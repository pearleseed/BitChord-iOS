import BitChordCore
import Observation
import XCTest

@testable import PlaybackQueue

extension PlaybackQueueControllerTests {

    // MARK: Skipping and repeat

    func testNextAndPreviousRespectRepeatMode() {
        controller.setItems([testSong("a"), testSong("b"), testSong("c")], startIndex: 0)
        XCTAssertFalse(controller.state.hasPrevious)
        XCTAssertTrue(controller.state.hasNext)
        controller.skipToNext()
        controller.skipToNext()
        XCTAssertEqual(controller.state.currentSong?.videoId, "c")
        XCTAssertFalse(controller.state.hasNext)
        XCTAssertEqual(controller.skipToNext(), .ignored)

        controller.setRepeatMode(.all)
        XCTAssertTrue(controller.state.hasNext)
        controller.skipToNext()
        XCTAssertEqual(controller.state.currentSong?.videoId, "a", "repeat-all wraps")
        controller.skipToPrevious()
        XCTAssertEqual(controller.state.currentSong?.videoId, "c", "and wraps back")

        controller.setRepeatMode(.one)
        controller.skipToNext()
        XCTAssertEqual(controller.state.currentSong?.videoId, "c", "repeat-one doesn't wrap a skip")
        XCTAssertFalse(controller.state.hasNext)
    }

    func testPreviousRestartsTheTrackOnceItIsTenSecondsIn() {
        controller.setItems([testSong("a"), testSong("b")], startIndex: 1)
        controller.recordPlayhead(positionMs: 10_001, isPlaying: true)
        controller.skipToPrevious()
        XCTAssertEqual(controller.state.currentSong?.videoId, "b")
        XCTAssertEqual(recorder.last?.reason, .restartCurrent)
        XCTAssertEqual(recorder.last?.startPositionMs, 0)

        controller.recordPlayhead(positionMs: 10_000, isPlaying: true)
        controller.skipToPrevious()
        XCTAssertEqual(controller.state.currentSong?.videoId, "a")
        XCTAssertEqual(recorder.last?.reason, .skipPrevious)

        // Nothing before the first track: back restarts it.
        controller.skipToPrevious()
        XCTAssertEqual(recorder.last?.reason, .restartCurrent)
    }

    func testPreviousDecidesOnThePlayheadTheEngineHandsIt() {
        controller.setItems([testSong("a"), testSong("b")], startIndex: 1)
        // The progress loop last sampled 2 s in; the track has actually played 15 s by now.
        controller.recordPlayhead(positionMs: 2_000, isPlaying: true)
        controller.skipToPrevious(positionMs: 15_000)
        XCTAssertEqual(controller.state.currentSong?.videoId, "b")
        XCTAssertEqual(recorder.last?.reason, .restartCurrent)

        // And the other way round: a stale sample past 10 s, a real playhead of 3 s.
        controller.recordPlayhead(positionMs: 40_000, isPlaying: true)
        controller.skipToPrevious(positionMs: 3_000)
        XCTAssertEqual(controller.state.currentSong?.videoId, "a")
        XCTAssertEqual(recorder.last?.reason, .skipPrevious)
    }

    func testTheFinishTargetFollowsTheRepeatMode() {
        controller.setItems([testSong("a"), testSong("b")], startIndex: 0)
        XCTAssertEqual(controller.state.finishTargetIndex, 1)
        controller.skipToNext()
        XCTAssertNil(controller.state.finishTargetIndex, "the queue ends here")
        controller.setRepeatMode(.all)
        XCTAssertEqual(controller.state.finishTargetIndex, 0)
        controller.setRepeatMode(.one)
        XCTAssertEqual(controller.state.finishTargetIndex, 1)
        XCTAssertNil(PlaybackQueueState().finishTargetIndex)
    }

    func testAShuffledQueueOfRowsWithoutEntryIdsStillUnshuffles() {
        controller.shuffler = { Array($0.reversed()) }
        controller.enableShuffleForNextQueue()
        controller.playSongs([testSong("a"), testSong("b"), testSong("c"), testSong("d")], startIndex: 0)
        XCTAssertEqual(controller.state.ids, ["a", "d", "c", "b"])
        controller.toggleShuffle()
        XCTAssertFalse(controller.state.shuffleEnabled)
        XCTAssertEqual(controller.state.ids, ["a", "b", "c", "d"], "the order the rows arrived in")
    }

    func testRepeatCyclesOffAllOneAndPersists() {
        XCTAssertEqual(controller.state.repeatMode, .off)
        controller.cycleRepeatMode()
        XCTAssertEqual(controller.state.repeatMode, .all)
        XCTAssertEqual(settings.repeatMode, .all)
        controller.cycleRepeatMode()
        XCTAssertEqual(controller.state.repeatMode, .one)
        controller.cycleRepeatMode()
        XCTAssertEqual(controller.state.repeatMode, .off)
        XCTAssertEqual(settings.repeatMode, .off)
    }

