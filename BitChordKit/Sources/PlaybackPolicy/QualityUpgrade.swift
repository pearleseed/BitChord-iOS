import BitChordCore
import Foundation
import os

// Ports playback/QualityUpgrade.kt, with the pieces of data/sources/SourceResolver.kt and
// TrackMatcher.kt it decides with (worthSwapping, sameRecordingAs, isSevereMismatch, Target), and
// the session side of PlaybackService.upgradeQualityNow.

/// What the second look needs from the source layer.
///
/// Android's `SourceResolver.canSubstituteForYouTube` and `SourceResolver.upgradeFor`, minus the
/// policy: *whether* a stream is worth the break in the audio is decided here
/// (``QualityUpgrade/worthSwapping(_:over:)``) and handed to the search as `isWorthSwapping`, so the
/// Sources module only has to do the searching. The app wires the concrete implementation in.
public protocol QualityUpgradeSearching: Sendable {
    /// Whether any enabled source outranks YouTube right now — answerable from the source list
    /// alone, without a search. Read on the player's hot path (every progress sample), so it must be
    /// cheap and synchronous; keep a cached value.
    var canSubstituteForYouTube: Bool { get }
    func hasUpgradeSource(excluding servedBy: String?) -> Bool
    func isEligibleUpgrade(_ stream: ResolvedStream) -> Bool

    /// A stream from a source ranked above YouTube for `target`, or nil if none exists.
    ///
    /// Contract, carried over from `upgradeFor`:
    /// - every ranked source is asked, including lossy ones, and they are raced rather than walked;
    ///   every module *within* a source is waited for (sound is already coming out, so there is time);
    /// - the source whose config id is `servedBy` is skipped: asked the same question again it can
    ///   only reproduce the stream already playing;
    /// - a match must share an artist credit and run within ``QualityUpgrade/sameRecordingToleranceSeconds``
    ///   of `target.durationSec` (always non-nil here): swapping audio mid-song is only defensible
    ///   for the same recording, and length is the check a title cannot fake;
    /// - the *first* stream for which `isWorthSwapping` returns true wins; refusals should be logged
    ///   (a silent skip reads exactly like a source having nothing).
    ///
    /// `playing` is the floor the track was marked with (resolved, or measured off the disk for a
    /// row nothing resolved): the search weighs candidates against it before proving any.
    ///
    /// Throw `CancellationError` (or let URLSession's cancellation propagate) when the calling task
    /// is cancelled; other errors mean the search itself failed and the question stays open.
    func findUpgrade(
        for target: QualityUpgrade.Target,
        playing: StreamFormat?,
        excluding servedBy: String?,
        isWorthSwapping: @escaping @Sendable (ResolvedStream) -> Bool
    ) async throws -> ResolvedStream?

    /// Drops the sources' completed answers, so the next search asks them again; running calls are
    /// left to be joined (Android `SourceRegistry.clearCompletedAddonTrackCalls`). A press of
    /// "Upgrade quality" means "ask now": an add-on whose upstream was briefly down answers "nothing"
    /// with a 200, and that answer is otherwise served again until it expires.
    func clearCompletedAnswers() async
}

extension QualityUpgradeSearching {
    public func hasUpgradeSource(excluding servedBy: String?) -> Bool { canSubstituteForYouTube }
    public func isEligibleUpgrade(_ stream: ResolvedStream) -> Bool { true }
}

/// The second look: a track that started on less than was asked for gets the question asked again,
/// properly, while it plays.
///
/// The live path has to answer in the time a listener will wait for a track to start, and it buys
/// that by giving up on the slow catalogue — regularly the one holding the lossless copy. Measured
/// on Android: the fastest module answered a search in 1.3 s, the slowest in 5.4 s plus a further
/// 8.2 s walking its fallback chain down to a 128 kbps MP3. Waiting for all of that costs 14 seconds
/// of silence; not waiting costs the FLAC. Neither trade has to be made once the search can happen
/// with sound already coming out.
///
/// So: play whatever can be had now, then look again under the playback lookup deadline, and swap only if the answer
/// is genuinely the same recording *and* genuinely better than what is playing — usually the lossless
/// copy that was asked for, but also a 320 kbps stream against YouTube's ~160. The swap is not free
/// (there is a short break in the audio), which is why every guard here errs towards not doing it.
/// A missed upgrade is a quieter failure than an interrupted song.
///
/// ### How the swap reaches the player
///
/// The queue holds `bitchord://watch?v=…` URIs that the player's resolver turns into real URLs at
/// open time (``PlaybackURI``). An upgrade re-points that indirection rather than touching the
/// queue: the stream is parked (``force(_:stream:)``), the item is replaced with the same URI plus a
/// `q=` marker (``upgradedURI(_:)``), and the marker does two jobs — it makes the item unequal to its
/// old self so the player actually rebuilds it, and it keys the disk cache separately
/// (``cacheTag(_:)``) so the FLAC is not written into the middle of the half-cached copy it replaces.
///
/// ### Lifetime
///
/// Everything here is scoped to the player. When the Playback engine is torn down and rebuilt within
/// one app process, call ``forgetLastSession()`` (and ``NerdStats/forgetLastSession()``) so a warm
/// restart behaves like a cold one.
///
/// Thread-safe; ``lookAgain(_:playingDurationSec:)`` is the only async entry point.
public final class QualityUpgrade: Sendable {

