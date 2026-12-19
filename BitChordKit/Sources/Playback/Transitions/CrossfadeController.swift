import BitChordCore
import Foundation

/// What the controller needs of a deck. The engine's ``PlaybackDeck`` is one; the tests drive fakes.
@MainActor
protocol TransitionDeck: AnyObject {
    var volume: Float { get set }
    /// Position in the deck's current item, seconds.
    var position: TimeInterval { get }
    /// The current item's length, when known.
    var knownDuration: TimeInterval? { get }
    var playWhenReady: Bool { get set }
    var isPlaying: Bool { get }
    /// Loaded and buffered at its position (Media3's `STATE_READY`).
    var isReadyToPlay: Bool { get }
    /// Stopped at the end of its item (`STATE_ENDED`).
    var hasEnded: Bool { get }
    /// Nothing loaded, or it failed (`STATE_IDLE`).
    var isIdle: Bool { get }
    func scheduleMix(with outgoing: TransitionDeck, at position: TimeInterval) -> Bool
    func setTransitionFilter(_ cutoffs: TransitionFilterCutoffs)
}

/// What the controller needs of the engine that owns it.
@MainActor
protocol CrossfadeHost: AnyObject {
    /// The deck the session is on right now. Swaps with the standby at every handoff.
    var activeTransitionDeck: TransitionDeck { get }
    /// The idle deck the next transition loads the incoming track onto.
    var standbyTransitionDeck: TransitionDeck { get }
    var transitionCurrentItem: PlayableItem? { get }
    var transitionUpcomingItem: PlayableItem? { get }
    /// Where the current item ends, allowing for a silent outro that skip silence trims.
    var transitionCurrentEnd: TimeInterval? { get }
    var transitionUpcomingDuration: TimeInterval? { get }
    /// The listener's crossfade length in seconds; 0 is off.
    var crossfadeSeconds: TimeInterval { get }
    var automixActive: Bool { get }
    var transitionPlanner: TransitionPlanning? { get }
    /// True in a Listen Together party or while a version swap owns the standby deck.
    var transitionsSuspended: Bool { get }
    var sleepsAfterCurrentTrack: Bool { get }
    var playbackSpeed: Float { get }
    var now: TimeInterval { get }

    /// Loads `item` onto the standby deck at `cue`, silent and paused, at `rate`.
    func armIncoming(_ item: PlayableItem, cue: TimeInterval, rate: Float)
    /// Moves the session onto the standby deck, which has just started the incoming track, and
    /// stops the outgoing deck advancing into it by itself.
    func handOffToStandby()
    /// Empties a deck and resets its volume, rate and filter.
    func retire(_ deck: TransitionDeck)
    func setRate(_ rate: Float, on deck: TransitionDeck)
    /// The sleep timer's fade-out finished: pause and disarm the timer.
    func finishSleepFade(on deck: TransitionDeck)
    func transitionStateChanged(isTransitioning: Bool)
    func mixInProgressChanged(_ inProgress: Bool)
    func transitionWindowChanged(_ window: TransitionWindow?)
    func transitionHandoffChanged(_ handoff: TransitionHandoff?)
}

/// A real crossfade: two tracks audible at once, the outgoing one falling as the incoming one rises
/// (port of the Android `CrossfadeController`).
///
/// ## Two decks, and which plays what
///
/// One player renders one item at a time, so at a track boundary the only gains available are 1 (no
/// fade) or 0 (silence). Overlap needs a second decoder. The two decks are peers: at any instant one
/// *is* the session and the other is idle, and they swap roles at every transition. To arm a
/// transition the standby is loaded with the **incoming** track, cued and silent. Loading the
/// incoming (never the outgoing) track on the standby means the two players never hold the same
/// audio, so there is nothing to align and no instant of audio rendered twice.
///
/// ## The handoff
///
/// Finishing the swap is a role change, not a seek: nothing is re-buffered. It happens as the
/// incoming track's first note sounds, not at the end of the blend, so the queue, the metadata and
/// the lock screen flip to the incoming song the moment it becomes audible. From then on the
/// outgoing deck is the idle one, still audible, being faded out.
///
/// ## Rules
///
/// - Crossfade is a property of tracks *running out*. A skip or a seek drops any blend in flight:
///   the point of pressing next is to stop hearing the current track.
/// - A pause parks the fade where it stands, because progress is read off the incoming track's
///   position rather than a clock, and the other deck follows the session's play/pause every tick.
/// - The fade is capped at a third of either track, so a long crossfade into a short track tightens
///   rather than swallowing it.
/// - Repeat-one never crossfades a track into itself; a Listen Together party never crossfades
///   (every member would start the next song at a different moment).
/// - With "sleep after this track" armed there is no next track: the outgoing one fades to silence
///   over the same span and pauses.
@MainActor
final class CrossfadeController {

