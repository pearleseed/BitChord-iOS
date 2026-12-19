import AVFoundation
import AudioCache
import BitChordCore

/// One item built for one deck: the `AVPlayerItem`, its tap, and what the engine knows about it.
@MainActor
final class DeckEntry {
    let item: PlayableItem
    let playerItem: AVPlayerItem
    let asset: AVURLAsset
    /// The asset-level audio track. Nil for a streaming playlist (HLS), whose tracks only exist
    /// on the player item once variants load; such an item plays without a processing tap.
    let audioTrack: AVAssetTrack?
    /// File format only. Transfer counters and adaptive stream formats are always live.
    var localFormatStats: PlaybackStats?
    let trackFormat: AudioTrackFormat
    let content: AudioContentKind
    let loudnessDb: Double?
    let declaredFormat: StreamFormat?
    /// The tap's context while the item is processed; nil while it plays without one.
    var tap: TapContext?
    private(set) var signalPath: PlaybackSignalPath = .unprocessed
    /// Where playback is trimmed to end because of a silent outro, when skip silence found one.
    private(set) var trimmedEnd: TimeInterval?
    /// The whole length the cache's source knows ahead of the bytes (a segmented copy's playlist).
    let knownLength: TimeInterval?

    init(
        item: PlayableItem,
        playerItem: AVPlayerItem,
        asset: AVURLAsset,
        audioTrack: AVAssetTrack?,
        trackFormat: AudioTrackFormat,
        loudnessDb: Double?,
        declaredFormat: StreamFormat?
    ) {
        self.item = item
        self.playerItem = playerItem
        self.asset = asset
        self.audioTrack = audioTrack
        self.trackFormat = trackFormat
        self.content = AudioContentKind.classify(trackFormat, declared: declaredFormat)
        self.loudnessDb = loudnessDb
        self.declaredFormat = declaredFormat
        self.knownLength = AudioStreamCache.knownDuration(of: asset)
    }

    /// Puts the item on `path`: a tap calling `context` for ``PlaybackSignalPath/processed``, no
    /// tap for anything else. Swapping a playing item's audio mix is supported by AVFoundation and
    /// takes effect within a render cycle, so a DSP setting switched on mid-track reaches a
    /// bit-transparent item without reopening it. Returns the path actually in effect.
    @discardableResult
    func apply(_ path: PlaybackSignalPath, context: @autoclosure () -> TapContext) -> PlaybackSignalPath {
        guard path != signalPath || (path == .processed && tap == nil) else { return signalPath }
        if path == .processed {
            let made = context()
            if let audioTrack, let mix = AudioTap.audioMix(for: audioTrack, context: made) {
                playerItem.audioMix = mix
                tap = made
                signalPath = .processed
            } else {
                playerItem.audioMix = nil
                tap = nil
                signalPath = .unprocessed
            }
        } else {
            playerItem.audioMix = nil
            tap = nil
            signalPath = path
        }
        return signalPath
    }

    /// The decoder's length once the item has loaded, else the catalogue's. A segmented copy
    /// still arriving shows its playlist's length while AVFoundation, counting only the fragments
    /// it has read, says less; once whole, AVFoundation's own figure stands.
    var duration: TimeInterval? {
        if let knownLength, isStillArriving { return knownLength }
        let decoded = playerItem.duration
        if decoded.isNumeric, decoded.seconds.isFinite, decoded.seconds > 0 { return decoded.seconds }
        return item.duration
    }

    /// Whether a seek here lands where it says. Not one in a raw FLAC or MP3 opened for a play from the
    /// top (see ``AudioStreamCache/preciselyTimed(_:)``): the engine reopens it for a mid-song seek.
    var isPreciselyTimed = true

    /// Whether the deck may stop this item for bytes still arriving (``PlaybackDeck/holdForBytes()``).
    var holdsForBytes = true

