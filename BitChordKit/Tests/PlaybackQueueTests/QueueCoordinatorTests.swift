import BitChordCore
import XCTest

@testable import PlaybackQueue

/// Ports QueueCoordinatorTest: how the two-tier queue is built, extended, jumped through and pruned.
/// The Kotlin tests that drove a fake Media3 player run here against the pure functions and against
/// ``PlaybackQueueController``, which applies them.
final class QueueCoordinatorTests: XCTestCase {

    private let abbeyRoad = QueueSource(title: "Abbey Road", type: .browse, id: "album-id")

}

extension QueueCoordinatorTests {

    // MARK: asQueueEntry

    func testAsQueueEntryGeneratesAUniqueEntryIdWhenMissing() {
        let entry = testSong("song1").asQueueEntry(.userQueue)
        XCTAssertNotNil(entry.queueEntryId)
        XCTAssertEqual(entry.queueTier, .userQueue)
        XCTAssertNotEqual(testSong("song1").asQueueEntry(.userQueue).queueEntryId, entry.queueEntryId)
    }

    func testAsQueueEntryPreservesAnExistingEntryId() {
        let entry = testSong("song1", entryId: "entry-123").asQueueEntry(.context)
        XCTAssertEqual(entry.queueEntryId, "entry-123")
        XCTAssertEqual(entry.queueTier, .context)
    }

    // MARK: buildContextQueue

    func testContextQueueKeepsOrderPutsUserQueueBehindSelectedAndStartsAtIt() {
        let userQ1 = testSong("u1", tier: .userQueue, entryId: "entry-u1")
        let userQ2 = testSong("u2", tier: .userQueue, entryId: "entry-u2")
        let current = [testSong("now"), userQ1, userQ2, testSong("old-auto", tier: .autoplay)]

        let result = QueueCoordinator.buildContextQueue(
            currentTimeline: current,
            currentIndex: 0,
            newContextSongs: [testSong("album-1"), testSong("album-2"), testSong("album-3")],
            selectedIndex: 1,
            contextSource: abbeyRoad
        )

        XCTAssertEqual(result.startIndex, 1)
        XCTAssertEqual(result.timeline.map(\.videoId), ["album-1", "album-2", "u1", "u2", "album-3"])
        for index in [0, 1, 4] {
            XCTAssertEqual(result.timeline[index].queueTier, .context)
            XCTAssertEqual(result.timeline[index].playbackSource, "Abbey Road")
            XCTAssertEqual(result.timeline[index].playbackSourceType, .browse)
            XCTAssertEqual(result.timeline[index].playbackSourceId, "album-id")
            XCTAssertNotNil(result.timeline[index].queueEntryId)
        }
        XCTAssertEqual(result.timeline[2].queueEntryId, "entry-u1")
        XCTAssertEqual(result.timeline[2].queueTier, .userQueue)
        XCTAssertEqual(result.timeline[3].queueEntryId, "entry-u2")
        XCTAssertEqual(result.timeline[3].queueTier, .userQueue)
    }

    func testContextQueueFromTheFirstTrackHasNoPrecedingContext() {
        let result = QueueCoordinator.buildContextQueue(
            currentTimeline: [testSong("now"), testSong("u1", tier: .userQueue, entryId: "entry-u1")],
            currentIndex: 0,
            newContextSongs: [testSong("album-1"), testSong("album-2"), testSong("album-3")],
            selectedIndex: 0,
            contextSource: abbeyRoad
        )
        XCTAssertEqual(result.startIndex, 0)
        XCTAssertEqual(result.timeline.map(\.videoId), ["album-1", "u1", "album-2", "album-3"])
    }

    func testContextQueueFromTheLastTrackHasNoFollowingContext() {
        let result = QueueCoordinator.buildContextQueue(
            currentTimeline: [testSong("now"), testSong("u1", tier: .userQueue, entryId: "entry-u1")],
            currentIndex: 0,
            newContextSongs: [testSong("album-1"), testSong("album-2"), testSong("album-3")],
            selectedIndex: 2,
            contextSource: abbeyRoad
        )
        XCTAssertEqual(result.startIndex, 2)
        XCTAssertEqual(result.timeline.map(\.videoId), ["album-1", "album-2", "album-3", "u1"])
    }

    func testContextQueueWithNoUserQueueKeepsTheExactContextOrder() {
        let result = QueueCoordinator.buildContextQueue(
            currentTimeline: [testSong("now")],
            currentIndex: 0,
            newContextSongs: [testSong("album-1"), testSong("album-2"), testSong("album-3")],
            selectedIndex: 1,
            contextSource: abbeyRoad
        )
        XCTAssertEqual(result.startIndex, 1)
        XCTAssertEqual(result.timeline.map(\.videoId), ["album-1", "album-2", "album-3"])
    }

    func testContextQueueHandlesAnEmptyContextAndOutOfRangeSelections() {
        let empty = QueueCoordinator.buildContextQueue(
            currentTimeline: [], currentIndex: -1, newContextSongs: [], selectedIndex: 0,
            contextSource: QueueSource(title: "Empty", type: .browse)
        )
        XCTAssertEqual(empty.startIndex, 0)
        XCTAssertEqual(empty.timeline, [])

        let album = [testSong("album-1"), testSong("album-2")]
        let underflow = QueueCoordinator.buildContextQueue(
            currentTimeline: [], currentIndex: -1, newContextSongs: album, selectedIndex: -10,
            contextSource: QueueSource(title: "Test", type: .browse)
        )
        XCTAssertEqual(underflow.startIndex, 0)
        XCTAssertEqual(underflow.timeline[0].videoId, "album-1")

        let overflow = QueueCoordinator.buildContextQueue(
            currentTimeline: [], currentIndex: -1, newContextSongs: album, selectedIndex: 50,
            contextSource: QueueSource(title: "Test", type: .browse)
        )
        XCTAssertEqual(overflow.startIndex, 1)
        XCTAssertEqual(overflow.timeline[1].videoId, "album-2")
    }

