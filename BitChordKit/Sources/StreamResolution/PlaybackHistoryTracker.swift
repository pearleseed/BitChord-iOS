import BitChordCore
import Foundation

/// The stats endpoints a player response nominates for one playback. Port of
/// `Innertube.PlaybackTracking`.
struct PlaybackTrackingURLs: Sendable, Equatable {
    var playbackURL: URL
    var watchtimeURL: URL?
    /// The ad-tracking ping real clients fire a few seconds in.
    var atrURL: URL?
    /// How far in `atrURL` is due, per the response's own schedule.
    var atrAfterSeconds: Int

    /// What YouTube Music itself schedules `atr` for, when it doesn't say.
    static let defaultAtrSeconds = 5

    init(playbackURL: URL, watchtimeURL: URL?, atrURL: URL?, atrAfterSeconds: Int) {
        self.playbackURL = playbackURL
        self.watchtimeURL = watchtimeURL
        self.atrURL = atrURL
        self.atrAfterSeconds = atrAfterSeconds
    }

    init?(_ tracking: PlayerResponse.PlaybackTracking?) {
        guard let playback = tracking?.videostatsPlaybackUrl?.baseUrl.flatMap(URL.init(string:)) else { return nil }
        playbackURL = playback
        watchtimeURL = tracking?.videostatsWatchtimeUrl?.baseUrl.flatMap(URL.init(string:))
        atrURL = tracking?.atrUrl?.baseUrl.flatMap(URL.init(string:))
        atrAfterSeconds = tracking?.atrUrl?.elapsedMediaTimeSeconds ?? Self.defaultAtrSeconds
    }
}

/// Registers plays against the signed-in account's YouTube Music history, so recommendations on
/// the home tab reflect what's actually been listened to. Port of `PlaybackTracker.kt` and the
/// `Innertube` calls it made (`playbackTracking`, `pingPlayback`, `pingWatchtime`, `pingAtr`).
///
/// Three pings make one play, which is the sequence a real client performs:
///  - `videostatsPlaybackUrl` the moment a track becomes audible. This creates the history entry.
///  - `atrUrl` a few seconds in, which separates a play that started from a play that happened.
///  - `videostatsWatchtimeUrl` as it plays on, and once more when it ends. An entry with no
///    watchtime behind it looks like a skip, which is close to worthless as a signal.
/// All three carry the same client-playback-nonce; a nonce reused across tracks gets the second
/// play discarded.
///
/// Best-effort only: a failure here must never affect playback. That constrains how failures
/// are handled; it is not permission to ignore them — opening a session is retried.
///
/// The Kotlin entry points were fire-and-forget; these are `async` but return as soon as state
/// has changed, with network work in child tasks, so callers keep ordering (a track change is
/// seen before the next track's `onPlaying`).
public actor PlaybackHistoryTracker {
    let session: URLSession
    let auth: StreamAuthProvider
    let signatureTimestamp: @Sendable () async -> Int?
    let anonymousVisitorData: @Sendable () async -> String?
    let isNetworkAvailable: @Sendable () -> Bool
    let language: @Sendable () -> String
    let openRetryDelay: TimeInterval
    let now: @Sendable () -> Date

    /// Report watched time once this much new audio has gone by.
    static let reportIntervalSeconds = 30
    /// Attempts at opening a session before the play is written off. A track starting is the
    /// worst moment to require a round trip to succeed first time.
    static let openAttempts = 3
    static let musicOrigin = "https://music.youtube.com"
    /// Only a starting point until the signed-in shell's live version is known.
    static let fallbackWebRemixVersion = "1.20260922.09.00"
    static let webRemixClientId = "67"

    var current: Session?
    /// Replaying the same video after a stop starts a distinct opening.
    struct Opening: Equatable, Sendable {
        let videoId: String
        let id = UUID()
    }
    var opening: Opening?
    var tasks: [UUID: Task<Void, Never>] = [:]
    let gate = SerialGate()
    var subscribers: [UUID: AsyncStream<Int>.Continuation] = [:]

    /// Bumped each time a play lands in the account's history. The home feed's lead shelf is
    /// built from that history, so it has gone stale whenever this moves.
    public internal(set) var registeredPlays = 0

    /// - Parameters:
    ///   - signatureTimestamp: the current player's (`StreamResolver.signatureTimestamp`). The
    ///     tracking request is not answered without a current one.
    ///   - visitorData: the anonymous visitor id, used when the session carries none of its own.
    ///   - isNetworkAvailable: false skips a play outright rather than spending retries offline
    ///     (Android: `AppSettings.meteredConnection == null`).
    public init(
        session: URLSession = BitChordHTTP.session,
        auth: StreamAuthProvider,
        signatureTimestamp: @escaping @Sendable () async -> Int?,
        visitorData: @escaping @Sendable () async -> String? = { nil },
        isNetworkAvailable: @escaping @Sendable () -> Bool = { true },
        language: @escaping @Sendable () -> String = { "en" },
        openRetryDelay: TimeInterval = 2,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session
        self.auth = auth
        self.signatureTimestamp = signatureTimestamp
        anonymousVisitorData = visitorData
        self.isNetworkAvailable = isNetworkAvailable
        self.language = language
        self.openRetryDelay = openRetryDelay
        self.now = now
    }

}
