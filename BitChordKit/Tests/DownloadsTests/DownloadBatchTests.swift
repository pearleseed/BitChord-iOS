import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Downloads

@MainActor
final class DownloadBatchTests: XCTestCase {
    func testOneQueueSnapshotPerBatchAndStableRestart() async throws {
        for count in [0, 1, 100, 1_000] {
            let harness = DownloadHarness(root: try makeTemporaryDirectory(), network: .cellular)
            harness.settings.wifiOnlyDownloads = true
            let tracks = (0..<count).map { song("id-\($0)") }
            let ids = tracks.map(\.videoId)
            var snapshots: [Int] = []
            #if DEBUG
                harness.manager.onQueueSnapshot = { snapshots.append($0) }
            #endif
            let result = harness.manager.download(tracks + tracks)
            XCTAssertEqual(result.queued, count)
            XCTAssertEqual(harness.manager.download(tracks).alreadyQueued, count)
            #if DEBUG
                XCTAssertEqual(snapshots.count, count == 0 ? 0 : 1)
                XCTAssertEqual(snapshots.reduce(0, +), count)
            #endif
            await harness.manager.flushPersistence()
            harness.terminate()
            harness.launch()
            XCTAssertEqual(harness.manager.pending.map { $0.song.videoId }, ids)
            XCTAssertEqual(harness.manager.session.state.items.map(\.videoId), ids)
            harness.terminate()
        }
    }

    func testOneRowChangeDoesNotRewriteOtherRows() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        let library = harness.library
        library.saved = ["a": "Tracks/a", "b": "Tracks/b"]
        library.persist()
        await library.flushPersistence()
        let db = try SQLiteSyncDatabase(url: library.store.records.url(for: DownloadLibrary.databaseFileName))
        try db.execute("CREATE TABLE edits (id TEXT)")
        try db.execute(
            "CREATE TRIGGER removed AFTER DELETE ON library_saved BEGIN INSERT INTO edits VALUES (OLD.video_id); END")
        try db.execute(
            "CREATE TRIGGER added AFTER INSERT ON library_saved BEGIN INSERT INTO edits VALUES (NEW.video_id); END")
        library.saved["b"] = nil
        library.saved["c"] = "Tracks/c"
        library.persist()
        await library.flushPersistence()
        XCTAssertEqual(try db.query("SELECT id FROM edits ORDER BY id") { $0.string(0) }, ["b", "c"])
        XCTAssertEqual(DownloadLibrary(store: library.store).saved, library.saved)
    }
}

extension DownloadBatchTests {
    func testLargeIndexChangesAndCoalescedEditsSurviveReopen() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        let library = harness.library
        for count in [100, 1_000, 10_000] {
            library.saved = Dictionary(uniqueKeysWithValues: (0..<count).map { ("id-\($0)", "Tracks/\($0)") })
            library.persist()
            await library.flushPersistence()
            let db = try SQLiteSyncDatabase(url: library.store.records.url(for: DownloadLibrary.databaseFileName))
            try db.execute("CREATE TABLE IF NOT EXISTS changes_log (id TEXT)")
            try db.execute("DELETE FROM changes_log")
            try db.execute(
                "CREATE TRIGGER IF NOT EXISTS log_change AFTER INSERT ON library_saved BEGIN INSERT INTO changes_log VALUES (NEW.video_id); END"
            )
            let track = song("id-0")
            let file = library.store.tracksDirectory.appending(path: "updated")
            library.remember(asked: track, fetched: track, file: file)
            library.rememberCollection(DownloadTarget(id: "list", title: "List-\(count)"), songs: [track])
            await library.flushPersistence()
            XCTAssertEqual(try db.query("SELECT id FROM changes_log") { $0.string(0) }, ["id-0"])
            var seed = UInt64(count)
            for step in 0..<40 {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1
                let key = "id-\(seed % UInt64(count))"
                library.saved[key] = step.isMultiple(of: 3) ? nil : "Tracks/updated-\(step)"
                library.persist()
                if step.isMultiple(of: 10) { await Task.yield() }
            }
            let success = await library.flushPersistence()
            XCTAssertTrue(success)
            let reopened = DownloadLibrary(store: library.store)
            XCTAssertEqual(reopened.saved, library.saved)
            XCTAssertEqual(reopened.records, library.records)
            XCTAssertEqual(reopened.collections, library.collections)
        }
    }
}

extension DownloadBatchTests {
    func testCancelAndResumeBatchAfterRelaunch() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), network: .cellular, workers: 2)
        harness.settings.wifiOnlyDownloads = true
        harness.serveYouTube(pattern(500))
        harness.manager.download([song("one"), song("two"), song("three")])
        harness.manager.cancel("two")
        await harness.manager.flushPersistence()
        harness.terminate()
        harness.launch()
        XCTAssertEqual(harness.manager.pending.map { $0.song.videoId }, ["one", "three"])
        harness.network.send(.wifi)
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(Set(harness.library.saved.keys), ["one", "three"])
    }
}
