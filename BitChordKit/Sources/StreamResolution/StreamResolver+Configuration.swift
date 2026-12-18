import BitChordCore
import Foundation

extension StreamResolver {
    public struct Configuration: Sendable {
        /// The walk, in order.
        public var catalog: [StreamClientProfile] = StreamClientProfile.defaultCatalog
        /// The playback ceiling in force right now, read at the start of each resolve
        /// (Android: `AppSettings.effectiveAudioQuality.maxKbps`).
        public var playbackCeilingKbps: @Sendable () -> Int = { Int.max }
        /// `hl` for requests (Android: `Innertube.currentLanguage`).
        public var language: @Sendable () -> String = { "en" }
        /// How long a probed URL is reused. Google issues them with hours of validity, but a URL
        /// is tied to the playback session that minted it, and holding one indefinitely lets a
        /// stale entry survive long enough to fail a play. Twenty minutes covers a track and the
        /// seeking around it.
        public var urlTTL: TimeInterval = 20 * 60
        /// How long a permanent verdict is remembered. Long enough that a retry storm cannot
        /// re-form, short enough that a listener who fixes the cause does not have to relaunch.
        public var unplayableTTL: TimeInterval = 10 * 60
        /// A URL this close to its `expire` is not handed out again.
        public var expiryMargin: TimeInterval = 5 * 60
        public var probeTimeout: TimeInterval = 6
        public init() {}
    }

    struct Remembered {
        let stream: ResolvedYouTubeStream
        let timestamp: Date
    }

    struct Verdict {
        let reason: String
        let timestamp: Date
    }

    /// The usual wiring: a private visitor-id store, the cipher tier with its on-disk player
    /// cache, and the given PoToken provider and auth.
    public static func standard(
        session: URLSession = BitChordHTTP.session,
        configuration: Configuration = Configuration(),
        defaults: UserDefaults? = .standard,
        poTokens: StreamPoTokenProvider? = nil,
        auth: StreamAuthProvider? = nil
    ) -> StreamResolver {
        let defaultsBox = defaults.map(UserDefaultsBox.init)
        let visitorData = StreamVisitorDataStore(session: session, defaultsBox: defaultsBox)
        let cipher = StreamCipherSolver(
            session: session, defaultsBox: defaultsBox, fallbackHash: { await visitorData.musicShell()?.playerHash }
        )
        return StreamResolver(
            session: session, configuration: configuration, visitorData: visitorData, cipher: cipher,
            poTokens: poTokens, auth: auth
        )
    }

    // MARK: - Playback

    /// A directly streamable URL that has been proven to serve bytes, or a thrown reason.
    ///
    /// Results are held briefly: resolving is the slow part of starting a track, and the player
    /// asks again for every re-open.
    public func resolve(_ videoId: String, privateUploadOwner: String? = nil) async throws -> ResolvedYouTubeStream {
        guard YouTubeVideoId.isValid(videoId) else { throw StreamResolutionError.invalidVideoId(videoId) }
        let session = await auth?.streamAuthSession()
        let ceiling = configuration.playbackCeilingKbps()
        if cachedSession != session || cachedCeiling != ceiling {
            clearPlaybackCache()
            if cachedSession != session { await extractor.clearPremiumRefusals() }
            cachedSession = session
            cachedCeiling = ceiling
        }
        // Uploads never share a public cache key, a verdict or an outstanding catalogue walk.
        if let owner = privateUploadOwner {
            guard !owner.isEmpty, session?.uploadOwner == owner, session?.sapisid != nil else {
                throw StreamResolutionError.permanentlyUnplayable(reason: "Switch to the profile that owns this upload")
            }
            let stream = try await resolveUncached(videoId, session: session, ceiling: ceiling, privateUpload: true)
            guard await auth?.streamAuthSession() == session else { throw CancellationError() }
            return stream
        }
        if let cached = freshRemembered(videoId) { return cached }

        // A verdict, not a failure: asking again cannot change the answer, so every caller after
        // the first is told so without a request being sent.
        if let reason = unplayableReason(videoId) { throw StreamResolutionError.permanentlyUnplayable(reason: reason) }

        return try await coalescedResolve(videoId, session: session, ceiling: ceiling)
    }

