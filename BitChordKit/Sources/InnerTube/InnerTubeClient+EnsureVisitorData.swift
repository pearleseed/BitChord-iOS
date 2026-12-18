import BitChordCore
import Foundation

extension InnerTubeClient {

    // MARK: - Visitor id

    /// A visitor id for this session, minting one if there isn't one yet.
    ///
    /// - Parameter refresh: discard the current id and take a fresh one — worth doing exactly once
    ///   when a request comes back accusing us of being a bot, since an id can be burned while the
    ///   session around it is fine.
    public func ensureVisitorData(refresh: Bool = false) async -> String? {
        if !refresh, let visitorData { return visitorData }
        let generation = identityGeneration
        if refresh {
            visitorFetch?.task.cancel()
            visitorFetch = nil
        }
        let task: Task<String?, Never>
        if let running = visitorFetch, running.generation == generation {
            task = running.task
        } else {
            task = Task { [weak self] in
                guard let self else { return nil }
                do {
                    return try await self.fetchVisitorData()
                } catch is CancellationError {
                    return nil
                } catch {
                    DebugLog.w(Self.log, "could not mint a visitor id: \(error.localizedDescription)")
                    return nil
                }
            }
            visitorFetch = (generation, task)
        }
        let minted = await task.value
        if let running = visitorFetch, running.task == task { visitorFetch = nil }
        if let minted, generation == identityGeneration, refresh || !visitorDataIsSessionBound {
            visitorData = minted
            visitorDataIsSessionBound = false
        }
        return visitorData
    }

    /// The service worker bootstrap the web player loads before anything else, which is where a
    /// fresh visitor id comes from without needing a page. It answers with an anti-hijacking prefix
    /// and then plain nested arrays, so the id is found by shape rather than by a path that would rot.
    private func fetchVisitorData() async throws -> String? {
        guard let url = URL(string: "\(Self.youtubeOrigin)/sw.js_data") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue(BitChordHTTP.UserAgent.chromeDesktop, forHTTPHeaderField: "User-Agent")
        let body = String(repairingUTF8: try await send(request, label: "sw.js_data").0)
        return try Self.visitorData(fromServiceWorkerData: body)
    }

    static func visitorData(fromServiceWorkerData body: String) throws -> String? {
        let payload = body.substring(after: "\n", missing: String(body.dropFirst(5)))
        return findVisitorData(try InnerTubeJSON.parse(payload))
    }

    private static func findVisitorData(_ element: InnerTubeJSON) -> String? {
        switch element {
        case .array(let array): return array.lazy.compactMap(findVisitorData).first
        case .string, .number, .bool:
            guard let text = element.primitiveContent, visitorDataShape.matches(text) else { return nil }
            return text
        default: return nil
        }
    }

    // MARK: - Identity for other modules

    /// The headers and context that make a request act as the current listener, for requests this
    /// client doesn't make itself — StreamResolution's `player` calls, above all. Reads the session
    /// scope first when signed in, so the answer names the right account.
    ///
    /// - Parameter origin: the origin the SAPISIDHASH is computed for (`https://music.youtube.com`
    ///   for WEB_REMIX, `https://www.youtube.com` for the youtube.com clients).
    public func requestIdentity(origin: String = InnerTubeClient.musicOrigin) async -> InnerTubeRequestIdentity {
        let generation = identityGeneration
        if cookie != nil { await ensureSessionScope() }
        // A caller that started under a different profile must not receive the new profile's credentials.
        guard generation == identityGeneration else {
            return InnerTubeRequestIdentity(
                headers: [:], onBehalfOfUser: nil, visitorData: nil, language: languageProvider(),
                region: Self.region, webRemixClientVersion: Self.fallbackClientVersion)
        }
        let session = scope
        return InnerTubeRequestIdentity(
            headers: signedHeaders(origin: origin, session: session, includePageId: true, includeAuthUser: true),
            cookie: cookie,
            authUser: authUser(for: session),
            pageId: cookie == nil ? nil : pageId(for: session),
            onBehalfOfUser: cookie == nil ? nil : dataSyncId(for: session),
            visitorData: visitorData,
            visitorDataIsSessionBound: visitorDataIsSessionBound,
            language: languageProvider(),
            region: Self.region,
            webRemixClientVersion: webRemixVersion,
            liveClientVersion: liveWebRemixVersion
        )
    }

