import BitChordCore
import Foundation
import os

/// Serializes and coalesces background persistence writes (SQLite for `DownloadLibrary`,
/// JSON for lightweight download queue and sync metadata) so `@MainActor` UI actions never stall on disk I/O.
public actor DownloadsPersistenceActor {
    public static let shared = DownloadsPersistenceActor()

    private enum PendingFileWrite: Sendable {
        case write(Data)
        case remove
    }

    private struct PendingQueue: Sendable {
        var saves: [URL: PendingFileWrite] = [:]
        var libraries: [URL: DownloadLibraryPersisted] = [:]
    }

    private let pending = OSAllocatedUnfairLock(initialState: PendingQueue())
    private var libraryDatabases: [URL: SQLiteDatabase] = [:]
    private var drainTask: Task<Void, Never>?

    public init() {}

    nonisolated func scheduleSave<Value: Encodable & Sendable>(
        _ value: Value,
        to store: JSONFileStore,
        fileName: String,
        label: String
    ) {
        let url = store.url(for: fileName)
        let data: Data
        do {
            let encoder = JSONFileStore.makeEncoder()
            data = try encoder.encode(value)
        } catch {
            DebugLog.e("Downloads", "could not encode \(label)", error: error)
            return
        }
        pending.withLock { $0.saves[url] = .write(data) }
        Task { await self.ensureDraining() }
    }

    nonisolated func scheduleLibrarySave(_ snapshot: DownloadLibraryPersisted, databaseURL: URL) {
        pending.withLock { $0.libraries[databaseURL] = snapshot }
        Task { await self.ensureDraining() }
    }

    nonisolated func scheduleRemove(from store: JSONFileStore, fileName: String) {
        let url = store.url(for: fileName)
        pending.withLock { $0.saves[url] = .remove }
        Task { await self.ensureDraining() }
    }

    public func flush() async {
        while true {
            if let drainTask {
                await drainTask.value
            }
            let hasMore = pending.withLock { !$0.saves.isEmpty || !$0.libraries.isEmpty }
            if !hasMore { return }
            await drain()
        }
    }

    private func ensureDraining() {
        guard drainTask == nil else { return }
        let hasWork = pending.withLock { !$0.saves.isEmpty || !$0.libraries.isEmpty }
        guard hasWork else { return }
        drainTask = Task {
            await self.drain()
        }
    }

    private func drain() async {
        defer { drainTask = nil }
        while true {
            let (batch, libraryBatch) = pending.withLock {
                state -> ([URL: PendingFileWrite], [URL: DownloadLibraryPersisted]) in
                let saves = state.saves
                let libraries = state.libraries
                state.saves.removeAll(keepingCapacity: true)
                state.libraries.removeAll(keepingCapacity: true)
                return (saves, libraries)
            }
            if batch.isEmpty && libraryBatch.isEmpty { return }

            for (url, op) in batch {
                switch op {
                case .write(let data):
                    await writeAtomically(url: url, payload: data)
                case .remove:
                    await writeAtomically(url: url, payload: nil)
                }
            }

            for (dbURL, snapshot) in libraryBatch {
                await writeLibrarySnapshot(snapshot, to: dbURL)
            }
        }
    }

    private func database(for url: URL) throws -> SQLiteDatabase {
        if let existing = libraryDatabases[url] { return existing }
        let db = try SQLiteDatabase(url: url, migrations: DownloadLibrary.databaseMigrations)
        libraryDatabases[url] = db
        return db
    }

    private func writeLibrarySnapshot(_ snapshot: DownloadLibraryPersisted, to dbURL: URL) async {
        do {
            let db = try database(for: dbURL)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let encodedRecords = snapshot.records.mapValues { try? encoder.encode($0) }
            let encodedCollections = snapshot.collections.mapValues { try? encoder.encode($0) }
            try await db.transaction { conn in
                try conn.execute("DELETE FROM library_saved")
                for (videoId, path) in snapshot.saved {
                    try conn.execute(
                        "INSERT INTO library_saved (video_id, path) VALUES (?, ?)",
                        bindings: [.text(videoId), .text(path)]
                    )
                }

                try conn.execute("DELETE FROM library_records")
                for (videoId, data) in encodedRecords {
                    guard let data else { continue }
                    try conn.execute(
                        "INSERT INTO library_records (video_id, payload) VALUES (?, ?)",
                        bindings: [.text(videoId), .blob(data)]
                    )
                }

                try conn.execute("DELETE FROM library_collections")
                for (collectionId, data) in encodedCollections {
                    guard let data else { continue }
                    try conn.execute(
                        "INSERT INTO library_collections (collection_id, payload) VALUES (?, ?)",
                        bindings: [.text(collectionId), .blob(data)]
                    )
                }
            }
        } catch {
            DebugLog.e("Downloads", "could not persist download library SQLite", error: error)
        }
    }

    private func writeAtomically(url: URL, payload: Data?) async {
        let dir = url.deletingLastPathComponent()
        if let data = payload {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                DebugLog.e("Downloads", "could not persist \(url.lastPathComponent)", error: error)
            }
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
