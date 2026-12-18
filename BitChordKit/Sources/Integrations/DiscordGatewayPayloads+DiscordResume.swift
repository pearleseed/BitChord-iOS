import Foundation

/// `RESUME` data (ports `Resume.kt`).
public struct DiscordResume: Hashable, Sendable, Codable {
    public var seq: Int
    public var sessionId: String?
    public var token: String
    public init(seq: Int, sessionId: String?, token: String) {
        self.seq = seq
        self.sessionId = sessionId
        self.token = token
    }

    enum CodingKeys: String, CodingKey {
        case seq
        case sessionId = "session_id"
        case token
    }
}

/// Identify properties (ports `Properties` in `Identify.kt`).
public struct DiscordIdentifyProperties: Hashable, Sendable, Codable {
    public var browser: String
    public var device: String
    enum CodingKeys: String, CodingKey {
        case operatingSystem = "os"
        case browser, device
    }
    public var operatingSystem: String
    public init(os operatingSystem: String, browser: String, device: String) {
        self.operatingSystem = operatingSystem
        self.browser = browser
        self.device = device
    }
}

/// Identify client state (ports `ClientState` in `Identify.kt`).
public struct DiscordClientState: Hashable, Sendable, Codable {
    public var guildVersions: [String: String]
    public var highestLastMessageId: String
    public var readStateVersion: Int
    public var userGuildSettingsVersion: Int
    public var userSettingsVersion: Int
    public var privateChannelsVersion: String
    public var apiCodeVersion: Int

    public init() {
        guildVersions = [:]
        highestLastMessageId = "0"
        readStateVersion = 0
        userGuildSettingsVersion = -1
        userSettingsVersion = -1
        privateChannelsVersion = "0"
        apiCodeVersion = 0
    }

    enum CodingKeys: String, CodingKey {
        case guildVersions = "guild_versions"
        case highestLastMessageId = "highest_last_message_id"
        case readStateVersion = "read_state_version"
        case userGuildSettingsVersion = "user_guild_settings_version"
        case userSettingsVersion = "user_settings_version"
        case privateChannelsVersion = "private_channels_version"
        case apiCodeVersion = "api_code_version"
    }
}

/// Identify data for op 2 (ports `Identify.kt`).
public struct DiscordIdentify: Hashable, Sendable, Codable {
    public var capabilities: Int
    public var compress: Bool
    public var largeThreshold: Int
    public var properties: DiscordIdentifyProperties
    public var clientState: DiscordClientState
    public var presence: DiscordPresence?
    public var shard: [Int]
    public var token: String

    public init(token: String, os operatingSystem: String, browser: String, device: String) {
        capabilities = 16_381
        compress = false
        largeThreshold = 100
        properties = DiscordIdentifyProperties(os: operatingSystem, browser: browser, device: device)
        clientState = DiscordClientState()
        presence = DiscordPresence(activities: [], afk: false, since: 0, status: "online")
        shard = [0, 1]
        self.token = token
    }

    enum CodingKeys: String, CodingKey {
        case capabilities, compress
        case largeThreshold = "largeThreshold"
        case properties
        case clientState = "client_state"
        case presence, shard, token
    }
}

// MARK: - Frame builders (used by the socket and asserted by tests)

public enum DiscordGatewayFrames {
    private struct Envelope<Payload: Encodable>: Encodable {
        let op: Int
        let d: Payload
    }

    public static func identify(
        token: String, os operatingSystem: String, browser: String, device: String
    ) throws
        -> String
    {
        let identify = DiscordIdentify(token: token, os: operatingSystem, browser: browser, device: device)
        let data = try DiscordGatewayPayload.encoder.encode(Envelope(op: DiscordOpCode.identify.rawValue, d: identify))
        return String(data: data, encoding: .utf8) ?? ""
    }

    public static func resume(seq: Int, sessionId: String?, token: String) throws -> String {
        let resume = DiscordResume(seq: seq, sessionId: sessionId, token: token)
        let data = try DiscordGatewayPayload.encoder.encode(Envelope(op: DiscordOpCode.resume.rawValue, d: resume))
        return String(data: data, encoding: .utf8) ?? ""
    }

    public static func heartbeat(sequence: Int) -> String {
        let payloadData: DiscordJSON = sequence == 0 ? .null : .int(sequence)
        let payload = DiscordGatewayPayload(op: .heartbeat, d: payloadData)
        return (try? payload.encode()) ?? "{\"op\":1,\"d\":null}"
    }

    public static func presenceUpdate(_ presence: DiscordPresence) throws -> String {
        let data = try DiscordGatewayPayload.encoder.encode(
            Envelope(op: DiscordOpCode.presenceUpdate.rawValue, d: presence))
        return String(data: data, encoding: .utf8) ?? ""
    }
}
