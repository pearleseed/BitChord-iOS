import AVFoundation
import BitChordCore
import Observation

/// The playback engine: AVFoundation in place of the Android service's ExoPlayer pair.
///
/// Plays one ``PlayableItem`` at a time on one of two `AVQueuePlayer` decks, preloading the item
/// after it for a gapless advance, or loading it on the other deck for a crossfade or an Automix
/// transition (``TransitionSpec``). Every item carries an `MTAudioProcessingTap` that runs the
/// app's DSP chain (``PlaybackAudioProcessor``) and a silence detector. The engine publishes Now
/// Playing info, takes remote commands, manages the iOS audio session (interruptions, "headphones
/// unplugged" pauses), executes the sleep timer, skips silence, retries failed streams through
/// ``sourceRecovery``, and samples stream stats.
///
/// It does not own the queue: the app answers ``AudioPlayerEngineDelegate/audioPlayerEngine(_:itemAfter:)``
/// and moves its queue when told the item changed. All state is `@Observable`; ``position`` is kept
/// apart from everything else so only a scrubber that reads it redraws four times a second.
@MainActor
@Observable
public final class AudioPlayerEngine {
    /// Past this point, "previous" restarts the track instead of going back one (Android's
    /// `BACK_RESTARTS_AFTER_MS`).
    public static let backRestartsAfter: TimeInterval = 10
    public static let speedRange: ClosedRange<Float> = 0.5...2
    public static let crossfadeRange: ClosedRange<TimeInterval> = 0...12

    // MARK: - Observable state

    /// The item the session is on. Changes the moment a crossfaded track becomes audible.
    public internal(set) var currentItem: PlayableItem?
    /// What plays next, as the delegate last answered.
    public internal(set) var upcomingItem: PlayableItem? {
        didSet { updatePeriodicTasks() }
    }
    /// The listener's intent — what the play/pause button shows. True while buffering towards play.
    public internal(set) var playWhenReady = false
    /// Audio is actually advancing.
    public internal(set) var isPlaying = false {
        didSet { updatePeriodicTasks() }
    }
    /// Waiting on a stream: opening the item (including the source's own resolution) or a stall.
    public internal(set) var isBuffering = false
    /// The last item finished with nothing after it; ``play()`` starts it over.
    public internal(set) var hasEnded = false
    /// Seconds into ``currentItem``.
    public internal(set) var position: TimeInterval = 0
    /// Length of ``currentItem``: the decoder's once known, else the catalogue's; 0 when unknown.
    public internal(set) var duration: TimeInterval = 0
    public internal(set) var lastError: PlaybackError?
    public internal(set) var stats: PlaybackStats?
    /// How ``currentItem``'s audio reaches the output: through the DSP tap, bit-transparent
    /// (lossless with nothing to process), or passed through for spatial rendering (Atmos). Nil
    /// until the item has opened. What the audio pipeline dialog reports.
    public internal(set) var signalPath: PlaybackSignalPath?
    public internal(set) var sleepTimer: SleepTimerState?
    /// A crossfade or Automix transition (or the sleep timer's fade-out) is in flight.
    public internal(set) var isTransitioning = false
    /// The transition in flight does something a plain crossfade couldn't (see
    /// ``TransitionSpec/isRealMix``); what the Android scrubber lit up for.
    public internal(set) var isSmartMixInProgress = false
    /// Where the planned Automix transition sits on the current track, when the planner lets it show.
    public internal(set) var transitionWindow: TransitionWindow?
    /// Live snapshot of the active or just-settled deck transition for UI presentation.
    public internal(set) var transitionHandoff: TransitionHandoff?

    var storedRate: Float = 1
    var storedCrossfade: TimeInterval = 0 {
        didSet { updatePeriodicTasks() }
    }
    var storedSkipSilence = false
    var storedSubtitle: String?
    var storedTransitionsSuspended = false {
        didSet { updatePeriodicTasks() }
    }
    /// The resolved animated covers for the current item; the app sets them, item changes clear them.
    var storedAnimatedArtworks: [NowPlayingAnimatedArtwork] = []

    /// Let ``transitionPlanner`` time each transition. Independent of ``crossfadeDuration``, which it
    /// only uses as the fallback length.
    public var automixEnabled = false {
        didSet { updatePeriodicTasks() }
    }

    @ObservationIgnored public weak var delegate: AudioPlayerEngineDelegate?
    @ObservationIgnored public weak var transitionPlanner: TransitionPlanning?
    /// Called when an item fails, to get a fresh source for it (see ``RecoveryReason``).
    @ObservationIgnored public var sourceRecovery: PlaybackSourceRecovery?
    /// Told of every audio-session event after the engine has acted on it, so a host that follows
    /// something else (Listen Together) can tell a pause the user asked for from one the system did.
    @ObservationIgnored public var onAudioSessionEvent: ((AudioSessionEvent) -> Void)?

    // MARK: - Internals

    @ObservationIgnored let configuration: Configuration
    @ObservationIgnored let clock: PlaybackClock
    @ObservationIgnored var deckA: PlaybackDeck
    @ObservationIgnored var deckB: PlaybackDeck
    @ObservationIgnored var active: PlaybackDeck
    @ObservationIgnored var standby: PlaybackDeck
    @ObservationIgnored var crossfade: CrossfadeController!
    @ObservationIgnored var recovery = RecoveryLedger()
    @ObservationIgnored let processors: [PlaybackDeckID: PlaybackAudioProcessor]
    @ObservationIgnored var nowPlaying: NowPlayingPublishing?
    @ObservationIgnored var remoteCommands: RemoteCommandRegistering?
    @ObservationIgnored let artwork: NowPlayingArtworkLoader
    @ObservationIgnored var feedbackStatus: LikeStatus = .indifferent
    #if os(iOS)
        @ObservationIgnored var audioSession: AudioSessionControlling?
    #endif
    @ObservationIgnored var resumeAfterInterruption = false

