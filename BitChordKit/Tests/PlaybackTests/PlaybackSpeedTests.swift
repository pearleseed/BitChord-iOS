import AVFoundation
import MediaPlayer
import XCTest

@testable import Playback

/// Playback speed 0.5×–2×, pitch preserved.
@MainActor
final class PlaybackSpeedTests: EngineTestCase {
    func testASpeedChangeRunsThePlayerFasterWithPitchKept() async throws {
        let item = try tone(8, name: "speed-fast")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying && testHarness.engine.position > 0.3 }

        testHarness.engine.rate = 1.5
        let deck = testHarness.engine.deck(testHarness.engine.activeDeckID)
        XCTAssertEqual(deck.player.rate, 1.5, accuracy: 0.001)
        XCTAssertEqual(deck.player.defaultRate, 1.5, accuracy: 0.001, "play() after a pause keeps the speed")
        XCTAssertEqual(deck.current?.playerItem.audioTimePitchAlgorithm, .spectral)

        // The playhead covers about 1.5 s of the track per second.
        let start = testHarness.engine.position
        let clock = Date()
        await pause(for: 1.0)
        let covered = testHarness.engine.position - start
        let elapsed = Date().timeIntervalSince(clock)
        XCTAssertEqual(covered / elapsed, 1.5, accuracy: 0.25)

        // The lock screen extrapolates at the new rate.
        XCTAssertEqual(
            testHarness.nowPlaying.info?[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? 0, 1.5, accuracy: 0.001)
        XCTAssertEqual(
            testHarness.nowPlaying.info?[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double ?? 0, 1.5,
            accuracy: 0.001)

        // Pause and resume keep it.
        testHarness.engine.pause()
        await waitUntil("paused") { !testHarness.engine.isPlaying }
        testHarness.engine.play()
        await waitUntil("playing again") { testHarness.engine.isPlaying }
        XCTAssertEqual(deck.player.rate, 1.5, accuracy: 0.001)
    }

    func testTheSpeedIsClampedToHalfToDouble() {
        let testHarness = harness()
        testHarness.engine.rate = 3
        XCTAssertEqual(testHarness.engine.rate, 2)
        testHarness.engine.rate = 0.1
        XCTAssertEqual(testHarness.engine.rate, 0.5)
        testHarness.engine.rate = 0.75
        XCTAssertEqual(testHarness.engine.rate, 0.75)
        XCTAssertEqual(
            testHarness.engine.deck(.deckA).player.defaultRate, 0.75,
            "both decks follow, so a crossfade's incoming track matches")
        XCTAssertEqual(testHarness.engine.deck(.deckB).player.defaultRate, 0.75)
    }

    func testANewItemStartsAtTheChosenSpeed() async throws {
        let item = try tone(4, name: "speed-slow")
        let testHarness = harness(queue: [item])
        testHarness.engine.rate = 0.5
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }
        XCTAssertEqual(testHarness.engine.deck(testHarness.engine.activeDeckID).player.rate, 0.5, accuracy: 0.001)
    }

    func testASpeedChangeMidTransitionLandsWhenItFinishes() async throws {
        let first = try tone(3, name: "speed-xfade-1")
        let second = try tone(5, frequency: 550, name: "speed-xfade-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.crossfadeDuration = 1
        testHarness.engine.load(first, playWhenReady: true)
        await waitUntil("fading", timeout: 6) { testHarness.engine.crossfade.phase == .fading }
        testHarness.engine.rate = 1.25
        XCTAssertEqual(testHarness.engine.rate, 1.25)
        await waitUntil("done", timeout: 4) { !testHarness.engine.isTransitioning }
        XCTAssertEqual(testHarness.engine.deck(testHarness.engine.activeDeckID).player.rate, 1.25, accuracy: 0.001)
    }
}