    /// Just the auth headers of ``requestIdentity(origin:)`` — `Cookie`, `Authorization`,
    /// `X-Goog-AuthUser`, `X-Goog-PageId` — or empty when signed out.
    public func authHeaders(origin: String = InnerTubeClient.musicOrigin) async -> [String: String] {
        await requestIdentity(origin: origin).headers
    }

    // MARK: - Request plumbing

    /// `Cookie`, `X-Goog-AuthUser`, `X-Goog-PageId` and a SAPISIDHASH `Authorization` for the current
    /// cookie; empty when signed out.
    func signedHeaders(
        origin: String,
        session: InnerTubeSessionScope?,
        includePageId: Bool,
        includeAuthUser: Bool
    ) -> [String: String] {
        guard let cookie else { return [:] }
        var headers = ["Cookie": cookie]
        // Which account in the jar, and which brand channel of it. Both were fixed at "the first
        // one" before the session scope existed, which is the same guess by another name.
        if includeAuthUser { headers["X-Goog-AuthUser"] = authUser(for: session) }
        if includePageId, let pageId = pageId(for: session) { headers["X-Goog-PageId"] = pageId }
        if let sapisid = SAPISIDAuth.sapisid(fromCookieHeader: cookie) {
            headers["Authorization"] = authorization(sapisid, origin: origin)
        }
        return headers
    }

    func authorization(_ sapisid: String, origin: String) -> String {
        SAPISIDAuth.authorization(sapisid: sapisid, origin: origin, timestamp: Int64(clock().timeIntervalSince1970))
    }

