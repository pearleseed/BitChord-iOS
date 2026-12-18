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
        #expect(reloaded.exportAll() == [replacement])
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
        try db.execute("ALTER TABLE unavailable RENAME TO replay_months")
        #expect(try stats.load(bucket.month) == bucket)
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
