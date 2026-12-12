import Foundation

// MARK: - Lenient decoding helpers

/// The party server is the only other writer of these payloads, and it may gain fields
/// (or predate ones this build knows). Every model below therefore decodes missing keys
/// as its default and skips unknown keys, mirroring Kotlin's `ignoreUnknownKeys = true`.
extension KeyedDecodingContainer {
    func decodePresent(_ type: String.Type, forKey key: Key) -> String {
        (try? decodeIfPresent(String.self, forKey: key)) ?? ""
    }

    func decodePresent(_ type: Int.Type, forKey key: Key) -> Int {
        Int(decodePresent(Int64.self, forKey: key))
    }

    func decodePresent(_ type: Int64.Type, forKey key: Key) -> Int64 {
        if let value = try? decodeIfPresent(Int64.self, forKey: key) { return partyClamped(value) }
        if let decimal = try? decodeIfPresent(Double.self, forKey: key) { return partyClamped(decimal) }
        return 0
    }

    func decodePresent(_ type: Bool.Type, forKey key: Key) -> Bool {
        (try? decodeIfPresent(Bool.self, forKey: key)) ?? false
    }

    func decodePresent<T: Decodable>(_ type: [T].Type, forKey key: Key) -> [T] {
        (try? decodeIfPresent([T].self, forKey: key)) ?? []
    }
}

/// The largest integer a party frame carries exactly: the server and the other clients treat JSON
/// numbers as doubles. Every number another device can set is clamped into ±this on decoding, so
/// nothing past Int64 traps converting and the sums and differences of positions, anchors and
/// clock readings can't overflow (a member's seek to near Int64.max crashed every client).
let partyMaxExactInteger: Int64 = 9_007_199_254_740_991

func partyClamped(_ value: Int64) -> Int64 {
    min(max(value, -partyMaxExactInteger), partyMaxExactInteger)
}

func partyClamped(_ value: Double) -> Int64 {
    guard !value.isNaN else { return 0 }
    return Int64(min(max(value, -Double(partyMaxExactInteger)), Double(partyMaxExactInteger)))
}

// MARK: - PartyTrack

/// A song as the party knows it.
///
/// Deliberately *not* a `Song`: what a party shares is which track is playing and where
/// the playhead is; how each device gets the audio — which source answered, at what
/// quality, from the network or from a download — stays that device's own business.
/// Two people in a party can be on entirely different sources and still be in the same
/// place in the same song, and keeping this type small is what guarantees that.
/// (Ports `PartyTrack` in `data/listentogether/PartyModels.kt`.)
public struct PartyTrack: Codable, Hashable, Sendable {
    public var videoId: String
    public var title: String
    public var artist: String
    public var thumbnailUrl: String?
    public var durationMs: Int64?
    /// Preserves the queue's shared manual/AutoPlay section boundary.
    public var fromAutoplay: Bool

    public init(
        videoId: String,
        title: String = "",
        artist: String = "",
        thumbnailUrl: String? = nil,
        durationMs: Int64? = nil,
        fromAutoplay: Bool = false
    ) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.thumbnailUrl = thumbnailUrl
        self.durationMs = durationMs
        self.fromAutoplay = fromAutoplay
    }

    public init(from decoder: Decoder) throws {
        let codingContainer = try decoder.container(keyedBy: CodingKeys.self)
        videoId = codingContainer.decodePresent(String.self, forKey: .videoId)
        title = codingContainer.decodePresent(String.self, forKey: .title)
        artist = codingContainer.decodePresent(String.self, forKey: .artist)
        thumbnailUrl = try? codingContainer.decodeIfPresent(String.self, forKey: .thumbnailUrl)
        durationMs = (try? codingContainer.decodeIfPresent(Int64.self, forKey: .durationMs)).map { partyClamped($0) }
        fromAutoplay = codingContainer.decodePresent(Bool.self, forKey: .fromAutoplay)
    }

    public func encode(to encoder: Encoder) throws {
        var codingContainer = encoder.container(keyedBy: CodingKeys.self)
        try codingContainer.encode(videoId, forKey: .videoId)
        try codingContainer.encode(title, forKey: .title)
        try codingContainer.encode(artist, forKey: .artist)
        try codingContainer.encodeIfPresent(thumbnailUrl, forKey: .thumbnailUrl)
        try codingContainer.encodeIfPresent(durationMs, forKey: .durationMs)
        try codingContainer.encode(fromAutoplay, forKey: .fromAutoplay)
    }

    enum CodingKeys: String, CodingKey {
        case videoId, title, artist, thumbnailUrl, durationMs, fromAutoplay
    }
}

// MARK: - PartyMember

