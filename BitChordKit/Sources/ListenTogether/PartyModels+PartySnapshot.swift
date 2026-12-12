import Foundation

// MARK: - PartySnapshot

/// (Ports `PartySnapshot` in `data/listentogether/PartyModels.kt`.)
public struct PartySnapshot: Codable, Hashable, Sendable {
    public var code: String
    public var createdAtMs: Int64
    public var maxMembers: Int
    /// Whether only the host may drive the music. Defaulted false so a party on a server
    /// that predates the setting reads as the shared free-for-all this feature shipped as.
    public var hostOnlyControl: Bool
    public var members: [PartyMember]
    public var playback: PartyPlayback
    public var queue: PartyQueue
    public var serverMs: Int64

    public init(
        code: String = "",
        createdAtMs: Int64 = 0,
        maxMembers: Int = 5,
        hostOnlyControl: Bool = false,
        members: [PartyMember] = [],
        playback: PartyPlayback = PartyPlayback(),
        queue: PartyQueue = PartyQueue(),
        serverMs: Int64 = 0
    ) {
        self.code = code
        self.createdAtMs = createdAtMs
        self.maxMembers = maxMembers
        self.hostOnlyControl = hostOnlyControl
        self.members = members
        self.playback = playback
        self.queue = queue
        self.serverMs = serverMs
    }

    public init(from decoder: Decoder) throws {
        let codingContainer = try decoder.container(keyedBy: CodingKeys.self)
        code = codingContainer.decodePresent(String.self, forKey: .code)
        createdAtMs = codingContainer.decodePresent(Int64.self, forKey: .createdAtMs)
        maxMembers = (try? codingContainer.decodeIfPresent(Int.self, forKey: .maxMembers)) ?? 5
        hostOnlyControl = codingContainer.decodePresent(Bool.self, forKey: .hostOnlyControl)
        members = codingContainer.decodePresent([PartyMember].self, forKey: .members)
        playback = (try? codingContainer.decodeIfPresent(PartyPlayback.self, forKey: .playback)) ?? PartyPlayback()
        queue = (try? codingContainer.decodeIfPresent(PartyQueue.self, forKey: .queue)) ?? PartyQueue()
        serverMs = codingContainer.decodePresent(Int64.self, forKey: .serverMs)
    }

    public func encode(to encoder: Encoder) throws {
        var codingContainer = encoder.container(keyedBy: CodingKeys.self)
        try codingContainer.encode(code, forKey: .code)
        try codingContainer.encode(createdAtMs, forKey: .createdAtMs)
        try codingContainer.encode(maxMembers, forKey: .maxMembers)
        try codingContainer.encode(hostOnlyControl, forKey: .hostOnlyControl)
        try codingContainer.encode(members, forKey: .members)
        try codingContainer.encode(playback, forKey: .playback)
        try codingContainer.encode(queue, forKey: .queue)
        try codingContainer.encode(serverMs, forKey: .serverMs)
    }

    enum CodingKeys: String, CodingKey {
        case code, createdAtMs, maxMembers, hostOnlyControl, members, playback, queue, serverMs
    }
}

// MARK: - PartyPreview

/// Who is in a party, to somebody who has not joined it: enough to show a face and a name
/// before committing a device slot, and nothing that would let the holder of a code act on
/// a party they are not in.
/// (Ports `PartyPreview` / `PartyPreviewMember` in `data/listentogether/PartyModels.kt`.)
public struct PartyPreviewMember: Codable, Hashable, Sendable {
    public var displayName: String
    public var avatarUrl: String?
    public var isHost: Bool

    public init(displayName: String = "", avatarUrl: String? = nil, isHost: Bool = false) {
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.isHost = isHost
    }

    public init(from decoder: Decoder) throws {
        let codingContainer = try decoder.container(keyedBy: CodingKeys.self)
        displayName = codingContainer.decodePresent(String.self, forKey: .displayName)
        avatarUrl = try? codingContainer.decodeIfPresent(String.self, forKey: .avatarUrl)
        isHost = codingContainer.decodePresent(Bool.self, forKey: .isHost)
    }

    public func encode(to encoder: Encoder) throws {
        var codingContainer = encoder.container(keyedBy: CodingKeys.self)
        try codingContainer.encode(displayName, forKey: .displayName)
        try codingContainer.encodeIfPresent(avatarUrl, forKey: .avatarUrl)
        try codingContainer.encode(isHost, forKey: .isHost)
    }

    enum CodingKeys: String, CodingKey { case displayName, avatarUrl, isHost }
}

public struct PartyPreview: Codable, Hashable, Sendable {
    public var code: String
    public var hostName: String
    public var memberCount: Int
    public var maxMembers: Int
    public var isFull: Bool
    public var members: [PartyPreviewMember]

    public init(
        code: String = "",
        hostName: String = "",
        memberCount: Int = 0,
        maxMembers: Int = 5,
        isFull: Bool = false,
        members: [PartyPreviewMember] = []
    ) {
        self.code = code
        self.hostName = hostName
        self.memberCount = memberCount
        self.maxMembers = maxMembers
        self.isFull = isFull
        self.members = members
    }

