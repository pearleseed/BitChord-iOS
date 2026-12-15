import AudioCache
import AudioDSP
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Replay

// Ports playback/PlayerConnection.kt (the UI's view of the player) and the controller glue
// PlaybackService.kt and MainActivity.kt spread between them: the queue model (PlaybackQueue)
// drives the engine (Playback), the engine reports back, and everything the UI shows about
// playback is read from here.

/// Where the player is, for the mini player's spinner and the audio pipeline readout.
enum PipelineStatus: Hashable {
    /// Nothing loaded.
    case idle
    /// Waiting for a stream URL (the source race, YouTube's client walk).
    case resolving
    /// Stream in hand, waiting on bytes.
    case buffering
    case playing
    case paused
    /// The queue ran out; play starts the last track over.
    case ended
    /// The current track could not be played.
    case failed(String)
}

/// A one-line confirmation or refusal after a queue action (Android's QueueActionNotice).
struct QueueNotice: Identifiable, Hashable {
    let id = UUID()
    var message: String
    var symbol: String?
}

/// Told about playback as it happens: scrobbling, Discord, Replay, YouTube history, the widget.
@MainActor
protocol PlaybackEventObserver: AnyObject {
    /// `song` became the current track. `previous` finished (`listened`) or was skipped.
    func playback(
        didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool,
        previousPositionMs: Int64)
    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64)
    /// Every checkpoint while playing (about every five seconds) and on pause/seek.
    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool)
    /// The final song completed without a transition to another row.
    func playbackQueueEnded(_ song: Song, positionMs: Int64)
    /// Playback stopped with nothing current (the queue was cleared).
    func playbackDidStop()
    /// The current track's like status changed.
    func playback(didChangeLike status: LikeStatus, song: Song)
}

extension PlaybackEventObserver {
    func playback(
        didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool,
        previousPositionMs: Int64
    ) {}
    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {}
    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {}
    func playbackQueueEnded(_ song: Song, positionMs: Int64) {}
    func playbackDidStop() {}
    func playback(didChangeLike status: LikeStatus, song: Song) {}
}

/// The app's one player API.
///
/// Binds ``PlaybackQueueController`` (what plays, in which order) to ``AudioPlayerEngine`` (how
/// it sounds): a queue change loads the named entry into the engine; the engine asks the queue
/// what follows for its gapless preload and crossfade, and reports when it moved on by itself so
/// the queue follows. Streams are resolved lazily through ``PlaybackSourceFactory`` under the
/// per-network ceiling and served through the audio cache; the DSP chain sits in the engine's tap.
@MainActor
@Observable
final class PlayerController {
    // MARK: Collaborators

    @ObservationIgnored let engine: AudioPlayerEngine
    @ObservationIgnored let queue: PlaybackQueueController
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let sources: PlaybackSourceFactory
    @ObservationIgnored let likeState: LikeState
    @ObservationIgnored let processors: [AudioDSPProcessor]
    /// Sends a rating to YouTube Music; nil keeps likes on the device (signed out, tests).
    @ObservationIgnored var rate: (@Sendable (String, LikeStatus) async throws -> Void)?
    /// Finds the song ↔ music video counterpart of a track (InnerTube's resolveAudio/resolveVideo).
    @ObservationIgnored var versionFinder: (@MainActor (Song) async -> Song?)?
    /// Measures the offset between two versions (Automix's VersionAudioAligner), in ms.
    @ObservationIgnored var versionAligner: (@MainActor (Song, Song) async -> Int64?)?
    /// Whether a Listen Together party member put the current track on, for "Played by".
    @ObservationIgnored var playedBy: (@MainActor (Song) -> String?)?
    /// The second look for a better copy of a track that started below what was asked for
    /// (PlaybackPolicy's QualityUpgrade). Nil: no upgrades (tests that don't ask for them).
    @ObservationIgnored var qualityUpgrades: QualityUpgradeController? {
        didSet { qualityUpgrades?.player = self }
    }
    /// Automix's planner, for its analysis readout (``automixPair``).
    @ObservationIgnored weak var automix: AutomixTransitionPlanner?
    /// Listen Together's say over play and pause (``ListenTogetherSession``): true means the party
    /// handled the press (a locked listener's own pause, or a play held for the party's start).
    @ObservationIgnored var partyTransport: (@MainActor (_ playing: Bool) async -> Bool)?
    /// Tells Listen Together the listener moved the playhead, so the party follows.
    @ObservationIgnored var partySeekIntent: (@MainActor () -> Void)?
    @ObservationIgnored var observers: [ObjectIdentifier: PlaybackEventObserver] = [:]
    @ObservationIgnored var trackers: [ChangeTracker] = []
    /// Monotonically bumped on every user playback command so transient overlays (like annual
    /// Replay clips) can detect that the listener took over main playback and cancel restoration.
    @ObservationIgnored var userPlaybackCommandEpoch: UInt64 = 0
    @ObservationIgnored var userPlaybackCommandHandlers: [UUID: @MainActor () -> Void] = [:]

    // MARK: Observable state

    /// The resolved stream behind the current track: its source and declared format (stats for
    /// nerds), loudness. Nil until the stream resolves, and for files on the device.
    var currentStream: ResolvedStream?
    /// The latest queue action's notice, for the toast above the mini player.
    var notice: QueueNotice?
    /// A version swap (song ↔ video, revert, upgrade) is under way.
    var isSwappingVersion = false
    /// How far the last song ↔ music video switch got lining the two cuts up (fetching,
    /// measuring, aligned with its offset, failed), for stats for nerds. Scoped to its pair: a
    /// view should ignore a status whose ids don't name the playing track.
    var versionAlignment: VersionAlignmentStatus?
    /// In a Listen Together party: transitions stay off (every device must change track at the
    /// same moment) and Automix measures nothing.
    var isInParty = false {
        didSet {
            updateTransitionSuspension()
            if isInParty { queue.dismissUndo() }
        }
    }

