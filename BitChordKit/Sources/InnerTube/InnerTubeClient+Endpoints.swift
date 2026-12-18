import BitChordCore
import Foundation

// Ports the public API, writes and stats pings of data/innertube/Innertube.kt.

extension InnerTubeClient {

    // MARK: - Reads

    public func browse(_ browseId: String, params: String? = nil) async throws -> InnerTubeJSON {
        try await browseWithUploads(browseId, params: params).json
    }

    func browseWithUploads(
        _ browseId: String, params: String? = nil
    ) async throws -> (json: InnerTubeJSON, uploads: PrivateUploadContext) {
        var body = InnerTubeJSONObject(["browseId": .string(browseId)])
        if let params { body["params"] = .string(params) }
        return try await postMusicWithUploads("browse", body: body)
    }

    func browseHome() async throws -> InnerTubeJSON {
        try await postMusic(
            "browse", body: InnerTubeJSONObject(["browseId": "FEmusic_home"]), recoverStaleVersion: true)
    }

    /// The next page of a paged browse response — playlists and library feeds come back roughly 100
    /// rows at a time. The web client passes the token in the body and the older query-string form
    /// is still honoured; both are sent so either is enough.
    public func browseContinuation(_ token: String) async throws -> InnerTubeJSON {
        try await browseContinuationWithUploads(token).json
    }

    func browseContinuationWithUploads(
        _ token: String
    ) async throws -> (json: InnerTubeJSON, uploads: PrivateUploadContext) {
        try await postMusicWithUploads(
            "browse", query: continuationQuery(token), body: InnerTubeJSONObject(["continuation": .string(token)]))
    }

    /// Signed-in profile: display name, email/handle and avatar.
    public func accountMenu() async throws -> InnerTubeJSON {
        try await postMusic("account/account_menu", recoverStaleVersion: true)
    }

    /// Every channel this session can act as, as Innertube's account switcher lists them: the
    /// account's own channel first, then its brand channels. Each entry carries the `pageIdToken`
    /// and `datasyncIdToken` a request needs to be made *as* that channel.
    public func accountsList() async throws -> InnerTubeJSON {
        try await postMusic("account/accounts_list")
    }

    /// The same list from youtube.com's own switcher, as a second route.
    ///
    /// `accounts_list` is the tidier call but it is not uniformly answered for every client
    /// identity, and a listener whose music is on a brand channel is stuck with the wrong library
    /// until *something* enumerates their channels. This endpoint is what the youtube.com avatar menu
    /// calls, and it answers a plain signed GET. The body is JSON behind Google's XSSI guard — a
    /// `)]}'` line that exists to make the response invalid JavaScript — trimmed before parsing.
    public func accountSwitcher() async throws -> InnerTubeJSON {
        try requireSession()
        await ensureSessionScope()
        let session = scope
        let text = try await withRetry { () async throws -> String in
            var request = URLRequest(url: URL(string: "\(Self.youtubeOrigin)/getAccountSwitcherEndpoint")!)
            request.setValue(BitChordHTTP.UserAgent.chromeDesktop, forHTTPHeaderField: "User-Agent")
            request.setValue(
                InnerTubeLocale.acceptLanguage(for: currentLanguage), forHTTPHeaderField: "Accept-Language")
            request.setValue(Self.youtubeOrigin, forHTTPHeaderField: "X-Origin")
            request.setValue("\(Self.youtubeOrigin)/", forHTTPHeaderField: "Referer")
            for (name, value) in signedHeaders(
                origin: Self.youtubeOrigin, session: session, includePageId: false, includeAuthUser: true)
            {
                request.setValue(value, forHTTPHeaderField: name)
            }
            return String(repairingUTF8: try await send(request, label: "getAccountSwitcherEndpoint").0)
        }
        return try Self.jsonObject(from: Data(Self.strippingXSSIGuard(text).utf8), label: "getAccountSwitcherEndpoint")
    }

    static func strippingXSSIGuard(_ text: String) -> String {
        text.substring(after: ")]}'", missing: text).trimmedText
    }

    /// The watch queue YouTube Music would play after `videoId` — the "RDAMVM" radio mix. Keeps
    /// AutoPlay going past the last track, and carries the track's own menu (rating, library tokens)
    /// and its Lyrics tab.
    public func next(videoId: String) async throws -> InnerTubeJSON {
        try await postMusic(
            "next",
            body: InnerTubeJSONObject([
                "videoId": .string(videoId),
                "playlistId": .string("RDAMVM\(videoId)"),
                "isAudioOnly": true
            ]))
    }

