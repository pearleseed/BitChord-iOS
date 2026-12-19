import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import Replay

@Suite("Replay SQLite Migrations")
struct ReplaySQLiteMigrationTests {
    @Test(arguments: [true, false])
    func restorePreservesImportedMonthsAndUnrelatedFiles(sqliteAvailable: Bool) throws {
        let dir = try TemporaryDirectory(prefix: "ReplayImport")
        defer { dir.remove() }
        let store = JSONFileStore(directory: dir.url)
        if !sqliteAvailable {
            try FileManager.default.createDirectory(
                at: store.url(for: ReplayListeningStats.databaseFileName), withIntermediateDirectories: true)
        }
        let folder = store.url(for: "2025-12.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try store.save(["value": 1], to: "preferences.json")
        try store.save(ReplayStoredBucket(month: "2026-01"), to: "2026-01.json")
        let replacement = ReplayStoredBucket(month: "2026-02", days: [2: 123])
        try ReplayListeningStats(store: store).importAll([replacement])
        let reloaded = ReplayListeningStats(store: store)
        #expect(try reloaded.exportAll() == [replacement])
        #expect(FileManager.default.fileExists(atPath: store.url(for: "preferences.json").path))
        #expect(!FileManager.default.fileExists(atPath: store.url(for: "2026-01.json").path))
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test
    func databaseReadFailureIsNotAnEmptyMonth() throws {
        let dir = try TemporaryDirectory(prefix: "ReplayReadError")
        defer { dir.remove() }
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir.url))
        let bucket = ReplayStoredBucket(month: "2026-02", days: [2: 123])
        try stats.importAll([bucket])
        let db = try #require(stats.openDatabase())
        try db.execute("ALTER TABLE replay_months RENAME TO unavailable")
        #expect(throws: (any Error).self) { try stats.load(bucket.month) }
        #expect(throws: (any Error).self) { try stats.exportAll() }
        try db.execute("ALTER TABLE unavailable RENAME TO replay_months")
        #expect(try stats.load(bucket.month) == bucket)
    }

