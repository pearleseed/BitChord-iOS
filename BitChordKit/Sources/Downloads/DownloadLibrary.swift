import BitChordCore
import Foundation
import Observation

// Ports the record-keeping half of download/Downloads.kt (saved, savedMetadata, collections,
// requested, getDownloadedSongs, getCollectionSongs, delete, …) plus the imported-file side of
// data/LocalMediaRepository.kt.

/// What deleting some downloads freed.
public struct DownloadDeletion: Hashable, Sendable {
    /// Files removed.
    public var deletedFiles: Int
    /// Bytes those files (and any cover no longer used by anything) took.
    public var freedBytes: Int64

    public init(deletedFiles: Int = 0, freedBytes: Int64 = 0) {
        self.deletedFiles = deletedFiles
        self.freedBytes = freedBytes
    }
}

/// How much space the library takes, for the Downloads screen and Settings → Storage.
public struct DownloadStorageUsage: Hashable, Sendable {
    public var downloadedBytes: Int64
    public var downloadedCount: Int
    public var importedBytes: Int64
    public var importedCount: Int
    /// Saved covers.
    public var artworkBytes: Int64
    /// Unfinished downloads and transfers waiting to be appended.
    public var partialBytes: Int64
    /// Free space on the volume for important data (`volumeAvailableCapacityForImportantUsage`), when known.
    public var availableBytes: Int64?

    public var totalBytes: Int64 { downloadedBytes + importedBytes + artworkBytes + partialBytes }

    /// `bytes` as Files shows sizes ("35.2 MB").
    public static func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// The record of what is on this device: downloads and imported files, the releases they were
/// downloaded as, and where each file is.
///
/// A claim about files, which is why every read verifies before it answers: an entry can outlive the
/// file it names (a restore without the excluded-from-backup `Tracks/` folder, a crash mid-delete,
/// the system reclaiming space), and a record that says a download exists when it doesn't makes the
/// menu offer to delete nothing and the player open a path that isn't there.
///
/// Main-actor isolated. Android guarded these maps with compare-and-set updates because four
/// download workers finish at once; here every writer is on one actor, so "read the map, add my
/// track, store it back" can't lose a track. Persisted as `library.json` in the store root after
/// every change (small, and written atomically).
@MainActor
@Observable
public final class DownloadLibrary {
    public let store: DownloadStore

    /// videoId → the file saved for it, relative to the store root. One file can answer to more
    /// than one id (see ``remember(asked:fetched:file:downloadFormat:artworkPath:)``).
    public internal(set) var saved: [String: String] = [:] {
        didSet { shelfPlaylists = nil }
    }
    /// videoId → what the row said when it was saved.
    public internal(set) var records: [String: SavedTrackRecord] = [:]
    /// The releases downloaded *as* releases, by the id they were asked for under.
    public internal(set) var collections: [String: SavedCollection] = [:] {
        didSet { shelfPlaylists = nil }
    }
    /// ``savedPlaylists(onDisk:)`` against the record, until ``saved`` or ``collections`` change. The
    /// Library page asks on every pass of its body, and each answer is a filter, a sort and a file
    /// check per playlist.
    @ObservationIgnored var shelfPlaylists: [SavedCollection]?
    /// Ids asked for as part of a release's own download tap, by the browseId that was tapped.
    ///
    /// ``DownloadManager/active`` is one flat map for the whole app, so a release page can't tell
    /// "one of my tracks is queued" apart from "one of my tracks is queued *because I was asked
    /// for*" by scanning it: two releases sharing a track would both read as downloading. This lets
    /// a release header ask the narrower question. In memory only, as on Android.
    public internal(set) var requested: [String: Set<String>] = [:]

    nonisolated static let fileName = "library.json"
    nonisolated static let databaseFileName = "library.sqlite3"
    nonisolated static let databaseMigrations = [
        """
        CREATE TABLE IF NOT EXISTS library_saved (
            video_id TEXT PRIMARY KEY,
            path TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS library_records (
            video_id TEXT PRIMARY KEY,
            payload BLOB NOT NULL
        );
        CREATE TABLE IF NOT EXISTS library_collections (
            collection_id TEXT PRIMARY KEY,
            payload BLOB NOT NULL
        );
        """
    ]

