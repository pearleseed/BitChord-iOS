import BitChordCore
import Foundation
import Observation

extension DownloadLibrary {

    // MARK: Deleting

    /// Delete the file saved for `videoId` and forget it (and every other id naming that file).
    @discardableResult
    public func delete(_ videoId: String) -> Bool {
        delete([videoId]).deletedFiles > 0
    }

    /// Delete the files saved for `videoIds` — the Downloads page's multi-select delete — and
    /// report the space freed, covers included once nothing else uses them.
    @discardableResult
    public func delete(_ videoIds: [String]) -> DownloadDeletion {
        guard recoverIndex() else { return DownloadDeletion() }
        var result = DownloadDeletion()
        var paths = Set<String>()
        for id in videoIds {
            if let path = saved[id] ?? records[id]?.path { paths.insert(path) }
        }
        for path in paths {
            let freed = store.delete(relativePath: path)
            // A file that could not be removed keeps its record, so it stays listed and deletable.
            guard freed > 0 || !store.exists(relativePath: path) else { continue }
            result.deletedFiles += freed > 0 ? 1 : 0
            result.freedBytes += freed
            forgetPath(path, persisting: false)
        }
        result.freedBytes += collectUnusedArtwork()
        persist()
        return result
    }

    /// Removes saved covers nothing refers to any more, returning the bytes freed.
    private func collectUnusedArtwork() -> Int64 {
        let used = Set(records.values.compactMap(\.artworkPath) + collections.values.compactMap(\.artworkPath))
        let fileManager = FileManager.default
        guard
            let names = try? fileManager.contentsOfDirectory(atPath: store.artworkDirectory.path(percentEncoded: false))
        else { return 0 }
        var freed: Int64 = 0
        for name in names where !name.hasPrefix(".") {
            let path = "\(DownloadStore.artworkFolder)/\(name)"
            if !used.contains(path) { freed += store.delete(relativePath: path) }
        }
        return freed
    }

    /// Forget every id recorded for the file at `path`.
    func forgetPath(_ path: String) {
        forgetPath(path, persisting: true)
    }

    func forgetPath(_ path: String, persisting: Bool) {
        let ids = Set(
            saved.filter { $0.value == path }.map(\.key) + records.filter { $0.value.path == path }.map(\.key))
        guard !ids.isEmpty else { return }
        for id in ids {
            saved.removeValue(forKey: id)
            records.removeValue(forKey: id)
        }
        if persisting { persist() }
    }

    // MARK: Releases

    /// Record that `browseId` asked for `videoIds` as its own release.
    public func markRequested(_ browseId: String, videoIds: some Collection<String>) {
        guard !videoIds.isEmpty else { return }
        requested[browseId, default: []].formUnion(videoIds)
    }

    /// Remember that `songs` were asked for as one release rather than one at a time.
    ///
    /// A batch download used to be indistinguishable from forty separate ones the moment it
    /// finished: an album page's rows don't carry the album (it is billed once, in the header) and a
    /// playlist's tracks are off forty different releases. So the thing the user tapped was the one
    /// thing not written down anywhere. Recorded at the tap and keyed by the id tapped, so
    /// re-downloading updates one entry instead of accumulating near-duplicates. Nothing here
    /// asserts the files exist; which of these tracks is on disk is answered where it is read.
    public func rememberCollection(_ target: DownloadTarget, songs: [Song]) {
        guard !songs.isEmpty else { return }
        guard recoverIndex() else {
            pendingCollectionEdits.append { $0.rememberCollection(target, songs: songs) }
            return
        }
        var seen = Set<String>()
        let ids = songs.map(\.videoId).filter { seen.insert($0).inserted }
        let existing = collections[target.id]
        var merged = Set<String>()
        collections[target.id] = SavedCollection(
            id: target.id,
            title: target.title,
            subtitle: target.subtitle,
            thumbnailUrl: target.thumbnailUrl ?? existing?.thumbnailUrl,
            // Once the cover has been cached, the same release downloaded again keeps it.
            artworkPath: existing?.artworkPath,
            playlist: target.playlist,
            // A release fetched in pages can be downloaded twice from two depths of the same page:
            // merged, with the new order leading since it is the one just seen on screen.
            videoIds: (ids + (existing?.videoIds ?? [])).filter { merged.insert($0).inserted },
            profileKey: target.profileKey ?? existing?.profileKey
        )
        persist()
    }