    /// Ramp used when a fade is interrupted, so an interruption has no click in it.
    static let bailDuration: TimeInterval = 0.12
    /// Head start the standby gets to open the incoming track and buffer to its cue.
    static let armLead: TimeInterval = 4
    /// Longest a transition waits on an incoming track that won't become ready; past this the queue
    /// moves on plainly — a missed crossfade rather than a broken one.
    static let armTimeout: TimeInterval = 12
    /// Automix's overlap before analysis lands, when the listener has no crossfade length set.
    static let defaultSmartFallback: TimeInterval = 6
    /// Where ``startLatency`` starts before anything has been measured: what an `AVPlayer` with a
    /// post-effects tap measures on a Mac.
    static let initialStartLatency: TimeInterval = 0.25
    /// A measurement above this is a stall (the incoming deck buffering), not output latency.
    static let maxStartLatency: TimeInterval = 0.6

    var phase: Phase = .idle
    unowned let host: CrossfadeHost

    /// The deck the transition began on — the one being left. Held explicitly because the handoff
    /// moves it out from under the "active" name halfway through the fade.
    var outgoing: TransitionDeck?
    /// The deck carrying the arriving track. Becomes the session at the handoff.
    var incoming: TransitionDeck?
    /// Whether the handoff has happened, which decides who owns what if the transition is unwound.
    var handedOff = false
    var startRequested = false
    var scheduledStart = false
    var fadeSpan: TimeInterval = 0
    var lastTempoUpdate: TimeInterval = 0
    var releasePosition: TimeInterval = 0
    var armedSpeed: Float = 1
    static let releaseDuration: TimeInterval = 2
    var spec = TransitionSpec(startTime: 0, overlap: 0)
    /// Which setting armed this transition, so switching the *other* one off isn't read as the fade
    /// being turned off (an Automix transition normally runs with the crossfade length at zero).
    var smart = false
    var armedItemID: String?
    var armDeadline: TimeInterval = 0
    var bailStartedAt: TimeInterval = 0
    var bailFromGain: Float = 0
    var sleepFadeLength: TimeInterval = 0
    var sleepFadeStartPosition: TimeInterval = 0
    var sleepFadeStartGain: Float = 1
    var settledAt: TimeInterval?
    /// When the incoming deck was told to play, and whether its start latency has been measured yet
    /// for this transition.
    var fadeStartedAt: TimeInterval = 0
    var latencyMeasured = true
    /// Where the incoming deck stood when it was told to play: the spec's cue, or past it when the
    /// engine opened the track past a silent intro.
    var fadeCue: TimeInterval = 0
    /// Strictly increasing identifier assigned to each armed transition.
    var nextTransitionID: UInt64 = 0
    /// Handoff snapshot for the transition currently in flight.
    var activeHandoff: TransitionHandoff?
    var lastPublishedHandoff: TransitionHandoff?

    /// How long a deck told to play takes to be *heard*, in seconds of wall time: the fade is started
    /// this much early so the incoming track sounds at the planned point rather than after it.
    ///
    /// ExoPlayer starts a prepared player within a few milliseconds, so the Android controller never
    /// needed this. `AVPlayer` with a processing tap does not: it renders the tap ahead and reports
    /// the position of what is audible, which on a Mac runs about a quarter of a second behind
    /// `play()`. Uncompensated, the outgoing track reaches its end with the incoming one still well
    /// short of full volume. Measured on every transition (see ``driveFade()``) and smoothed; the
    /// engine seeds it, and it stays 0 for a host that never measures one.
    var startLatency: TimeInterval = 0

    init(host: CrossfadeHost) {
        self.host = host
    }

}