    /// How many bytes the whole track is, or nil if neither the URL nor the format says. Read
    /// from the resolved URL's `clen`, falling back to the format's declared `contentLength`
    /// (the two agree in practice) rather than learned from a request that reaches the end of
    /// the resource: a bounded range never reveals the total. Resolving is memoised, so asking
    /// costs nothing after the first time.
    public func contentLength(for videoId: String) async throws -> Int64? {
        try await resolve(videoId).contentLength
    }

    /// The headers a media fetch for `url` must carry to match whoever minted it.
    public func mediaHeaders(for url: URL) async -> [String: String] {
        if let minted = await extractor.headers(for: url) { return minted }
        if let cached = recent.values.first(where: { $0.stream.url == url }) { return cached.stream.mediaHeaders }
        return StreamPlayerClient.forStreamURL(url).mediaHeaders
    }

    /// Largest single range googlevideo reliably serves for `url`'s client.
    public nonisolated static func rangeBytes(for url: URL) -> Int64 { StreamPlayerClient.rangeBytes(for: url) }

    /// A URL the probe cleared has been refused while actually playing.
    ///
    /// The probe runs before playback and not again, so without this the cache would hand back
    /// the same dead URL for the rest of its lifetime. So the refusal is fed back: forget the
    /// URL, and bench the client that minted it for this track.
    public func onPlaybackRefused(url: URL, statusCode: Int) async {
        guard StreamURLProbe.refusalCodes.contains(statusCode) else { return }
        // Only googlevideo's URLs say anything about the client that minted them. Another
        // server's 404 is that server's business and must not bench a YouTube client.
        guard url.isGoogleVideo else { return }
        let videoId: String?
        if let minted = await extractor.onRefused(url) {
            videoId = minted
        } else {
            videoId = recent.first(where: { $0.value.stream.url == url })?.key
        }
        guard let videoId else { return }
        recent[videoId] = nil
    }

    /// Signing in is the one event that can turn an age-gated track playable, and signing out
    /// the one that can turn it back — so both clear every verdict, and clients refused while
    /// anonymous get a fresh hearing. The visitor id goes too, as Android's did with the cookie:
    /// it belonged to the session that just left.
    public func onSessionChanged() async {
        clearPlaybackCache()
        cachedSession = nil
        await extractor.onSessionChanged()
        await visitorData.invalidate()
    }

    private func clearPlaybackCache() {
        recent.removeAll()
        unplayable.removeAll()
        for walk in inFlight.values { walk.fulfil(.failure(CancellationError())) }
        inFlight.removeAll()
    }

    /// Pays the cold costs before a track needs them: the visitor id, the player script and its
    /// evaluation, and (when a provider is set) BotGuard. Measured on Android, paying them on the
    /// play path put a cold track 15–20 s from first audio. Best-effort; failures are logged.
    public func prewarm() async {
        let started = now()
        let visitor = await visitorData.visitorData()
        await cipher?.prewarm()
        if let poTokens, let visitor { await poTokens.prewarm(visitorData: visitor) }
        let milliseconds = Int(now().timeIntervalSince(started) * 1000)
        streamLog.debug("stream resolution warmed in \(milliseconds)ms")
    }

    /// The current player's `signatureTimestamp` (for `PlaybackHistoryTracker`), or nil.
    public func signatureTimestamp() async -> Int? { await cipher?.signatureTimestamp() }

    // MARK: - Download