    func testAFinishedTrackAdvancesRepeatsOrEndsPerTheRepeatMode() {
        controller.setItems([testSong("a"), testSong("b")], startIndex: 0)
        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 1))
        XCTAssertEqual(recorder.last?.reason, .autoAdvance)
        XCTAssertEqual(controller.trackDidFinish(), .ended)
        XCTAssertEqual(controller.state.currentSong?.videoId, "b")

        controller.setRepeatMode(.all)
        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 0))
        controller.setRepeatMode(.one)
        XCTAssertEqual(controller.trackDidFinish(), .repeated)
        XCTAssertEqual(controller.state.currentSong?.videoId, "a")
        XCTAssertEqual(recorder.last?.reason, .repeatCurrent)

        controller.setItems([testSong("solo")], startIndex: 0)
        controller.setRepeatMode(.all)
        XCTAssertEqual(controller.trackDidFinish(), .repeated, "repeat-all over one track replays it")
    }

    func testRepeatAllLoopsTheAlbumAfterConsumingTheUserQueue() {
        controller.setItems([testSong("c1"), testSong("u1", tier: .userQueue), testSong("c2")], startIndex: 0)
        controller.setRepeatMode(.all)
        controller.trackDidFinish()
        controller.trackDidFinish()
        XCTAssertEqual(controller.state.ids, ["c1", "c2"], "u1 played and was consumed")
        controller.trackDidFinish()
        XCTAssertEqual(controller.state.currentSong?.videoId, "c1")
    }

    func testASystemSeekFollowsTheSessionRule() {
        controller.setItems(
            [testSong("now"), testSong("c1"), testSong("u1", tier: .userQueue), testSong("c2")], startIndex: 0)
        XCTAssertEqual(controller.seekToItemFromSystem(3), .done)
        XCTAssertEqual(controller.state.ids, ["now", "c2", "u1"])
        XCTAssertEqual(controller.state.currentSong?.videoId, "c2")
        XCTAssertEqual(recorder.last?.playback, .keep)
    }

    // MARK: Locked parties

    func testAListenerInALockedPartyCantEditTheQueue() {
        controller.setItems([testSong("a"), testSong("b"), testSong("c")], startIndex: 0)
        controller.party = AutoplayPartyContext(
            code: "ABC123", yourMemberId: "me", members: [.init(memberId: "host", isHost: true), .init(memberId: "me")],
            hostOnlyControl: true, controlsLocked: true)
        let before = controller.state
        XCTAssertEqual(controller.playFrom([testSong("x")], index: 0, source: album), .refusedByHost)
        XCTAssertEqual(controller.playSong(testSong("x"), source: album), .refusedByHost)
        XCTAssertEqual(controller.playNext(testSong("x")), .refusedByHost)
        XCTAssertEqual(controller.addToQueue(testSong("x")), .refusedByHost)
        XCTAssertEqual(controller.queueSongs([testSong("x")], next: true), .refusedByHost)
        XCTAssertEqual(controller.jump(to: 2), .refusedByHost)
        XCTAssertEqual(controller.removeFromQueue(at: 1), .refusedByHost)
        XCTAssertEqual(controller.moveInQueue(from: 1, to: 2), .refusedByHost)
        XCTAssertEqual(controller.clearUserQueue(), .refusedByHost)
        XCTAssertEqual(controller.clearPlayedHistory(), .refusedByHost)
        XCTAssertEqual(controller.skipToNext(), .refusedByHost)
        XCTAssertEqual(controller.skipToPrevious(), .refusedByHost)
        XCTAssertEqual(controller.state, before)
        XCTAssertEqual(intents, 0)

        // The party's own reconciliation still applies.
        controller.appendItems([testSong("from-host")])
        XCTAssertEqual(controller.state.ids.last, "from-host")
    }

    // MARK: Captions

    func testThePlaybackOriginCaption() {
        var song = testSong("s", source: "Liked Music", album: "Album")
        XCTAssertEqual(PlaybackOrigin.of(song, queueLabel: "Queue"), .playingFrom("Liked Music"))
        song.radioName = "Kesariya"
        XCTAssertEqual(PlaybackOrigin.of(song, queueLabel: "Queue"), .radio("Kesariya"))
        XCTAssertEqual(PlaybackOrigin.of(song, playedBy: "Sam", queueLabel: "Queue"), .playedBy("Sam"))
        XCTAssertEqual(PlaybackOrigin.of(testSong("t", album: "Album"), queueLabel: "Queue"), .playingFrom("Album"))
        XCTAssertEqual(PlaybackOrigin.of(testSong("t"), queueLabel: "Queue"), .playingFrom("Queue"))
        XCTAssertEqual(
            QueueSource.playingFrom(testSong("t"), queueLabel: "Queue"), QueueSource(title: "Queue", type: .queue))
    }
}

// MARK: Previously played

extension PlaybackQueueControllerTests {
    func testClearPlayedHistoryKeepsTheCurrentEntryAndAllUpcomingTiers() {
        let songs = [
            testSong("same"), testSong("earlier"), testSong("same"),
            testSong("next", tier: .userQueue), testSong("album"), testSong("radio", tier: .autoplay)
        ]
        controller.setItems(songs, startIndex: 2)
        let before = controller.state
        let changes = recorder.changes
        let initialIntents = intents

        XCTAssertEqual(controller.clearPlayedHistory(), .done)
        XCTAssertEqual(controller.state.currentIndex, 0)
        XCTAssertEqual(controller.state.songs, Array(before.songs.dropFirst(2)))
        XCTAssertEqual(recorder.changes, changes)
        XCTAssertEqual(intents, initialIntents + 1)
        XCTAssertEqual(controller.clearPlayedHistory(), .ignored)
        XCTAssertEqual(intents, initialIntents + 1)
    }
}