    /// Updates a saved collection's track order after a complete remote sync, keeping its cached
    /// cover and profile ownership intact. Never call with a partial or failed fetch.
    public func reconcileCollection(
        id: String,
        videoIds: [String],
        title: String? = nil,
        subtitle: String? = nil,
        thumbnailUrl: String? = nil,
        profileKey: String? = nil
    ) {
        guard recoverIndex() else {
            pendingCollectionEdits.append {
                $0.reconcileCollection(
                    id: id, videoIds: videoIds, title: title, subtitle: subtitle,
                    thumbnailUrl: thumbnailUrl, profileKey: profileKey)
            }
            return
        }
        guard var existing = collections[id] else { return }
        var seen = Set<String>()
        existing.videoIds = videoIds.filter { seen.insert($0).inserted }
        if let title, !title.isEmpty { existing.title = title }
        if let subtitle, !subtitle.isEmpty { existing.subtitle = subtitle }
        if let thumbnailUrl, !thumbnailUrl.isEmpty { existing.thumbnailUrl = thumbnailUrl }
        if let profileKey, existing.profileKey == nil { existing.profileKey = profileKey }
        collections[id] = existing
        persist()
    }

    /// Point a collection at its cached local cover (a path relative to the store root).
    public func rememberCollectionArtwork(id: String, artworkPath: String) {
        guard recoverIndex() else {
            pendingCollectionEdits.append { $0.rememberCollectionArtwork(id: id, artworkPath: artworkPath) }
            return
        }
        guard var existing = collections[id], existing.artworkPath != artworkPath else { return }
        existing.artworkPath = artworkPath
        collections[id] = existing
        persist()
    }

    /// Drop a release from the record without touching the files under it.
    public func forgetCollection(_ id: String) {
        guard recoverIndex() else {
            pendingCollectionEdits.append { $0.forgetCollection(id) }
            return
        }
        guard collections.removeValue(forKey: id) != nil else { return }
        persist()
    }

    /// Delete every file downloaded for release `id` and drop the record of it — the "delete
    /// download" an album or playlist card offers.
    @discardableResult
    public func deleteCollection(_ id: String) -> DownloadDeletion? {
        guard recoverIndex(), let record = collections[id] else { return nil }
        collections.removeValue(forKey: id)
        let result = delete(record.videoIds)
        persist()
        return result
    }

    /// The page id a downloaded playlist opens under. Under `local:` so the rest of the app knows it
    /// is already on the device, but in a segment of its own so it isn't mistaken for one of the
    /// device folders (`local:downloads`, `local:all`), which open the tabbed view instead.
    public nonisolated static func pageId(for id: String) -> String { LocalBrowseID.playlistPrefix + id }

    /// The release ``pageId(for:)`` built `browseId` from, or nil if it didn't.
    public nonisolated static func recordId(of browseId: String) -> String? {
        guard browseId.hasPrefix(LocalBrowseID.playlistPrefix) else { return nil }
        let id = String(browseId.dropFirst(LocalBrowseID.playlistPrefix.count))
        return id.isEmpty ? nil : id
    }

    /// The playlists downloaded whole, in name order — what the Library page's On Device shelf
    /// draws. Prunes against `onDisk` (default: the record), which drops a playlist once its last
    /// file is gone and keeps it off the shelf between the tap that queues it and the first track
    /// landing. Albums aren't here: a downloaded album stamps its name on each track, so the Albums
    /// tab groups it back up without help; a playlist can't be inferred that way.
    public func savedPlaylists(onDisk: [String: String]? = nil) -> [SavedCollection] {
        // Both read on a cached answer too, so a view drawing the shelf still hears either change.
        let fromRecord = onDisk == nil
        let onDisk = onDisk ?? saved
        let collections = self.collections
        if fromRecord, let shelfPlaylists { return shelfPlaylists }
        let playlists = collections.values
            .filter { record in record.playlist && record.videoIds.contains { onDisk[$0] != nil } }
            .sorted { $0.title.lowercased() < $1.title.lowercased() }
            .map { record in
                var copy = record
                if let local = artworkURL(forRelativePath: record.artworkPath) {
                    copy.thumbnailUrl = local.absoluteString
                }
                return copy
            }
        if fromRecord { shelfPlaylists = playlists }
        return playlists
    }