    /// As `resolve`, but for a file being kept rather than a stream being heard: the best
    /// format the *download* setting allows, and no connection has a say.
    ///
    /// `requireM4a` defaults to true on iOS (Android defaulted to false and kept Opus-in-WebM
    /// for app-private downloads): AVPlayer cannot play a WebM file, so a WebM download is only
    /// worth asking for when the caller has its own Opus decoder.
    ///
    /// There is no "best available" fallback to the other container: a walk that takes another
    /// container can no longer fulfil the destination already chosen. Nothing here touches the
    /// playback cache — its entries are picked under the *playback* ceiling.
    ///
    /// - Parameter maxKbps: the ceiling from the download quality setting, passed in so one
    ///   download resolves at one bitrate even if the setting changes mid-fetch.
    public func resolveForDownload(
        _ videoId: String, maxKbps: Int, requireM4a: Bool = true
    ) async throws -> ResolvedYouTubeStream {
        guard YouTubeVideoId.isValid(videoId) else { throw StreamResolutionError.invalidVideoId(videoId) }
        let selection = StreamSelection.download(maxKbps: maxKbps, requireM4a: requireM4a)
        var skip: Set<String> = []
        // Whether any client offered the container at all, as distinct from whether one could be
        // turned into a working URL. Only the second is worth "try again".
        var offered = false
        for _ in 0..<max(1, configuration.catalog.count) {
            switch await extractor.extract(videoId: videoId, selection: selection, skip: skip) {
            case .found(let found):
                offered = true
                let verdict = await probe.probe(found.url, headers: found.headers)
                if verdict == .reachable {
                    await extractor.noteProbe(profileId: found.profileId, ok: true)
                    let stream = found.resolved
                    let allowed: Set<String> = requireM4a ? ["m4a"] : ["m4a", "webm"]
                    guard allowed.contains(stream.downloadExtension) else {
                        throw StreamResolutionError.downloadUnavailable(
                            message: "Can't save \(stream.mimeType) — try again")
                    }
                    return stream
                }
                if verdict == .refused { await extractor.noteProbe(profileId: found.profileId, ok: false) }
                skip.insert(found.profileId)
            case .exhausted(_, let anyOffered, let detail):
                if anyOffered { offered = true }
                streamLog.warning("no downloadable copy of \(videoId, privacy: .private): \(detail, privacy: .private)")
                return try downloadFailure(offered: offered)
            }
        }
        return try downloadFailure(offered: offered)
    }

    private func downloadFailure(offered: Bool) throws -> ResolvedYouTubeStream {
        if offered {
            throw StreamResolutionError.downloadUnavailable(
                message: "Couldn't reach a downloadable copy just now — try again")
        }
        throw StreamResolutionError.downloadUnavailable(message: "No downloadable audio for this track")
    }

    // MARK: - Walk

    private func coalescedResolve(_ videoId: String, session: StreamAuthSession?, ceiling: Int) async throws
        -> ResolvedYouTubeStream
    {
        if let running = inFlight[videoId] { return try await running.value() }
        let walk = SharedWalk<ResolvedYouTubeStream>()
        inFlight[videoId] = walk
        // Unstructured, so a caller giving up cancels only its own wait, never the walk another
        // caller may still be waiting on. Unregistered by the walk's own completion rather than
        // by an awaiter, which is the difference between coalescing and only appearing to.
        Task {
            let result: Result<ResolvedYouTubeStream, Error>
            do {
                let stream = try await self.resolveUncached(
                    videoId, session: session, ceiling: ceiling, privateUpload: false)
                guard self.inFlight[videoId] === walk else { throw CancellationError() }
                // Remembered by the walk itself, before it stops being in flight, so no caller
                // can slip between the two and start a second walk — and a result nobody is
                // waiting for any more (read-ahead the queue moved past) still warms the cache.
                self.remember(stream)
                result = .success(stream)
            } catch {
                result = .failure(error)
            }
            self.finishWalk(videoId, walk: walk)
            walk.fulfil(result)
        }
        return try await walk.value()
    }

    private func finishWalk(_ videoId: String, walk: SharedWalk<ResolvedYouTubeStream>) {
        if inFlight[videoId] === walk { inFlight[videoId] = nil }
    }