    /// Loads the record from `store` (SQLite primary storage, migrating legacy `library.json` once
    /// if present). A missing or unreadable legacy file is handled safely without data loss.
    public init(store: DownloadStore) {
        self.store = store
        let loaded = Self.loadInitialState(store: store)
        saved = loaded.saved
        records = loaded.records
        collections = loaded.collections
    }

}

struct DownloadLibraryPersisted: Codable, Sendable {
    var saved: [String: String] = [:]
    var records: [String: SavedTrackRecord] = [:]
    var collections: [String: SavedCollection] = [:]
}

extension DownloadLibrary {

    typealias Persisted = DownloadLibraryPersisted

    private static func loadInitialState(store: DownloadStore) -> Persisted {
        let dbURL = store.records.url(for: databaseFileName)
        let db = try? SQLiteSyncDatabase(url: dbURL, migrations: databaseMigrations)
        let legacyURL = store.records.url(for: fileName)

        var result = Persisted()
        if let db {
            let decoder = JSONDecoder()
            if let savedRows = try? db.query(
                "SELECT video_id, path FROM library_saved",
                {
                    ($0.string(0) ?? "", $0.string(1) ?? "")
                })
            {
                for (id, path) in savedRows where !id.isEmpty {
                    result.saved[id] = path
                }
            }
            if let recordRows = try? db.query(
                "SELECT video_id, payload FROM library_records",
                {
                    ($0.string(0) ?? "", $0.data(1))
                })
            {
                for (id, data) in recordRows where !id.isEmpty {
                    if let rec = try? decoder.decode(SavedTrackRecord.self, from: data) {
                        result.records[id] = rec
                    }
                }
            }
            if let colRows = try? db.query(
                "SELECT collection_id, payload FROM library_collections",
                {
                    ($0.string(0) ?? "", $0.data(1))
                })
            {
                for (id, data) in colRows where !id.isEmpty {
                    if let col = try? decoder.decode(SavedCollection.self, from: data) {
                        result.collections[id] = col
                    }
                }
            }
        }

        // One-time import from legacy library.json when SQLite has not been populated yet.
        if result.saved.isEmpty && result.records.isEmpty && result.collections.isEmpty,
            FileManager.default.fileExists(atPath: legacyURL.path)
        {
            do {
                if let legacy = try store.records.load(Persisted.self, from: fileName) {
                    result = legacy
                    if let db {
                        let encoder = JSONEncoder()
                        let imported = try? db.transaction { conn -> Bool in
                            for (id, path) in legacy.saved {
                                try conn.execute(
                                    "INSERT OR REPLACE INTO library_saved (video_id, path) VALUES (?, ?)",
                                    bindings: [.text(id), .text(path)]
                                )
                            }
                            for (id, rec) in legacy.records {
                                if let data = try? encoder.encode(rec) {
                                    try conn.execute(
                                        "INSERT OR REPLACE INTO library_records (video_id, payload) VALUES (?, ?)",
                                        bindings: [.text(id), .blob(data)]
                                    )
                                }
                            }
                            for (id, col) in legacy.collections {
                                if let data = try? encoder.encode(col) {
                                    try conn.execute(
                                        """
                                        INSERT OR REPLACE INTO library_collections (collection_id, payload)
                                        VALUES (?, ?)
                                        """,
                                        bindings: [.text(id), .blob(data)]
                                    )
                                }
                            }
                            let savedCount =
                                (try? conn.query("SELECT COUNT(*) FROM library_saved") { $0.int(0) })?.first ?? 0
                            return savedCount >= legacy.saved.count
                        }
                        if imported == true {
                            let migratedURL = legacyURL.appendingPathExtension("migrated")
                            if !FileManager.default.fileExists(atPath: migratedURL.path) {
                                try? FileManager.default.moveItem(at: legacyURL, to: migratedURL)
                            }
                        }
                    }
                }
            } catch {
                DebugLog.e("Downloads", "download library unreadable; starting empty", error: error)
                try? FileManager.default.moveItem(at: legacyURL, to: legacyURL.appendingPathExtension("corrupt"))
            }
        }

        return result
    }

    /// The app's library, in `Application Support/BitChord/Downloads`.
    public static func live() -> DownloadLibrary {
        DownloadLibrary(store: .applicationSupport())
    }