    // MARK: Constants

    /// The marker that distinguishes an upgraded item from the one it replaced.
    public static let marker = PlaybackURI.renditionParameter
    static let upgraded = "hifi"
    /// What a revert tags its rendition with — see ``PlaybackURI/directYouTube(for:)``.
    static let original = "original"

    /// How far a replacement's runtime may sit from the playing track's before it stops being the
    /// same recording (Android `SourceResolver.UPGRADE_DRIFT_SEC`). Far tighter than the matcher's
    /// own tolerance, deliberately: that one decides what to play, this one whether to cut the audio
    /// a listener is in the middle of. Two seconds allows for a service rounding differently.
    public static let sameRecordingToleranceSeconds = 2

    /// Past this, two tracks sharing a title are not sharing a recording (Android
    /// `TrackMatcher.DURATION_LIMIT_SEC`): wide enough for a fade a service trims differently,
    /// narrow enough to rule out an extended cut.
    public static let severeMismatchSeconds = 30

    /// How many kbps a lossy stream has to gain before it earns a seam in the audio (Android
    /// `UPGRADE_MIN_GAIN_KBPS`). Sized off YouTube's ~160 against a lossy module tier's 320;
    /// anything much smaller would fire on differences no one can hear.
    public static let minimumLossyGainKbps = 96

    /// The cooldown between accepted manual upgrade requests (Android `MANUAL_UPGRADE_COOLDOWN_MS`).
    public static let manualUpgradeCooldownMs: Int64 = 30_000

    private let lockedState = OSAllocatedUnfairLock(initialState: State())
    func withState<T>(_ body: (inout State) -> T) -> T { lockedState.withLockUnchecked(body) }
    // AVFoundation callbacks may arrive outside the task that created this session.
    let trackLog = TrackLog.shared
    let search: QualityUpgradeSearching
    let requestForNow: @Sendable () -> StreamRequest
    let streamChoice: StreamChoice
    let nerdStats: NerdStats
    let manualThrottle: ManualUpgradeThrottle

    /// - Parameters:
    ///   - search: the source layer (Sources' resolver, wired by the app).
    ///   - requestForNow: what the connection and settings currently add up to — usually
    ///     ``PlaybackQualityCeiling/currentRequest``. Decides whether a lossy upgrade earns a
    ///     lossless follow-up.
    public init(
        search: QualityUpgradeSearching,
        requestForNow: @escaping @Sendable () -> StreamRequest,
        streamChoice: StreamChoice = .shared,
        nerdStats: NerdStats = .shared,
        manualThrottle: ManualUpgradeThrottle = ManualUpgradeThrottle(
            cooldownMs: QualityUpgrade.manualUpgradeCooldownMs)
    ) {
        self.search = search
        self.requestForNow = requestForNow
        self.streamChoice = streamChoice
        self.nerdStats = nerdStats
        self.manualThrottle = manualThrottle
    }

    static let logCategory = "PlaybackPolicy"

}

extension QualityUpgrade {
    /// The recording being looked for, as much of it as the queue knows (Android's
    /// `TrackMatcher.Target`).
    public struct Target: Hashable, Sendable {
        public var title: String
        public var artist: String
        /// Runtime in whole seconds; nil when the queue row never carried one.
        public var durationSec: Int?
        /// Release name, when the queue knows it. Used to separate catalogue collisions.
        public var album: String?
        /// Explicit/clean edition; nil when the originating catalogue did not say.
        public var isExplicit: Bool?
        /// Music-video timing includes visual intros/outros that catalogue audio omits.
        public var isVideo: Bool

