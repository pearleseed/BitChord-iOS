import BitChordCore
import CryptoKit
import Foundation

extension MusixmatchProvider {

    // MARK: Signing

    /// Signs and issues the URL `build` makes for a token; an auth failure refreshes both
    /// moving credentials once.
    func signedGet(_ build: (String) -> String) async -> String? {
        let secret = await secret()
        guard let token = await token(secret: secret) else { return nil }
        if let first = await apiGet(Self.sign(build(token), secret: secret, date: now())),
            !Self.looksUnauthorized(first)
        {
            return first
        }
        await credentials.reset()
        let freshSecret = await self.secret()
        guard let freshToken = await self.token(secret: freshSecret) else { return nil }
        return await apiGet(Self.sign(build(freshToken), secret: freshSecret, date: now()))
    }

    /// Musixmatch reports an expired token inside a successful HTTP response.
    static func looksUnauthorized(_ body: String) -> Bool {
        guard let code = LyricsJSON.parse(body)?["message"]?["header"]?["status_code"]?.long else { return false }
        return code == 401 || code == 402
    }

    func token(secret: String) async -> String? {
        await credentials.token {
            let url = LyricsURL.string(
                Self.base + "/token.get",
                [
                    ("app_id", Self.appID), ("guid", self.guid), ("format", "json")
                ])
            guard let body = await self.apiGet(Self.sign(url, secret: secret, date: self.now())) else { return nil }
            return LyricsJSON.parse(body)?["message"]?["body"]?["user_token"]?.content
        }
    }

    /// Reads the rotating signing key from the JavaScript linked by the current web client.
    private func secret() async -> String {
        await credentials.secret {
            guard let page = await self.browserGet(Self.searchPage, accept: "text/html,application/xhtml+xml"),
                let script = Self.appScript.firstMatch(in: page)?.groupValues[1],
                let scriptURL = URL(string: script, relativeTo: URL(string: Self.searchPage))?.absoluteString,
                let javascript = await self.browserGet(scriptURL, accept: "*/*"),
                let encoded = Self.encodedSecret.firstMatch(in: javascript)?.groupValues[1],
                let data = Data(base64Encoded: String(encoded.reversed())),
                let key = String(data: data, encoding: .utf8), !key.kIsBlank
            else { return Self.fallbackSigningSecret }
            return key
        }
    }

    /// `<url><UTC yyyyMMdd>` signed with HMAC-SHA256, matching the current web client.
    static func sign(_ url: String, secret: String, date: Date) -> String {
        let normalized = url.replacingOccurrences(of: "%20", with: "+").replacingOccurrences(of: " ", with: "+")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let day = String(
            format: "%04d%02d%02d", locale: Locale(identifier: "en_US_POSIX"), parts.year!, parts.month!, parts.day!)
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data((normalized + day).utf8),
            using: SymmetricKey(data: Data(secret.utf8))
        )
        let signature = Data(mac).base64EncodedString()
        return normalized + "&signature=" + LyricsURL.formComponent(signature) + "&signature_protocol=sha256"
    }

    private func apiGet(_ url: String) async -> String? {
        await request(url, accept: "application/json, text/plain, */*", cookie: nil)
    }

    private func browserGet(_ url: String, accept: String) async -> String? {
        await request(url, accept: accept, cookie: "mxm_bab=AB")
    }

    func request(_ url: String, accept: String, cookie: String?) async -> String? {
        var headers = [
            "User-Agent": Self.browserAgent,
            "Accept": accept,
            "Accept-Language": "en-US,en;q=0.9"
        ]
        if let cookie { headers["Cookie"] = cookie }
        return await http.get(URL(string: url), headers: headers, deadline: Self.deadline)
    }

    /// The signing key and user token, each fetched once and shared by concurrent lookups.
    actor Credentials {
        private var cachedSecret: String?
        private var cachedToken: String?
        private var tokenTask: Task<String?, Never>?
        private var secretTask: Task<String, Never>?

        func secret(_ fetch: @escaping @Sendable () async -> String) async -> String {
            if let cachedSecret { return cachedSecret }
            let task = secretTask ?? Task { await fetch() }
            secretTask = task
            let value = await task.value
            cachedSecret = value
            secretTask = nil
            return value
        }

        func token(_ fetch: @escaping @Sendable () async -> String?) async -> String? {
            if let cachedToken { return cachedToken }
            let task = tokenTask ?? Task { await fetch() }
            tokenTask = task
            let value = await task.value
            if let value { cachedToken = value }
            tokenTask = nil
            return value
        }

        func reset() {
            cachedSecret = nil
            cachedToken = nil
        }
    }
}