    func testContextQueueDropsUserQueueAlreadyBehindThePlayhead() {
        // Only what is still to come is preserved; a user-queued track already played is history.
        let result = QueueCoordinator.buildContextQueue(
            currentTimeline: [testSong("u0", tier: .userQueue), testSong("now"), testSong("u1", tier: .userQueue)],
            currentIndex: 1,
            newContextSongs: [testSong("album-1")],
            selectedIndex: 0,
            contextSource: abbeyRoad
        )
        XCTAssertEqual(result.timeline.map(\.videoId), ["album-1", "u1"])
    }

    // MARK: buildOneOffQueue

    func testOneOffQueueKeepsUpcomingUserQueueBehindTheTappedSong() {
        let result = QueueCoordinator.buildOneOffQueue(
            currentTimeline: [
                testSong("now"), testSong("u1", tier: .userQueue, entryId: "entry-u1"),
                testSong("old-auto", tier: .autoplay)
            ],
            currentIndex: 0,
            tappedSong: testSong("search-song"),
            source: QueueSource(title: "Search", type: .search)
        )
        XCTAssertEqual(result.map(\.videoId), ["search-song", "u1"])
        XCTAssertEqual(result[0].queueTier, .context)
        XCTAssertEqual(result[0].playbackSource, "Search")
        XCTAssertEqual(result[0].playbackSourceType, .search)
        XCTAssertEqual(result[1].queueEntryId, "entry-u1")
        XCTAssertEqual(result[1].queueTier, .userQueue)
    }

    // MARK: findUserQueueInsertionIndex

    func testPlayNextInsertsRightAfterTheCurrentEntry() {
        let timeline = [testSong("song0"), testSong("u1", tier: .userQueue), testSong("c1")]
        XCTAssertEqual(
            QueueCoordinator.findUserQueueInsertionIndex(timeline: timeline, currentIndex: 0, isNext: true), 1)
    }

    func testAddToQueueInsertsAfterTheLastUserQueueEntry() {
        let timeline = [
            testSong("song0"), testSong("u1", tier: .userQueue), testSong("u2", tier: .userQueue),
            testSong("c1"), testSong("a1", tier: .autoplay)
        ]
        XCTAssertEqual(
            QueueCoordinator.findUserQueueInsertionIndex(timeline: timeline, currentIndex: 0, isNext: false), 3)
    }

    func testAddToQueueWithNoUserQueueInsertsAheadOfContext() {
        let timeline = [testSong("song0"), testSong("c1"), testSong("c2")]
        XCTAssertEqual(
            QueueCoordinator.findUserQueueInsertionIndex(timeline: timeline, currentIndex: 0, isNext: false), 1)
    }

    func testInsertionIntoAnEmptyOrFullyUserQueuedTimeline() {
        XCTAssertEqual(QueueCoordinator.findUserQueueInsertionIndex(timeline: [], currentIndex: 0, isNext: false), 0)
        let allUser = [testSong("now"), testSong("u1", tier: .userQueue)]
        XCTAssertEqual(
            QueueCoordinator.findUserQueueInsertionIndex(timeline: allUser, currentIndex: 0, isNext: false), 2)
    }

    // MARK: clearing and consuming the user queue

    @MainActor
    func testClearUserQueueRemovesOnlyUpcomingUserQueueEntries() {
        let songs = [
            testSong("playing"), testSong("u1", tier: .userQueue), testSong("u2", tier: .userQueue),
            testSong("c1"), testSong("a1", tier: .autoplay)
        ]
        XCTAssertEqual(QueueCoordinator.userQueueIndicesToClear(timeline: songs, currentIndex: 0), [1, 2])

        let controller = PlaybackQueueController(settings: makeSettings())
        controller.setItems(songs, startIndex: 0)
        XCTAssertEqual(controller.clearUserQueue(), .done)
        XCTAssertEqual(controller.state.ids, ["playing", "c1", "a1"])
    }

    @MainActor
    func testConsumePlayedUserQueuePrunesItOnEnteringContext() {
        let songs = [testSong("u1", tier: .userQueue), testSong("u2", tier: .userQueue), testSong("c1"), testSong("c2")]
        XCTAssertEqual(QueueCoordinator.playedUserQueueIndices(timeline: songs, currentIndex: 2), [0, 1])
        XCTAssertEqual(
            QueueCoordinator.playedUserQueueIndices(timeline: songs, currentIndex: 1), [], "still inside the user queue"
        )
        XCTAssertEqual(QueueCoordinator.playedUserQueueIndices(timeline: songs, currentIndex: 0), [])

        // The controller applies it on every transition.
        let controller = PlaybackQueueController(settings: makeSettings())
        controller.setItems(songs, startIndex: 0)
        controller.trackDidFinish()
        XCTAssertEqual(controller.state.ids, ["u1", "u2", "c1", "c2"])
        controller.trackDidFinish()
        XCTAssertEqual(controller.state.ids, ["c1", "c2"])
        XCTAssertEqual(controller.state.currentSong?.videoId, "c1")
        XCTAssertEqual(controller.state.currentIndex, 0)
    }
}
