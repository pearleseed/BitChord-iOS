import BitChordCore
import Foundation
import os

extension ReplayListeningStats {

    // MARK: Backup

    /// Charts tolerate partial reads. A backup must account for every local month.
    public func exportAll() throws -> [ReplayStoredBucket] {
        try mutationLock.withLock {
            try recoverIfNeeded()
            try checkDatabaseAvailability()
            flush()
            return try ioQueue.sync {
                var keys = try state.withLock { state in
                    guard state.dirty.isEmpty else { throw BackupRestoreError.incompleteHistory }
                    return Set(state.knownMonths.map(\.key)).union(state.open.keys)
                }
                if let db = openDatabase() {
                    keys.formUnion(try db.query("SELECT month_key FROM replay_months") { $0.string(0) ?? "" })
                }
                for name in try store.fileNames() {
                    guard let month = ReplayMonth(fileName: name) else { continue }
                    let attrs = try store.url(for: name).resourceValues(forKeys: [.isRegularFileKey])
                    if attrs.isRegularFile == true { keys.insert(month.key) }
                }
                return try keys.sorted().map { key in
                    guard ReplayMonth(key: key)?.key == key, let bucket = try load(key) else {
                        throw BackupRestoreError.incompleteHistory
                    }
                    return bucket
                }
            }
        }
    }

    func pushSnapshot() throws -> (buckets: [ReplayStoredBucket], removed: Set<String>) {
        try mutationLock.withLock {
            (try exportAll(), try replacedMonths())
        }
    }

    static let recoveryName = "restore-recovery.json"
    private static let replacedName = "replaced-months.json"

    struct Recovery: Codable, Equatable {
        let listening: [ReplayStoredBucket]
        let replaced: Set<String>
    }

    private func replacedMonths() throws -> Set<String> {
        try store.load(Set<String>.self, from: Self.replacedName) ?? []
    }

    /// A JSON-only store is valid. An existing SQLite file that cannot be opened
    /// must never be mistaken for an empty JSON-only store.
    private func checkDatabaseAvailability() throws {
        if openDatabase() == nil, store.exists(Self.databaseFileName) {
            let url = store.url(for: Self.databaseFileName)
            guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw BackupRestoreError.incompleteHistory
            }
        }
    }

    /// Called under mutationLock on first use after launch and after failed rollback.
    /// No new plays reach the partially restored store while recovery is pending.
    func recoverIfNeeded() throws {
        guard state.withLock({ $0.recoveryPending }) else { return }
        do {
            if let original = try store.load(Recovery.self, from: Self.recoveryName) {
                try checkDatabaseAvailability()
                try replace(original.listening, restoring: original.replaced)
                try store.remove(Self.recoveryName)
            }
        } catch {
            throw BackupRestoreError.rollbackFailed
        }
        let pending = state.withLock { state in
            state.recoveryPending = false
            defer { state.pendingSamples.removeAll() }
            return state.pendingSamples
        }
        for sample in pending {
            replayRecord(sample.song, playedMs: sample.milliseconds, countsAsPlay: sample.counts, at: sample.date)
        }
    }

    /// Leave a verified copy on disk if even rollback fails. A subsequent sync must
    /// never publish a half-applied restore.
    func withRecovery<T>(expectedLocal: [ReplayStoredBucket]? = nil, _ apply: ([ReplayStoredBucket]) throws -> T) throws
        -> T
    {
        try mutationLock.withLock {
            let staged = try exportAll()
            if let expectedLocal, expectedLocal != staged { throw BackupRestoreError.incompleteHistory }
            let original = Recovery(listening: staged, replaced: try replacedMonths())
            try store.save(original, to: Self.recoveryName)
            do {
                guard try store.load(Recovery.self, from: Self.recoveryName) == original else {
                    throw BackupRestoreError.incompleteHistory
                }
                let result = try apply(staged)
                try store.remove(Self.recoveryName)
                return result
            } catch {
                do {
                    try replace(staged, restoring: original.replaced)
                    try store.remove(Self.recoveryName)
                } catch {
                    state.withLock { $0.recoveryPending = true }
                    throw BackupRestoreError.rollbackFailed
                }
                throw error
            }
        }
    }

    /// Replaces everything held with `buckets`.
    ///
    /// A replace rather than a merge, and deliberately so: an import is a restore onto a new
    /// device, and two copies of the same month added together would silently double every number
    /// on the page with no way to tell afterwards.
    ///
    /// Throws on the first month it cannot write, so a restore that fell short says so instead of
    /// reporting success.
    public func importAll(_ buckets: [ReplayStoredBucket]) throws {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        try replace(buckets, restoring: nil)
    }

    private func replace(_ buckets: [ReplayStoredBucket], restoring prior: Set<String>?) throws {
        try checkDatabaseAvailability()
        try ioQueue.sync {
            let encoder = JSONEncoder()
            var encoded: [(String, Data)] = []
            var importedMonths: Set<ReplayMonth> = []
            for bucket in buckets {
                guard let parsedMonth = ReplayMonth(key: bucket.month), parsedMonth.key == bucket.month,
                    importedMonths.insert(parsedMonth).inserted
                else { throw BackupRestoreError.notValidated }
                let data = try encoder.encode(bucket)
                encoded.append((bucket.month, data))
            }
            // Preserve explicit removals across restarts. Only omit these from the
            // next manifest, leaving physical deletion to the retention policy.
            var replaced = try prior ?? replacedMonths()
            if prior == nil {
                let known = state.withLock { $0.knownMonths }
                replaced.formUnion(known.subtracting(importedMonths).map(\.key))
                replaced.subtract(importedMonths.map(\.key))
            }
            try writeReplacement(buckets, encoded: encoded)
            if !replaced.isEmpty || store.exists(Self.replacedName) {
                try store.save(replaced, to: Self.replacedName)
            }
            let finalImportedMonths = importedMonths
            state.withLock { state in
                state.open.removeAll()
                state.dirty.removeAll()
                state.knownMonths = finalImportedMonths
                state.knownMonthsLoaded = true
                state.offsetYearsMigrated = true
                state.version += 1
                state.cached = nil
            }
        }
    }

    private func writeReplacement(_ buckets: [ReplayStoredBucket], encoded: [(String, Data)]) throws {
        let nowSec = Date().timeIntervalSince1970
        var written: Set<String> = []
        if let db = openDatabase() {
            try db.transaction { conn in
                try conn.execute("DELETE FROM replay_months")
                for (monthKey, payload) in encoded {
                    try conn.execute(
                        """
                        INSERT OR REPLACE INTO replay_months (month_key, payload, updated_at)
                        VALUES (?, ?, ?)
                        """,
                        bindings: [.text(monthKey), .blob(payload), .real(nowSec)]
                    )
                }
            }
        } else {
            for bucket in buckets {
                let name = "\(bucket.month).json"
                try store.save(bucket, to: name)
                written.insert(name)
            }
        }
        // Only remove superseded months. The fallback files are the live store without SQLite.
        for name in try store.fileNames() where ReplayMonth(fileName: name) != nil && !written.contains(name) {
            let attributes = try store.url(for: name).resourceValues(forKeys: [.isRegularFileKey])
            guard attributes.isRegularFile == true else { continue }
            try store.remove(name)
        }
    }
}
