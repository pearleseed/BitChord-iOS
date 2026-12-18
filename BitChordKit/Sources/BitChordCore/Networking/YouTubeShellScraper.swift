import Foundation

/// Parsed fields from the `music.youtube.com` HTML shell (`ytcfg`) using precompiled regexes.
public struct YouTubeShellFacts: Sendable, Equatable {
    public var visitorData: String?
    public var clientVersion: String?
    public var playerJsPath: String?
    public var loggedIn: Bool?
    public var dataSyncId: String?
    public var delegatedSessionId: String?
    public var sessionIndex: String?

    public init(
        visitorData: String? = nil,
        clientVersion: String? = nil,
        playerJsPath: String? = nil,
        loggedIn: Bool? = nil,
        dataSyncId: String? = nil,
        delegatedSessionId: String? = nil,
        sessionIndex: String? = nil
    ) {
        self.visitorData = visitorData
        self.clientVersion = clientVersion
        self.playerJsPath = playerJsPath
        self.loggedIn = loggedIn
        self.dataSyncId = dataSyncId
        self.delegatedSessionId = delegatedSessionId
        self.sessionIndex = sessionIndex
    }
}

/// Shared, zero-recompilation regex parser for `music.youtube.com` HTML shells.
public enum YouTubeShellScraper: Sendable {
    private static let loggedInRegex = try? NSRegularExpression(pattern: #""LOGGED_IN"\s*:\s*(true|false)"#)
    private static let dataSyncIdRegex = try? NSRegularExpression(pattern: #""DATASYNC_ID"\s*:\s*"([^"]+)""#)
    private static let delegatedSessionRegex = try? NSRegularExpression(
        pattern: #""DELEGATED_SESSION_ID"\s*:\s*"([^"]+)""#)
    private static let sessionIndexRegex = try? NSRegularExpression(pattern: #""SESSION_INDEX"\s*:\s*"?(\d+)"#)
    private static let visitorDataRegex = try? NSRegularExpression(pattern: #""VISITOR_DATA"\s*:\s*"([^"]+)""#)
    private static let clientVersionRegex = try? NSRegularExpression(
        pattern: #""INNERTUBE_CLIENT_VERSION"\s*:\s*"([^"]+)""#)
    private static let jsUrlRegex = try? NSRegularExpression(pattern: #""jsUrl"\s*:\s*"([^"]+)""#)
    private static let playerJsUrlRegex = try? NSRegularExpression(pattern: #""PLAYER_JS_URL"\s*:\s*"([^"]+)""#)

    public static func parse(_ html: String) -> YouTubeShellFacts {
        YouTubeShellFacts(
            visitorData: firstGroup(visitorDataRegex, in: html),
            clientVersion: firstGroup(clientVersionRegex, in: html),
            playerJsPath: firstGroup(jsUrlRegex, in: html) ?? firstGroup(playerJsUrlRegex, in: html),
            loggedIn: firstGroup(loggedInRegex, in: html).map { $0 == "true" },
            dataSyncId: firstGroup(dataSyncIdRegex, in: html),
            delegatedSessionId: firstGroup(delegatedSessionRegex, in: html),
            sessionIndex: firstGroup(sessionIndexRegex, in: html)
        )
    }

    private static func firstGroup(_ regex: NSRegularExpression?, in text: String) -> String? {
        guard let regex else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
            match.numberOfRanges > 1,
            let captured = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[captured])
    }
}
