import BitChordCore
import Foundation
import Observation

// Ports data/spotify/LocalPlaylistStore.kt for imported external catalogue playlists.
// Deliberately kept in InnerTube (not Downloads) and persisted under ImportedPlaylists so matched
// YouTube catalogue `videoId`s are never conflated with T26 offline downloaded/imported file IDs.

/// An account-independent local playlist storing confirmed YouTube Music catalogue track
/// references (for example imported from a public Spotify playlist).
public struct ImportedCataloguePlaylist: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var sourceURL: String?
    public var sourcePlaylistId: String?
    public var thumbnailUrl: String?
    public var tracks: [Song]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String,
        title: String,
        subtitle: String = "",
        sourceURL: String? = nil,
        sourcePlaylistId: String? = nil,
        thumbnailUrl: String? = nil,
        tracks: [Song],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.sourceURL = sourceURL
        self.sourcePlaylistId = sourcePlaylistId
        self.thumbnailUrl = thumbnailUrl
        self.tracks = Self.sanitizedTracks(tracks)
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var browseId: String {
        LocalBrowseID.importedCataloguePlaylistPrefix + id
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, sourceURL, sourcePlaylistId, thumbnailUrl, tracks, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL)
        sourcePlaylistId = try container.decodeIfPresent(String.self, forKey: .sourcePlaylistId)
        thumbnailUrl = try container.decodeIfPresent(String.self, forKey: .thumbnailUrl)
        tracks = Self.sanitizedTracks(try container.decodeIfPresent([Song].self, forKey: .tracks) ?? [])
        createdAt = (try container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
        updatedAt = (try container.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? createdAt
    }

    /// Strips any local/offline file fields so catalogue references never pose as downloaded audio.
    static func sanitizedTracks(_ songs: [Song]) -> [Song] {
        songs.compactMap { song in
            let id = song.videoId.trimmedText
            guard !id.isEmpty,
                !LocalBrowseID.isLocal(id),
                !id.hasPrefix("file:"),
                !id.hasPrefix("ipod-library:")
            else { return nil }
            return Song(
                videoId: id,
                title: song.title,
                artist: song.artist,
                thumbnailUrl: song.thumbnailUrl,
                durationText: song.durationText,
                artistId: song.artistId,
                albumId: song.albumId,
                albumName: song.albumName,
                isVideo: song.isVideo,
                isVideoOrigin: song.isVideoOrigin,
                sourceQuality: song.sourceQuality,
                isExplicit: song.isExplicit
            )
        }
    }
}

/// Account-independent persistence for imported local catalogue playlists.
///
/// Persists JSON under `Application Support/BitChord/ImportedPlaylists/catalogue-playlists.json`
/// (or an injected directory in tests), completely separate from T26 `DownloadLibrary` and
/// `LocalPlaylistStore`. Survives YouTube sign-out and Spotify disconnection.
@MainActor
@Observable
public final class ImportedCataloguePlaylistStore {
    private struct Persisted: Codable {
        var playlists: [ImportedCataloguePlaylist]
    }

    public static let fileName = "catalogue-playlists.json"

    @ObservationIgnored private let store: JSONFileStore?
    @ObservationIgnored private let now: @Sendable () -> Date

    public private(set) var playlists: [ImportedCataloguePlaylist]

    /// The live store in `Application Support/BitChord/ImportedPlaylists/catalogue-playlists.json`.
    public static func live() -> ImportedCataloguePlaylistStore {
        ImportedCataloguePlaylistStore(store: JSONFileStore.applicationSupport("ImportedPlaylists"))
    }

    public convenience init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.init(store: JSONFileStore(directory: directory), now: now)
    }

    public init(store: JSONFileStore?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.now = now
        var loaded: [ImportedCataloguePlaylist] = []
        if let store {
            do {
                if let persisted = try store.load(Persisted.self, from: Self.fileName) {
                    loaded = persisted.playlists
                }
            } catch {
                DebugLog.e("InnerTube", "imported catalogue playlists unreadable; starting fresh", error: error)
                let url = store.url(for: Self.fileName)
                try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("corrupt"))
            }
        }
        playlists = Self.normalized(loaded)
    }

    public func playlist(id: String) -> ImportedCataloguePlaylist? {
        playlists.first { $0.id == id }
    }

    public func playlist(browseId: String) -> ImportedCataloguePlaylist? {
        guard let id = LocalBrowseID.cataloguePlaylistId(of: browseId) else { return nil }
        return playlist(id: id)
    }

    /// Saves a confirmed imported playlist locally, keeping track order intact.
    @discardableResult
    public func savePlaylist(
        title: String,
        subtitle: String = "",
        sourceURL: String? = nil,
        sourcePlaylistId: String? = nil,
        thumbnailUrl: String? = nil,
        tracks: [Song]
    ) -> ImportedCataloguePlaylist? {
        let trimmed = title.trimmedText
        let sanitized = ImportedCataloguePlaylist.sanitizedTracks(tracks)
        guard !trimmed.isEmpty, !sanitized.isEmpty else { return nil }

        let timestamp = now()
        let entry = ImportedCataloguePlaylist(
            id: UUID().uuidString,
            title: trimmed,
            subtitle: subtitle.trimmedText,
            sourceURL: sourceURL,
            sourcePlaylistId: sourcePlaylistId,
            thumbnailUrl: thumbnailUrl ?? sanitized.first?.thumbnailUrl,
            tracks: sanitized,
            createdAt: timestamp,
            updatedAt: timestamp
        )
        playlists.insert(entry, at: 0)
        persist()
        return entry
    }

    @discardableResult
    public func renamePlaylist(id: String, to title: String) -> Bool {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return false }
        let trimmed = title.trimmedText
        guard !trimmed.isEmpty else { return false }
        guard playlists[index].title != trimmed else { return true }
        playlists[index].title = trimmed
        playlists[index].updatedAt = now()
        persist()
        return true
    }

    @discardableResult
    public func deletePlaylist(id: String) -> Bool {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return false }
        playlists.remove(at: index)
        persist()
        return true
    }

    private func persist() {
        guard let store else { return }
        do {
            try store.save(Persisted(playlists: playlists), to: Self.fileName)
        } catch {
            DebugLog.e("InnerTube", "could not save imported catalogue playlists", error: error)
        }
    }

    private static func normalized(_ raw: [ImportedCataloguePlaylist]) -> [ImportedCataloguePlaylist] {
        var seen = Set<String>()
        var result: [ImportedCataloguePlaylist] = []
        for var entry in raw {
            let trimmed = entry.title.trimmedText
            guard !trimmed.isEmpty, !entry.id.isEmpty, seen.insert(entry.id).inserted else { continue }
            entry.title = trimmed
            entry.tracks = ImportedCataloguePlaylist.sanitizedTracks(entry.tracks)
            result.append(entry)
        }
        return result
    }
}