    // AVFoundation callbacks may arrive outside the task that created this session.
    let trackLog = TrackLog.shared
    @ObservationIgnored var isLoadingItem = false
    /// The item opened last and when it was asked for, until its first audio is logged: the one
    /// figure a slow start or a swap's silence is measured by.
    @ObservationIgnored var awaitingFirstAudio: (itemID: String, since: ContinuousClock.Instant)?
    /// The player said it was playing at `from` and its clock hasn't been seen to move since.
    @ObservationIgnored var clockWatch:
        (entry: DeckEntry, from: TimeInterval, since: ContinuousClock.Instant, after: String)?
    @ObservationIgnored var isShutDown = false
    @ObservationIgnored var tasks = EngineTasks()
    @ObservationIgnored var loadGeneration = 0
    @ObservationIgnored var swapGeneration = 0
    /// How the last swap's crossover began: how far the better copy was from the playing one, in
    /// the track's seconds (positive is ahead, a span skipped; negative behind, a span heard twice),
    /// and whether it was started in step by the host clock. Nil until the latest swap has crossed over
    /// (not when it was cut over instead).
    /// For the log and the tests.
    @ObservationIgnored var lastSwap: (skew: TimeInterval, inStep: Bool)?
    /// The item ``EngineTasks/preload`` is opening, so a refresh that asks for the same one leaves it be.
    @ObservationIgnored var preloadingItemID: String?
    @ObservationIgnored var preloadGeneration = 0
    @ObservationIgnored var openedAudio: [String: OpenedAudio] = [:]
    /// Opens still running, by item id, so a second caller waits on the first instead of resolving again.
    @ObservationIgnored var openingAudio: [String: AudioOpenFlight] = [:]
    @ObservationIgnored var restreamedMissingFiles: Set<String> = []
    /// Where the current item was last reopened for bytes it ran out of, and how many of them were
    /// on disk then (see ``itemEnded(_:genuine:)``).
    @ObservationIgnored var shortEnd: (itemID: String, at: TimeInterval, bytes: Int64)?
    @ObservationIgnored var skipSilenceState = SkipSilenceTracker()

    @MainActor
    struct EngineTasks {
        var load: Task<Void, Never>?
        /// The ``load`` task waiting to reopen after a media-services reset an item reported, which the
        /// other items reporting the same reset don't start again.
        var resetWait: Task<Void, Never>?
        /// A ``AudioPlayerEngine/replaceCurrent(with:whenReady:didCommit:)`` in flight.
        var swap: Task<Void, Never>?
        var swapDeadline: Task<Void, Never>?
        var preload: Task<Void, Never>?
        var arm: Task<Void, Never>?
        var stats: Task<Void, Never>?
        var sleep: Task<Void, Never>?
        var ticker: Task<Void, Never>?
        var sampler: Task<Void, Never>?

        mutating func cancelPlayback() {
            for task in [load, preload, arm, stats] { task?.cancel() }
        }

        mutating func cancelSwap() {
            swap?.cancel()
            swap = nil
            swapDeadline?.cancel()
            swapDeadline = nil
        }

        mutating func cancelSleep() {
            sleep?.cancel()
            sleep = nil
        }

        mutating func cancelAll() {
            cancelPlayback()
            cancelSwap()
            cancelSleep()
            ticker?.cancel()
            sampler?.cancel()
            ticker = nil
            sampler = nil
        }
    }

    @MainActor
    struct SkipSilenceTracker {
        var maps: [String: SilenceMap] = [:]
        var scans: [String: Task<Void, Never>] = [:]
        var failures: Set<String> = []
        /// The deck and entry the live skip-silence fallback is fast-forwarding, if it is.
        var liveSkip: (deck: PlaybackDeck, entry: DeckEntry)?

        mutating func cancelScans() {
            for task in scans.values { task.cancel() }
            scans.removeAll()
        }

        mutating func prune(keeping keep: Set<String>) {
            if maps.count > 16 {
                for key in maps.keys where !keep.contains(key) { maps[key] = nil }
            }
            for (key, task) in scans where !keep.contains(key) {
                task.cancel()
                scans[key] = nil
            }
        }
    }

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        self.clock = configuration.clock
        var processors: [PlaybackDeckID: PlaybackAudioProcessor] = [:]
        for id in PlaybackDeckID.allCases {
            if let processor = configuration.audioProcessorFactory?(id) { processors[id] = processor }
        }
        self.processors = processors
        deckA = PlaybackDeck(id: .deckA, processor: processors[.deckA])
        deckB = PlaybackDeck(id: .deckB, processor: processors[.deckB])
        active = deckA
        standby = deckB
        artwork = NowPlayingArtworkLoader(session: configuration.artworkSession)
        nowPlaying =
            configuration.nowPlayingPublisher
            ?? (configuration.integratesWithSystem ? SystemNowPlayingCenter() : nil)
        remoteCommands =
            configuration.remoteCommandCenter
            ?? (configuration.integratesWithSystem ? SystemRemoteCommandCenter() : nil)
        crossfade = CrossfadeController(host: self)
        crossfade.startLatency = CrossfadeController.initialStartLatency
        wire(deckA)
        wire(deckB)
        remoteCommands?.activate { [weak self] command in
            self?.dispatchRemoteCommand(command) ?? .noActionableNowPlayingItem
        }
        #if os(iOS)
            if configuration.integratesWithSystem {
                audioSession = AudioSessionController { [weak self] event in self?.handleAudioSessionEvent(event) }
            }
        #endif
    }

}
