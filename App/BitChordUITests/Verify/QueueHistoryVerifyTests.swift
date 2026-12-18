import XCTest

/// Verifies the queue's "Previously played" history (Android v1.8.1, kushagrasinghx/BitChord#167),
/// driven the way a user does it, with a screenshot per step. Run it from the folder that holds
/// `BitChord.xcworkspace`:
/// `xcodebuild test -workspace BitChord.xcworkspace -scheme BitChord -testPlan BitChordE2E
/// -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:BitChordUITests/QueueHistoryVerifyTests`.
/// The history builds from what the drive plays: two songs, so a skip leaves one played row.
/// Streaming on a simulator sometimes never starts; the queue still moves on `next`, so the drive
/// keeps its screenshots either way and a stall shows up in the evidence.
@MainActor
final class QueueHistoryVerifyTests: XCTestCase {
    func testPreviouslyPlayedListedAboveNowPlaying() {
        continueAfterFailure = false
        let app = launchForVerify(["-show_queue_history", "YES"])
        capture(app, "1-launched")

        // Start a multi-track queue. A single search hit depends on autoplay fetching a second song.
        app.tabBars.buttons.element(boundBy: 3).tap()
        let field = app.textFields["search.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "search.field is missing")
        field.typeText("daft punk\n")
        let album = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'browseRow' AND label CONTAINS[c] 'Album'"))
            .firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 30), "no album in the results")
        capture(app, "2-search-results")
        album.tap()
        XCTAssertTrue(app.staticTexts["detail.title"].waitForExistence(timeout: 20))
        let tracks = app.descendants(matching: .any).matching(identifier: "songRow")
        XCTAssertTrue(tracks.element(boundBy: 1).waitForExistence(timeout: 30), "the album needs two tracks")
        tracks.firstMatch.tap()
        let skipped = app.descendants(matching: .any)
            .matching(identifier: "miniPlayer.title").firstMatch
        XCTAssertTrue(skipped.waitForExistence(timeout: 30), "no mini player after tapping a song (see 3-playing)")
        let firstTitle = skipped.label
        capture(app, "3-playing")

        // Down the queue once, so the tapped song sits above Now playing.
        app.descendants(matching: .any).matching(identifier: "miniPlayer").firstMatch.tap()
        XCTAssertTrue(
            app.descendants(matching: .any).matching(identifier: "screen.nowPlaying").firstMatch.waitForExistence(
                timeout: 15), "Now Playing did not open")
        app.buttons["nowPlaying.next"].tap()
        capture(app, "4-now-playing-after-next")
        XCTAssertTrue(app.buttons["nowPlaying.queue"].waitForExistence(timeout: 10), "no queue button on Now Playing")

        app.buttons["nowPlaying.queue"].tap()
        let panel = app.descendants(matching: .any).matching(identifier: "nowPlaying.queuePanel").firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "the queue panel did not open")
        // The list starts on Now playing, so earlier rows can be outside the accessibility tree.
        let history = app.staticTexts["Previously played"]
        if !history.isHittable { panel.swipeDown() }
        XCTAssertTrue(
            history.waitForExistence(timeout: 10),
            "no Previously played heading with the setting on (see 8-queue-history-on)")
        let nowPlayingRow = app.descendants(matching: .any).matching(identifier: "queue.nowPlaying").firstMatch
        XCTAssertTrue(nowPlayingRow.exists, "Now playing is missing beside the history")
        XCTAssertLessThan(history.frame.minY, nowPlayingRow.frame.minY, "the history is not above Now playing")
        capture(app, "8-queue-history-on")

        let previous = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == 'queue.row' AND label CONTAINS %@", firstTitle))
            .firstMatch
        XCTAssertTrue(previous.exists, "the skipped song is missing from history")
        XCTAssertLessThan(previous.frame.minY, nowPlayingRow.frame.minY)
        XCTAssertTrue(
            history.isHittable, "the Previously played heading is not reachable by scrolling up (see 9-history-reached)"
        )
        capture(app, "9-history-reached")

        let clear = app.buttons["queue.clearHistory"]
        XCTAssertTrue(clear.isHittable)
        let playingTitle = nowPlayingRow.label
        clear.tap()
        XCTAssertTrue(history.waitForNonExistence(timeout: 5))
        XCTAssertTrue(nowPlayingRow.exists)
        XCTAssertEqual(nowPlayingRow.label, playingTitle)
    }
}