/// One signed-in device in the party, as every other device sees it.
/// (Ports `PartyMember` in `data/listentogether/PartyModels.kt`.)
public struct PartyMember: Codable, Hashable, Sendable {
    public var memberId: String
    public var userId: String
    public var displayName: String
    public var avatarUrl: String?
    public var isHost: Bool
    /// Whether they are currently holding a socket — not whether they are still in.
    public var connected: Bool
    public var joinedAtMs: Int64
    public var lastSeenMs: Int64

    public init(
        memberId: String,
        userId: String = "",
        displayName: String = "",
        avatarUrl: String? = nil,
        isHost: Bool = false,
        connected: Bool = false,
        joinedAtMs: Int64 = 0,
        lastSeenMs: Int64 = 0
    ) {
        self.memberId = memberId
        self.userId = userId
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.isHost = isHost
        self.connected = connected
        self.joinedAtMs = joinedAtMs
        self.lastSeenMs = lastSeenMs
    }

    public init(from decoder: Decoder) throws {
        let codingContainer = try decoder.container(keyedBy: CodingKeys.self)
        memberId = codingContainer.decodePresent(String.self, forKey: .memberId)
        userId = codingContainer.decodePresent(String.self, forKey: .userId)
        displayName = codingContainer.decodePresent(String.self, forKey: .displayName)
        avatarUrl = try? codingContainer.decodeIfPresent(String.self, forKey: .avatarUrl)
        isHost = codingContainer.decodePresent(Bool.self, forKey: .isHost)
        connected = codingContainer.decodePresent(Bool.self, forKey: .connected)
        joinedAtMs = codingContainer.decodePresent(Int64.self, forKey: .joinedAtMs)
        lastSeenMs = codingContainer.decodePresent(Int64.self, forKey: .lastSeenMs)
    }

    public func encode(to encoder: Encoder) throws {
        var codingContainer = encoder.container(keyedBy: CodingKeys.self)
        try codingContainer.encode(memberId, forKey: .memberId)
        try codingContainer.encode(userId, forKey: .userId)
        try codingContainer.encode(displayName, forKey: .displayName)
        try codingContainer.encodeIfPresent(avatarUrl, forKey: .avatarUrl)
        try codingContainer.encode(isHost, forKey: .isHost)
        try codingContainer.encode(connected, forKey: .connected)
        try codingContainer.encode(joinedAtMs, forKey: .joinedAtMs)
        try codingContainer.encode(lastSeenMs, forKey: .lastSeenMs)
    }

    enum CodingKeys: String, CodingKey {
        case memberId, userId, displayName, avatarUrl, isHost, connected, joinedAtMs, lastSeenMs
    }
}

// MARK: - PartyPlayback

/// Where the party is, as of a server timestamp.
///
/// `positionMs` is not a current position. It is the position at `anchorMs`, and it only
/// becomes a current position once the reader adds the time since — see
/// `PartySessionState.positionMs(serverNowMs:)`. That indirection is the entire sync
/// mechanism: a frame delayed by 300 ms carries an anchor 300 ms older and still lands
/// this device in exactly the right place.
/// (Ports `PartyPlayback` in `data/listentogether/PartyModels.kt`.)
public struct PartyPlayback: Codable, Hashable, Sendable {
    /// Bumped by the server on every change. A state whose `seq` is not greater than the one
    /// already applied is dropped unread — which is what makes two people hitting pause at the
    /// same moment settle rather than oscillate.
    public var seq: Int64
    public var track: PartyTrack?
    /// Bumped only when the queue's *contents* change, and deliberately the only thing about
    /// the queue that rides along with the state. The queue itself travels separately and
    /// rarely; a queue inside the heartbeat frame would be large, near-constant, and paid for
    /// continuously on somebody's mobile data.
    public var queueSeq: Int64
    public var queueLength: Int
    public var queueIndex: Int
    public var isPlaying: Bool
    public var positionMs: Int64
    public var anchorMs: Int64
    /// The server's own reading of `positionMs` at the instant it sent the frame.
    public var effectivePositionMs: Int64
    public var updatedBy: String?
    /// Member who selected this track; stable across pause, play, and seek controls.
    public var startedBy: String?
    /// Snapshot of their name so attribution survives that member leaving.
    public var startedByName: String?
    /// Party-wide setting so a connected listener can refill AutoPlay on host loss.
    public var autoplayEnabled: Bool
    public var updatedAtMs: Int64

    public init(
        seq: Int64 = 0,
        track: PartyTrack? = nil,
        queueSeq: Int64 = 0,
        queueLength: Int = 0,
        queueIndex: Int = -1,
        isPlaying: Bool = false,
        positionMs: Int64 = 0,
        anchorMs: Int64 = 0,
        effectivePositionMs: Int64 = 0,
        updatedBy: String? = nil,
        startedBy: String? = nil,
        startedByName: String? = nil,
        autoplayEnabled: Bool = false,
        updatedAtMs: Int64 = 0
    ) {
        self.seq = seq
        self.track = track
        self.queueSeq = queueSeq
        self.queueLength = queueLength
        self.queueIndex = queueIndex
        self.isPlaying = isPlaying
        self.positionMs = positionMs
        self.anchorMs = anchorMs
        self.effectivePositionMs = effectivePositionMs
        self.updatedBy = updatedBy
        self.startedBy = startedBy
        self.startedByName = startedByName
        self.autoplayEnabled = autoplayEnabled
        self.updatedAtMs = updatedAtMs
    }