    /// Set while the queue follows a move the engine already made, so the queue's report of it
    /// isn't loaded into the engine a second time.
    @ObservationIgnored var followingEngine = false
    @ObservationIgnored var lastStartedSong: Song?
    /// The last checkpointed position of each item, in ms. The engine resets its own `position`
    /// before announcing a track it had to open itself (nothing preloaded, or a skip), so the
    /// track that just ended is read from here.
    @ObservationIgnored var lastCheckpointMs: [String: Int64] = [:]
    /// The item whose first checkpoint is still to come: the engine takes it before it has moved
    /// its position onto the new item, so on a preloaded advance it carries the track before's end.
    @ObservationIgnored var awaitingFirstCheckpoint: String?
    @ObservationIgnored var lastReportedPlaying = false
    @ObservationIgnored var reopenCount = 0
    @ObservationIgnored var holdingTransitionsForSwap = false
    /// A video the listener deliberately switched back to from its audio version: the music-only
    /// preference must leave it alone until the playing song changes (Android's `keepVideoId`).
    @ObservationIgnored var keepVideoId: String?
    /// The last cache read-ahead update this player asked for. Cache updates are chained through
    /// this so a stop's cancellation can never overtake the plan a queue set right after it.
    @ObservationIgnored var readAheadJob: Task<Void, Never>?
    /// How long after a track starts the partial add-on copies behind it are dropped (Android's
    /// `FOREIGN_CACHE_PURGE_DELAY_MS`): long enough for a crossfade to be done with the outgoing
    /// track, and for a run of skips to come to rest.
    @ObservationIgnored var addonCachePurgeDelay: Duration = .seconds(30)
    @ObservationIgnored var addonCachePurge: Task<Void, Never>?
    /// Streams that resolved for a queue row *before* it became the current track, keyed by engine
    /// item id. The engine preloads the next item for a gapless or crossfaded advance, so its stream
    /// resolves while the previous song still plays; holding it here lets ``trackStarted(_:reason:)``
    /// apply it the moment the row is reached, exactly as a live resolution would. Bounded to a
    /// handful, and pruned to the rows still queued.
    @ObservationIgnored var heldStreams: [String: ResolvedStream] = [:]
    /// The order ids were first held in, so the bound drops the oldest first.
    @ObservationIgnored var heldStreamOrder: [String] = []
    /// Where the engine's last failure left the playhead, by engine item id: a fallback to YouTube
    /// picks up there.
    @ObservationIgnored var failedAt: (itemID: String, position: TimeInterval)?
    /// How many resolved-but-not-yet-current streams to keep. Two decks preload at most a couple of
    /// items; a handful covers a rapid skip through the queue.
    static let heldStreamLimit = 8

    init(
        engine: AudioPlayerEngine,
        queue: PlaybackQueueController,
        settings: AppSettings,
        sources: PlaybackSourceFactory,
        likeState: LikeState,
        processors: [AudioDSPProcessor] = []
    ) {
        self.engine = engine
        self.queue = queue
        self.settings = settings
        self.sources = sources
        self.likeState = likeState
        self.processors = processors
        queue.queueLabel = L10n.queue
        queue.onCurrentItemChange = { [weak self] change in self?.queueDidChangeItem(change) }
        engine.delegate = self
        engine.sourceRecovery = { [weak self, sources] item, reason in
            if let self, await self.fellBackToYouTube(item, reason: reason) { return nil }
            return await sources.recoveredSource(for: item, reason: reason)
        }
        sources.onResolved = { [weak self] itemID, stream in self?.streamResolved(itemID: itemID, stream: stream) }
        sources.onOpenedFromDisk = { [weak self] itemID in self?.openedFromDisk(itemID: itemID) }
        sources.onLoudness = { [weak self] videoId in
            guard let self else { return }
            for processor in self.processors { processor.loudnessArrived(forTrack: videoId) }
            // A lossless copy that began with no figure plays with no tap: this gives it one.
            self.engine.audioProcessingDidChange()
        }
        bindSettings()
        bindQueue()
        bindMusicOnlyConversion()
    }

    /// An automatic conversion was refused because a transition was under way; it runs again when
    /// the transition ends.
    @ObservationIgnored var musicOnlyWaitingForMix = false

    /// An automatic conversion was refused because another switch was still under way; it runs
    /// again when that one ends.
    @ObservationIgnored var musicOnlyWaitingForSwap = false

    /// The row an automatic conversion paused while it looks the other cut up, over a listener who
    /// was playing. That pause is the lookup's, not theirs: a skip off the row meanwhile carries
    /// their playing on to the next one (see ``queueDidChangeItem(_:)``), and a pause they press
    /// meanwhile drops it so nothing resumes over them.
    @ObservationIgnored var musicOnlyHold: Song?

    /// Version lookups by video id, in flight or answered: the music-only preference looks the next
    /// videos' audio versions up while the current track plays, so their switch needs no search.
    @ObservationIgnored var versionLookups: [String: Task<Song?, Never>] = [:]
    @ObservationIgnored var versionLookupOrder: [String] = []
    /// How many videos ahead the music-only preference converts: a quick skip through two or three
    /// still lands on songs the engine could preload.
    static let musicOnlyLookahead = 3
    /// An automatic conversion this close to the start of a track starts the song from its top, so
    /// the two cuts aren't measured (seconds of fetching and decoding for nothing heard yet).
    static let musicOnlyFromTheTopSeconds: TimeInterval = 3

}
