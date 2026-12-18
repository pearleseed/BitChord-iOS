import BitChordTestSupport
import Foundation
import Testing

@testable import BitChordCore

@Suite("SQLite Database Infrastructure")
struct SQLiteDatabaseTests {
    private static let initialSchema = """
        CREATE TABLE artists (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL
        );
        CREATE TABLE albums (
            id INTEGER PRIMARY KEY,
            artist_id INTEGER NOT NULL REFERENCES artists(id) ON DELETE RESTRICT,
            title TEXT NOT NULL,
            rating REAL,
            artwork BLOB
        );
        """

    @Test
    func actorDatabaseEnforcesWALForeignKeysAndValueBindings() async throws {
        let dir = try TemporaryDirectory(prefix: "SQLiteActor")
        defer { dir.remove() }
        let dbURL = dir.url.appending(path: "test.sqlite3")
        let db = try SQLiteDatabase(url: dbURL, excludeFromBackup: true, migrations: [Self.initialSchema])

        #expect(try await db.query("PRAGMA journal_mode;") { $0.string(0)?.lowercased() } == ["wal"])
        #expect(try await db.query("PRAGMA foreign_keys;") { $0.int(0) } == [1])
        #expect(try await db.query("PRAGMA user_version;") { $0.int(0) } == [1])
        #expect(try dbURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        let payload = Data([0xDE, 0xAD, 0xBE, 0xEF])
        try await db.transaction { conn in
            try conn.execute(
                "INSERT INTO artists (id, name) VALUES (?, ?);", bindings: [.integer(1), .text("Artist One")]
            )
            try conn.execute(
                "INSERT INTO albums (id, artist_id, title, rating, artwork) VALUES (?, ?, ?, ?, ?);",
                bindings: [.integer(10), .integer(1), .text("Record"), .real(4.75), .blob(payload)]
            )
            try conn.execute(
                "INSERT INTO albums (id, artist_id, title, rating, artwork) VALUES (?, ?, ?, ?, ?);",
                bindings: [.integer(11), .integer(1), .text("Nullables"), .null, .null]
            )
        }

        let rows = try await db.query("SELECT id, title, rating, artwork FROM albums ORDER BY id;") {
            (title: $0.string(1), ratingNull: $0.isNull(2), rating: $0.double(2), artwork: $0.data(3))
        }
        #expect(rows.count == 2)
        #expect(rows[0].title == "Record" && abs(rows[0].rating - 4.75) < 1e-6 && rows[0].artwork == payload)
        #expect(rows[1].ratingNull && rows[1].artwork.isEmpty)
    }

    @Test
    func actorDatabaseRollsBackFailedTransactionsAndMigratesSchemas() async throws {
        let dir = try TemporaryDirectory(prefix: "SQLiteActorMigrate")
        defer { dir.remove() }
        let dbURL = dir.url.appending(path: "migrate.sqlite3")
        let db = try SQLiteDatabase(url: dbURL, migrations: [Self.initialSchema])

        try await db.transaction { conn in
            try conn.execute(
                "INSERT INTO artists (id, name) VALUES (?, ?);", bindings: [.integer(1), .text("Artist One")]
            )
            try conn.execute(
                "INSERT INTO albums (id, artist_id, title) VALUES (?, ?, ?);",
                bindings: [.integer(10), .integer(1), .text("Record")]
            )
        }

        await #expect(throws: Error.self) {
            try await db.transaction { conn in
                try conn.execute(
                    "INSERT INTO artists (id, name) VALUES (?, ?);", bindings: [.integer(2), .text("Transient")]
                )
                try conn.execute("DELETE FROM artists WHERE id = 1;")
            }
        }
        #expect(try await db.query("SELECT name FROM artists;") { $0.string(0) ?? "" } == ["Artist One"])
        await db.checkpoint()

        let migration2 = "ALTER TABLE artists ADD COLUMN note TEXT NOT NULL DEFAULT 'legacy';"
        let reopened = try SQLiteDatabase(url: dbURL, migrations: [Self.initialSchema, migration2])
        #expect(try await reopened.query("PRAGMA user_version;") { $0.int(0) } == [2])
        let notes = try await reopened.query("SELECT name, note FROM artists;") {
            "\($0.string(0) ?? ""):\($0.string(1) ?? "")"
        }
        #expect(notes == ["Artist One:legacy"])
    }

    @Test
    func syncDatabaseHandlesTransactionsAndErrorsCleanly() throws {
        let dir = try TemporaryDirectory(prefix: "SQLiteSync")
        defer { dir.remove() }
        let dbURL = dir.url.appending(path: "sync.sqlite3")
        let db = try SQLiteSyncDatabase(
            url: dbURL,
            migrations: ["CREATE TABLE items (key TEXT PRIMARY KEY, count INTEGER NOT NULL);"]
        )
        try db.execute("INSERT INTO items (key, count) VALUES (?, ?);", bindings: [.text("a"), .integer(3)])

        struct SentinelError: Error {}
        #expect(throws: SentinelError.self) {
            try db.transaction { conn in
                try conn.execute("UPDATE items SET count = 99 WHERE key = 'a';")
                throw SentinelError()
            }
        }

        let count = try db.query("SELECT count FROM items WHERE key = ?;", bindings: [.text("a")]) { $0.int(0) }
        #expect(count == [3])
        db.checkpoint()
    }
}
