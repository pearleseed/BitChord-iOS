import BitChordCore
import Foundation

extension InnerTubeStreamExtractor {

    // MARK: - Requests

    func requestPlayer(
        _ profile: StreamClientProfile, videoId: String, auth: StreamAuthSession?
    ) async throws -> PlayerResponse {
        let sessionAuth = profile.sendsAuth ? auth : nil
        var embed: EmbedConfig?
        if profile.embedsPage {
            embed = try await embedConfig(videoId: videoId, profile: profile)
        }
        var visitor = embed?.visitorData ?? sessionAuth?.visitorData
        if visitor == nil { visitor = await visitorData.visitorData() }
        if profile.requiresVisitorData && visitor == nil {
            throw StreamResolutionError.noPlayableStream(detail: "no visitor id for \(profile.clientName)")
        }
        var signatureTimestamp: Int?
        if profile.usesPlayerScript {
            signatureTimestamp = await cipher?.signatureTimestamp()
            guard signatureTimestamp != nil else {
                throw StreamResolutionError.noPlayableStream(detail: "no signature timestamp for \(profile.clientName)")
            }
        }
        var clientVersion = embed?.clientVersion ?? profile.clientVersion
        if profile.clientName == "WEB_REMIX" {
            if let live = sessionAuth?.webRemixClientVersion {
                clientVersion = live
            } else if let live = await visitorData.shellClientVersion {
                clientVersion = live
            }
        }
        let poToken = await poTokenIfUseful(for: profile, videoId: videoId, visitorData: visitor)
        let request = try Self.playerRequest(
            profile: profile, clientVersion: clientVersion, videoId: videoId, visitorData: visitor,
            signatureTimestamp: signatureTimestamp, auth: sessionAuth, poToken: poToken,
            language: language(), cpn: Self.newCpn(), now: now(), embed: embed
        )
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw StreamResolutionError.noPlayableStream(detail: "\(profile.clientName) player HTTP \(status)")
        }
        var decoded = try PlayerResponse.decode(data)
        decoded.authenticated = sessionAuth?.sapisid != nil
        if let poToken { decoded.attachedPoToken = poToken }
        return decoded
    }

    /// What the embedded player's `player` request borrows from its embed page's ytcfg (yt-dlp's
    /// `web_embedded`: `_download_ytcfg` + `_fix_embedded_ytcfg` + `encryptedHostFlags`).
    struct EmbedConfig {
        /// Any non-YouTube page: what the request claims to be embedded on.
        static let embedUrl = "https://www.reddit.com/"
        var client: [String: Any]
        var thirdParty: [String: Any]
        var clientVersion: String?
        var visitorData: String?
        var encryptedHostFlags: String?
    }

    private func embedConfig(videoId: String, profile: StreamClientProfile) async throws -> EmbedConfig {
        var components = URLComponents(string: "https://www.youtube.com/embed/\(videoId)")!
        components.queryItems = [URLQueryItem(name: "html5", value: "1")]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = Self.requestTimeout
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(EmbedConfig.embedUrl, forHTTPHeaderField: "Referer")
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-us,en;q=0.5", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let html = String(data: data, encoding: .utf8) else {
            throw StreamResolutionError.noPlayableStream(detail: "embed page HTTP \(status)")
        }
        guard let config = Self.parseEmbedConfig(html) else {
            throw StreamResolutionError.noPlayableStream(detail: "no ytcfg on the embed page")
        }
        return config
    }

    /// Reads every `ytcfg.set({...})` on the page, merged, into an ``EmbedConfig``.
    static func parseEmbedConfig(_ html: String) -> EmbedConfig? {
        var merged: [String: Any] = [:]
        var searchStart = html.startIndex
        while let marker = html.range(of: "ytcfg.set({", range: searchStart..<html.endIndex) {
            let open = html.index(before: marker.upperBound)
            guard let close = matchingBrace(in: html, from: open) else { break }
            let json = String(html[open...close])
            if let data = json.data(using: .utf8),
                let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            {
                merged.merge(object) { _, new in new }
            }
            searchStart = html.index(after: close)
        }
        guard let context = merged["INNERTUBE_CONTEXT"] as? [String: Any],
            let client = context["client"] as? [String: Any]
        else { return nil }
        let flags =
            ((merged["WEB_PLAYER_CONTEXT_CONFIGS"] as? [String: Any])?["WEB_PLAYER_CONTEXT_CONFIG_ID_EMBEDDED_PLAYER"]
            as? [String: Any])?["encryptedHostFlags"] as? String
        return EmbedConfig(
            client: client,
            thirdParty: context["thirdParty"] as? [String: Any] ?? [:],
            clientVersion: client["clientVersion"] as? String ?? merged["INNERTUBE_CLIENT_VERSION"] as? String,
            visitorData: client["visitorData"] as? String ?? merged["VISITOR_DATA"] as? String,
            encryptedHostFlags: flags
        )
    }

    /// The `}` closing the `{` at `open`, skipping braces inside JSON strings.
    private static func matchingBrace(in text: String, from open: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        var index = open
        while index < text.endIndex {
            let character = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 { return index }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private func poTokenIfUseful(
        for profile: StreamClientProfile, videoId: String, visitorData: String?
    ) async -> StreamPoToken? {
        guard profile.usesPoToken, let poTokens, let visitorData else { return nil }
        do {
            return try await poTokens.poToken(videoId: videoId, visitorData: visitorData)
        } catch {
            // Walking on without a token beats blocking the whole play path on one.
            streamLog.warning(
                "no PoToken for \(profile.id, privacy: .public): \(error.localizedDescription, privacy: .private)")
            TrackLog.w(
                StreamResolver.logCategory, "YouTube: no PoToken for \(profile.id): \(error.localizedDescription)",
                about: videoId)
            return nil
        }
    }
}

extension InnerTubeStreamExtractor {

    /// The `player` request exactly as this client would send it.
    static func playerRequest(
        profile: StreamClientProfile, clientVersion: String, videoId: String, visitorData: String?,
        signatureTimestamp: Int?, auth: StreamAuthSession?, poToken: StreamPoToken?, language: String,
        cpn: String, now: Date, embed: EmbedConfig? = nil
    ) throws -> URLRequest {
        var client: [String: Any] = [
            "clientName": profile.clientName,
            "clientVersion": clientVersion,
            "hl": language,
            "gl": "US",
            "utcOffsetMinutes": 0
        ]
        if let value = profile.clientScreen { client["clientScreen"] = value }
        if let value = profile.platform { client["platform"] = value }
        if let value = profile.deviceMake { client["deviceMake"] = value }
        if let value = profile.deviceModel { client["deviceModel"] = value }
        if let value = profile.osName { client["osName"] = value }
        if let value = profile.osVersion { client["osVersion"] = value }
        if let value = profile.androidSdkVersion { client["androidSdkVersion"] = value }
        if profile.origin == nil { client["userAgent"] = profile.userAgent }
        if let visitorData { client["visitorData"] = visitorData }

        var user: [String: Any] = ["lockedSafetyMode": false]
        if let dataSyncId = auth?.dataSyncId, !dataSyncId.isEmpty { user["onBehalfOfUser"] = dataSyncId }

        var context: [String: Any] = [
            "client": client,
            "request": ["internalExperimentFlags": [Any](), "useSsl": true] as [String: Any],
            "user": user
        ]
        if let embed {
            // The embed page's own client block (visitor id, version, form factor) with this
            // request's language, and a third-party embed URL: the embedded player refuses a
            // request that claims to be embedded on YouTube itself.
            var embedClient = embed.client
            embedClient["hl"] = language
            embedClient["clientName"] = profile.clientName
            embedClient["clientVersion"] = clientVersion
            if let visitorData { embedClient["visitorData"] = visitorData }
            context["client"] = embedClient
            var thirdParty = embed.thirdParty
            thirdParty["embedUrl"] = EmbedConfig.embedUrl
            context["thirdParty"] = thirdParty
        }
        var body: [String: Any] = [
            "context": context,
            "videoId": videoId,
            "cpn": cpn,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        if let signatureTimestamp {
            var playback: [String: Any] = [
                "html5Preference": "HTML5_PREF_WANTS",
                "signatureTimestamp": signatureTimestamp
            ]
            if let origin = profile.origin { playback["referer"] = "\(origin)/watch?v=\(videoId)" }
            if let flags = embed?.encryptedHostFlags { playback["encryptedHostFlags"] = flags }
            body["playbackContext"] = ["contentPlaybackContext": playback]
        }
        if let poToken { body["serviceIntegrityDimensions"] = ["poToken": poToken.playerRequestToken] }

        var components = URLComponents()
        components.scheme = "https"
        components.host = profile.endpointHost
        components.path = "/youtubei/v1/player"
        var query = [URLQueryItem(name: "prettyPrint", value: "false")]
        if profile.endpointHost.hasSuffix("googleapis.com") {
            // NewPipe's shape for this host: a random `t` and the id again.
            query.append(URLQueryItem(name: "t", value: randomToken(length: 12)))
            query.append(URLQueryItem(name: "id", value: videoId))
        }
        components.queryItems = query

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = requestTimeout
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(profile.clientNameId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let origin = profile.origin {
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        }
        for (name, value) in profile.extraHeaders { request.setValue(value, forHTTPHeaderField: name) }
        if let auth {
            let origin = profile.origin ?? StreamPlayerClient.youtubeOrigin
            request.setValue(origin, forHTTPHeaderField: "X-Origin")
            for (name, value) in auth.headers(origin: origin, now: now) {
                request.setValue(value, forHTTPHeaderField: name)
            }
        }
        return request
    }

    // MARK: - Formats

    func makeStream(
        _ format: PlayerResponse.Format, response: PlayerResponse, profile: StreamClientProfile, videoId: String
    ) async throws -> ExtractedStream {
        var url: URL
        if let direct = format.url.flatMap(URL.init(string:)) {
            url = direct
            if url.streamQueryValue("n") != nil, let cipher {
                url = try await cipher.transformN(in: url)
            }
        } else if let signatureCipher = format.signatureCipher ?? format.cipher {
            guard let cipher else { throw StreamCipherSolver.CipherError.malformedCipher }
            url = try await cipher.decipher(signatureCipher: signatureCipher)
        } else {
            throw StreamCipherSolver.CipherError.malformedCipher
        }
        // The streaming token binds the URL to the session that asked (`pot`).
        if let token = response.attachedPoToken {
            url = url.settingStreamQuery("pot", token.streamingDataToken)
        }
        let mime = format.mimeType ?? ""
        let expires =
            url.streamQueryValue("expire").flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
            ?? response.streamingData?.expiresInSeconds.flatMap(TimeInterval.init).map { now().addingTimeInterval($0) }
        return ExtractedStream(
            videoId: videoId,
            url: url,
            itag: format.itag,
            kbps: format.kbps,
            mimeType: mime,
            loudnessDb: response.loudnessDb(for: format),
            contentLength: url.streamQueryValue("clen").flatMap { Int64($0) } ?? format.contentLengthValue,
            approxDurationMs: format.approxDurationMsValue,
            clientName: profile.clientName,
            profileId: profile.id,
            headers: profile.mediaHeaders,
            expiresAt: expires
        )
    }

    /// A fresh client-playback-nonce, identifying one play of one track.
    static func newCpn() -> String { randomToken(length: 16) }

    static func randomToken(length: Int) -> String {
        String((0..<length).map { _ in nonceAlphabet.randomElement()! })
    }
}
