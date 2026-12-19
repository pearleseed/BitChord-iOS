import AVFoundation
import BitChordCore
import XCTest

@testable import Playback

/// The engine's observable state through a track's life: loading, playing, pausing, seeking,
/// ending, stopping — against real audio files played by AVFoundation.
@MainActor
final class EnginePlaybackStateTests: EngineTestCase {
    #if os(iOS)
        /// On a USB DAC the session's rate is the DAC's rate, so the track's rate must be asked for
        /// before the deck plays — otherwise the opening plays at the previous rate.
        func testTheRateIsRequestedBeforePlayStarts() async throws {
            let item = try tone(4, name: "state-rate-first")
            let testHarness = harness(queue: [item])
            let session = FakeAudioSession()
            session.playbackStateProbe = { testHarness.engine.active.wantsToPlay }
            testHarness.engine.audioSession = session

            testHarness.engine.load(item, playWhenReady: true)
            await waitUntil("playing") { testHarness.engine.isPlaying && testHarness.engine.position > 0.2 }

            XCTAssertEqual(session.trackSampleRate, 44_100)
            XCTAssertFalse(session.rateRequestedWhilePlaying.isEmpty)
            XCTAssertEqual(session.rateRequestedWhilePlaying.first, false, "the rate request must come before play")
        }
    #endif

    func testPlaceholderArtworkIsReusedOnlyForTheSameItem() {
        let loader = NowPlayingArtworkLoader(session: .shared)
        let cover = loader.placeholderArtwork(for: "one")
        XCTAssertTrue(loader.placeholderArtwork(for: "one") === cover)
        XCTAssertFalse(loader.placeholderArtwork(for: "two") === cover)
    }

    func testPeriodicWorkFollowsPlaybackAndTransitionSettings() async throws {
        let first = try tone(12, name: "energy-first")
        let next = try tone(12, name: "energy-next")
        let session = harness(queue: [first, next])
        defer { withExtendedLifetime(session) {} }
        let engine = session.engine
        XCTAssertNil(engine.tasks.ticker)
        XCTAssertNil(engine.tasks.sampler)
        engine.load(first, playWhenReady: true)
        await waitUntil("playing with a successor") { engine.isPlaying && engine.upcomingItem != nil }
        XCTAssertNotNil(engine.tasks.sampler)
        XCTAssertNil(engine.tasks.ticker)
        engine.crossfadeDuration = 1
        XCTAssertNotNil(engine.tasks.ticker)
        engine.pause()
        await waitUntil("paused") { !engine.isPlaying }
        XCTAssertNil(engine.tasks.ticker)
        XCTAssertNil(engine.tasks.sampler)
        engine.play()
        await waitUntil("resumed") { engine.isPlaying }
        XCTAssertNotNil(engine.tasks.sampler)
        XCTAssertNotNil(engine.tasks.ticker)
        engine.crossfadeDuration = 0
        XCTAssertNil(engine.tasks.ticker)
        engine.transitionsSuspended = true
        engine.automixEnabled = true
        XCTAssertNil(engine.tasks.ticker)
        engine.transitionsSuspended = false
        XCTAssertNotNil(engine.tasks.ticker)
        engine.stop()
        XCTAssertNil(engine.tasks.sampler)
        XCTAssertNil(engine.tasks.ticker)
    }

    func testLoadingBuffersThenPlays() async throws {
        let item = try tone(3, name: "state-load")
        let testHarness = harness(queue: [item])
        XCTAssertNil(testHarness.engine.currentItem)
        XCTAssertFalse(testHarness.engine.isPlaying)

        testHarness.engine.load(item, playWhenReady: true)
        // The item is current at once, before its audio has opened, and the engine says it is
        // waiting on it.
        XCTAssertEqual(testHarness.engine.currentItem?.id, item.id)
        XCTAssertTrue(testHarness.engine.playWhenReady)
        XCTAssertTrue(testHarness.engine.isBuffering)
        XCTAssertEqual(testHarness.delegate.changes.map(\.reason), [.requested])

        await waitUntil("playing") { testHarness.engine.isPlaying }
        XCTAssertFalse(testHarness.engine.isBuffering)
        // A track now sounds on its first samples, which can be a moment before the
        // decoder's length is read for an item that states none.
        await waitUntil("the decoder's length") { abs(testHarness.engine.duration - 3) < 0.05 }
        XCTAssertEqual(testHarness.engine.duration, 3, accuracy: 0.05)
        await waitUntil("position advancing") { testHarness.engine.position > 0.3 }
        XCTAssertNil(testHarness.engine.lastError)
    }

    func testPauseAndPlayHoldThePosition() async throws {
        let item = try tone(4, name: "state-pause")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying && testHarness.engine.position > 0.4 }

        testHarness.engine.pause()
        XCTAssertFalse(testHarness.engine.playWhenReady)
        await waitUntil("stopped") { !testHarness.engine.isPlaying }
        let parked = testHarness.engine.position
        await pause(for: 0.4)
        XCTAssertEqual(testHarness.engine.position, parked, accuracy: 0.06, "a paused engine keeps its place")

