import BitChordCore
import Foundation

/// Turns a YouTube videoId into a URL AVPlayer can actually stream. Port of `StreamResolver.kt`.
///
///  1. **The client catalog.** Each `StreamClientProfile` is asked in order — direct-URL clients
///     first, then the cipher tier (web identities whose formats need the player script) — and
///     the first usable answer wins. See `InnerTubeStreamExtractor`.
///  2. **Whether the URL is real.** A URL can be dead on arrival for reasons no amount of care
///     predicts, so nothing is handed to the player, or cached, until bytes have been fetched
///     from it. See `StreamURLProbe`.
///
/// iOS differences from Android, all forced by AVPlayer: playback only ever picks AAC-in-MP4
/// (itag 140, 139 under a low ceiling), never Opus/WebM; and the stream comes back with its
/// media headers attached, because `AVURLAsset` takes them at creation.
public actor StreamResolver {

    let configuration: Configuration
    let extractor: InnerTubeStreamExtractor
    let probe: StreamURLProbe
    let cipher: StreamCipherSolver?
    let poTokens: StreamPoTokenProvider?
    let visitorData: StreamVisitorDataStore
    let auth: StreamAuthProvider?
    let now: @Sendable () -> Date

    /// Stream URLs already resolved, by videoId — and, since only probed URLs are stored,
    /// already known good rather than merely recent.
    var cachedSession: StreamAuthSession?
    var cachedCeiling: Int?
    var recent: [String: Remembered] = [:]
    /// Tracks that failed for a reason retrying cannot fix, and since when. This is what turns a
    /// track stuck in BUFFERING while every retry layer re-walks the catalog back into a failure
    /// that happens once.
    var unplayable: [String: Verdict] = [:]
    /// One walk per videoId at a time.
    var inFlight: [String: SharedWalk<ResolvedYouTubeStream>] = [:]

    /// Enough for the queue in hand; this is a latency cache, not a store.
    static let maxRemembered = 32

    /// - Parameters:
    ///   - session: every request (player, probe, cipher, visitor id) goes through it.
    ///   - visitorData: share one store with the InnerTube module if it has one; default is private.
    ///   - cipher: the cipher tier; nil drops the web identities from the walk.
    ///   - poTokens: BotGuard tokens for web identities; nil walks them without tokens.
    ///   - auth: the signed-in session for identities that accept one.
    public init(
        session: URLSession = BitChordHTTP.session,
        configuration: Configuration = Configuration(),
        visitorData: StreamVisitorDataStore? = nil,
        cipher: StreamCipherSolver? = nil,
        poTokens: StreamPoTokenProvider? = nil,
        auth: StreamAuthProvider? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let visitorStore = visitorData ?? StreamVisitorDataStore(session: session, now: now)
        self.configuration = configuration
        self.cipher = cipher
        self.poTokens = poTokens
        self.visitorData = visitorStore
        self.auth = auth
        self.now = now
        probe = StreamURLProbe(session: session, timeout: configuration.probeTimeout)
        extractor = InnerTubeStreamExtractor(
            session: session, catalog: configuration.catalog, visitorData: visitorStore, cipher: cipher,
            poTokens: poTokens, auth: auth, language: configuration.language, now: now
        )
    }

    static let logCategory = "StreamResolution"

    /// How long the embedded player's fresh URLs are waited out: up to 5 × 1.5 s.
    static let embeddedWarmUpRetries = 5
    static let embeddedWarmUpInterval: TimeInterval = 1.5

}
