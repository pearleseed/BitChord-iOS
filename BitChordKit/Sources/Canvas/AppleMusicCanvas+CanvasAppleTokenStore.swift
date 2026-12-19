import BitChordCore
import Foundation

/// The anonymous bearer token the Apple Music web player uses for catalog reads. It isn't
/// published anywhere and rotates every few weeks, so it is read the way the browser gets it:
/// load the web player, find the JS bundle it pulls in, and pick the token out of it. Held
/// until shortly before it expires (Android: `AppleMusicCanvas.token`).
///
/// The bundle ships several unrelated JWTs and only the web player's own is accepted here —
/// the others come back 401 — so this picks by issuer rather than taking the first one that
/// parses.
///
/// A failed scrape backs off for `retryInterval` rather than retrying per track: if Apple has
/// changed the page shape, hammering it on every skip fixes nothing and makes every canvas
/// lookup pay for the round trip.
public actor CanvasAppleTokenStore {
    static let retryInterval: TimeInterval = 30 * 60

    let http: CanvasHTTP
    private var cachedToken: String?
    private var tokenExpiresAt: Date = .distantPast
    private var retryAfter: Date = .distantPast
    /// Tokens the catalog API has already turned down.
    var rejected: Set<String> = []

    public init(session: URLSession = BitChordHTTP.session) {
        http = CanvasHTTP(session: session)
    }

    public func token() async -> String? {
        let now = Date()
        if let cachedToken, now < tokenExpiresAt.addingTimeInterval(-60) { return cachedToken }
        if now < retryAfter { return nil }

        guard
            let html = await http.get(
                AppleMusicCanvas.webPlayer, headers: ["User-Agent": CanvasHTTP.userAgent])
        else {
            // A transport failure does not mean the page format changed.
            retryAfter = now.addingTimeInterval(10)
            return nil
        }

        let scripts = Self.scriptPaths(in: html)
        for path in scripts {
            guard let scriptURL = URL(string: "https://music.apple.com\(path)"),
                let script = await http.get(scriptURL, headers: ["User-Agent": CanvasHTTP.userAgent])
            else { continue }
            let nowMillis = Int64(now.timeIntervalSince1970 * 1000)
            let candidates = Self.candidateJWTs(in: script)
                .filter { !rejected.contains($0) }
                .compactMap { jwt -> (String, Int64)? in
                    guard let expiresAt = Self.jwtExpiry(jwt), expiresAt > nowMillis else { return nil }
                    return (jwt, expiresAt)
                }
            if candidates.isEmpty { continue }

            // The web player's own token first; anything else is a guess kept only so a change
            // in how Apple labels it isn't fatal.
            let (jwt, expiresAt) = candidates.first { Self.isWebPlayerToken($0.0) } ?? candidates[0]
            cachedToken = jwt
            tokenExpiresAt = Date(timeIntervalSince1970: TimeInterval(expiresAt) / 1000)
            canvasLogDebug("AppleMusicCanvas: web player token good until \(self.tokenExpiresAt)")
            return jwt
        }

        canvasLogWarning("AppleMusicCanvas: no usable web player token in \(scripts.count) bundle(s); backing off")
        retryAfter = now.addingTimeInterval(Self.retryInterval)
        return nil
    }

    public func noteRejection(_ bearer: String) {
        rejected.insert(bearer)
        if cachedToken == bearer {
            cachedToken = nil
            tokenExpiresAt = .distantPast
        }
    }

    /// Test hook: pretend a scrape already succeeded.
    func seed(token: String, expiresAt: Date) {
        cachedToken = token
        tokenExpiresAt = expiresAt
    }

    static func scriptPaths(in html: String) -> [String] {
        let regex = try? NSRegularExpression(pattern: "/assets/index(?:-legacy)?[~-][A-Za-z0-9_-]+\\.js")
        let range = NSRange(html.startIndex..., in: html)
        var seen: [String] = []
        for match in regex?.matches(in: html, range: range) ?? [] {
            guard let matchRange = Range(match.range, in: html) else { continue }
            let path = String(html[matchRange])
            if !seen.contains(path) { seen.append(path) }
        }
        return seen
    }

    static func candidateJWTs(in script: String) -> [String] {
        let regex = try? NSRegularExpression(pattern: "ey[A-Za-z0-9_-]+\\.ey[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+")
        let range = NSRange(script.startIndex..., in: script)
        var seen: [String] = []
        for match in regex?.matches(in: script, range: range) ?? [] {
            guard let matchRange = Range(match.range, in: script) else { continue }
            let jwt = String(script[matchRange])
            if !seen.contains(jwt) { seen.append(jwt) }
        }
        return seen
    }

    /// The web player's token names itself in the header `kid` and payload `iss`.
    static func isWebPlayerToken(_ jwt: String) -> Bool {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3,
            let header = Self.base64URLDecode(String(parts[0])),
            let payload = Self.base64URLDecode(String(parts[1]))
        else { return false }
        return header.contains("WebPlayKid") || payload.contains("AMPWebPlay")
    }

    /// A JWT's `exp` in milliseconds since epoch, or nil if this isn't one that can be read.
    static func jwtExpiry(_ jwt: String) -> Int64? {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3, let payload = Self.base64URLDecode(String(parts[1])) else { return nil }
        guard let regex = try? NSRegularExpression(pattern: "\"exp\"\\s*:\\s*(\\d+)"),
            let match = regex.firstMatch(
                in: payload, range: NSRange(payload.startIndex..., in: payload)),
            match.numberOfRanges == 2,
            let expRange = Range(match.range(at: 1), in: payload)
        else { return nil }
        return Int64(payload[expRange]).map { $0 * 1000 }
    }

    static func base64URLDecode(_ value: String) -> String? {
        var base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
