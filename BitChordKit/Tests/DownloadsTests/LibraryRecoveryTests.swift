import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Downloads

@MainActor
final class LibraryRecoveryTests: XCTestCase {
    func testIncompleteIndexNeverOverwritesExistingRows() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        let store = harness.library.store
        let db = try SQLiteSyncDatabase(url: store.records.url(for: DownloadLibrary.databaseFileName))
        try db.execute("INSERT INTO library_saved VALUES ('old', 'Tracks/old.mp3')")
        try db.execute("ALTER TABLE library_saved RENAME TO unavailable")
        let library = DownloadLibrary(store: store)
        try db.execute("ALTER TABLE unavailable RENAME TO library_saved")
        library.saved["new"] = "Tracks/new.mp3"
        library.persist()
        await library.flushPersistence()
        let reopened = DownloadLibrary(store: store)
        XCTAssertEqual(reopened.saved, ["old": "Tracks/old.mp3", "new": "Tracks/new.mp3"])
    }

    func testMalformedPayloadIsNeverErasedByAnotherSave() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        let store = harness.library.store
        let db = try SQLiteSyncDatabase(url: store.records.url(for: DownloadLibrary.databaseFileName))
        try db.execute("INSERT INTO library_records VALUES ('bad', X'01')")
        let library = DownloadLibrary(store: store)
        library.saved["new"] = "Tracks/new.mp3"
        library.persist()
        await library.flushPersistence()
        XCTAssertEqual(try db.query("SELECT video_id FROM library_records") { $0.string(0) }, ["bad"])
    }
}

extension LibraryRecoveryTests {
    func testWriteFailureCanBeRetriedAfterRepair() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        let library = harness.library
        let db = try SQLiteSyncDatabase(url: library.store.records.url(for: DownloadLibrary.databaseFileName))
        try db.execute("CREATE TRIGGER blocked BEFORE INSERT ON library_saved BEGIN SELECT RAISE(ABORT, 'full'); END")
        library.saved["retry"] = "Tracks/retry.m4a"
        library.persist()
        let failed = await library.flushPersistence()
        XCTAssertFalse(failed)
        try db.execute("DROP TRIGGER blocked")
        let recovered = await library.flushPersistence()
        XCTAssertTrue(recovered)
        XCTAssertEqual(DownloadLibrary(store: library.store).saved, library.saved)
    }

    func testUnavailableIndexPreventsUntrackedDownload() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        let store = harness.library.store
        let db = try SQLiteSyncDatabase(url: store.records.url(for: DownloadLibrary.databaseFileName))
        try db.execute("ALTER TABLE library_saved RENAME TO unavailable")
        let reopened = DownloadHarness(root: store.root)
        reopened.serveYouTube(pattern(500))
        reopened.manager.enqueue(song("blocked"))
        await reopened.manager.waitUntilIdle()
        XCTAssertTrue(reopened.resolver.requests.isEmpty)
    }
}

extension LibraryRecoveryTests {
    func testFailedWriteSurvivesRestartAndCleanup() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        let store = harness.library.store
        let db = try SQLiteSyncDatabase(url: store.records.url(for: DownloadLibrary.databaseFileName))
        try db.execute("CREATE TRIGGER blocked BEFORE INSERT ON library_saved BEGIN SELECT RAISE(ABORT, 'full'); END")
        harness.serveYouTube(pattern(500))
        harness.manager.enqueue(song("pending"))
        await harness.manager.waitUntilIdle()
        let file = try XCTUnwrap(harness.library.savedFileURL(for: "pending"))
        await harness.library.flushPersistence()
        harness.terminate()
        try db.execute("DROP TRIGGER blocked")
        harness.launch()
        XCTAssertEqual(harness.library.savedFileURL(for: "pending"), file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
}

extension LibraryRecoveryTests {
    func testDeferredCollectionEditsRespectOrderAndOwnership() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        let store = harness.library.store
        for id in ["kept", "removed"] {
            harness.library.rememberCollection(
                DownloadTarget(id: id, title: id, thumbnailUrl: "cover", playlist: true, profileKey: "owner"),
                songs: [song("one"), song("two")])
        }
        await harness.library.flushPersistence()
        let db = try SQLiteSyncDatabase(url: store.records.url(for: DownloadLibrary.databaseFileName))
        try db.execute("ALTER TABLE library_records RENAME TO unavailable")
        let library = DownloadLibrary(store: store)
        library.rememberCollection(DownloadTarget(id: "kept", title: "new", playlist: true), songs: [song("three")])
        library.reconcileCollection(id: "kept", videoIds: ["three", "one"])
        library.forgetCollection("removed")
        try db.execute("ALTER TABLE unavailable RENAME TO library_records")
        await library.flushPersistence()
        let reopened = DownloadLibrary(store: store)
        XCTAssertNil(reopened.collections["removed"])
        let kept = try XCTUnwrap(reopened.collections["kept"])
        XCTAssertEqual(kept.videoIds, ["three", "one"])
        XCTAssertEqual(kept.profileKey, "owner")
        XCTAssertEqual(kept.thumbnailUrl, "cover")
    }
}