    public init(from decoder: Decoder) throws {
        let codingContainer = try decoder.container(keyedBy: CodingKeys.self)
        code = codingContainer.decodePresent(String.self, forKey: .code)
        hostName = codingContainer.decodePresent(String.self, forKey: .hostName)
        memberCount = codingContainer.decodePresent(Int.self, forKey: .memberCount)
        maxMembers = (try? codingContainer.decodeIfPresent(Int.self, forKey: .maxMembers)) ?? 5
        isFull = codingContainer.decodePresent(Bool.self, forKey: .isFull)
        members = codingContainer.decodePresent([PartyPreviewMember].self, forKey: .members)
    }

    public func encode(to encoder: Encoder) throws {
        var codingContainer = encoder.container(keyedBy: CodingKeys.self)
        try codingContainer.encode(code, forKey: .code)
        try codingContainer.encode(hostName, forKey: .hostName)
        try codingContainer.encode(memberCount, forKey: .memberCount)
        try codingContainer.encode(maxMembers, forKey: .maxMembers)
        try codingContainer.encode(isFull, forKey: .isFull)
        try codingContainer.encode(members, forKey: .members)
    }

    enum CodingKeys: String, CodingKey {
        case code, hostName, memberCount, maxMembers, isFull, members
    }
}

// MARK: - PartyMembership

/// The answer to a create or a join: the code, and this device's key to it.
/// (Ports `PartyMembership` in `data/listentogether/PartyModels.kt`.)
public struct PartyMembership: Codable, Hashable, Sendable {
    public var code: String
    public var token: String
    public var you: PartyMember
    public var party: PartySnapshot
    public var serverMs: Int64

    public init(
        code: String,
        token: String,
        you: PartyMember,
        party: PartySnapshot,
        serverMs: Int64 = 0
    ) {
        self.code = code
        self.token = token
        self.you = you
        self.party = party
        self.serverMs = serverMs
    }

    public init(from decoder: Decoder) throws {
        let codingContainer = try decoder.container(keyedBy: CodingKeys.self)
        code = codingContainer.decodePresent(String.self, forKey: .code)
        token = codingContainer.decodePresent(String.self, forKey: .token)
        you = (try? codingContainer.decodeIfPresent(PartyMember.self, forKey: .you)) ?? PartyMember(memberId: "")
        party = (try? codingContainer.decodeIfPresent(PartySnapshot.self, forKey: .party)) ?? PartySnapshot()
        serverMs = codingContainer.decodePresent(Int64.self, forKey: .serverMs)
    }

    enum CodingKeys: String, CodingKey { case code, token, you, party, serverMs }
}

// MARK: - PartyActivity

/// A compact local-only record of a live party action.
/// (Ports `PartyActivity` in `data/listentogether/PartyModels.kt`.)
public struct PartyActivity: Codable, Hashable, Sendable {
    public var action: String
    enum CodingKeys: String, CodingKey {
        case action, atMs, detail
        case actorName = "by"
    }
    public var actorName: String
    public var atMs: Int64
    public var detail: String

    public init(action: String, by actorName: String, atMs: Int64, detail: String = "") {
        self.action = action
        self.actorName = actorName
        self.atMs = atMs
        self.detail = detail
    }
}

// MARK: - Join request / API error

/// The identity submitted when creating or joining a party (matches Go's `JoinRequest`).
public struct PartyJoinRequest: Codable, Hashable, Sendable {
    public var userId: String
    public var deviceId: String
    public var displayName: String
    public var avatarUrl: String?
    public var maxMembers: Int?
    public var autoplayEnabled: Bool?

    public init(
        userId: String,
        deviceId: String,
        displayName: String,
        avatarUrl: String? = nil,
        maxMembers: Int? = nil,
        autoplayEnabled: Bool? = nil
    ) {
        self.userId = userId
        self.deviceId = deviceId
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.maxMembers = maxMembers
        self.autoplayEnabled = autoplayEnabled
    }

    public func encode(to encoder: Encoder) throws {
        var codingContainer = encoder.container(keyedBy: CodingKeys.self)
        try codingContainer.encode(userId, forKey: .userId)
        try codingContainer.encode(deviceId, forKey: .deviceId)
        try codingContainer.encode(displayName, forKey: .displayName)
        try codingContainer.encodeIfPresent(avatarUrl, forKey: .avatarUrl)
        try codingContainer.encodeIfPresent(maxMembers, forKey: .maxMembers)
        try codingContainer.encodeIfPresent(autoplayEnabled, forKey: .autoplayEnabled)
    }

    enum CodingKeys: String, CodingKey {
        case userId, deviceId, displayName, avatarUrl, maxMembers, autoplayEnabled
    }
}

/// A refusal from the server, carrying the machine-readable half.
public struct PartyApiError: Codable, Hashable, Sendable {
    public var code: String
    public var message: String

    public init(code: String = "", message: String = "") {
        self.code = code
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let codingContainer = try decoder.container(keyedBy: CodingKeys.self)
        // The server's field is `error`; accept `code` too for forward compatibility.
        let raw = ((try? codingContainer.decodeIfPresent(String.self, forKey: .error)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let alt = ((try? codingContainer.decodeIfPresent(String.self, forKey: .code)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        code = raw.isEmpty ? alt : raw
        message = (try? codingContainer.decodeIfPresent(String.self, forKey: .message)) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var codingContainer = encoder.container(keyedBy: CodingKeys.self)
        try codingContainer.encode(code, forKey: .error)
        try codingContainer.encode(message, forKey: .message)
    }

    enum CodingKeys: String, CodingKey { case error, code, message }
}
