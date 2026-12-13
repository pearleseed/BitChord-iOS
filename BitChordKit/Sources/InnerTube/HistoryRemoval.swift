import BitChordCore
import Foundation

/// Identifies a single play in one history response. The account action stays out of Song,
/// which can travel to the queue, downloads and other profiles.
public struct HistoryEntry: Identifiable, Sendable {
    public let id = UUID()
    public let song: Song
    let token: String?
    let clientID: ObjectIdentifier?
    let generation: Int

    public var canRemove: Bool { token != nil }

    public init(song: Song) {
        self.init(song: song, token: nil, clientID: nil, generation: 0)
    }

    init(song: Song, token: String?, clientID: ObjectIdentifier?, generation: Int) {
        self.song = song
        self.token = token
        self.clientID = clientID
        self.generation = generation
    }
}

extension InnerTubeParser {
    static func historyToken(_ renderer: InnerTubeJSON) -> String? {
        for item in renderer.o("menu").o("menuRenderer").a("items") ?? [] {
            let service = item.o("menuServiceItemRenderer")
            guard service.o("icon").s("iconType") == "DELETE" else { continue }
            if let token = service.o("serviceEndpoint").o("feedbackEndpoint").s("feedbackToken").nonBlank {
                return token
            }
        }
        return nil
    }
}

extension YTMusicRepository {
    /// Unlike the Home shelf, history keeps repeated plays in their original positions.
    public func historyEntries() async throws -> [HistoryEntry] {
        let generation = await client.identityGeneration
        let page = try await call("history") { try await self.client.browse(Self.historyBrowseId) }
        guard generation == (await client.identityGeneration) else { throw CancellationError() }
        return InnerTubeParser.collectRenderers(page, "musicResponsiveListItemRenderer").compactMap { row in
            guard let song = InnerTubeParser.parseResponsiveListItem(row) else { return nil }
            return HistoryEntry(
                song: song, token: InnerTubeParser.historyToken(row),
                clientID: ObjectIdentifier(client), generation: generation)
        }
    }

    public func removeFromHistory(_ entry: HistoryEntry) async throws {
        guard let token = entry.token, entry.clientID == ObjectIdentifier(client) else { throw CancellationError() }
        try await call("history:feedback") {
            try await self.client.sendFeedback(token: token, historyGeneration: entry.generation)
        }
    }
}
