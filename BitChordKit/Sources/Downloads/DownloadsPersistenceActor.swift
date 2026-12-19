import BitChordCore
import Foundation
import os

/// Serializes and coalesces background persistence writes (SQLite for `DownloadLibrary`,
/// JSON for lightweight download queue and sync metadata) so `@MainActor` UI actions never stall on disk I/O.
public actor DownloadsPersistenceActor {
    public static let shared = DownloadsPersistenceActor()

    private enum PendingFileWrite: Sendable {
        case write(@Sendable () throws -> Data, String)
        case remove
    }

    private struct LibraryWrite: Sendable {
        let snapshot: DownloadLibraryPersisted
        let committed: OSAllocatedUnfairLock<DownloadLibraryPersisted>
    }

    private struct PendingQueue: Sendable {
        var saves: [URL: PendingFileWrite] = [:]
        var libraries: [URL: LibraryWrite] = [:]
    }

    private let pending = OSAllocatedUnfairLock(initialState: PendingQueue())
    private var libraryDatabases: [URL: SQLiteDatabase] = [:]
    private var failedLibraries: [URL: LibraryWrite] = [:]
    private var drainTask: Task<Void, Never>?

    public init() {}

    nonisolated func scheduleSave<Value: Encodable & Sendable>(
        _ value: Value,
        to store: JSONFileStore,
        fileName: String,
        label: String
    ) {
        let url = store.url(for: fileName)
        pending.withLock { queue in
            queue.saves[url] = .write({ try JSONFileStore.makeEncoder().encode(value) }, label)
        }
        Task { await self.ensureDraining() }
    }

    nonisolated func scheduleLibrarySave(
        _ snapshot: DownloadLibraryPersisted, committed: OSAllocatedUnfairLock<DownloadLibraryPersisted>,
        databaseURL: URL
    ) {
        pending.withLock { $0.libraries[databaseURL] = LibraryWrite(snapshot: snapshot, committed: committed) }
        Task { await self.ensureDraining() }
    }

    nonisolated func scheduleRemove(from store: JSONFileStore, fileName: String) {
        let url = store.url(for: fileName)
        pending.withLock { $0.saves[url] = .remove }
        Task { await self.ensureDraining() }
    }

    public func flush() async {
        ensureDraining()
        while let task = drainTask {
            await task.value
            ensureDraining()
        }
    }

    func flushLibrary(at url: URL) async -> Bool {
        await flush()
        if let snapshot = failedLibraries.removeValue(forKey: url) {
            pending.withLock { queue in
                if queue.libraries[url] == nil { queue.libraries[url] = snapshot }
            }
            await flush()
        }
        return failedLibraries[url] == nil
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
                state -> ([URL: PendingFileWrite], [URL: LibraryWrite]) in
                let saves = state.saves
                let libraries = state.libraries
                state.saves.removeAll(keepingCapacity: true)
                state.libraries.removeAll(keepingCapacity: true)
                return (saves, libraries)
            }
            if batch.isEmpty && libraryBatch.isEmpty { return }

            for (url, op) in batch {
                switch op {
                case .write(let encode, let label):
                    do {
                        try await writeAtomically(url: url, payload: encode())
                    } catch {
                        DebugLog.e("Downloads", "could not encode \(label)", error: error)
                    }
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

    private func writeLibrarySnapshot(_ write: LibraryWrite, to dbURL: URL) async {
        let snapshot = write.snapshot
        let store = JSONFileStore(directory: dbURL.deletingLastPathComponent())
        let recovery = DownloadLibrary.recoveryFile
        do {
            let db = try database(for: dbURL)
            if store.exists(recovery) { try store.save(snapshot, to: recovery) }
            let previous = write.committed.withLock { $0 }
            try await db.transaction { try snapshot.applyChanges(since: previous, to: $0) }
            write.committed.withLock { $0 = snapshot }
            if store.exists(recovery) { try store.remove(recovery) }
            failedLibraries[dbURL] = nil
        } catch {
            failedLibraries[dbURL] = write
            do {
                try store.save(snapshot, to: recovery)
            } catch {
                DebugLog.e("Downloads", "could not stage download library recovery", error: error)
            }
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

extension DownloadLibraryPersisted {
    func applyChanges(since previous: Self, to conn: SQLiteConnection) throws {
        for id in previous.saved.keys where saved[id] == nil {
            try conn.execute("DELETE FROM library_saved WHERE video_id = ?", bindings: [.text(id)])
        }
        for id in previous.records.keys where records[id] == nil {
            try conn.execute("DELETE FROM library_records WHERE video_id = ?", bindings: [.text(id)])
        }
        for id in previous.collections.keys where collections[id] == nil {
            try conn.execute("DELETE FROM library_collections WHERE collection_id = ?", bindings: [.text(id)])
        }
        try Self(
            saved: saved.filter { previous.saved[$0.key] != $0.value },
            records: records.filter { previous.records[$0.key] != $0.value },
            collections: collections.filter { previous.collections[$0.key] != $0.value }
        ).write(to: conn)
    }

    func replace(in conn: SQLiteConnection) throws {
        try conn.execute("DELETE FROM library_saved")
        try conn.execute("DELETE FROM library_records")
        try conn.execute("DELETE FROM library_collections")
        try write(to: conn)
    }

    func write(to conn: SQLiteConnection) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for (id, path) in saved {
            try conn.execute(
                "INSERT OR REPLACE INTO library_saved (video_id, path) VALUES (?, ?)",
                bindings: [.text(id), .text(path)])
        }
        for (id, record) in records {
            try conn.execute(
                "INSERT OR REPLACE INTO library_records (video_id, payload) VALUES (?, ?)",
                bindings: [.text(id), .blob(try encoder.encode(record))])
        }
        for (id, collection) in collections {
            try conn.execute(
                "INSERT OR REPLACE INTO library_collections (collection_id, payload) VALUES (?, ?)",
                bindings: [.text(id), .blob(try encoder.encode(collection))])
        }
    }
}
