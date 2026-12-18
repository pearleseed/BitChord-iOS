import AVFoundation
import BitChordCore
import XCTest

@testable import Playback

/// With crossfade off, the next item is preloaded on the same queue player and follows without a
/// gap; the app hears about the change so it can move its queue.
@MainActor
final class GaplessAdvanceTests: EngineTestCase {
    func testTheNextItemIsPreloadedAndFollowsGaplessly() async throws {
        let first = try tone(1.2, frequency: 440, name: "gapless-1")
        let second = try tone(2, frequency: 660, name: "gapless-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.load(first, playWhenReady: true)
        XCTAssertEqual(testHarness.engine.upcomingItem?.id, second.id, "the delegate is asked what follows at once")

        // Preloaded behind the playing item on the same player, long before the boundary.
        let deckID = testHarness.engine.activeDeckID
        await waitUntil("preloaded") { testHarness.engine.deck(deckID).queued?.item.id == second.id }
        XCTAssertLessThan(testHarness.engine.position, 1.0)

        await waitUntil("advanced", timeout: 5) { testHarness.engine.currentItem?.id == second.id }
        XCTAssertEqual(testHarness.delegate.changes.map(\.reason), [.requested, .ended])
        XCTAssertEqual(testHarness.engine.activeDeckID, deckID, "a gapless advance stays on the same player")
        XCTAssertTrue(testHarness.engine.playWhenReady)
        // The queue player moved on by itself, so the new item is already playing from its start.
        await waitUntil("second playing") { testHarness.engine.isPlaying }
        XCTAssertLessThan(testHarness.engine.position, 0.6)
        XCTAssertEqual(testHarness.engine.duration, 2, accuracy: 0.05)

        // Both items went through the same deck's processor, each announced before its audio.
        let processor = try XCTUnwrap(testHarness.processors[deckID])
        await waitUntil("second announced to the processor") { processor.begunItems.contains { $0.id == second.id } }
        XCTAssertEqual(processor.begunItems.first?.id, first.id)
        // Nothing was loaded on the other deck.
        XCTAssertEqual(testHarness.processors[deckID == .deckA ? .deckB : .deckA]?.frames, 0)
    }

    func testRepeatOneLoopsTheItemGaplessly() async throws {
        let item = try tone(1, name: "gapless-repeat")
        let testHarness = harness(queue: [item])
        testHarness.delegate.repeatOne = true
        testHarness.engine.crossfadeDuration = 5 // Repeat-one must never crossfade a track into itself.
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("looped", timeout: 5) { testHarness.delegate.changes.count >= 2 }
        XCTAssertEqual(testHarness.delegate.changes.map(\.reason).prefix(2), [.requested, .repeated])
        XCTAssertEqual(testHarness.engine.currentItem?.id, item.id)
        XCTAssertFalse(testHarness.engine.isTransitioning)
        await waitUntil("playing the loop") { testHarness.engine.isPlaying }
    }

    func testLoadingThePreloadedItemUsesItAtOnce() async throws {
        // "Next" pressed with the next item already preloaded: no reopening, no buffering.
        let first = try tone(5, name: "gapless-skip-1")
        let second = try tone(5, frequency: 550, name: "gapless-skip-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.load(first, playWhenReady: true)
        let deckID = testHarness.engine.activeDeckID
        await waitUntil("preloaded") { testHarness.engine.deck(deckID).queued?.item.id == second.id }

        let preloaded = try XCTUnwrap(testHarness.engine.deck(deckID).queued)
        XCTAssertTrue(testHarness.engine.skipToNext())
        XCTAssertEqual(testHarness.engine.currentItem?.id, second.id)
        XCTAssertTrue(
            testHarness.engine.deck(deckID).current === preloaded, "the preloaded copy starts without reopening")
        XCTAssertFalse(testHarness.engine.isLoadingItem)
        XCTAssertEqual(testHarness.delegate.changes.last?.reason, .requested)
        await waitUntil("second playing") { testHarness.engine.isPlaying }
        XCTAssertFalse(testHarness.engine.skipToNext(), "nothing follows the last item")
    }

    /// Skip timing is measured from this log line. A preloaded start used to log "at once" as the
    /// skip happened, before anything sounded (a playlist's row was still waiting a second later).
    func testAPreloadedStartLogsItsFirstAudioWhenItPlaysWithTheDelay() async throws {
        let first = try tone(5, name: "gapless-timed-1")
        let second = try tone(5, frequency: 550, name: "gapless-timed-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.load(first, playWhenReady: true)
        let deckID = testHarness.engine.activeDeckID
        await waitUntil("preloaded") { testHarness.engine.deck(deckID).queued?.item.id == second.id }
        await waitUntil("first playing") { testHarness.engine.isPlaying }

        XCTAssertTrue(testHarness.engine.skipToNext())

        let logged = {
            TrackLog.shared.heldLines.map(\.text).filter { $0.contains("first audio for \(second.id) ") }
        }
        await waitUntil("its first audio is logged") { !logged().isEmpty }
        XCTAssertTrue(testHarness.engine.deck(deckID).isPlaying, "logged only once the player plays")
        XCTAssertEqual(logged().count, 1)
        XCTAssertTrue(logged().first?.hasSuffix("ms after it was asked for") == true, "the real delay: \(logged())")
    }

    func testASeekStillLandingWhenTheNextItemStartsLeavesThePositionToTheNextItem() async throws {
        let first = try tone(5, name: "gapless-seek-1")
        let second = try tone(5, frequency: 550, name: "gapless-seek-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.load(first, playWhenReady: true)
        let deckID = testHarness.engine.activeDeckID
        await waitUntil("preloaded") { testHarness.engine.deck(deckID).queued?.item.id == second.id }

        // The seek's completion runs on a later main-queue turn, so "next" lands before it.
        testHarness.engine.seek(to: 3)
        XCTAssertTrue(testHarness.engine.skipToNext())
        await waitUntil("second playing") { testHarness.engine.isPlaying }
        await waitUntil("the old seek's completion ran") {
            testHarness.engine.deck(deckID).player.currentTime().seconds > 0.2
        }
        XCTAssertLessThan(
            testHarness.engine.deck(deckID).position, 2,
            "the first item's seek target is not the second item's position")
    }

    func testAQueueEditReplacesThePreloadedItem() async throws {
        let first = try tone(5, name: "gapless-edit-1")
        let second = try tone(2, frequency: 550, name: "gapless-edit-2")
        let inserted = try tone(2, frequency: 770, name: "gapless-edit-3")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.load(first, playWhenReady: true)
        let deckID = testHarness.engine.activeDeckID
        await waitUntil("preloaded") { testHarness.engine.deck(deckID).queued?.item.id == second.id }

        // "Play next".
        testHarness.delegate.queue = [first, inserted, second]
        testHarness.engine.upcomingItemDidChange()
        XCTAssertEqual(testHarness.engine.upcomingItem?.id, inserted.id)
        await waitUntil("re-preloaded") { testHarness.engine.deck(deckID).queued?.item.id == inserted.id }

        // End of queue: nothing preloaded.
        testHarness.delegate.queue = [first]
        testHarness.engine.upcomingItemDidChange()
        XCTAssertNil(testHarness.engine.upcomingItem)
        XCTAssertNil(testHarness.engine.deck(deckID).queued)
    }
}