    /// Whether AVFoundation knows less of this segmented copy than its playlist says there is.
    var isStillArriving: Bool {
        guard let knownLength else { return false }
        let decoded = playerItem.duration
        guard decoded.isNumeric, decoded.seconds.isFinite, decoded.seconds > 0 else { return true }
        return decoded.seconds < knownLength - Self.arrivingMargin
    }

    /// How far short of the known length AVFoundation's figure must be to count as a copy still
    /// arriving: it lags by at least a segment (seconds), and is within a frame once the copy is whole.
    static let arrivingMargin: TimeInterval = 1

    /// Where the item stops: its trimmed end, else its length.
    var effectiveEnd: TimeInterval? { trimmedEnd ?? duration }

    /// How far past `position` an item that reported its end there still has to be off for it not
    /// to count as finished: more than a catalogue's rounding, less than the shortest gap worth
    /// getting back.
    static let shortEndMargin: TimeInterval = 3

    /// The length this item is known to have, when an end reported at `position` falls well short
    /// of it; nil for an end where it should be, or a length nobody knows. The catalogue's figure
    /// counts only through the cache: anywhere else the decoder has the whole file's length.
    func lengthBeyondEnd(at position: TimeInterval) -> TimeInterval? {
        let catalogue = asset.url.scheme == AudioStreamCache.urlScheme ? item.duration ?? 0 : 0
        let known = trimmedEnd ?? max(duration ?? 0, catalogue)
        return known - position > Self.shortEndMargin ? known : nil
    }

    /// What AVFoundation has loaded, for the log.
    var loadedDescription: String {
        playerItem.loadedTimeRanges.map(\.timeRangeValue)
            .map { String(format: "%.1f-%.1fs", $0.start.seconds, $0.end.seconds) }.joined(separator: ", ")
    }

    func trimEnd(at time: TimeInterval?) {
        trimmedEnd = time
        playerItem.forwardPlaybackEndTime = time.map { CMTime(seconds: $0, preferredTimescale: 1_000) } ?? .invalid
    }
}

/// What a deck tells the engine.
enum DeckEvent {
    /// The queue player moved on to the queued entry by itself (gapless advance).
    case advanced(from: DeckEntry, next: DeckEntry)
    /// The current entry played to its end and the deck stopped there (nothing queued, or
    /// automatic advance switched off).
    case endedWithoutAdvancing(DeckEntry)
    case itemReady(DeckEntry)
    case itemFailed(DeckEntry, Error)
    case timeControlChanged
    case stalled(DeckEntry)
    /// The entry the deck is holding has the bytes it stopped for on disk and the player hasn't
    /// taken them up.
    case bytesArrivedWhileHeld(DeckEntry)
}

/// One of the engine's two players.
///
/// An `AVQueuePlayer` holding the current entry and, for a gapless advance, the entry queued after
/// it: the queue player opens the next item while the current one plays and switches without a gap.
/// A crossfade needs the next track on the *other* deck, so the controller loads it there instead
/// and the queued copy here is dropped as the fade starts.
@MainActor
final class PlaybackDeck: TransitionDeck {
    let id: PlaybackDeckID
    let player: AVQueuePlayer
    let binding: DeckProcessorBinding
    var onEvent: ((PlaybackDeck, DeckEvent) -> Void)?

