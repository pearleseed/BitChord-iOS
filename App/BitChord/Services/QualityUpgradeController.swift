import AVFoundation
import AudioCache
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import Sources

// Ports the session side of the quality upgrade in PlaybackService.kt (`lookForBetterCopy`,
// `swapPointFor`, `auditionUpgrade`, `watchUpgrade`, `upgradeQualityNow`): a track that started
// on less than was asked for — YouTube's AAC because the lossless source was still searching —
// gets the question asked again while it plays, and swaps to the better copy if one turns up.

/// Where the playing track's quality upgrade stands, for the Now Playing badge.
struct QualityUpgradeStatus: Hashable {
    enum Phase: Hashable {
        /// A better copy is being looked for ("Upgrading quality").
        case searching
        /// One was found and is being opened silently before the audio is touched.
        case proving(StreamFormat)
        /// The track now plays the better copy.
        case upgraded(from: StreamFormat?, format: StreamFormat)
        /// Nothing better exists (or the one found didn't hold up); the track stays as it is.
        case unavailable
    }

    var videoId: String
    var phase: Phase

    /// Whether the badge should read "Upgrading quality".
    var isUpgrading: Bool {
        switch phase {
        case .searching, .proving: return true
        case .upgraded, .unavailable: return false
        }
    }
}

/// What a manual "Upgrade quality" press came to.
enum ManualUpgradeResult: Hashable {
    /// The second look is running.
    case searching
    /// This track's upgrade was already running; nothing changed.
    case alreadyRunning
    /// Pressed again within 30 s of the last accepted press.
    case coolingDown(remainingMs: Int64)
    /// Nothing outranks YouTube to search: the caller reopens the track instead.
    case nothingToSearch
}

/// Runs the second look for the playing track and swaps the better copy in.
///
/// One upgrade per play, plus at most one lossless follow-up after a lossy win (JioSaavn's 320
/// first, then the slower FLAC): the rendition tags are `hifi`, then `hifi-2`, and nothing after.
/// Before a note of the playing stream is touched the found copy is opened silently and its length
/// checked against the one playing (the listener's upgrade-length slack); after the swap the new
/// copy is watched the same way and the old one put back if it disagrees.
@MainActor
@Observable
final class QualityUpgradeController {
    /// The playing track's upgrade, or nil when none was ever in question.
    var status: QualityUpgradeStatus?

    @ObservationIgnored let upgrade: QualityUpgrade
    @ObservationIgnored weak var player: PlayerController?
    @ObservationIgnored let search: SourceUpgradeSearch?
    @ObservationIgnored let nerdStats: NerdStats
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let isPinned: (String) -> Bool
    /// Opens a stream silently and answers its length in seconds, or nil if it wouldn't open.
    @ObservationIgnored let prove: @MainActor (Song, ResolvedStream, String) async -> TimeInterval?
    @ObservationIgnored var job: Task<Void, Never>?
    @ObservationIgnored var jobVideoId: String?
    @ObservationIgnored var jobID: UUID?
    @ObservationIgnored var awaitingSwap = false
    @ObservationIgnored var availableSourceURLs: [String: String] = [:]
    /// The copy the running look has in hand and hasn't swapped in yet, so a lowered ceiling can
    /// tell one it still allows from one it doesn't (``follow(_:)``).
    @ObservationIgnored var candidate: ResolvedStream?
    /// The ceiling ``follow(_:)`` last saw.
    @ObservationIgnored var ceilingInForce: AudioQuality?
    /// Reads the ceiling again at every change of connection.
    @ObservationIgnored var connectionWatch: Task<Void, Never>?
    /// The least of the track left for a swap to go ahead; see ``roomToSwap(length:)``.
    @ObservationIgnored let minRemaining: TimeInterval
    @ObservationIgnored let proofClock: ProofClock
    /// The monotonic clock the manual throttle counts in.
    @ObservationIgnored let nowMs: () -> Int64

