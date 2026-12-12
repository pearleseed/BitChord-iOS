import XCTest

@testable import Playback

@MainActor
final class TimedFadeTests: EngineTestCase {
    func testLinearClampedGain() async {
        XCTAssertEqual(TimedFade.gain(remainingMs: 15_000, enabled: true), 0.5)
        XCTAssertEqual(TimedFade.gain(remainingMs: 30_000, enabled: true), 1)
        XCTAssertEqual(TimedFade.gain(remainingMs: 90_000, enabled: true), 1)
        XCTAssertEqual(TimedFade.gain(remainingMs: 0, enabled: true), 0)
        XCTAssertEqual(TimedFade.gain(remainingMs: -1, enabled: true), 0)
        XCTAssertEqual(TimedFade.gain(remainingMs: 0, enabled: false), 1)
    }

    func testDeadlinePausesAndRestoresBothDecks() async throws {
        let item = try tone(4, name: "timed-fade")
        let engine = harness(queue: [item]).engine
        engine.load(item, playWhenReady: true)
        await waitUntil("playing") { engine.isPlaying }
        engine.startSleepTimer(.duration(0.5), fadeOut: true)
        let deadline = engine.sleepTimer?.deadline
        engine.setTimedFadeEnabled(false)
        XCTAssertEqual(engine.active.player.volume, 1)
        engine.setTimedFadeEnabled(true)
        XCTAssertEqual(engine.sleepTimer?.deadline, deadline)
        XCTAssertLessThan(engine.active.player.volume, 0.02)
        await waitUntil("timer expired", timeout: 3) { engine.sleepTimer == nil }
        XCTAssertFalse(engine.playWhenReady)
        XCTAssertEqual(engine.active.sleepGain, 1)
        XCTAssertEqual(engine.standby.sleepGain, 1)
    }

    func testOverlapInterruptionRestartAndCancellation() async {
        let engine = harness().engine
        engine.active.volume = 0.8
        engine.startSleepTimer(.duration(15), fadeOut: true)
        engine.standby.volume = 0.4
        XCTAssertEqual(engine.active.player.volume, 0.4, accuracy: 0.01)
        XCTAssertEqual(engine.standby.player.volume, 0.2, accuracy: 0.01)
        engine.handleAudioSessionEvent(.interruptionBegan)
        engine.cancelSleepTimer()
        engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertEqual(engine.active.player.volume, 0.8, accuracy: 0.01)
        XCTAssertEqual(engine.standby.player.volume, 0.4, accuracy: 0.01)
        engine.startSleepTimer(.duration(10), fadeOut: true)
        engine.startSleepTimer(.minutes(5), fadeOut: true)
        XCTAssertEqual(engine.active.player.volume, 0.8, accuracy: 0.01)
        engine.startSleepTimer(.endOfTrack, fadeOut: true)
        XCTAssertEqual(engine.active.player.volume, 0.8, accuracy: 0.01)
    }
}