    @Test
    func failedFlushAndWrongIdentityBlockSnapshots() throws {
        let dir = try TemporaryDirectory(prefix: "ReplayStrict")
        defer { dir.remove() }
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir.url), calendar: replayUTCCalendar())
        let db = try #require(stats.openDatabase())
        try db.execute(
            """
            CREATE TRIGGER full BEFORE INSERT ON replay_months BEGIN SELECT RAISE(FAIL, 'full'); END
            """)
        stats.record(replaySong("pending"), playedMs: 123, countsAsPlay: true, at: replayUTCDate(2026, 2, 1, 12))
        #expect(throws: BackupRestoreError.incompleteHistory) { try stats.exportAll() }
        try db.execute("DROP TRIGGER full")
        #expect(try stats.exportAll().first?.tracks.first?.milliseconds == 123)
        try db.execute("UPDATE replay_months SET month_key = '2026-03'")
        let reopened = ReplayListeningStats(store: stats.store)
        #expect(throws: BackupRestoreError.incompleteHistory) { try reopened.exportAll() }
    }

    @Test(arguments: [true, false])
    func interruptedRestoreRecoversBeforeNewPlays(sqlite: Bool) throws {
        let dir = try TemporaryDirectory(prefix: "ReplayInterrupted")
        defer { dir.remove() }
        let store = JSONFileStore(directory: dir.url)
        if !sqlite {
            try FileManager.default.createDirectory(
                at: store.url(for: ReplayListeningStats.databaseFileName), withIntermediateDirectories: true)
        }
        let original = ReplayStoredBucket(month: "2026-02", days: [1: 100])
        let recovery = ReplayListeningStats.Recovery(listening: [original], replaced: [])
        try store.save(recovery, to: ReplayListeningStats.recoveryName)
        try ReplayListeningStats(store: store).importAll([ReplayStoredBucket(month: "2026-03")])
        let restarted = ReplayListeningStats(store: store, calendar: replayUTCCalendar())
        restarted.record(replaySong("after"), playedMs: 50, countsAsPlay: true, at: replayUTCDate(2026, 2, 1, 12))
        restarted.flush()
        let result = try ReplayListeningStats(store: store).exportAll()
        #expect(result.map(\.month) == ["2026-02"])
        #expect(result.first?.days[1] == 150)
        #expect(!store.exists(ReplayListeningStats.recoveryName))
    }

    @Test
    func failedRollbackRetainsRecoveryAndDefersRecording() throws {
        let dir = try TemporaryDirectory(prefix: "ReplayRollback")
        defer { dir.remove() }
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir.url), calendar: replayUTCCalendar())
        let original = ReplayStoredBucket(month: "2026-02", days: [1: 100])
        try stats.importAll([original])
        let db = try #require(stats.openDatabase())
        #expect(throws: BackupRestoreError.rollbackFailed) {
            try stats.withRecovery { _ in
                try stats.importAll([ReplayStoredBucket(month: "2026-03")])
                try db.execute("ALTER TABLE replay_months RENAME TO unavailable")
                throw BackupRestoreError.notValidated
            }
        }
        #expect(
            try stats.store.load(ReplayListeningStats.Recovery.self, from: ReplayListeningStats.recoveryName)?.listening
                == [original])
        stats.record(replaySong("after"), playedMs: 50, countsAsPlay: true, at: replayUTCDate(2026, 2, 1, 12))
        #expect(throws: BackupRestoreError.rollbackFailed) { try stats.exportAll() }
        try db.execute("ALTER TABLE unavailable RENAME TO replay_months")
        #expect(try stats.exportAll().first?.days[1] == 150)
    }

    @Test
    func concurrentPlaybackWaitsForReplacementAndSurvivesRestart() throws {
        let dir = try TemporaryDirectory(prefix: "ReplayConcurrent")
        defer { dir.remove() }
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir.url), calendar: replayUTCCalendar())
        try stats.importAll([ReplayStoredBucket(month: "2026-01")])
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        try stats.withRecovery { _ in
            DispatchQueue.global().async {
                started.signal()
                stats.record(replaySong("new"), playedMs: 50, countsAsPlay: true, at: replayUTCDate(2026, 2, 1, 12))
                finished.signal()
            }
            #expect(started.wait(timeout: .now() + 2) == .success)
            try stats.importAll([ReplayStoredBucket(month: "2026-02", days: [1: 100])])
        }
        #expect(finished.wait(timeout: .now() + 2) == .success)
        stats.flush()
        let snapshot = try ReplayListeningStats(store: stats.store).pushSnapshot()
        #expect(snapshot.buckets.first?.days[1] == 150)
        #expect(snapshot.removed == ["2026-01"])
    }

    private struct LegacyArtistsPayload: Codable {
        var version: Int = 2
        var artists: [ReplayArtistFacts.StoredArtist]
    }

    @Test
    func artistFactsMigratesLegacyJSONIntoSQLiteAndPreservesFacts() throws {
        let dir = try TemporaryDirectory(prefix: "ReplayFactsMigration")
        defer { dir.remove() }

        let store = JSONFileStore(directory: dir.url)
        let now: Int64 = 1_700_000_000_000
        let legacy = LegacyArtistsPayload(artists: [
            ReplayArtistFacts.StoredArtist(
                key: "daft punk",
                genres: ["electronic", "french house"],
                genresAt: now,
                image: "https://example.com/daftpunk.jpg",
                browseId: "UC_daftpunk",
                cardAt: now
            )
        ])
        try store.save(legacy, to: ReplayArtistFacts.fileName)

        let facts = ReplayArtistFacts(store: store, genresEnabled: true, nowMillis: { now })
        facts.load()

        #expect(FileManager.default.fileExists(atPath: store.url(for: ReplayArtistFacts.databaseFileName).path))
        #expect(!FileManager.default.fileExists(atPath: store.url(for: ReplayArtistFacts.fileName).path))
        #expect(
            FileManager.default.fileExists(
                atPath: store.url(for: ReplayArtistFacts.fileName).appendingPathExtension("migrated").path
            )
        )
        #expect(facts.replayImage(for: "Daft Punk") == "https://example.com/daftpunk.jpg")
        #expect(facts.replayBrowseId(for: "Daft Punk") == "UC_daftpunk")
        #expect(facts.replayGenres(for: "Daft Punk") == ["electronic", "french house"])

        // A fresh instance with no legacy JSON reads straight from SQLite.
        let reloaded = ReplayArtistFacts(store: store, genresEnabled: true, nowMillis: { now })
        reloaded.load()
        #expect(reloaded.replayImage(for: "daft punk") == "https://example.com/daftpunk.jpg")
        #expect(reloaded.replayBrowseId(for: "daft punk") == "UC_daftpunk")
        #expect(reloaded.replayGenres(for: "daft punk") == ["electronic", "french house"])
    }

    @Test
    func listeningStatsMigratesLegacyMonthJSONIntoSQLite() throws {
        let dir = try TemporaryDirectory(prefix: "ReplayStatsMigration")
        defer { dir.remove() }

        let store = JSONFileStore(directory: dir.url)
        let bucket = ReplayStoredBucket(
            version: 1,
            month: "2026-03",
            tracks: [
                ReplayTrackEntry(
                    id: "vid1",
                    title: "Veridis Quo",
                    artist: "Daft Punk",
                    album: "Discovery",
                    ms: 180_000,
                    plays: 2,
                    last: 1_774_000_000_000
                )
            ],
            artists: [
                ReplayNameEntry(name: "Daft Punk", ms: 180_000, plays: 2)
            ],
            albums: [
                ReplayNameEntry(name: "Discovery", sub: "Daft Punk", ms: 180_000, plays: 2)
            ],
            days: [14: 180_000]
        )
        try store.save(bucket, to: "2026-03.json")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let fixedToday = Date(timeIntervalSince1970: 1_774_000_000)

        let stats = ReplayListeningStats(store: store, now: { fixedToday }, calendar: calendar)
        let summary = stats.summary(for: .allTime, today: fixedToday)

        #expect(summary.totalMs == 180_000)
        #expect(summary.totalPlays == 2)
        #expect(summary.songs.first?.song.title == "Veridis Quo")
        #expect(FileManager.default.fileExists(atPath: store.url(for: "replay.sqlite3").path))
        #expect(!FileManager.default.fileExists(atPath: store.url(for: "2026-03.json").path))
        #expect(FileManager.default.fileExists(atPath: store.url(for: "2026-03.json.migrated").path))

        // Fresh instance reads migrated totals solely from replay.sqlite3.
        let reloaded = ReplayListeningStats(store: store, now: { fixedToday }, calendar: calendar)
        let reloadedSummary = reloaded.summary(for: .allTime, today: fixedToday)
        #expect(reloadedSummary.totalMs == 180_000)
        #expect(reloadedSummary.totalPlays == 2)
        #expect(reloadedSummary.artists.first?.title == "Daft Punk")
    }
}
