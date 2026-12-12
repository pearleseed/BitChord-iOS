import AVFoundation
import XCTest

@testable import Playback

/// A quality upgrade's swap moves the track onto another copy of the same recording while it plays
/// (``AudioPlayerEngine/replaceCurrent(with:)``). Where the copy stands when the crossover begins is
/// the whole of whether the listener hears a moment twice (behind the playhead) or misses one (ahead).
@MainActor
final class UpgradeSwapTests: EngineTestCase {
    /// Plays a track, swaps another copy of it in, and answers how that copy stood against the
    /// playing one as the crossover began.
    private func swap(copyHasTap: Bool) async throws -> (skew: TimeInterval, inStep: Bool) {
        let current = try tone(20, frequency: 440, name: "swap-current-\(copyHasTap)")
        let better = PlayableItem.file(
            try ToneFile.tone(20, frequency: 660, in: directory, name: "swap-better-\(copyHasTap)"),
            id: "swap-better-\(copyHasTap)")
        let testHarness = harness(queue: [current])
        testHarness.engine.load(current, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { testHarness.engine.isPlaying && testHarness.engine.position > 0.5 }
        // A lossless copy runs with no processing tap where the lossy one has one, so the two decks
        // take different times to sound once told to play.
        let standby: PlaybackDeckID = testHarness.engine.activeDeckID == .deckA ? .deckB : .deckA
        testHarness.processors[standby]?.alters = copyHasTap

        testHarness.engine.replaceCurrent(with: better)
        await waitUntil("the copy is swapped in", timeout: 20) { testHarness.engine.currentItem?.id == better.id }
        return try XCTUnwrap(testHarness.engine.lastSwap, "the swap cut over instead of crossing over")
    }

    func testTheCopyIsStartedInStepWithThePlayingOneWhenItHasNoTap() async throws {
        let landed = try await swap(copyHasTap: false)
        XCTAssertTrue(landed.inStep, "the copy was started by the host clock")
        XCTAssertEqual(
            landed.skew, 0, accuracy: 0.04,
            "the copy began \(Int(landed.skew * 1_000)) ms off the playhead (negative: a repeat)")
    }

    func testTheCopyIsStartedInStepWithThePlayingOneWhenItHasATap() async throws {
        let landed = try await swap(copyHasTap: true)
        XCTAssertTrue(landed.inStep, "the copy was started by the host clock")
        XCTAssertEqual(
            landed.skew, 0, accuracy: 0.04,
            "the copy began \(Int(landed.skew * 1_000)) ms off the playhead (negative: a repeat)")
    }

    func testAutomaticUpgradeKeepsPlayingWhenTheReplacementCannotOpen() async throws {
        let current = try tone(20, frequency: 440, name: "swap-keep-current")
        let missing = PlayableItem(
            id: "unavailable", title: "Track", artist: "Artist",
            source: .asset {
                throw URLError(.resourceUnavailable)
            })
        let player = harness(queue: [current])
        player.engine.load(current, playWhenReady: true)
        await waitUntil("original is playing", timeout: 10) { player.engine.isPlaying && player.engine.position > 0.5 }
        let position = player.engine.position

        player.engine.replaceCurrent(with: missing, whenReady: { true })

        await waitUntil("the failed upgrade leaves the current player advancing", timeout: 10) {
            !player.engine.isSwappingRendition && player.engine.position > position + 0.25
        }
        XCTAssertEqual(player.engine.currentItem?.id, current.id)
        XCTAssertTrue(player.engine.isPlaying)
        XCTAssertNil(player.engine.lastError)
    }

    func testPausedUpgradeKeepsTheOriginalLoadedWhenTheReplacementCannotOpen() async throws {
        let current = try tone(20, name: "swap-keep-paused")
        let missing = PlayableItem(
            id: "unavailable", title: "Track", artist: "Artist",
            source: .asset {
                throw URLError(.resourceUnavailable)
            })
        let player = harness(queue: [current])
        player.engine.load(current, startingAt: 4, playWhenReady: false)
        await waitUntil("original is ready at the paused playhead") {
            player.engine.currentItem?.id == current.id && !player.engine.isBuffering
        }

        player.engine.replaceCurrent(with: missing, whenReady: { true })

        await waitUntil("the replacement is rejected") { !player.engine.isSwappingRendition }
        XCTAssertEqual(player.engine.currentItem?.id, current.id)
        XCTAssertFalse(player.engine.playWhenReady)
        XCTAssertEqual(player.engine.position, 4, accuracy: 0.1)
        XCTAssertNil(player.engine.lastError)
    }

    func testReadyUpgradePreservesAStationaryPlayhead() async throws {
        let current = try tone(20, name: "swap-paused")
        let replacement = try tone(20, name: "swap-paused-upgraded")
        let player = harness(queue: [current])
        player.engine.load(current, startingAt: 4, playWhenReady: false)
        await waitUntil("original is ready at the paused playhead") {
            player.engine.currentItem?.id == current.id && !player.engine.isBuffering
        }

        player.engine.replaceCurrent(with: replacement, whenReady: { true })

        await waitUntil("the ready replacement became current") {
            player.engine.currentItem?.id == replacement.id && !player.engine.isBuffering
        }
        XCTAssertFalse(player.engine.playWhenReady)
        XCTAssertEqual(player.engine.position, 4, accuracy: 0.1)
    }
}