        testHarness.engine.togglePlayPause()
        XCTAssertTrue(testHarness.engine.playWhenReady)
        await waitUntil("playing again") { testHarness.engine.isPlaying && testHarness.engine.position > parked + 0.2 }
    }

    func testLoadingPausedRestoresWithoutPlaying() async throws {
        // What a cold start does with the last queue: the track is there, at its position, silent.
        let item = try tone(5, name: "state-restore")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, startingAt: 2.5, playWhenReady: false)
        await waitUntil("loaded") { !testHarness.engine.isBuffering && testHarness.engine.duration > 0 }
        await pause(for: 0.3)
        XCTAssertFalse(testHarness.engine.isPlaying)
        XCTAssertFalse(testHarness.engine.playWhenReady)
        XCTAssertEqual(testHarness.engine.position, 2.5, accuracy: 0.05)

        testHarness.engine.play()
        await waitUntil("playing from the restored position") {
            testHarness.engine.isPlaying && testHarness.engine.position > 2.6
        }
    }

    func testSeekMovesThePlayheadAndClampsToTheTrack() async throws {
        let item = try tone(6, name: "state-seek")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }

        testHarness.engine.seek(to: 4)
        XCTAssertEqual(
            testHarness.engine.position, 4, accuracy: 0.01, "the scrubber moves at once, not when the seek lands")
        await waitUntil("playing past the seek") { testHarness.engine.isPlaying && testHarness.engine.position > 4.1 }

        testHarness.engine.skip(by: -10)
        XCTAssertEqual(testHarness.engine.position, 0, accuracy: 0.01)
        testHarness.engine.seek(to: 60)
        XCTAssertLessThanOrEqual(testHarness.engine.position, 6)
    }

    func testTheLastTrackEndingStopsAndReportsTheQueueFinished() async throws {
        let item = try tone(1, name: "state-end")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("queue finished", timeout: 6) { testHarness.engine.hasEnded }
        XCTAssertEqual(testHarness.delegate.finished.map(\.id), [item.id])
        // `isPlaying` follows the player's own time-control status, which settles a beat after the
        // end-of-item notice that sets `hasEnded`: sampled at that instant it can still read true
        // (CI: a bare XCTAssertFalse failed here 4 times, each passing on retry).
        await waitUntil("the player stops") { !testHarness.engine.isPlaying }
        XCTAssertFalse(testHarness.engine.playWhenReady, "the play button goes back to play")
        XCTAssertEqual(testHarness.engine.currentItem?.id, item.id, "the finished track stays on screen")

        // Play starts it over.
        testHarness.engine.play()
        await waitUntil("restarted") { testHarness.engine.isPlaying && testHarness.engine.position < 0.9 }
        XCTAssertFalse(testHarness.engine.hasEnded, "playing again clears the finished state")
    }

    func testStopForgetsTheItem() async throws {
        let item = try tone(3, name: "state-stop")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }
        testHarness.engine.stop()
        XCTAssertNil(testHarness.engine.currentItem)
        XCTAssertFalse(testHarness.engine.isPlaying)
        XCTAssertFalse(testHarness.engine.isBuffering)
        XCTAssertEqual(testHarness.engine.position, 0)
        XCTAssertEqual(testHarness.engine.duration, 0)
        XCTAssertEqual(testHarness.nowPlaying.lastState?.hasItem, false)
        XCTAssertNil(testHarness.nowPlaying.info)
    }

    func testCheckpointsFollowPlayPauseSeekAndTheSampler() async throws {
        // Position persistence: the delegate hears where playback is at the moments the Android
        // service saved it — play/pause, item changes, seeks, and every sample interval.
        let item = try tone(4, name: "state-checkpoint")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }
        await waitUntil("a playing checkpoint") {
            testHarness.delegate.checkpoints.contains { $0.isPlaying && $0.position > 0 }
        }

        testHarness.engine.seek(to: 2)
        XCTAssertEqual(testHarness.delegate.checkpoints.last?.position ?? -1, 2, accuracy: 0.01)
        XCTAssertEqual(testHarness.delegate.checkpoints.last?.itemID, item.id)

        // The sampler (every 0.5 s in the harness) keeps saving while it plays.
        let count = testHarness.delegate.checkpoints.count
        await waitUntil("sampler checkpoints", timeout: 3) { testHarness.delegate.checkpoints.count >= count + 2 }

        testHarness.engine.pause()
        await waitUntil("paused checkpoint") { testHarness.delegate.checkpoints.last?.isPlaying == false }
        XCTAssertGreaterThan(testHarness.delegate.checkpoints.last?.position ?? 0, 2)
    }

    func testRestartsOnPreviousAfterTenSeconds() async throws {
        let item = try tone(12, name: "state-previous")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, startingAt: 3, playWhenReady: false)
        await waitUntil("loaded") { testHarness.engine.duration > 0 }
        XCTAssertFalse(testHarness.engine.restartsOnPrevious)
        testHarness.engine.seek(to: 10.5)
        XCTAssertTrue(
            testHarness.engine.restartsOnPrevious,
            "past ten seconds, previous restarts the track (BACK_RESTARTS_AFTER_MS)")
    }

    func testTheCatalogueDurationShowsUntilTheDecoderKnows() throws {
        let url = try ToneFile.tone(2, in: directory, name: "state-catalogue")
        let item = PlayableItem(id: "c", title: "C", artist: "A", duration: 185, source: .file(url))
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: false)
        XCTAssertEqual(testHarness.engine.duration, 185, "the row's own duration stands in while the item opens")
    }
}
