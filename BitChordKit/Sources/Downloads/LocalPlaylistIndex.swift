import BitChordCore
import Foundation
import Observation

/// Pure visibility resolution for offline playlists so missing media retains its saved slot and
/// reappears in order once restored.
public enum LocalPlaylistIndex {
    /// Returns the IDs from `saved` that are currently present in `present`, preserving `saved`
    /// order.
    public static func visibleIDs(saved: [String], present: [String]) -> [String] {
        let available = Set(present)
        return saved.filter { available.contains($0) }
    }
}

/// One offline playlist stored independently of any YouTube account.
public struct LocalPlaylist: Codable, Hashable, Sendable, Identifiable {
    public static let favoritesID = "local:favorites"
    public static let defaultFavoritesTitle = "Local Favorites"

    public var id: String
    public var title: String
    public var trackIDs: [String]
    public var isFavorites: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String,
        title: String,
        trackIDs: [String] = [],
        isFavorites: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.trackIDs = Self.deduplicated(trackIDs)
        self.isFavorites = isFavorites
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public static func makeFavorites(trackIDs: [String] = [], now: Date = Date()) -> LocalPlaylist {
        LocalPlaylist(
            id: favoritesID,
            title: defaultFavoritesTitle,
            trackIDs: trackIDs,
            isFavorites: true,
            createdAt: now,
            updatedAt: now
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, trackIDs, isFavorites, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        trackIDs = Self.deduplicated(try container.decodeIfPresent([String].self, forKey: .trackIDs) ?? [])
        isFavorites = (try container.decodeIfPresent(Bool.self, forKey: .isFavorites)) ?? (id == Self.favoritesID)
        createdAt = (try container.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
        updatedAt = (try container.decodeIfPresent(Date.self, forKey: .updatedAt)) ?? createdAt
    }

    static func deduplicated(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// Account-independent persistence and editing for Local Favorites and named offline playlists.
///
/// Built-in Local Favorites always stays at index 0 and inserts newly favorited tracks newest-first
/// (at index 0). Missing files retain their saved slots and reappear in place when restored;
/// deleting a playlist never touches audio files or `DownloadLibrary`.
@MainActor
@Observable
public final class LocalPlaylistStore {
    private struct Persisted: Codable {
        var playlists: [LocalPlaylist]
    }

    public static let fileName = "local-playlists.json"

    @ObservationIgnored private let store: JSONFileStore?
    @ObservationIgnored private let now: @Sendable () -> Date

    public private(set) var playlists: [LocalPlaylist]

    /// The live store in `Application Support/BitChord/Downloads/local-playlists.json`, alongside
    /// `DownloadLibrary` and independent of any account.
    public static func live() -> LocalPlaylistStore {
        LocalPlaylistStore(store: JSONFileStore.applicationSupport("Downloads"))
    }

    public convenience init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.init(store: JSONFileStore(directory: directory), now: now)
    }

    public init(store: JSONFileStore?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.now = now
        var loaded: [LocalPlaylist] = []
        if let store {
            do {
                if let persisted = try store.load(Persisted.self, from: Self.fileName) {
                    loaded = persisted.playlists
                }
            } catch {
                DebugLog.e("Downloads", "offline playlists unreadable; starting fresh", error: error)
                let url = store.url(for: Self.fileName)
                try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("corrupt"))
            }
        }
        playlists = Self.normalized(loaded, now: now())
    }

    public var favorites: LocalPlaylist {
        playlists.first ?? LocalPlaylist.makeFavorites(now: now())
    }

    public var namedPlaylists: [LocalPlaylist] {
        Array(playlists.dropFirst())
    }

    public func playlist(id: String) -> LocalPlaylist? {
        playlists.first { $0.id == id }
    }

    public func isFavorite(_ trackID: String) -> Bool {
        favorites.trackIDs.contains(trackID)
    }

    public func contains(_ trackID: String, in playlistID: String) -> Bool {
        playlist(id: playlistID)?.trackIDs.contains(trackID) ?? false
    }

    /// Toggles `trackID` in Local Favorites, inserting new favorites at index 0. Returns the new
    /// favorite state.
    @discardableResult
    public func toggleFavorite(_ trackID: String) -> Bool {
        guard !trackID.isEmpty else { return false }
        if isFavorite(trackID) {
            setFavorite(false, trackID: trackID)
            return false
        }
        setFavorite(true, trackID: trackID)
        return true
    }

    public func setFavorite(_ favorite: Bool, trackID: String) {
        guard !trackID.isEmpty else { return }
        if favorite {
            _ = addTrack(trackID, to: LocalPlaylist.favoritesID)
        } else {
            _ = removeTrack(trackID, from: LocalPlaylist.favoritesID)
        }
    }

    @discardableResult
    public func createPlaylist(title: String, trackIDs: [String] = []) -> LocalPlaylist? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let timestamp = now()
        let playlist = LocalPlaylist(
            id: UUID().uuidString,
            title: trimmed,
            trackIDs: trackIDs,
            isFavorites: false,
            createdAt: timestamp,
            updatedAt: timestamp
        )
        playlists.append(playlist)
        persist()
        return playlist
    }

    @discardableResult
    public func renamePlaylist(id: String, to title: String) -> Bool {
        guard id != LocalPlaylist.favoritesID,
            let index = playlists.firstIndex(where: { $0.id == id && !$0.isFavorites })
        else { return false }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard playlists[index].title != trimmed else { return true }
        playlists[index].title = trimmed
        playlists[index].updatedAt = now()
        persist()
        return true
    }

    /// Removes the playlist entry without deleting any audio files on disk or in `DownloadLibrary`.
    @discardableResult
    public func deletePlaylist(id: String) -> Bool {
        guard id != LocalPlaylist.favoritesID,
            let index = playlists.firstIndex(where: { $0.id == id && !$0.isFavorites })
        else { return false }
        playlists.remove(at: index)
        persist()
        return true
    }

    @discardableResult
    public func addTrack(_ trackID: String, to playlistID: String) -> Bool {
        guard !trackID.isEmpty, let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return false }
        guard !playlists[index].trackIDs.contains(trackID) else { return false }
        if playlists[index].isFavorites {
            playlists[index].trackIDs.insert(trackID, at: 0)
        } else {
            playlists[index].trackIDs.append(trackID)
        }
        playlists[index].updatedAt = now()
        persist()
        return true
    }