    /// How long a proof may take before the upgrade is let go (Android `UPGRADE_AUDITION_MS`),
    /// unless its copy is still arriving faster than it plays (see ``proof(of:stream:tag:against:)``).
    static let proveTimeout: Duration = .seconds(20)
    /// How often a proof past ``proveTimeout`` looks at how much of its copy has arrived.
    static let proveCheck: Duration = .seconds(1)
    /// How long a proof past ``proveTimeout`` goes on with nothing new arriving: longer than a
    /// segment takes at the rate it plays, so only a fetch that has stopped (a dropped connection
    /// whose retry never lands) trips it.
    static let proveStall: Duration = .seconds(10)
    /// The longest any proof runs, however its copy is arriving: past it the track has mostly
    /// played without the copy.
    static let proveCeiling: Duration = .seconds(120)
    static let standardProof = ProofClock(
        timeout: proveTimeout, check: proveCheck, stall: proveStall, ceiling: proveCeiling)
    /// How much of the track must be left for a swap to be worth its fetch (Android
    /// `UPGRADE_MIN_REMAINING_MS`).
    static let minRemaining: TimeInterval = 20
    /// How long a swap can hold the standby deck: the engine's crossover deadline (8 s) and a margin.
    /// A crossfade or Automix due meanwhile is held back by the engine, so it has to start after.
    static let swapHold: TimeInterval = 10
    /// How long a resolved row's second look waits for the decoder's length before it searches with
    /// the catalogue's: an ordinary start reports within it, a slow one doesn't hold the search.
    static let decoderGrace: Duration = .seconds(2)
    /// The longest anything waits for the decoder's length: a cached row's adoption, and the proof.
    static let decoderWait: Duration = .seconds(10)
    /// How long the swapped-in copy has to report a length that agrees (Android `UPGRADE_PROVE_MS`).
    static let watchTimeout: Duration = .seconds(10)
    /// How long the engine's crossover may take to land: its own 8 s deadline, the copy's open
    /// and the wait for it to sound.
    static let swapTimeout: Duration = .seconds(15)
    /// The longest a swap waits on a crossfade in flight (Android `UPGRADE_CROSSFADE_WAIT_TIMEOUT_MS`):
    /// well past any transition the engine plans, so it only ever binds on something stuck.
    static let crossfadeWait: Duration = .seconds(20)
    /// How often the wait looks at whether the crossfade has ended (Android `UPGRADE_CROSSFADE_POLL_MS`).
    static let crossfadePoll: Duration = .milliseconds(250)
    /// How long a crossfade must have been over before a swap may cut into the track it handed to
    /// (Android `UPGRADE_AFTER_CROSSFADE_MS`): the mix lands, then the music doesn't stop for the swap.
    static let afterCrossfade: TimeInterval = 5

    init(
        upgrade: QualityUpgrade,
        search: SourceUpgradeSearch? = nil,
        nerdStats: NerdStats = .shared,
        settings: AppSettings,
        isPinned: @escaping (String) -> Bool = { OriginalVersion.shared.isPinned($0) },
        nowMs: @escaping () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) },
        minRemaining: TimeInterval? = nil,
        proofClock: ProofClock? = nil,
        prove: (@MainActor (Song, ResolvedStream, String) async -> TimeInterval?)? = nil,
        crossfade: (@MainActor () -> CrossfadeReading)? = nil
    ) {
        self.upgrade = upgrade
        self.search = search
        self.nerdStats = nerdStats
        self.settings = settings
        self.isPinned = isPinned
        self.nowMs = nowMs
        self.minRemaining = minRemaining ?? Self.minRemaining
        self.proofClock = proofClock ?? Self.standardProof
        self.prove = prove ?? { _, _, _ in nil }
        if prove == nil { usesDefaultProof = true }
        self.crossfadeOverride = crossfade
        observeSources()
    }

    /// Stands in for the engine's crossfade state, for a test that cannot run a real blend.
    @ObservationIgnored let crossfadeOverride: (@MainActor () -> CrossfadeReading)?

    @ObservationIgnored var usesDefaultProof = false

}