    var current: DeckEntry? {
        didSet { if current !== oldValue { stopHolding() } }
    }
    var queued: DeckEntry?
    var hasEnded = false
    var failure: Error?
    /// The listener's intent on this deck, which is what the play/pause glyph shows. AVPlayer's own
    /// rate drops to 0 at the end of an item and while waiting, so it can't answer this.
    var wantsToPlay = false
    /// Whether an item that ends moves straight on to the queued one. Off while "sleep after this
    /// track" is armed, so the next track is never heard.
    var advancesAutomatically = true { didSet { updateActionAtItemEnd() } }
    var pendingSeek: TimeInterval?
    /// Preroll state for a deck armed to start a crossfade: requested, running, done.
    var wantsPreroll = false
    var prerolling = false
    var prerolled = false
    var retriedPreroll = false
    var filter = TransitionFilterCutoffs.open
    /// The current entry has stalled since it started (or was last sought): it then waits for
    /// ``resumeBuffer`` rather than ``startBuffer`` before it is started again.
    var rebuffering = false
    /// Where the buffer ended when ``startIfBuffered()`` last started the current entry: it starts it
    /// again only on more than that, so a stream that won't play what it has isn't kicked in a loop.
    var startedOnBufferEnd: TimeInterval?
    /// The current entry's "nothing buffered at the playhead" was logged: once per entry is enough.
    var reportedNothingBuffered = false
    /// Stopped at the end of what AVFoundation has read of a copy still arriving, until more has
    /// (see ``holdForBytes()``). The listener still wants it playing, so it shows as buffering.
    var isHeldForBytes = false
    var holdTask: Task<Void, Never>?
    var playerObservations: [NSKeyValueObservation] = []
    var itemObservations: [ObjectIdentifier: [NSKeyValueObservation]] = [:]
    var itemNotifications: [ObjectIdentifier: [NSObjectProtocol]] = [:]
    var timeObserver: Any?

    init(id: PlaybackDeckID, processor: PlaybackAudioProcessor?) {
        self.id = id
        self.player = AVQueuePlayer()
        self.binding = DeckProcessorBinding(processor: processor)
        player.actionAtItemEnd = .pause
        playerObservations.append(
            player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.currentItemChanged() } }
            })
        playerObservations.append(
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.startIfBuffered()
                        self.onEvent?(self, .timeControlChanged)
                    }
                }
            })
        // The reason can turn from "evaluating" to "minimizing stalls" with the status unchanged.
        playerObservations.append(
            player.observe(\.reasonForWaitingToPlay, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.startIfBuffered() } }
            })
    }

    /// Audio in hand before a stream that is waiting on its bytes is started anyway, and after a
    /// stall: Android's `START_PLAYBACK_MS` and `RESUME_PLAYBACK_MS`. More after a stall, which says
    /// the link really is struggling and a second in hand only buys the next one.
    static let startBuffer: TimeInterval = 0.5
    static let resumeBuffer: TimeInterval = 2

    // MARK: - Transport

    /// The deck's gain. Held here as well as on the player: an `AVPlayer` with no item can drop a
    /// volume set while it is empty (measured on macOS: a retired deck set back to 1 still read as
    /// the gain it had faded out on), and the next transition would then bring the incoming track in
    /// already turned down. Re-applied whenever an item goes onto the player.
    var storedVolume: Float = 1
    var fadingThroughTap = false
    // Keep the transition envelope independent from the sleep timer.
    var sleepGain: Float = 1 {
        didSet { applyVolume() }
    }

    func applyVolume() {
        // Changing AVQueuePlayer.volume with a preloaded successor can restart the
        // outgoing tap near the handoff. Keep the player gain stable for that deck.
        if fadingThroughTap, let tap = current?.tap,
            let format = tap.currentFormat, format.isFloat, format.bitsPerChannel == 32
        {
            tap.setOutgoingGain(storedVolume * sleepGain)
        } else {
            fadingThroughTap = false
            player.volume = storedVolume * sleepGain
        }
    }

    // MARK: - Bytes still arriving

    /// How close to the end of what's loaded a copy still arriving is stopped. Three position ticks,
    /// so a tick that comes late still lands before the end.
    static let holdMargin: TimeInterval = 0.75
    /// Audio in hand before it plays on: Android's `RESUME_PLAYBACK_MS`.
    static let resumeAhead: TimeInterval = 2

    /// How much is fetched before a held copy is opened again: more than a segment, so the next open
    /// has a whole fragment past the playhead, and few enough stops on a link that can't keep up.
    static let fetchAhead: TimeInterval = 10
    /// How long a hold waits on a link that brings nothing before it counts as a failure.
    static let stallLimit: Duration = .seconds(90)

}
