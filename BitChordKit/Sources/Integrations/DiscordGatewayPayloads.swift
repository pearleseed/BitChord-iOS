import Foundation

/// Gateway opcodes (ports `OpCode.kt`). Unknown opcodes decode as `.unknown`
/// rather than throwing: Discord's user gateway carries opcodes this app has
/// no interest in and the set grows over time, so refusing one would drop the
/// connection until the app is updated.
public enum DiscordOpCode: Hashable, Sendable {
    case dispatch
    case heartbeat
    case identify
    case presenceUpdate
    case voiceState
    case resume
    case reconnect
    case requestGuildMembers
    case invalidSession
    case hello
    case heartbeatAck
    case unknown(Int)

    public init(rawValue: Int) {
        switch rawValue {
        case 0: self = .dispatch
        case 1: self = .heartbeat
        case 2: self = .identify
        case 3: self = .presenceUpdate
        case 4: self = .voiceState
        case 6: self = .resume
        case 7: self = .reconnect
        case 8: self = .requestGuildMembers
        case 9: self = .invalidSession
        case 10: self = .hello
        case 11: self = .heartbeatAck
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: Int {
        switch self {
        case .dispatch: return 0
        case .heartbeat: return 1
        case .identify: return 2
        case .presenceUpdate: return 3
        case .voiceState: return 4
        case .resume: return 6
        case .reconnect: return 7
        case .requestGuildMembers: return 8
        case .invalidSession: return 9
        case .hello: return 10
        case .heartbeatAck: return 11
        case .unknown(let value): return value
        }
    }
}

extension DiscordOpCode: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(rawValue: try container.decode(Int.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A JSON value of any shape, for the gateway envelope's polymorphic `d`.
public enum DiscordJSON: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([DiscordJSON])
    case object([String: DiscordJSON])

    /// The sequence number for heartbeats: `"null"` when nothing seen yet.
    public var heartbeatDescription: String {
        if case .int(let value) = self { return String(value) }
        return "null"
    }
}

extension DiscordJSON: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? container.decode(Int.self) {
            self = .int(value)
            return
        }
        if let value = try? container.decode(Double.self) {
            self = .double(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? container.decode([DiscordJSON].self) {
            self = .array(value)
            return
        }
        self = .object(try container.decode([String: DiscordJSON].self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// The gateway envelope (ports `Payload.kt`).
public struct DiscordGatewayPayload: Hashable, Sendable, Codable {
    enum CodingKeys: String, CodingKey {
        case eventName = "t"
        case sequenceNumber = "s"
        case operation = "op"
        case payloadData = "d"
    }
    public var eventName: String?
    public var sequenceNumber: Int?
    public var operation: DiscordOpCode?
    public var payloadData: DiscordJSON?

    public init(
        t eventName: String? = nil, s sequenceNumber: Int? = nil, op operation: DiscordOpCode? = nil,
        d payloadData: DiscordJSON? = nil
    ) {
        self.eventName = eventName
        self.sequenceNumber = sequenceNumber
        self.operation = operation
        self.payloadData = payloadData
    }
}

extension DiscordGatewayPayload {
    static let coder: JSONDecoder = {
        let decoder = JSONDecoder()
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    public static func decode(_ text: String) throws -> DiscordGatewayPayload {
        try coder.decode(DiscordGatewayPayload.self, from: Data(text.utf8))
    }

    public func encode() throws -> String {
        String(data: try Self.encoder.encode(self), encoding: .utf8) ?? ""
    }
}

/// `HELLO` data: the heartbeat interval to use.
public struct DiscordHello: Hashable, Sendable, Codable {
    public var heartbeatInterval: Int64
    public init(heartbeatInterval: Int64) { self.heartbeatInterval = heartbeatInterval }

    enum CodingKeys: String, CodingKey { case heartbeatInterval = "heartbeat_interval" }

    public static func interval(from payload: DiscordGatewayPayload) -> Int64? {
        guard let data = try? DiscordGatewayPayload.encoder.encode(payload.payloadData),
            let hello = try? JSONDecoder().decode(DiscordHello.self, from: data)
        else { return nil }
        return hello.heartbeatInterval
    }
}

/// Presence timestamps: absolute instants Discord counts down on its own clock.
public struct DiscordTimestamps: Hashable, Sendable, Codable {
    public var start: Int64?
    public var end: Int64?
    public init(start: Int64? = nil, end: Int64? = nil) {
        self.start = start
        self.end = end
    }
}

/// Artwork + text on the presence card.
public struct DiscordAssets: Hashable, Sendable, Codable {
    public var largeImage: String?
    public var smallImage: String?
    public var largeText: String?
    public var smallText: String?

    public init(
        largeImage: String? = nil, smallImage: String? = nil, largeText: String? = nil, smallText: String? = nil
    ) {
        self.largeImage = largeImage
        self.smallImage = smallImage
        self.largeText = largeText
        self.smallText = smallText
    }

    enum CodingKeys: String, CodingKey {
        case largeImage = "large_image"
        case smallImage = "small_image"
        case largeText = "large_text"
        case smallText = "small_text"
    }
}

/// Button URLs carried alongside button labels.
public struct DiscordActivityMetadata: Hashable, Sendable, Codable {
    public var buttonUrls: [String?]?
    public init(buttonUrls: [String?]? = nil) { self.buttonUrls = buttonUrls }

    enum CodingKeys: String, CodingKey { case buttonUrls = "button_urls" }
}

/// One rich-presence activity (ports `Activity.kt`).
public struct DiscordActivity: Hashable, Sendable, Codable {
    public var name: String?
    public var state: String?
    public var stateUrl: String?
    public var details: String?
    public var detailsUrl: String?
    public var type: Int?
    public var statusDisplayType: Int?
    public var timestamps: DiscordTimestamps?
    public var assets: DiscordAssets?
    public var buttons: [String?]?
    public var metadata: DiscordActivityMetadata?
    public var applicationId: String?
    public var url: String?

    public init(
        name: String? = nil,
        state: String? = nil,
        stateUrl: String? = nil,
        details: String? = nil,
        detailsUrl: String? = nil,
        type: Int? = 0,
        statusDisplayType: Int? = 0,
        timestamps: DiscordTimestamps? = nil,
        assets: DiscordAssets? = nil,
        buttons: [String?]? = nil,
        metadata: DiscordActivityMetadata? = nil,
        applicationId: String? = nil,
        url: String? = nil
    ) {
        self.name = name
        self.state = state
        self.stateUrl = stateUrl
        self.details = details
        self.detailsUrl = detailsUrl
        self.type = type
        self.statusDisplayType = statusDisplayType
        self.timestamps = timestamps
        self.assets = assets
        self.buttons = buttons
        self.metadata = metadata
        self.applicationId = applicationId
        self.url = url
    }

    enum CodingKeys: String, CodingKey {
        case name, state
        case stateUrl = "state_url"
        case details
        case detailsUrl = "details_url"
        case type
        case statusDisplayType = "status_display_type"
        case timestamps, assets, buttons, metadata
        case applicationId = "application_id"
        case url
    }
}

/// Presence update body for op 3 (ports `Presence.kt`).
public struct DiscordPresence: Hashable, Sendable, Codable {
    public var activities: [DiscordActivity?]?
    public var afk: Bool?
    public var since: Int64?
    public var status: String?

    public init(
        activities: [DiscordActivity?]? = nil, afk: Bool? = true, since: Int64? = 0, status: String? = "online"
    ) {
        self.activities = activities
        self.afk = afk
        self.since = since
        self.status = status
    }
}

/// Activity type for `setActivity` (ports `KizzyRPC.Type`).
public enum DiscordActivityType: Int, Hashable, Sendable {
    case playing = 0
    case streaming = 1
    case listening = 2
    case watching = 3
    case competing = 5

    public init(name: String) {
        switch name {
        case "playing": self = .playing
        case "watching": self = .watching
        case "competing": self = .competing
        default: self = .listening
        }
    }
}

/// Where the activity name renders (ports `KizzyRPC.StatusDisplayType`).
public enum DiscordStatusDisplayType: Int, Hashable, Sendable {
    case name = 0
    case state = 1
    case details = 2
}

/// `READY` data (ports `Ready.kt`).
public struct DiscordReady: Hashable, Sendable, Codable {
    public var resumeGatewayUrl: String?
    public var sessionId: String?
    public init(resumeGatewayUrl: String? = nil, sessionId: String? = nil) {
        self.resumeGatewayUrl = resumeGatewayUrl
        self.sessionId = sessionId
    }

    enum CodingKeys: String, CodingKey {
        case resumeGatewayUrl = "resume_gateway_url"
        case sessionId = "session_id"
    }
}