        public init(
            title: String,
            artist: String = "",
            durationSec: Int? = nil,
            album: String? = nil,
            isExplicit: Bool? = nil,
            isVideo: Bool = false
        ) {
            self.title = title
            self.artist = artist
            self.durationSec = durationSec
            self.album = album
            self.isExplicit = isExplicit
            self.isVideo = isVideo
        }

        /// The target a queued song describes (Android `TrackMatcher.targetOf`).
        public init(song: Song) {
            self.init(
                title: song.title,
                artist: song.artist,
                durationSec: PlaybackURI.durationSeconds(of: song),
                album: song.albumName,
                isExplicit: song.isExplicit,
                isVideo: song.isVideo
            )
        }

        func with(durationSec: Int?) -> Target {
            var copy = self
            copy.durationSec = durationSec
            return copy
        }
    }

    /// What a manual "Upgrade quality" request came to (Android `upgradeQualityNow`'s branches).
    public enum ManualUpgradeOutcome: Hashable, Sendable {
        /// A second look for this track is already running; the command is ignored and the cooldown
        /// is not charged.
        case alreadyRunning
        /// Asked too soon after the last accepted request.
        case coolingDown(remainingMs: Int64)
        /// The pin is cleared and the verdicts reopened; start the second look now.
        case accepted
    }

    // MARK: State

    /// A track playing on less than was asked for.
    struct Pending: Sendable {
        var generation = UUID()
        var target: Target
        /// The live lookup that lost the race rather than ran out of answers — still running, and
        /// worth waiting on rather than repeating, because whatever it returns is precisely the
        /// stream that would have played had it been quicker.
        var inFlight: Task<ResolvedStream?, Never>?
        /// What the listener is actually hearing — the yardstick a lossy candidate is measured
        /// against. Nil only when nothing could say; an unknown floor is one nothing lossy clears.
        var playing: StreamFormat?
        /// The source already serving this track, left out of the second look.
        var servedBy: String?
    }

    struct State: Sendable {
        var pending: [String: Pending] = [:]
        /// A second pass to make after a worthwhile *lossy* upgrade when lossless was asked for:
        /// JioSaavn's 320 can win the first pass while a slower FLAC source is still searching, so
        /// once it plays, ask again with its bitrate as the floor. Dolby Atmos is final.
        var followUps: [String: Pending] = [:]
        var forced: [String: ResolvedStream] = [:]
        /// Streams being *proved* rather than played — see ``beginAudition(_:)``.
        var auditioning: Set<String> = []
        /// Upgrades found, proved and cached that never got to happen because the queue moved on
        /// in the last moments before the swap — see ``shelve(_:stream:)``.
        var shelved: [String: ResolvedStream] = [:]
        /// Tracks whose upgrade broke the playback it was meant to improve. Lives exactly as long as
        /// the player that broke on it (``forgetLastSession()``).
        var refused: Set<String> = []
        /// Tracks that have had their second look, whatever it found.
        /// ``QualityUpgrade/lookAgain(_:playingDurationSec:)``
        /// empties `pending` as the question is asked, so without this a track asked about and a
        /// track never a candidate look identical — which is the whole difference for
        /// ``QualityUpgrade/adoptUnresolved(_:uri:target:playingMime:playing:)``, offered the same
        /// playing track every few seconds.
        var asked: Set<String> = []
        /// Tracks the listener has asked to upgrade themselves — the one exemption from the marker
        /// rule in ``QualityUpgrade/couldStillUpgrade(_:uri:)``; see ``QualityUpgrade/askByHand(_:)``.
        var handAsked: Set<String> = []
    }

    // MARK: Decisions (pure)

    /// Whether `candidate` is enough better than `playing` to be worth the break in the audio that
    /// swapping to it costs (Android `SourceResolver.worthSwapping`).
    ///
    /// Lossless always is: it is what was asked for. A lossy candidate has to clear
    /// ``minimumLossyGainKbps`` over what is playing — a wide gap on purpose, because bitrate
    /// compares poorly across codecs (Opus 160 and AAC 256 are much the same to listen to). 160 to
    /// 320 clears it; 128 to 192 does not. An unknown bitrate on either side is a no.
    public static func worthSwapping(_ candidate: StreamFormat, over playing: StreamFormat?) -> Bool {
        // Never away from an immersive mix. A FLAC is a better *copy* and a worse *mix* once Atmos is
        // what the listener chose; this also covers a late answer from a pass started before the
        // Atmos stream landed.
        if playing?.isDolbyAtmos == true && !candidate.isDolbyAtmos { return false }
        if candidate.isLossless == true || candidate.isDolbyAtmos { return true }
        guard let candidateKbps = candidate.kbps, let playingKbps = playing?.kbps else { return false }
        return candidateKbps - playingKbps >= minimumLossyGainKbps
    }