    public init(from decoder: Decoder) throws {
        let codingContainer = try decoder.container(keyedBy: CodingKeys.self)
        seq = codingContainer.decodePresent(Int64.self, forKey: .seq)
        track = try? codingContainer.decodeIfPresent(PartyTrack.self, forKey: .track)
        queueSeq = codingContainer.decodePresent(Int64.self, forKey: .queueSeq)
        queueLength = codingContainer.decodePresent(Int.self, forKey: .queueLength)
        queueIndex = (try? codingContainer.decodeIfPresent(Int.self, forKey: .queueIndex)) ?? -1
        isPlaying = codingContainer.decodePresent(Bool.self, forKey: .isPlaying)
        positionMs = codingContainer.decodePresent(Int64.self, forKey: .positionMs)
        anchorMs = codingContainer.decodePresent(Int64.self, forKey: .anchorMs)
        effectivePositionMs = codingContainer.decodePresent(Int64.self, forKey: .effectivePositionMs)
        updatedBy = try? codingContainer.decodeIfPresent(String.self, forKey: .updatedBy)
        startedBy = try? codingContainer.decodeIfPresent(String.self, forKey: .startedBy)
        startedByName = try? codingContainer.decodeIfPresent(String.self, forKey: .startedByName)
        autoplayEnabled = codingContainer.decodePresent(Bool.self, forKey: .autoplayEnabled)
        updatedAtMs = codingContainer.decodePresent(Int64.self, forKey: .updatedAtMs)
    }

    public func encode(to encoder: Encoder) throws {
        var codingContainer = encoder.container(keyedBy: CodingKeys.self)
        try codingContainer.encode(seq, forKey: .seq)
        try codingContainer.encodeIfPresent(track, forKey: .track)
        try codingContainer.encode(queueSeq, forKey: .queueSeq)
        try codingContainer.encode(queueLength, forKey: .queueLength)
        try codingContainer.encode(queueIndex, forKey: .queueIndex)
        try codingContainer.encode(isPlaying, forKey: .isPlaying)
        try codingContainer.encode(positionMs, forKey: .positionMs)
        try codingContainer.encode(anchorMs, forKey: .anchorMs)
        try codingContainer.encode(effectivePositionMs, forKey: .effectivePositionMs)
        try codingContainer.encodeIfPresent(updatedBy, forKey: .updatedBy)
        try codingContainer.encodeIfPresent(startedBy, forKey: .startedBy)
        try codingContainer.encodeIfPresent(startedByName, forKey: .startedByName)
        try codingContainer.encode(autoplayEnabled, forKey: .autoplayEnabled)
        try codingContainer.encode(updatedAtMs, forKey: .updatedAtMs)
    }

    enum CodingKeys: String, CodingKey {
        case seq, track, queueSeq, queueLength, queueIndex, isPlaying, positionMs, anchorMs,
            effectivePositionMs, updatedBy, startedBy, startedByName, autoplayEnabled, updatedAtMs
    }
}

// MARK: - PartyQueue

/// The party's running order, which travels on its own schedule: whole when a device joins,
/// and after that only when it actually changes. `seq` is how a device knows its copy is
/// stale — every state frame carries the server's current one.
/// (Ports `PartyQueue` in `data/listentogether/PartyModels.kt`.)
public struct PartyQueue: Codable, Hashable, Sendable {
    public var seq: Int64
    public var index: Int
    public var items: [PartyTrack]

    public init(seq: Int64 = 0, index: Int = -1, items: [PartyTrack] = []) {
        self.seq = seq
        self.index = index
        self.items = items
    }

    public init(from decoder: Decoder) throws {
        let codingContainer = try decoder.container(keyedBy: CodingKeys.self)
        seq = codingContainer.decodePresent(Int64.self, forKey: .seq)
        index = (try? codingContainer.decodeIfPresent(Int.self, forKey: .index)) ?? -1
        items = codingContainer.decodePresent([PartyTrack].self, forKey: .items)
    }

    public func encode(to encoder: Encoder) throws {
        var codingContainer = encoder.container(keyedBy: CodingKeys.self)
        try codingContainer.encode(seq, forKey: .seq)
        try codingContainer.encode(index, forKey: .index)
        try codingContainer.encode(items, forKey: .items)
    }

    enum CodingKeys: String, CodingKey { case seq, index, items }
}