    private func resolveUncached(_ videoId: String, session: StreamAuthSession?, ceiling: Int, privateUpload: Bool)
        async throws -> ResolvedYouTubeStream
    {
        let started = now()
        var selection = StreamSelection.playback(maxKbps: ceiling, premium: session?.premiumAudioEnabled == true)
        var skip: Set<String> = []
        // A stream was offered at some point in this walk; a later "permanent" answer from
        // another client then describes that client, not the track.
        var sawStream = false
        // The embedded player's URL, refused at first: waited out only if no other client can play
        // the track (see `waitOut`).
        var warmingUp: ExtractedStream?
        // One extra pass for a rejected Premium rendition, including a one-client catalog.
        for _ in 0...configuration.catalog.count {
            switch await extractor.extract(
                videoId: videoId, selection: selection, skip: skip,
                session: session, privateUpload: privateUpload)
            {
            case .found(let found):
                sawStream = true
                let verdict = await probe.probe(found.url, headers: found.headers)
                if verdict != .reachable, found.isPremium, selection.requestsPremium {
                    selection = .playback(maxKbps: ceiling)
                    continue
                }
                // The embedded player's URLs answer 403 for the first few seconds after they are
                // minted, then serve the whole file (measured 2026-09-26: 403 at +2 s and +4 s, 206
                // from +6 s). Rather than sleep through that on the play path, the walk asks the
                // next client; this URL is waited out only if none of them can play the track, by
                // which time its seconds are partly spent.
                if verdict == .refused, found.profileId == StreamClientProfile.webEmbedded.id, warmingUp == nil {
                    TrackLog.d(
                        Self.logCategory,
                        "\(found.profileId)'s URL refused at first; asking the other clients while it warms up",
                        about: videoId)
                    warmingUp = found
                    // Not counted toward its bench: a URL still warming up isn't a broken client, and
                    // a benched embedded player is then missing on the track nothing else can play.
                    // It is counted only when `waitOut` gives up on it.
                    skip.insert(found.profileId)
                    continue
                }
                let milliseconds = Int(now().timeIntervalSince(started) * 1000)
                if verdict == .reachable {
                    await extractor.noteProbe(profileId: found.profileId, ok: true)
                    streamLog.debug(
                        """
                        resolved \(videoId, privacy: .private) via \(found.profileId, privacy: .public) itag\
                         \(found.itag) @ \(found.kbps)kbps in \(milliseconds)ms
                        """
                    )
                    TrackLog.d(
                        Self.logCategory,
                        """
                        YouTube: \(found.profileId) itag \(found.itag) @ \(found.kbps) kbps, probed, in\
                         \(milliseconds)ms
                        """,
                        about: videoId)
                    return found.resolved
                }
                streamLog.warning(
                    """
                    \(found.profileId, privacy: .public) minted an unusable URL for\
                     \(videoId, privacy: .private): \(String(describing: verdict), privacy: .public)
                    """
                )
                TrackLog.w(
                    Self.logCategory,
                    "YouTube: \(found.profileId)'s URL failed its probe (\(verdict)) at \(milliseconds)ms; next client",
                    about: videoId)
                // An unreachable probe (timeout, dropped connection) says nothing about the client.
                if verdict == .refused { await extractor.noteProbe(profileId: found.profileId, ok: false) }
                skip.insert(found.profileId)
            case .exhausted(let permanent, _, let detail):
                if let warmingUp, let stream = await waitOut(warmingUp, videoId: videoId, started: started) {
                    return stream
                }
                if let permanent, !sawStream {
                    let signedIn = session != nil
                    let reason = permanent.message(signedIn: signedIn)
                    if !privateUpload, cachedSession == session, cachedCeiling == ceiling {
                        rememberUnplayable(videoId, reason: reason)
                    }
                    streamLog.warning(
                        """
                        \(videoId, privacy: .private) is not playable: \(reason, privacy: .private); not asking\
                         again for \(Int(self.configuration.unplayableTTL / 60)) minutes
                        """
                    )
                    throw StreamResolutionError.permanentlyUnplayable(reason: reason)
                }
                streamLog.warning("resolve failed for \(videoId, privacy: .private): \(detail, privacy: .private)")
                TrackLog.w(
                    Self.logCategory,
                    "YouTube: no client could play it (\(Int(now().timeIntervalSince(started) * 1000))ms): \(detail)",
                    about: videoId)
                throw StreamResolutionError.noPlayableStream(detail: detail)
            }
        }
        if let warmingUp, let stream = await waitOut(warmingUp, videoId: videoId, started: started) { return stream }
        throw StreamResolutionError.noPlayableStream(detail: "every client's URL was refused")
    }
}
