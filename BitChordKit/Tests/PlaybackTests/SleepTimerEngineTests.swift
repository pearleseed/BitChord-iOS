import AVFoundation
import XCTest

@testable import Playback

/// The sleep timer as the engine executes it: a deadline that pauses, or the end of the track
/// playing now (port of `SleepTimer` and the service's `watchSleepTimer` / "sleep after this song").
@MainActor
final class SleepTimerEngineTests: EngineTestCase {
    func testTheTimerPausesAtItsDeadline() async throws {
        let item = try tone(6, name: "sleep-deadline")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }

        testHarness.engine.startSleepTimer(.duration(1.0))
        XCTAssertNotNil(testHarness.engine.sleepTimer?.deadline)
        XCTAssertFalse(testHarness.engine.sleepTimer?.afterTrack ?? true)
        let remaining = try XCTUnwrap(testHarness.engine.sleepTimerRemaining)
        XCTAssertEqual(remaining, 1.0, accuracy: 0.1)

        await pause(for: 0.5)
        XCTAssertTrue(testHarness.engine.isPlaying, "not before the deadline")
        await waitUntil("paused by the timer", timeout: 3) { !testHarness.engine.playWhenReady }
        XCTAssertNil(testHarness.engine.sleepTimer, "a timer that ran out is spent")
        XCTAssertNil(testHarness.engine.sleepTimerRemaining)
        await waitUntil("stopped") { !testHarness.engine.isPlaying }
        XCTAssertEqual(testHarness.engine.currentItem?.id, item.id)
    }

    func testSettingTheTimerAgainReplacesTheWait() async throws {
        let item = try tone(6, name: "sleep-reset")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }

        testHarness.engine.startSleepTimer(.duration(0.6))
        testHarness.engine.startSleepTimer(.minutes(15))
        XCTAssertEqual(testHarness.engine.sleepTimer?.presetMinutes, 15)
        XCTAssertEqual(testHarness.engine.sleepTimerRemaining ?? 0, 900, accuracy: 1)
        await pause(for: 1.0)
        XCTAssertTrue(testHarness.engine.playWhenReady, "the earlier, shorter wait was cancelled, not left to fire")

        testHarness.engine.cancelSleepTimer()
        XCTAssertNil(testHarness.engine.sleepTimer)
    }

    func testStoppingForgetsTheTimer() async throws {
        let item = try tone(6, name: "sleep-stop")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }

        testHarness.engine.startSleepTimer(.minutes(15))
        testHarness.engine.stop()
        XCTAssertNil(testHarness.engine.sleepTimer, "clearing the queue takes the timer with it")
        XCTAssertNil(testHarness.engine.sleepTimerRemaining)
    }

    func testEndOfTrackPausesOnTheNextTrackWithoutPlayingIt() async throws {
        let first = try tone(1.2, frequency: 440, name: "sleep-eot-1")
        let second = try tone(3, frequency: 660, name: "sleep-eot-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.load(first, playWhenReady: true)
        testHarness.engine.startSleepTimer(.endOfTrack)
        XCTAssertEqual(testHarness.engine.sleepTimer?.afterTrack, true)
        XCTAssertNil(testHarness.engine.sleepTimerRemaining, "no deadline: it waits for the track to end")

        await waitUntil("moved on", timeout: 5) { testHarness.engine.currentItem?.id == second.id }
        XCTAssertEqual(testHarness.delegate.changes.last?.reason, .ended)
        XCTAssertFalse(testHarness.engine.playWhenReady)
        XCTAssertNil(testHarness.engine.sleepTimer)
        await pause(for: 0.5)
        XCTAssertFalse(testHarness.engine.isPlaying, "the next track is cued, not heard")
        XCTAssertLessThan(testHarness.engine.position, 0.3)
        XCTAssertEqual(
            testHarness.processors[testHarness.engine.activeDeckID]?.begunItems.map(\.id).contains(second.id), false)
    }

    func testEndOfTrackOnTheLastTrackStopsThere() async throws {
        let item = try tone(1, name: "sleep-eot-last")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        testHarness.engine.startSleepTimer(.endOfTrack)
        await waitUntil("finished", timeout: 5) { testHarness.engine.hasEnded }
        XCTAssertNil(testHarness.engine.sleepTimer)
        XCTAssertFalse(testHarness.engine.playWhenReady)
    }

    func testEndOfTrackWithCrossfadeFadesTheTrackOutAndPauses() async throws {
        // With a crossfade set there is still no next track to fade into: the track fades to
        // silence over the crossfade span and playback pauses.
        let first = try tone(3, frequency: 440, name: "sleep-fade-1")
        let second = try tone(3, frequency: 660, name: "sleep-fade-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.crossfadeDuration = 1
        testHarness.engine.load(first, playWhenReady: true)
        testHarness.engine.startSleepTimer(.endOfTrack)
        let deck = testHarness.engine.activeDeckID

        await waitUntil("fading out", timeout: 5) { testHarness.engine.crossfade.phase == .sleepFade }
        XCTAssertTrue(testHarness.engine.isTransitioning)
        await waitUntil("quieter", timeout: 2) { testHarness.engine.deck(deck).volume < 0.7 }
        await waitUntil("paused", timeout: 3) { !testHarness.engine.playWhenReady }
        XCTAssertNil(testHarness.engine.sleepTimer)
        XCTAssertEqual(testHarness.engine.deck(deck).volume, 1, "the deck is handed back at full volume for next time")
        XCTAssertNil(testHarness.engine.deck(deck == .deckA ? .deckB : .deckA).current, "no second deck was armed")
        XCTAssertFalse(testHarness.delegate.changes.contains { $0.item.id == second.id && $0.reason == .crossfade })
    }
}
