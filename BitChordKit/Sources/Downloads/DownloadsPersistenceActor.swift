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
    private var failedLibraries: [URL: DownloadLibraryPersisted] = [:]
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
        let store = JSONFileStore(directory: dbURL.deletingLastPathComponent())
        let recovery = DownloadLibrary.recoveryFile
        do {
            let db = try database(for: dbURL)
            if store.exists(recovery) { try store.save(snapshot, to: recovery) }
            try await db.transaction { try snapshot.replace(in: $0) }
            if store.exists(recovery) { try store.remove(recovery) }
            failedLibraries[dbURL] = nil
        } catch {
            failedLibraries[dbURL] = snapshot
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
                "INSERT INTO library_saved (video_id, path) VALUES (?, ?)", bindings: [.text(id), .text(path)])
        }
        for (id, record) in records {
            try conn.execute(
                "INSERT INTO library_records (video_id, payload) VALUES (?, ?)",
                bindings: [.text(id), .blob(try encoder.encode(record))])
        }
        for (id, collection) in collections {
            try conn.execute(
                "INSERT INTO library_collections (collection_id, payload) VALUES (?, ?)",
                bindings: [.text(id), .blob(try encoder.encode(collection))])
        }
    }
}