    /// Sends a request, failing on any non-2xx status (Ktor's `expectSuccess`).
    func send(_ request: URLRequest, label: String) async throws -> (Data, HTTPURLResponse) {
        var request = request
        if request.timeoutInterval > BitChordHTTP.requestTimeout {
            request.timeoutInterval = BitChordHTTP.requestTimeout
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw InnerTubeError.invalidResponse("\(label): not an HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw InnerTubeError.httpStatus(http.statusCode, endpoint: label)
        }
        return (data, http)
    }

    /// Runs `block`, giving transport failures another go before letting them reach the caller.
    ///
    /// A connection reset on mobile data is weather, not information: the request was fine and
    /// asking again generally answers. Only transport failures, though — an HTTP error status is an
    /// answer, and a timeout is this app's own decision that the request had long enough (retrying
    /// it multiplies the ceiling instead of sharing it). Cancellation isn't caught at all: the sleep
    /// throws when the task is cancelled, so a search the user has typed past stops here.
    func withRetry<T>(attempts: Int = 3, _ block: () async throws -> T) async throws -> T {
        var backoff = retryBaseDelay
        for _ in 0..<(attempts - 1) {
            do {
                return try await block()
            } catch let error as URLError where error.code == .timedOut || error.code == .cancelled {
                DebugLog.d(Self.log, "not retrying: \(error.localizedDescription)")
                throw error
            } catch let error as URLError {
                DebugLog.d(Self.log, "retrying: \(error.localizedDescription)")
            }
            try await Task.sleep(for: backoff)
            backoff *= 2
        }
        return try await block()
    }

    /// A POST to `youtubei/v1/<endpoint>` as the current listener.
    ///
    /// This is the common authenticated request path: Home, Library, likes, playlists, account menus
    /// and all their continuations pass through it. Waiting for the session scope here makes the
    /// right identity process-wide rather than a special case implemented by whichever screen
    /// happened to open first.
    func postMusic(
        _ endpoint: String,
        query: [URLQueryItem] = [],
        body extras: InnerTubeJSONObject = InnerTubeJSONObject(),
        recoverStaleVersion: Bool = false,
        expectedGeneration: Int? = nil
    ) async throws -> InnerTubeJSON {
        try await postMusicWithUploads(
            endpoint,
            query: query,
            body: extras,
            recoverStaleVersion: recoverStaleVersion,
            expectedGeneration: expectedGeneration
        ).json
    }

    func postMusicWithUploads(
        _ endpoint: String,
        query: [URLQueryItem] = [],
        body extras: InnerTubeJSONObject = InnerTubeJSONObject(),
        recoverStaleVersion: Bool = false,
        expectedGeneration: Int? = nil
    ) async throws -> (json: InnerTubeJSON, uploads: PrivateUploadContext) {
        if cookie != nil { await ensureSessionScope() }
        // A profile can change while the signed-in shell is loading.
        if let expectedGeneration, expectedGeneration != identityGeneration { throw CancellationError() }
        let generation = identityGeneration
        let version = webRemixVersion
        let language = languageProvider()
        do {
            return try await postMusicRequest(
                endpoint, query: query, extras: extras, clientVersion: version, language: language)
        } catch let error as InnerTubeError where recoverStaleVersion && error == .httpStatus(400, endpoint: endpoint) {
            DebugLog.w(Self.log, "\(endpoint) HTTP 400 (WEB_REMIX \(version), gl=\(Self.region), hl=\(language))")
            try Task.checkCancellation()
            guard identityGeneration == generation else { throw error }
            let updated: String?
            if webRemixVersion != version {
                updated = webRemixVersion
            } else if let shell = try? await fetchMusicShell(cookie: cookie) {
                updated = YouTubeShellScraper.parse(shell).clientVersion.nonBlank
            } else {
                updated = nil
            }
            try Task.checkCancellation()
            guard identityGeneration == generation, let updated, updated != version else { throw error }
            // The shell may be for a different channel. Only its client version is applicable.
            refreshedClientVersion = updated
            DebugLog.d(Self.log, "\(endpoint) retrying with WEB_REMIX \(updated)")
            return try await postMusicRequest(
                endpoint, query: query, extras: extras, clientVersion: updated, language: language)
        }
    }

    private func postMusicRequest(
        _ endpoint: String,
        query: [URLQueryItem],
        extras: InnerTubeJSONObject,
        clientVersion: String,
        language: String
    ) async throws -> (json: InnerTubeJSON, uploads: PrivateUploadContext) {
        let generation = identityGeneration
        let session = scope
        let response = try await withRetry { () async throws -> InnerTubeJSON in
            guard generation == identityGeneration else { throw CancellationError() }
            var components = URLComponents(string: "\(Self.musicBase)/\(endpoint)")!
            components.queryItems =
                [URLQueryItem(name: "prettyPrint", value: "false"), URLQueryItem(name: "hl", value: language)] + query
            var request = URLRequest(url: components.url!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(InnerTubeLocale.acceptLanguage(for: language), forHTTPHeaderField: "Accept-Language")
            request.setValue(BitChordHTTP.UserAgent.chromeDesktop, forHTTPHeaderField: "User-Agent")
            request.setValue(Self.musicOrigin, forHTTPHeaderField: "X-Origin")
            request.setValue(Self.musicOrigin, forHTTPHeaderField: "Origin")
            request.setValue("\(Self.musicOrigin)/", forHTTPHeaderField: "Referer")
            // Stats pings are only honoured for a session Google recognises as a real client, so
            // identify as one here too.
            request.setValue(Self.webRemixClientId, forHTTPHeaderField: "X-YouTube-Client-Name")
            request.setValue(clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
            if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
            for (name, value) in signedHeaders(
                origin: Self.musicOrigin, session: session, includePageId: true, includeAuthUser: true)
            {
                request.setValue(value, forHTTPHeaderField: name)
            }
            request.httpBody = requestBody(
                clientVersion: clientVersion,
                language: language,
                // Only ever a value read back from a shell that said it was signed in (or a channel
                // the listener picked): Google answers an `onBehalfOfUser` it cannot tie to the
                // cookie with 401, so a guess here would take the whole app down.
                onBehalfOfUser: cookie == nil ? nil : dataSyncId(for: session),
                extras: extras
            ).serialized()
            return try Self.jsonObject(from: try await send(request, label: endpoint).0, label: endpoint)
        }
        if identityGeneration == generation, visitorData == nil {
            visitorData = response.o("responseContext").s("visitorData")
        }
        guard identityGeneration == generation else { throw CancellationError() }
        let context = uploads.recordAndContext(in: response)
        return (response, context)
    }

    /// Like ``postMusic(_:query:body:)`` but deliberately without the session, so YouTube Music does
    /// not record the call against any account — for typeahead lookups whose intermediate keystrokes
    /// must stay anonymous.
    func postMusicAnonymous(_ endpoint: String, body extras: InnerTubeJSONObject) async throws -> InnerTubeJSON {
        let clientVersion = webRemixVersion
        return try await withRetry { () async throws -> InnerTubeJSON in
            var components = URLComponents(string: "\(Self.musicBase)/\(endpoint)")!
            components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
            var request = URLRequest(url: components.url!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(BitChordHTTP.UserAgent.chromeDesktop, forHTTPHeaderField: "User-Agent")
            request.setValue(Self.musicOrigin, forHTTPHeaderField: "X-Origin")
            request.setValue(Self.musicOrigin, forHTTPHeaderField: "Origin")
            request.setValue("\(Self.musicOrigin)/", forHTTPHeaderField: "Referer")
            request.setValue(Self.webRemixClientId, forHTTPHeaderField: "X-YouTube-Client-Name")
            request.setValue(clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
            if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
            // No Cookie / Authorization headers, and no onBehalfOfUser — no account context.
            request.httpBody = requestBody(
                clientVersion: clientVersion, language: "en", onBehalfOfUser: nil, extras: extras
            ).serialized()
            return try Self.jsonObject(from: try await send(request, label: endpoint).0, label: endpoint)
        }
    }
}

extension InnerTubeClient {

    private func requestBody(
        clientVersion: String,
        language: String,
        onBehalfOfUser: String?,
        extras: InnerTubeJSONObject
    ) -> InnerTubeJSON {
        var client = InnerTubeJSONObject([
            "clientName": "WEB_REMIX",
            "clientVersion": .string(clientVersion),
            "hl": .string(language),
            "gl": .string(Self.region)
        ])
        if let visitorData { client["visitorData"] = .string(visitorData) }
        var user = InnerTubeJSONObject(["lockedSafetyMode": false])
        if let onBehalfOfUser { user["onBehalfOfUser"] = .string(onBehalfOfUser) }
        var body = InnerTubeJSONObject([
            "context": .object(
                InnerTubeJSONObject([
                    "client": .object(client),
                    "user": .object(user),
                    "request": ["useSsl": true]
                ]))
        ])
        for (key, value) in extras.entries { body[key] = value }
        return .object(body)
    }

    static func jsonObject(from data: Data, label: String) throws -> InnerTubeJSON {
        let parsed: InnerTubeJSON
        do {
            parsed = try InnerTubeJSON.parse(data)
        } catch {
            throw InnerTubeError.invalidResponse("\(label): \(error)")
        }
        guard case .object = parsed else { throw InnerTubeError.invalidResponse("\(label): not a JSON object") }
        return parsed
    }

    func requireSession() throws {
        if cookie == nil { throw InnerTubeError.notSignedIn }
    }

    func now() -> Date { clock() }
}

extension Optional where Wrapped == String {
    /// The value unless nil or blank (Kotlin's `?.takeIf { it.isNotBlank() }`).
    var nonBlank: String? {
        guard let self, !self.isBlankText else { return nil }
        return self
    }
}