    /// Whether two runtimes are close enough to be the same recording, for a swap into a track that
    /// is already playing (Android `SourceResolver.sameRecordingAs`). Either side unknown is a no:
    /// an unverifiable length is not a length that agrees.
    public static func sameRecording(candidateSec: Int?, playingSec: Int?) -> Bool {
        guard let candidateSec, let playingSec else { return false }
        return abs(candidateSec - playingSec) <= sameRecordingToleranceSeconds
    }

    /// Whether two runtimes differ by more than ``severeMismatchSeconds``, meaning they cannot be the
    /// same recording (Android `TrackMatcher.isSevereMismatch`). Unknown on either side is not a
    /// mismatch.
    public static func isSevereMismatch(expectedSec: Int?, actualSec: Int?) -> Bool {
        guard let expectedSec, let actualSec else { return false }
        return abs(actualSec - expectedSec) > severeMismatchSeconds
    }

    /// The duration to match against during an upgrade.
    ///
    /// The decoder's runtime is the one measured figure and normally wins — but when it disagrees
    /// severely with the catalogue's (a 3:29 music video cached for a 5:02 album track), it is the
    /// wrong recording that is playing, and matching against it would reject the right one. The
    /// catalogue duration is kept then.
    public static func effectiveTargetDuration(expectedSec: Int?, playingSec: Int?) -> Int? {
        if let expectedSec, let playingSec, isSevereMismatch(expectedSec: expectedSec, actualSec: playingSec) {
            return expectedSec
        }
        return playingSec ?? expectedSec
    }

    /// The upgraded stream should be followed by a lossless pass: lossless is what the connection
    /// and settings add up to, and this stream is neither lossless nor the (final) Atmos tier.
    func needsLosslessFollowUp(_ format: StreamFormat) -> Bool {
        requestForNow().tier == .lossless && format.isLossless != true && !format.isDolbyAtmos
    }

    // MARK: Auditions

    /// Marks `mediaId`'s upgraded stream as being *proved* on a silent second player rather than
    /// played. The audition reads through the same resolver the real player does, where the format
    /// it promises would be recorded for the stats; for the length of an audition the listener is
    /// still hearing the old stream, and a "Lossless" badge over it would describe a swap that has
    /// not happened and might never.
    public func beginAudition(_ mediaId: String) {
        _ = withState { $0.auditioning.insert(mediaId) }
    }

    public func endAudition(_ mediaId: String) {
        _ = withState { $0.auditioning.remove(mediaId) }
    }

    /// Whether the fetch about to happen for `videoId` is an audition, not playback.
    public func isAuditioning(_ videoId: String?) -> Bool {
        guard let videoId else { return false }
        return withState { $0.auditioning.contains(videoId) }
    }

    // MARK: Shelf

    /// Keeps a proved-but-unused upgrade for `mediaId` against a return visit.
    ///
    /// Measured on Android: a FLAC found in 10.1 s, proved in 2.0 s and cached in full, discarded
    /// because the listener skipped 254 ms before the swap. Held here, skipping back costs no
    /// search, no download, and an audition that reads from disk.
    public func shelve(_ mediaId: String, stream: ResolvedStream) {
        withState { state in
            state.shelved[mediaId] = stream
            // The answer was yes. Recording it as settled is what would stop couldStillUpgrade ever
            // offering the track again.
            state.asked.remove(mediaId)
        }
    }

    /// The upgrade already proved for `mediaId`, if one ran out of track.
    public func shelved(_ mediaId: String) -> ResolvedStream? {
        withState { $0.shelved[mediaId] }
    }

    /// Takes `mediaId`'s upgrade off the shelf — it has happened. Without this the entry outlives
    /// the swap, is offered again on the next visit, the swap declines (the URI already carries the
    /// marker), and the decline is shelved afresh.
    public func unshelve(_ mediaId: String) {
        _ = withState { $0.shelved.removeValue(forKey: mediaId) }
    }
}
