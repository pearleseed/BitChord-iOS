import BitChordCore
import Foundation
import Observation

// Ports the queue half of playback/PlaybackService.kt (transition bookkeeping, AutoPlay, repeat,
// shuffle toggle, restart persistence, stations, the session's queue-jump rule), the queue
// operations MainActivity.kt performs through the MediaController (play, play next, add to queue,
// start radio, jump, remove, move, clear, dislike skip) and PlayerConnection.kt's playSongs.

/// The playback queue: the one owner of what plays next.
///
/// On Android the queue lives in ExoPlayer, and the service reacts to its callbacks. Here the queue
/// is a plain model the playback engine follows: the engine loads whatever
/// ``onCurrentItemChange`` names, and reports back through ``trackDidFinish()`` and
/// ``recordPlayhead(positionMs:isPlaying:)``. Every rule the service applied on a transition —
/// bounded history, consuming played user-queue entries, topping AutoPlay up, persisting the
/// restart snapshot — runs here, whichever path moved the queue.
///
/// Two kinds of edit, as on Android:
/// - **User intents** (``playFrom(_:index:source:)``, ``playNext(_:)``, ``jump(to:)``,
///   ``removeFromQueue(at:)`` …) are refused while a party's host has locked control, and report
///   ``onLocalIntent`` so a party can publish them.
/// - **Programmatic edits** (``setItems(_:startIndex:startPositionMs:playback:)``,
///   ``insertItems(_:at:)``, ``removeItems(in:)``, ``moveItem(from:to:)``,
///   ``replaceItems(in:with:)``, ``seek(toItem:positionMs:)``) are what a sync layer uses to
///   reconcile the queue with a party's. They are never refused and never reported.
///
/// Set ``onCurrentItemChange`` before calling ``restore()``, and call
/// ``flushPersistence(positionMs:isPlaying:)`` when the app leaves the foreground.
@MainActor
@Observable
public final class PlaybackQueueController {

    /// The queue. Replaced as a whole on every change.
    public internal(set) var state: PlaybackQueueState {
        didSet {
            let now = state.currentSong
            if now != currentSong { currentSong = now }
        }
    }

    /// The playing row, the same as `state.currentSong` but observed on its own: every visible list
    /// row asks whether it is the one playing, and reading that through ``state`` re-rendered them
    /// all on any queue edit, an append or a reorder far down the list included.
    public internal(set) var currentSong: Song?

    /// Latest-action undo token for the personal queue, cleared on consumption, replacement, or party takeover.
    public internal(set) var undoToken: QueueUndoToken?

    /// Monotonically increases whenever the queue is replaced or a party takes over, invalidating prior undo tokens.
    @ObservationIgnored public internal(set) var queueRevision: UInt64 = 0

    /// The Listen Together party this device is in, if any. The app keeps it current.
    public var party: AutoplayPartyContext = .solo {
        didSet { partyDidChange(from: oldValue) }
    }

    /// The localised generic source name ("Queue") for entries with no page of their own.
    public var queueLabel = "Queue"

    /// The engine's hook: load and play (or not) the entry named. See ``QueueItemChange``.
    @ObservationIgnored public var onCurrentItemChange: (@MainActor (QueueItemChange) -> Void)?

    /// Called for every queue edit the user asked for, so a party can publish it (Android's
    /// `onUserIntent`). Programmatic edits and AutoPlay's own appends don't call it.
    @ObservationIgnored public var onLocalIntent: (@MainActor () -> Void)?

    /// In a party, AutoPlay's tracks go to the party rather than straight into this queue: the
    /// server's state broadcast then reconciles every device, this one included, so the AutoPlay
    /// section is identical for all listeners. Return true once the party's queue shows the tracks
    /// (Android waits up to ``AutoplayPolicy/partyQueueEchoTimeout``); false means refused, and the
    /// seed is released so AutoPlay can try again.
    @ObservationIgnored public var partyAutoplaySupplier: (@MainActor ([Song]) async -> Bool)?

    /// In a party the AutoPlay switch is the party's: this forwards a toggle to it.
    @ObservationIgnored public var partyAutoplayToggle: (@MainActor (Bool) -> Void)?

    public let settings: AppSettings
    public let sleepTimer: SleepTimer?
    @ObservationIgnored var lastPlayed: LastPlayedStore?
    @ObservationIgnored var partyStash: PartyPersonalQueueStash?
    @ObservationIgnored var listenerChangedInParty = false
    let autoplayLoader: AutoplayLoader?