    /// Anonymous desktop youtube.com `next` response for `videoId`, used for "Most replayed"
    /// heatmap markers (`MARKER_TYPE_HEATMAP`) that YouTube Music's `WEB_REMIX` client omits.
    /// Deliberately unauthenticated so background highlight lookups never touch account history.
    public func webNext(videoId: String) async throws -> Data {
        try await withRetry { () async throws -> Data in
            var components = URLComponents(string: "\(Self.youtubeOrigin)/youtubei/v1/next")!
            components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
            var request = URLRequest(url: components.url!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(BitChordHTTP.UserAgent.chromeDesktop, forHTTPHeaderField: "User-Agent")
            request.setValue(Self.youtubeOrigin, forHTTPHeaderField: "X-Origin")
            request.setValue(Self.youtubeOrigin, forHTTPHeaderField: "Origin")
            request.setValue("\(Self.youtubeOrigin)/watch?v=\(videoId)", forHTTPHeaderField: "Referer")
            request.setValue(Self.webClientId, forHTTPHeaderField: "X-YouTube-Client-Name")
            request.setValue(Self.webClientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
            if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
            var client = InnerTubeJSONObject([
                "clientName": "WEB",
                "clientVersion": .string(Self.webClientVersion),
                "hl": "en",
                "gl": .string(Self.region)
            ])
            if let visitorData { client["visitorData"] = .string(visitorData) }
            let body = InnerTubeJSON.object(
                InnerTubeJSONObject([
                    "context": .object(
                        InnerTubeJSONObject([
                            "client": .object(client),
                            "user": ["lockedSafetyMode": false],
                            "request": ["useSsl": true]
                        ])),
                    "videoId": .string(videoId)
                ]))
            request.httpBody = body.serialized()
            return try await send(request, label: "web/next").0
        }
    }

    /// Track metadata (`videoDetails` and `microformat`) for `videoId`.
    public func player(videoId: String) async throws -> InnerTubeJSON {
        try await postMusic(
            "player",
            body: InnerTubeJSONObject([
                "videoId": .string(videoId),
                "contentCheckOk": true,
                "racyCheckOk": true
            ]))
    }

    /// Timed caption transcript, a last-resort lyrics source. `get_transcript` expects a tiny
    /// protobuf: field 1, length, video id.
    public func transcript(videoId: String) async throws -> InnerTubeJSON {
        try await postMusic(
            "get_transcript", body: InnerTubeJSONObject(["params": .string(Self.transcriptParams(videoId: videoId))]))
    }

    static func transcriptParams(videoId: String) -> String {
        let id = Array(videoId.utf8)
        return Data([10, UInt8(truncatingIfNeeded: id.count)] + id).base64EncodedString()
    }

    public func search(_ query: String, params: String? = nil) async throws -> InnerTubeJSON {
        try await searchWithUploads(query, params: params).json
    }

    func searchWithUploads(
        _ query: String, params: String? = nil
    ) async throws -> (json: InnerTubeJSON, uploads: PrivateUploadContext) {
        var body = InnerTubeJSONObject(["query": .string(query)])
        if let params { body["params"] = .string(params) }
        return try await postMusicWithUploads("search", body: body)
    }

    /// The next page of a filtered search result.
    public func searchContinuation(_ token: String) async throws -> InnerTubeJSON {
        try await searchContinuationWithUploads(token).json
    }

    func searchContinuationWithUploads(
        _ token: String
    ) async throws -> (json: InnerTubeJSON, uploads: PrivateUploadContext) {
        try await postMusicWithUploads(
            "search", query: continuationQuery(token), body: InnerTubeJSONObject(["continuation": .string(token)]))
    }

    /// The typeahead list YouTube Music's own search box shows for a half-typed query — query
    /// strings, not results. A different endpoint from ``search(_:params:)`` and far cheaper: a few
    /// hundred bytes of text, which is what makes it affordable per keystroke.
    public func searchSuggestions(_ input: String) async throws -> InnerTubeJSON {
        try await postMusic("music/get_search_suggestions", body: InnerTubeJSONObject(["input": .string(input)]))
    }

    /// Live media results for the typeahead phase — same shape as ``search(_:params:)`` but
    /// deliberately unauthenticated, so YouTube Music does not log each debounced keystroke ("P",
    /// "Pe", "Perf…") to the account's server-side search history. Confirmed searches still go
    /// through the authenticated path.
    public func searchTypeahead(_ query: String) async throws -> InnerTubeJSON {
        try await postMusicAnonymous("search", body: InnerTubeJSONObject(["query": .string(query)]))
    }

    private func continuationQuery(_ token: String) -> [URLQueryItem] {
        [
            URLQueryItem(name: "ctoken", value: token),
            URLQueryItem(name: "continuation", value: token),
            URLQueryItem(name: "type", value: "next")
        ]
    }

    // MARK: - Play history

    /// A player response fetched *with* the session cookie, purely to read back `playbackTracking`.
    /// Nil for guests: there's no account history to update.
    ///
    /// `signatureTimestamp` is not optional in practice. WEB_REMIX is a browser identity, and a
    /// browser proves it is running YouTube's current player by quoting that player's timestamp.
    /// Without one — or with a stale one — Google answers HTTP 200, `playabilityStatus` `UNPLAYABLE`,
    /// "The page needs to be reloaded", and simply omits `playbackTracking`. Nothing fails loudly;
    /// no history is written. It is the *only* gate (verified against the live endpoint on Android).
    public func playbackTracking(videoId: String, signatureTimestamp: Int?) async throws -> InnerTubePlaybackTracking? {
        guard cookie != nil else { return nil }
        await ensureSessionScope()
        var contentContext = InnerTubeJSONObject([
            "html5Preference": "HTML5_PREF_WANTS",
            "referer": .string("\(Self.musicOrigin)/watch?v=\(videoId)")
        ])
        if let signatureTimestamp { contentContext["signatureTimestamp"] = .number(String(signatureTimestamp)) }
        let response = try await postMusic(
            "player",
            body: InnerTubeJSONObject([
                "videoId": .string(videoId),
                "contentCheckOk": true,
                "racyCheckOk": true,
                // Real clients always describe where playback is happening; the response's tracking
                // block is scoped to it.
                "playbackContext": ["contentPlaybackContext": .object(contentContext)]
            ]))
        return Self.playbackTracking(from: response, videoId: videoId, signatureTimestamp: signatureTimestamp)
    }

    static func playbackTracking(
        from response: InnerTubeJSON, videoId: String, signatureTimestamp: Int?
    ) -> InnerTubePlaybackTracking? {
        guard let tracking = response.o("playbackTracking") else {
            let playability = response.o("playabilityStatus")
            DebugLog.w(
                log,
                "player response has no playbackTracking for \(videoId) (status=\(playability.s("status") ?? "nil"), "
                    + """
                    reason=\(playability.s("reason") ?? "nil"),\
                     sts=\(signatureTimestamp.map(String.init) ?? "none"))
                    """
            )
            return nil
        }
        guard let playbackUrl = tracking.o("videostatsPlaybackUrl").s("baseUrl") else { return nil }
        return InnerTubePlaybackTracking(
            playbackUrl: playbackUrl,
            watchtimeUrl: tracking.o("videostatsWatchtimeUrl").s("baseUrl"),
            atrUrl: tracking.o("atrUrl").s("baseUrl"),
            atrAfterSeconds: tracking.o("atrUrl").s("elapsedMediaTimeSeconds").flatMap { Int64($0) }
                ?? defaultATRSeconds
        )
    }

    /// What YouTube Music itself schedules `atr` for, when it doesn't say.
    static let defaultATRSeconds: Int64 = 5

    /// The "playback started" ping real YouTube Music clients send once a track becomes audible.
    /// This creates the history entry the home feed feeds off. `cpn` identifies this one play and
    /// must be the same for every watchtime ping that follows.
    ///
    /// No `el` here: the base URL already carries `el=detailpage`, and a repeated query parameter is
    /// an ambiguous request rather than a stronger statement.
    @discardableResult
    public func pingPlayback(baseUrl: String, cpn: String) async throws -> Int {
        try await pingStats(baseUrl: baseUrl, cpn: cpn, extras: [])
    }

    /// The follow-up ping reporting how much of the track was heard. A history entry with no
    /// watchtime behind it reads as a skip. `st`/`et` bound the watched segment; `cmt` is the
    /// playhead position — the web client sends both and they are not redundant.
    ///
    /// - Parameter final: whether this is the last report for the play, which lets Google close the
    ///   play out rather than leave it looking abandoned.
    @discardableResult
    public func pingWatchtime(baseUrl: String, cpn: String, seconds: Int64, final: Bool = false) async throws -> Int {
        var extras = [
            URLQueryItem(name: "st", value: "0"),
            URLQueryItem(name: "et", value: String(seconds)),
            URLQueryItem(name: "cmt", value: String(seconds)),
            URLQueryItem(name: "state", value: final ? "paused" : "playing")
        ]
        if final { extras.append(URLQueryItem(name: "final", value: "1")) }
        return try await pingStats(baseUrl: baseUrl, cpn: cpn, extras: extras)
    }

    /// The `atr` ping, fired a few seconds into a play — the leg that distinguishes a play that
    /// started from a play that happened. Its base URL already carries `ver`, `c` and `cver`, so
    /// unlike the others it is sent as-is.
    @discardableResult
    public func pingAtr(baseUrl: String, cpn: String) async throws -> Int {
        // Playback can outlive the screen that restored the session; make sure the selected
        // profile's headers exist before this first history ping.
        if cookie != nil { await ensureSessionScope() }
        let session = scope
        guard let url = Self.appendingQuery(to: baseUrl, [URLQueryItem(name: "cpn", value: cpn)]) else {
            throw InnerTubeError.invalidResponse("atr url \(baseUrl)")
        }
        return try await send(statsRequest(url, session: session), label: "atr").1.statusCode
    }

    private func pingStats(baseUrl: String, cpn: String, extras: [URLQueryItem]) async throws -> Int {
        if cookie != nil { await ensureSessionScope() }
        let session = scope
        // What the web client says about itself. Cheap, and pings are weighted by how much they
        // look like a real session.
        let query =
            [
                URLQueryItem(name: "ver", value: "2"),
                URLQueryItem(name: "c", value: "WEB_REMIX"),
                URLQueryItem(name: "cver", value: webRemixVersion),
                URLQueryItem(name: "cpn", value: cpn),
                URLQueryItem(name: "cplayer", value: "UNIPLAYER"),
                URLQueryItem(name: "cbr", value: "Chrome"),
                URLQueryItem(name: "cbrver", value: "141.0.0.0"),
                URLQueryItem(name: "cos", value: "Windows"),
                URLQueryItem(name: "cosver", value: "10.0"),
                URLQueryItem(name: "hl", value: "en_US"),
                URLQueryItem(name: "cr", value: "US")
            ] + extras
        guard let url = Self.appendingQuery(to: baseUrl, query) else {
            throw InnerTubeError.invalidResponse("stats url \(baseUrl)")
        }
        return try await send(statsRequest(url, session: session), label: "stats").1.statusCode
    }

    /// The headers the tracking block asks for by name — `USER_AUTH`, `VISITOR_ID` and
    /// `PLUS_PAGE_ID`. Sending fewer is what makes a ping land somewhere other than the listener's
    /// own history.
    private func statsRequest(_ url: URL, session: InnerTubeSessionScope?) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(Self.musicOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue(Self.musicOrigin, forHTTPHeaderField: "Origin")
        request.setValue("\(Self.musicOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(BitChordHTTP.UserAgent.chromeDesktop, forHTTPHeaderField: "User-Agent")
        if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        for (name, value) in signedHeaders(
            origin: Self.musicOrigin, session: session, includePageId: true, includeAuthUser: true)
        {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    /// `base` with `items` appended to whatever query it already has (Ktor's `parameter`).
    static func appendingQuery(to base: String, _ items: [URLQueryItem]) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        let existing = components.percentEncodedQuery.map { $0.isEmpty ? [] : [$0] } ?? []
        let added = items.map { item in
            "\(encodeQueryComponent(item.name))=\(encodeQueryComponent(item.value ?? ""))"
        }
        components.percentEncodedQuery = (existing + added).joined(separator: "&")
        return components.url
    }

    private static func encodeQueryComponent(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    /// A fresh client-playback-nonce, identifying one play of one track.
    public nonisolated static func newCpn() -> String {
        String((0..<16).map { _ in cpnAlphabet.randomElement()! })
    }

    private static let cpnAlphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
}