    // MARK: Asking

    /// Whether the record says `videoId` is on the device. Unverified and cheap — for badges on
    /// rows. Use ``savedFileURL(for:)`` before playing.
    public func isDownloaded(_ videoId: String) -> Bool { saved[videoId] != nil }

    /// The file saved for `videoId`, or nil — pruning the record if the file has been deleted from
    /// under it. What Playback should open instead of resolving a stream.
    public func savedFileURL(for videoId: String) -> URL? {
        guard let path = saved[videoId] else { return nil }
        if store.exists(relativePath: path) { return store.url(forRelativePath: path) }
        DebugLog.d("Downloads", "\(videoId) was downloaded but the file is gone; forgetting it")
        forgetPath(path)
        return nil
    }

    /// True when `uriString` names a `file://` path that is not there. False for anything else,
    /// which keeps "I could not tell" out of "the file is missing". Cheap enough (a `stat`) to call
    /// per item while building a queue.
    public nonisolated static func isMissingLocalFile(_ uriString: String) -> Bool {
        guard uriString.hasPrefix("file://"), let url = URL(string: uriString) else { return false }
        return !FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    /// Drop the record for `videoId` because a read of the file it names has just failed. For
    /// Playback's recovery path, which has already done better than a check: it opened the file and
    /// got ENOENT. Named for what it asserts, so a caller that hasn't established that has no
    /// business calling it.
    public func forgetMissing(_ videoId: String) {
        guard let path = saved[videoId] else { return }
        DebugLog.d("Downloads", "\(videoId) could not be opened; forgetting the download")
        forgetPath(path)
    }

    /// Every file in the library that is still on disk, downloads and imports alike (PORTING.md Q8:
    /// Files imports feed the same library as downloads).
    ///
    /// A downloaded track answering to two ids is one file, verified and listed once. Records whose
    /// file is gone are pruned — every alias of them.
    public func songs(includeImported: Bool = true) -> [Song] {
        listing(Self.inspect(listedRecords(includeImported: includeImported), store: store))
    }

    /// ``songs(includeImported:)`` with the file checks done off the main actor. A big library is a
    /// stat per track and per cover, and the Downloads page lists itself again each time a download
    /// in a batch lands; on the main actor that was a stall in the middle of a scroll.
    public func listSongs(includeImported: Bool = true) async -> [Song] {
        let records = listedRecords(includeImported: includeImported)
        let store = store
        let files = await Task.detached(priority: .userInitiated) { Self.inspect(records, store: store) }.value
        return listing(files)
    }

    /// What a listing found on disk for one record.
    private struct ListedFile: Sendable {
        var record: SavedTrackRecord
        var url: URL
        var exists = false
        var modifiedMillis: Int64?
        var artwork: URL?
    }

    /// The records a listing checks: one per file, in a stable order.
    private func listedRecords(includeImported: Bool) -> [SavedTrackRecord] {
        var seenPaths = Set<String>()
        return records.values.sorted(by: { $0.videoId < $1.videoId }).filter { record in
            (includeImported || record.origin != .imported) && seenPaths.insert(record.path).inserted
        }
    }

    /// The disk half of a listing: whether each file is there, when it changed, and its cover.
    private nonisolated static func inspect(_ records: [SavedTrackRecord], store: DownloadStore) -> [ListedFile] {
        records.map { record in
            let url = store.url(forRelativePath: record.path)
            guard store.exists(relativePath: record.path) else { return ListedFile(record: record, url: url) }
            let artwork = record.artworkPath.flatMap {
                store.exists(relativePath: $0) ? store.url(forRelativePath: $0) : nil
            }
            return ListedFile(
                record: record, url: url, exists: true, modifiedMillis: DownloadStore.modificationMillis(url),
                artwork: artwork)
        }
    }

    /// The record half: the rows for the files that are there, the record pruned of those that
    /// aren't, and added dates filled in from the files for records saved before they were kept.
    private func listing(_ files: [ListedFile]) -> [Song] {
        var result: [Song] = []
        var missing = Set<String>()
        var migratedAdded: [String: Int64] = [:]

        for file in files {
            let record = file.record
            guard file.exists else {
                missing.insert(record.path)
                continue
            }
            let dates = resolvedDownloadDates(
                persistedAddedSeconds: record.dateAddedSeconds, fileModifiedMillis: file.modifiedMillis)
            if record.dateAddedSeconds == nil, let added = dates.added { migratedAdded[record.path] = added }
            result.append(song(for: record, url: file.url, dates: dates, artwork: file.artwork))
        }
        // Looked at again before the record goes: ``listSongs(includeImported:)`` saw the disk a
        // moment ago, and a track saved again to the same path since then keeps its record.
        missing.filter { !store.exists(relativePath: $0) }.forEach(forgetPath)
        if !migratedAdded.isEmpty {
            for (id, record) in records where record.dateAddedSeconds == nil {
                records[id]?.dateAddedSeconds = migratedAdded[record.path]
            }
            persist()
        }
        return result
    }

    /// The library row for one id, if its file is there.
    public func song(for videoId: String) -> Song? {
        guard let record = records[videoId], store.exists(relativePath: record.path) else { return nil }
        let url = store.url(forRelativePath: record.path)
        let dates = resolvedDownloadDates(
            persistedAddedSeconds: record.dateAddedSeconds,
            fileModifiedMillis: DownloadStore.modificationMillis(url))
        return song(for: record, url: url, dates: dates, artwork: artworkURL(forRelativePath: record.artworkPath))
    }

    /// Only the files that came from Files import.
    public func importedSongs() -> [Song] {
        songs().filter { records[$0.videoId]?.origin == .imported }
    }

    /// The available files for one downloaded collection, in its saved running order. Only the files
    /// the record names are verified, so opening a ten-track playlist doesn't cost a pass over the
    /// whole library.
    public func collectionSongs(_ collectionId: String) -> [Song] {
        guard let record = collections[collectionId] else { return [] }
        var seen = Set<String>()
        let byPath = Dictionary(records.values.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        return record.videoIds.compactMap { videoId in
            guard let path = saved[videoId] ?? records[videoId]?.path, seen.insert(path).inserted else { return nil }
            guard store.exists(relativePath: path) else {
                // Every alias can name this file; prune them all now the one check has shown it gone.
                forgetPath(path)
                return nil
            }
            guard var meta = records[videoId] ?? byPath[path] else { return nil }
            meta.videoId = videoId
            let url = store.url(forRelativePath: path)
            let dates = resolvedDownloadDates(
                persistedAddedSeconds: meta.dateAddedSeconds,
                fileModifiedMillis: DownloadStore.modificationMillis(url))
            return song(for: meta, url: url, dates: dates, artwork: artworkURL(forRelativePath: meta.artworkPath))
        }
    }

    /// Resolves the currently present tracks in `songs` matching `savedIDs` in saved order,
    /// honoring alias `videoId`s that point at the same file on disk.
    public func visiblePlaylistSongs(savedIDs: [String], among songs: [Song]) -> [Song] {
        guard !savedIDs.isEmpty, !songs.isEmpty else { return [] }
        var byID: [String: Song] = [:]
        var byPath: [String: Song] = [:]
        for song in songs {
            if byID[song.videoId] == nil { byID[song.videoId] = song }
            if let uri = song.localUri, let url = URL(string: uri), let path = store.relativePath(of: url),
                byPath[path] == nil
            {
                byPath[path] = song
            }
        }
        var resolvedBySavedID: [String: Song] = [:]
        for id in savedIDs {
            if let match = byID[id] ?? saved[id].flatMap({ byPath[$0] }) {
                resolvedBySavedID[id] = match
            }
        }
        let visible = LocalPlaylistIndex.visibleIDs(saved: savedIDs, present: Array(resolvedBySavedID.keys))
        var seen = Set<String>()
        return visible.compactMap { id in
            guard let song = resolvedBySavedID[id] else { return nil }
            let dedupeKey = song.localUri ?? song.videoId
            return seen.insert(dedupeKey).inserted ? song : nil
        }
    }

    /// All recorded IDs for `song` (its own `videoId` plus any alias IDs sharing its saved file).
    public func trackIDs(for song: Song) -> [String] {
        var ids = [song.videoId]
        let path =
            saved[song.videoId]
            ?? records[song.videoId]?.path
            ?? song.localUri.flatMap(URL.init(string:)).flatMap { store.relativePath(of: $0) }
        if let path {
            for (alias, savedPath) in saved where savedPath == path && alias != song.videoId {
                ids.append(alias)
            }
        }
        return ids
    }

    /// `artwork` is the saved cover's file when it is there.
    func song(
        for record: SavedTrackRecord, url: URL, dates: (added: Int64?, modified: Int64?), artwork: URL?
    ) -> Song {
        Song(
            videoId: record.videoId,
            title: record.title,
            artist: record.artist,
            thumbnailUrl: artwork?.absoluteString ?? record.thumbnailUrl,
            durationText: record.durationText,
            albumName: record.albumName,
            localUri: url.absoluteString,
            downloadFormat: record.downloadFormat,
            localPath: url.path(percentEncoded: false),
            localDateAddedSeconds: dates.added,
            localDateModifiedSeconds: dates.modified
        )
    }

    /// A saved cover's file URL, when the path is set and the file is there.
    public func artworkURL(forRelativePath path: String?) -> URL? {
        guard let path, store.exists(relativePath: path) else { return nil }
        return store.url(forRelativePath: path)
    }

    // MARK: Recording

    /// Record one file under every id it could be asked about.
    ///
    /// `asked` is the row the user tapped and `fetched` is what was actually downloaded. On Android
    /// those differ for a music video swapped for its catalogue track; on iOS the queue saves the
    /// exact row asked for (as Android now does too), but the two-id shape is kept so a resolver
    /// that does swap still files under both.
    func remember(
        asked: Song,
        fetched: Song,
        file: URL,
        downloadFormat: String? = nil,
        artworkPath: String? = nil,
        isSegmented: Bool? = nil,
        isProtected: Bool? = nil,
        sourceOrigin: StreamOrigin? = nil,
        sourceConfigId: String? = nil
    ) {
        guard let path = store.relativePath(of: file) else {
            DebugLog.e("Downloads", "refusing to record \(file.lastPathComponent): outside the download folder")
            return
        }
        let ids = [asked.videoId, fetched.videoId]
        let existingAdded = ids.lazy.compactMap { self.records[$0]?.dateAddedSeconds }.first
        let existingByPath = records.values.first { $0.path == path }
        let added =
            resolvedDownloadDates(
                persistedAddedSeconds: existingAdded,
                fileModifiedMillis: DownloadStore.modificationMillis(file)
            ).added
            ?? Int64(Date().timeIntervalSince1970)
        // Either row may be the one that knew the release.
        let album = [fetched.albumName, asked.albumName].compactMap { $0 }.first { !$0.isBlank }
        let protectedFlag =
            isProtected
            ?? (asked.privateUploadOwner != nil || fetched.privateUploadOwner != nil
                || existingByPath?.isProtected == true)
        let segmentedFlag = isSegmented ?? existingByPath?.isSegmented ?? false
        let originFlag = sourceOrigin ?? existingByPath?.sourceOrigin
        let configFlag = sourceConfigId ?? existingByPath?.sourceConfigId
        for song in [asked, fetched] {
            saved[song.videoId] = path
            records[song.videoId] = SavedTrackRecord(
                videoId: song.videoId,
                title: song.title,
                artist: song.artist,
                thumbnailUrl: song.thumbnailUrl,
                artworkPath: artworkPath ?? records[song.videoId]?.artworkPath,
                durationText: song.durationText,
                albumName: album,
                path: path,
                downloadFormat: downloadFormat,
                dateAddedSeconds: added,
                origin: .download,
                isSegmented: segmentedFlag,
                isProtected: protectedFlag,
                sourceOrigin: originFlag,
                sourceConfigId: configFlag
            )
        }
        persist()
    }

    /// Record a file copied in from Files.
    func rememberImported(_ record: SavedTrackRecord) {
        saved[record.videoId] = record.path
        records[record.videoId] = record
        persist()
    }

    /// The imported record whose file has these bytes, if any (dedupe on re-import).
    func importedRecord(where matches: (SavedTrackRecord) -> Bool) -> SavedTrackRecord? {
        records.values.first { $0.origin == .imported && matches($0) }
    }
}