    // Test seams.
    @ObservationIgnored var shuffler: QueueShuffle.Shuffler = QueueShuffle.randomShuffler
    @ObservationIgnored var autoplayEmptyRefreshDelay: Duration = AutoplayPolicy.emptyRefreshDelay

    /// Entry ids in their pre-shuffle order. Empty while shuffle is off.
    @ObservationIgnored var shuffleOriginal: [String] = []
    /// Index in the live queue that entry zero of the persisted window stands for.
    @ObservationIgnored var persistedQueueStart = 0
    @ObservationIgnored var playheadMs: Int64 = 0
    @ObservationIgnored var isPlaying = false
    /// The last track finished with nothing after it. Tracks appended now play on by themselves.
    @ObservationIgnored var queueEnded = false
    /// Invalidates an in-flight "Start radio" when a later play request wins.
    @ObservationIgnored var playRequestGeneration = 0

    @ObservationIgnored var autoplayTask: Task<Void, Never>?
    @ObservationIgnored var autoplayGeneration = 0
    @ObservationIgnored var autoplayLoading = false
    /// The track AutoPlay last loaded for, so the several callbacks one edit causes load once.
    @ObservationIgnored var autoplaySeed: String?
    /// Optional fallback loader for playlist/album continuations when a source doesn't supply one.
    @ObservationIgnored public var continuationLoader: (@Sendable (String) async throws -> QueueContinuation.Page)?
    @ObservationIgnored var continuation: QueueContinuation?
    @ObservationIgnored var continuationContextEntries = QueueContinuation.SeenContextEntries()
    @ObservationIgnored var continuationGeneration = 0
    @ObservationIgnored var continuationTask: Task<Void, Never>?
    @ObservationIgnored var continuationSource: QueueSource?
    @ObservationIgnored var continuationPageLoader: (@Sendable (String) async throws -> QueueContinuation.Page)?
    /// Entry ids rotated from history to the tail under repeat-all so new continuation pages insert
    /// ahead of the wrapped loop rather than behind already-played cycle tracks.
    @ObservationIgnored var repeatCycleTailIds: Set<String> = []
    /// What AutoPlay had queued when repeat-all was switched on, and the track it followed.
    ///
    /// Repeat-all loops the queue as it stands, so AutoPlay's endless supply of new tracks comes out
    /// of it first. Fetching a replacement mix when repeat goes off again is the obvious thing and
    /// the wrong one: the track queued next has usually been analysed for the transition into it by
    /// then, and a different track there spends that analysis again. Turning repeat on and back off
    /// should leave the queue where it found it.
    @ObservationIgnored var repeatAllStash: [Song] = []
    @ObservationIgnored var repeatAllStashSeed: String?
    /// Every song AutoPlay has offered or played this session, for "Don't repeat suggestions" once
    /// a song scrolls out of the live queue. Never persisted: a fresh launch is a fresh session.
    @ObservationIgnored var sessionSongHistory: [Song] = []

    /// - Parameters:
    ///   - settings: shuffle, repeat and AutoPlay are read from and written back to it.
    ///   - lastPlayed: the restart snapshot; nil keeps nothing across launches.
    ///   - partyStash: the personal queue put aside during a party.
    ///   - radioSource: where AutoPlay and "Start radio" get related songs; nil disables both.
    ///   - sleepTimer: consulted when a track finishes ("end of this track").
    public init(
        settings: AppSettings,
        lastPlayed: LastPlayedStore? = nil,
        partyStash: PartyPersonalQueueStash? = nil,
        radioSource: (any AutoplayRadioSource)? = nil,
        sleepTimer: SleepTimer? = nil
    ) {
        self.settings = settings
        self.lastPlayed = lastPlayed
        self.partyStash = partyStash
        self.autoplayLoader = radioSource.map(AutoplayLoader.init(source:))
        self.sleepTimer = sleepTimer
        // Shuffle and repeat are restored from settings on launch; the queue itself by restore().
        state = PlaybackQueueState(repeatMode: settings.repeatMode, shuffleEnabled: settings.shuffleEnabled)
    }

    /// Past this point in a track, "previous" restarts it instead of going to the previous one.
    public static let restartThresholdMs: Int64 = 10_000

}
