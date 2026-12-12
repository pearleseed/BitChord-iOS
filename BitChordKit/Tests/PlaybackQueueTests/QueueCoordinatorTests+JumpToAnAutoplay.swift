import BitChordCore
import XCTest

@testable import PlaybackQueue

extension QueueCoordinatorTests {

    // MARK: buildJumpQueue

    func testJumpToAnAutoplayTrackKeepsTheUserQueueAndPromotesTheTargetToContext() throws {
        let timeline = [
            testSong("now"),
            testSong("u1", tier: .userQueue, entryId: "entry-u1"),
            testSong("u2", tier: .userQueue, entryId: "entry-u2"),
            testSong("c1"),
            testSong("a1", tier: .autoplay),
            testSong("a2", tier: .autoplay, entryId: "entry-a2", source: "Radio Seed")
        ]
        let result = try XCTUnwrap(
            QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: 0, targetIndex: 5))
        XCTAssertEqual(result.map(\.videoId), ["a2", "u1", "u2"])
        XCTAssertEqual(result[0].queueTier, .context)
        XCTAssertEqual(result[0].playbackSourceType, .queue)
        XCTAssertEqual(result[0].playbackSource, "Radio Seed")
        XCTAssertEqual(result[0].queueEntryId, "entry-a2", "promotion keeps the entry's identity")
        XCTAssertEqual(result[1].queueEntryId, "entry-u1")
        XCTAssertEqual(result[2].queueEntryId, "entry-u2")
        XCTAssertEqual(result[1].queueTier, .userQueue)
    }

    func testAPromotedAutoplayTrackWithoutASourceIsNamedAfterItself() throws {
        let timeline = [testSong("now"), testSong("a1", tier: .autoplay, source: "  ")]
        let result = try XCTUnwrap(
            QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: 0, targetIndex: 1))
        XCTAssertEqual(result[0].playbackSource, "Title a1")
    }

    func testJumpToAContextTrackKeepsAutoplay() throws {
        let timeline = [
            testSong("now"), testSong("c1"), testSong("c2"), testSong("a1", tier: .autoplay),
            testSong("a2", tier: .autoplay)
        ]
        let result = try XCTUnwrap(
            QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: 0, targetIndex: 1))
        XCTAssertEqual(result.map(\.videoId), ["c1", "c2", "a1", "a2"])
        XCTAssertEqual(result[2].queueTier, .autoplay)
        XCTAssertEqual(result[3].queueTier, .autoplay)
    }

    func testJumpToAMiddleAutoplayTrackKeepsTheAutoplayAfterIt() throws {
        let timeline = [
            testSong("now"), testSong("u1", tier: .userQueue), testSong("c1"),
            testSong("a1", tier: .autoplay), testSong("a2", tier: .autoplay), testSong("a3", tier: .autoplay)
        ]
        let result = try XCTUnwrap(
            QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: 0, targetIndex: 4))
        // a1 was skipped over and c1 was the old context; a3 is still to come.
        XCTAssertEqual(result.map(\.videoId), ["a2", "u1", "a3"])
        XCTAssertEqual(result[0].queueTier, .context)
        XCTAssertEqual(result[2].queueTier, .autoplay)
    }

    func testJumpToAContextTrackWithInterleavedUserQueueKeepsEveryUserQueueEntry() throws {
        let timeline = [
            testSong("now"), testSong("c1"), testSong("u1", tier: .userQueue, entryId: "entry-u1"),
            testSong("c2"), testSong("u2", tier: .userQueue, entryId: "entry-u2"), testSong("c3")
        ]
        let result = try XCTUnwrap(
            QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: 0, targetIndex: 3))
        XCTAssertEqual(result.map(\.videoId), ["c2", "u1", "u2", "c3"])
        XCTAssertEqual(result.map(\.queueTier), [.context, .userQueue, .userQueue, .context])
    }

    func testJumpToAUserQueueTrackDropsSkippedUserQueueButKeepsTheRest() throws {
        let timeline = [
            testSong("now"), testSong("u1", tier: .userQueue), testSong("u2", tier: .userQueue),
            testSong("u3", tier: .userQueue), testSong("c1"), testSong("a1", tier: .autoplay)
        ]
        let result = try XCTUnwrap(
            QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: 0, targetIndex: 2))
        XCTAssertEqual(result.map(\.videoId), ["u2", "u3", "c1", "a1"])
        XCTAssertEqual(result.map(\.queueTier), [.userQueue, .userQueue, .context, .autoplay])
    }

    func testJumpQueueIsNilForBackwardSameOrOutOfRangeJumps() {
        let timeline = [testSong("s0"), testSong("s1"), testSong("s2")]
        XCTAssertNil(QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: 1, targetIndex: 1))
        XCTAssertNil(QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: 2, targetIndex: 1))
        XCTAssertNil(QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: 0, targetIndex: 10))
        XCTAssertNil(QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: -1, targetIndex: 1))
        XCTAssertNil(QueueCoordinator.buildJumpQueue(currentTimeline: timeline, currentIndex: 0, targetIndex: -1))
    }

    // MARK: jumpToQueueItem

    @MainActor
    func testJumpingForwardKeepsHistoryAndInstallsTheNewUpcomingQueue() {
        let songs = [
            testSong("history0", entryId: "e0"),
            testSong("u1", tier: .userQueue, entryId: "entry-u1"),
            testSong("c1", entryId: "e2"),
            testSong("a1", tier: .autoplay, entryId: "e3")
        ]
        let plan = QueueCoordinator.jumpPlan(timeline: songs, currentIndex: 0, targetIndex: 3)
        XCTAssertEqual(plan?.timeline.map(\.videoId), ["history0", "a1", "u1"])
        XCTAssertEqual(plan?.startIndex, 1)

        let controller = PlaybackQueueController(settings: makeSettings())
        let recorder = ItemChangeRecorder()
        recorder.attach(to: controller)
        controller.setItems(songs, startIndex: 0)
        XCTAssertEqual(controller.jump(to: 3), .done)
        XCTAssertEqual(controller.state.ids, ["history0", "a1", "u1"])
        XCTAssertEqual(controller.state.currentIndex, 1)
        XCTAssertEqual(controller.state.currentSong?.queueTier, .context, "the AutoPlay target was promoted")
        XCTAssertEqual(recorder.last?.reason, .jump)
        XCTAssertEqual(recorder.last?.playback, .play)
        XCTAssertEqual(recorder.last?.song?.videoId, "a1")
    }

    @MainActor
    func testJumpingBackwardSeeksWithoutChangingTheQueue() {
        let songs = [testSong("s0"), testSong("s1"), testSong("s2")]
        let controller = PlaybackQueueController(settings: makeSettings())
        let recorder = ItemChangeRecorder()
        recorder.attach(to: controller)
        controller.setItems(songs, startIndex: 2)
        controller.jump(to: 0)
        XCTAssertEqual(controller.state.ids, ["s0", "s1", "s2"])
        XCTAssertEqual(controller.state.currentIndex, 0)
        XCTAssertEqual(recorder.last?.playback, .play)

        // A tap on the playing row restarts it.
        recorder.reset()
        controller.jump(to: 0)
        XCTAssertEqual(recorder.changes.count, 1)
        XCTAssertEqual(recorder.last?.startPositionMs, 0)
        XCTAssertEqual(controller.jump(to: 7), .ignored)
    }

    // MARK: System seeks (the session's seekTo(index))

    func testASystemSeekToUserQueueConsumesOnlySkippedUserQueue() throws {
        let timeline = [
            testSong("now"), testSong("c1"), testSong("u1", tier: .userQueue),
            testSong("c2"), testSong("u2", tier: .userQueue)
        ]
        let plan = try XCTUnwrap(QueueCoordinator.systemSeekPlan(timeline: timeline, currentIndex: 0, targetIndex: 4))
        // u1 (skipped user queue) goes; c1 and c2 stay, and u2 moves up to play next.
        XCTAssertEqual(plan.timeline.map(\.videoId), ["now", "u2", "c1", "c2"])
        XCTAssertEqual(plan.startIndex, 1)
    }

    func testASystemSeekToContextNeverDeletesUserQueue() throws {
        let timeline = [
            testSong("now"), testSong("u1", tier: .userQueue), testSong("c1"),
            testSong("a1", tier: .autoplay), testSong("c2")
        ]
        let plan = try XCTUnwrap(QueueCoordinator.systemSeekPlan(timeline: timeline, currentIndex: 0, targetIndex: 4))
        XCTAssertEqual(plan.timeline.map(\.videoId), ["now", "c2", "u1"])
        XCTAssertEqual(plan.startIndex, 1)
    }

    func testASystemSeekToTheNextRowOrBackwardIsAPlainSeek() throws {
        let timeline = [testSong("s0"), testSong("s1"), testSong("s2")]
        let next = try XCTUnwrap(QueueCoordinator.systemSeekPlan(timeline: timeline, currentIndex: 1, targetIndex: 2))
        XCTAssertEqual(next.timeline, timeline)
        XCTAssertEqual(next.startIndex, 2)
        let back = try XCTUnwrap(QueueCoordinator.systemSeekPlan(timeline: timeline, currentIndex: 2, targetIndex: 0))
        XCTAssertEqual(back.startIndex, 0)
        XCTAssertNil(QueueCoordinator.systemSeekPlan(timeline: timeline, currentIndex: 0, targetIndex: 3))
    }
}