    /// The releases at least one of `songs` belongs to, each with its own tracks picked out of that
    /// list.
    ///
    /// Given the page's own songs rather than reading the disk itself, because the page has already
    /// done that work — every row in it is a file that was there when it was taken — and a release
    /// is only worth drawing for the tracks that survived. The lookup also goes through ``saved``,
    /// because one file can answer to two ids.
    public func collectionsAmong(_ songs: [Song]) -> [DownloadedCollection] {
        guard !songs.isEmpty, !collections.isEmpty else { return [] }
        var byId: [String: Song] = [:]
        for song in songs where byId[song.videoId] == nil { byId[song.videoId] = song }
        var byPath: [String: Song] = [:]
        for song in songs {
            guard let uri = song.localUri, let url = URL(string: uri), let path = store.relativePath(of: url) else {
                continue
            }
            if byPath[path] == nil { byPath[path] = song }
        }
        return collections.values
            .compactMap { record -> DownloadedCollection? in
                var seen = Set<String>()
                let tracks = record.videoIds
                    .compactMap { id in byId[id] ?? saved[id].flatMap { byPath[$0] } }
                    .filter { seen.insert($0.localUri ?? $0.videoId).inserted }
                guard !tracks.isEmpty else { return nil }
                return DownloadedCollection(
                    id: record.id,
                    title: record.title,
                    subtitle: record.subtitle,
                    thumbnailUrl: artworkURL(forRelativePath: record.artworkPath)?.absoluteString
                        ?? record.thumbnailUrl
                        ?? tracks.lazy.compactMap(\.thumbnailUrl).first,
                    playlist: record.playlist,
                    songs: tracks
                )
            }
            .sorted { $0.title.lowercased() < $1.title.lowercased() }
    }

    // MARK: Storage

    /// What the library takes on disk right now.
    public func storageUsage() -> DownloadStorageUsage {
        var usage = DownloadStorageUsage(
            downloadedBytes: 0, downloadedCount: 0, importedBytes: 0, importedCount: 0,
            artworkBytes: 0, partialBytes: 0, availableBytes: nil)
        var counted = Set<String>()
        for record in records.values where counted.insert(record.path).inserted {
            let size = store.size(relativePath: record.path)
            guard size > 0 else { continue }
            switch record.origin {
            case .download:
                usage.downloadedBytes += size
                usage.downloadedCount += 1
            case .imported:
                usage.importedBytes += size
                usage.importedCount += 1
            }
        }
        usage.artworkBytes = Self.directorySize(store.artworkDirectory) { _ in true }
        usage.partialBytes =
            Self.directorySize(store.tracksDirectory) { $0.hasSuffix(".part") }
            + Self.directorySize(store.stagingDirectory) { _ in true }
        let values = try? store.root.deletingLastPathComponent().resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey
        ])
        usage.availableBytes = values?.volumeAvailableCapacityForImportantUsage
        return usage
    }

    private static func directorySize(_ directory: URL, including: (String) -> Bool) -> Int64 {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        else { return 0 }
        return names.filter(including).reduce(0) { $0 + DownloadStore.fileSize(directory.appending(path: $1)) }
    }

    // MARK: Persistence

    func persist() {
        guard recoverIndex() else { return }
        let snapshot = Persisted(saved: saved, records: records, collections: collections)
        let dbURL = store.records.url(for: Self.databaseFileName)
        DownloadsPersistenceActor.shared.scheduleLibrarySave(snapshot, committed: committed, databaseURL: dbURL)
    }

    /// Awaits completion of any queued background library persistence writes (for tests and app background hooks).
    @discardableResult
    public func flushPersistence() async -> Bool {
        if !loadedIndex {
            guard recoverIndex() else { return false }
            persist()
        }
        return await DownloadsPersistenceActor.shared.flushLibrary(at: store.records.url(for: Self.databaseFileName))
    }
}