    @discardableResult
    public func addTracks(_ trackIDs: [String], to playlistID: String) -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return 0 }
        var added = 0
        for id in LocalPlaylist.deduplicated(trackIDs) where !playlists[index].trackIDs.contains(id) {
            if playlists[index].isFavorites {
                playlists[index].trackIDs.insert(id, at: 0)
            } else {
                playlists[index].trackIDs.append(id)
            }
            added += 1
        }
        if added > 0 {
            playlists[index].updatedAt = now()
            persist()
        }
        return added
    }

    @discardableResult
    public func removeTrack(_ trackID: String, from playlistID: String) -> Bool {
        guard !trackID.isEmpty, let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return false }
        let before = playlists[index].trackIDs.count
        playlists[index].trackIDs.removeAll { $0 == trackID }
        guard playlists[index].trackIDs.count != before else { return false }
        playlists[index].updatedAt = now()
        persist()
        return true
    }

    /// Removes the track at `visibleIndex` within the currently present rows while keeping any
    /// missing tracks at their saved positions.
    @discardableResult
    public func removeVisibleTrack(at visibleIndex: Int, presentIDs: [String], from playlistID: String) -> Bool {
        guard let playlist = playlist(id: playlistID) else { return false }
        let visible = LocalPlaylistIndex.visibleIDs(saved: playlist.trackIDs, present: presentIDs)
        guard visible.indices.contains(visibleIndex) else { return false }
        return removeTrack(visible[visibleIndex], from: playlistID)
    }

    /// Resolves visible `Song` rows for `playlistID` from `songs`, preserving saved order.
    public func visibleSongs(for playlistID: String, among songs: [Song], library: DownloadLibrary? = nil) -> [Song] {
        guard let playlist = playlist(id: playlistID) else { return [] }
        if let library {
            return library.visiblePlaylistSongs(savedIDs: playlist.trackIDs, among: songs)
        }
        var byID: [String: Song] = [:]
        for song in songs where byID[song.videoId] == nil {
            byID[song.videoId] = song
        }
        let visible = LocalPlaylistIndex.visibleIDs(saved: playlist.trackIDs, present: Array(byID.keys))
        return visible.compactMap { byID[$0] }
    }

    private func persist() {
        guard let store else { return }
        do {
            try store.save(Persisted(playlists: playlists), to: Self.fileName)
        } catch {
            DebugLog.e("Downloads", "could not save offline playlists", error: error)
        }
    }

    private static func normalized(_ raw: [LocalPlaylist], now: Date) -> [LocalPlaylist] {
        var favorites =
            raw.first(where: { $0.isFavorites || $0.id == LocalPlaylist.favoritesID })
            .map { existing in
                LocalPlaylist(
                    id: LocalPlaylist.favoritesID,
                    title: existing.title.isBlank ? LocalPlaylist.defaultFavoritesTitle : existing.title,
                    trackIDs: existing.trackIDs,
                    isFavorites: true,
                    createdAt: existing.createdAt,
                    updatedAt: existing.updatedAt
                )
            } ?? LocalPlaylist.makeFavorites(now: now)
        favorites.id = LocalPlaylist.favoritesID
        favorites.isFavorites = true

        var seenIDs: Set<String> = [LocalPlaylist.favoritesID]
        var named: [LocalPlaylist] = []
        for var entry in raw where !entry.isFavorites && entry.id != LocalPlaylist.favoritesID {
            let trimmed = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seenIDs.insert(entry.id).inserted else { continue }
            entry.title = trimmed
            entry.trackIDs = LocalPlaylist.deduplicated(entry.trackIDs)
            named.append(entry)
        }
        return [favorites] + named
    }
}
