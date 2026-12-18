import BitChordCore
import Foundation
import os

extension ReplayListeningStats {

    // MARK: Backup

    /// Every bucket, for `ReplayBackup`.
    public func exportAll() -> [ReplayStoredBucket] {
        flush()
        return months().compactMap { read($0.key) }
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
        try ioQueue.sync {
            let encoder = JSONEncoder()
            let nowSec = Date().timeIntervalSince1970
            var encoded: [(String, Data)] = []
            var importedMonths: Set<ReplayMonth> = []
            for bucket in buckets {
                guard let parsedMonth = ReplayMonth(key: bucket.month) else { continue }
                let data = try encoder.encode(bucket)
                encoded.append((bucket.month, data))
                importedMonths.insert(parsedMonth)
            }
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
                for bucket in buckets where ReplayMonth(key: bucket.month) != nil {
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
}
