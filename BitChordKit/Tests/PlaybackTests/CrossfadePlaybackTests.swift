import AVFoundation
import XCTest

@testable import Playback

/// Crossfades and Automix transitions executed on the engine's two real players.
@MainActor
final class CrossfadePlaybackTests: EngineTestCase {
    struct Sample {
        var phase: CrossfadeController.Phase
        var volumeA: Float
        var volumeB: Float
        var playingA: Bool
        var playingB: Bool
        var currentID: String?
        var positionA: TimeInterval
        var positionB: TimeInterval
        var rateA: Float
        var rateB: Float
    }

    /// Samples both decks every 10 ms until `until` holds.
    func sample(
        _ testHarness: EngineHarness, timeout: TimeInterval = 10, until done: @MainActor () -> Bool
    ) async
        -> [Sample]
    {
        var samples: [Sample] = []
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !done() {
            let first = testHarness.engine.deck(.deckA)
            let second = testHarness.engine.deck(.deckB)
            samples.append(
                Sample(
                    phase: testHarness.engine.crossfade.phase,
                    volumeA: first.volume,
                    volumeB: second.volume,
                    playingA: first.isPlaying,
                    playingB: second.isPlaying,
                    currentID: testHarness.engine.currentItem?.id,
                    positionA: first.position,
                    positionB: second.position,
                    rateA: first.player.rate,
                    rateB: second.player.rate
                ))
            await pause(for: 0.01)
        }
        return samples
    }

    func testBothTracksOverlapWithEqualPowerGains() async throws {
        // A fade long enough that a machine busy enough to start the incoming player late still
        // leaves most of it to measure.
        let first = try tone(6, frequency: 440, name: "xfade-1")
        let second = try tone(6, frequency: 660, name: "xfade-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.crossfadeDuration = 2
        testHarness.engine.load(first, playWhenReady: true)
        let outgoing = testHarness.engine.activeDeckID
        let incoming: PlaybackDeckID = outgoing == .deckA ? .deckB : .deckA

        let samples = await sample(testHarness) {
            testHarness.engine.currentItem?.id == second.id && !testHarness.engine.isTransitioning
        }
        XCTAssertEqual(testHarness.delegate.changes.map(\.reason), [.requested, .crossfade])
        XCTAssertEqual(
            testHarness.engine.activeDeckID, incoming, "the session moved onto the deck that started the incoming track"
        )

        let fading = samples.filter { $0.phase == .fading }
        XCTAssertGreaterThan(fading.count, 50, "a 2 s fade sampled every 10 ms")
        func volumes(_ text: Sample) -> (out: Float, in: Float) {
            outgoing == .deckA ? (text.volumeA, text.volumeB) : (text.volumeB, text.volumeA)
        }
        // Both audible at once, both players running.
        let overlapping = fading.filter { volumes($0).out > 0.2 && volumes($0).in > 0.2 && $0.playingA && $0.playingB }
        XCTAssertGreaterThan(overlapping.count, 20, "the two tracks are heard together for a real stretch of the fade")
        // Equal power throughout: rise² + fall² = 1, so no dip in the middle.
        for (index, text) in fading.enumerated() {
            let value = volumes(text)
            XCTAssertEqual(
                value.out * value.out + value.in * value.in, 1, accuracy: 0.02,
                "sample \(index) of \(fading.count): \(text)")
        }
        // The incoming track rises and the outgoing one falls, monotonically.
        let incomingVolumes = fading.map { volumes($0).in }
        let outgoingVolumes = fading.map { volumes($0).out }
        XCTAssertEqual(incomingVolumes, incomingVolumes.sorted())
        XCTAssertEqual(outgoingVolumes, outgoingVolumes.sorted(by: >))
        XCTAssertLessThan(incomingVolumes.first ?? 1, 0.25)
        XCTAssertGreaterThan(incomingVolumes.last ?? 0, 0.85)

        // Metadata flipped as the incoming track became audible, not when the blend ended.
        let firstFading = try XCTUnwrap(fading.first)
        XCTAssertEqual(firstFading.currentID, second.id)
        // Arming happened, silently, before the fade.
        let arming = samples.filter { $0.phase == .arming }
        XCTAssertFalse(arming.isEmpty)
        for text in arming {
            XCTAssertEqual(outgoing == .deckA ? text.volumeB : text.volumeA, 0, "the standby is silent while it arms")
        }

        // Afterwards the outgoing deck is retired: emptied and back at full volume.
        XCTAssertNil(testHarness.engine.deck(outgoing).current)
        XCTAssertEqual(testHarness.engine.deck(outgoing).volume, 1)
        XCTAssertEqual(testHarness.engine.deck(incoming).volume, 1)
        XCTAssertTrue(testHarness.engine.isPlaying)
        XCTAssertFalse(testHarness.engine.isSmartMixInProgress, "a plain crossfade is not advertised as a mix")
    }

    /// Taking the queued item off a player this near its item's end cuts the outgoing track's sound
    /// just as the incoming one starts. It stays on the player, unused, until the deck retires.
    func testTheHandoffLeavesTheOutgoingPlayersQueueInPlace() async throws {
        let first = try tone(4, name: "xfade-queue-1")
        let second = try tone(4, frequency: 550, name: "xfade-queue-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.crossfadeDuration = 1
        testHarness.engine.load(first, playWhenReady: true)
        let deck = testHarness.engine.deck(testHarness.engine.activeDeckID)
        await waitUntil("preloaded") { deck.queued?.item.id == second.id }
        let queuedItem = try XCTUnwrap(deck.queued).playerItem

        await waitUntil("handoff", timeout: 8) { testHarness.engine.currentItem?.id == second.id }

        XCTAssertTrue(deck.player.items().contains(queuedItem), "still on the player while the outgoing track is heard")
        XCTAssertNil(deck.queued)
        XCTAssertEqual(deck.player.actionAtItemEnd, .pause, "and it never goes on to it")

        await waitUntil("the fade over", timeout: 8) { !testHarness.engine.isTransitioning }
        XCTAssertTrue(deck.player.items().isEmpty, "gone with the deck")
    }

    func testTheFadeStartsWhereTheOutgoingTrackHasOverlapLeft() async throws {
        let first = try tone(4, name: "xfade-timing-1")
        let second = try tone(4, frequency: 550, name: "xfade-timing-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.crossfadeDuration = 1
        testHarness.engine.load(first, playWhenReady: true)
        let outgoing = testHarness.engine.activeDeckID
        await waitUntil("handoff", timeout: 8) { testHarness.engine.currentItem?.id == second.id }
        // Handed off with about a second of the outgoing track left.
        let timestamp = testHarness.engine.deck(outgoing).position
        XCTAssertEqual(timestamp, 3, accuracy: 0.25)
    }

    func testASkipDuringTheFadeRampsTheOutgoingTrackAway() async throws {
        let first = try tone(4, name: "xfade-skip-1")
        let second = try tone(5, frequency: 550, name: "xfade-skip-2")
        let third = try tone(3, frequency: 770, name: "xfade-skip-3")
        let testHarness = harness(queue: [first, second, third])
        testHarness.engine.crossfadeDuration = 2
        testHarness.engine.load(first, playWhenReady: true)
        let outgoing = testHarness.engine.activeDeckID
        await waitUntil("fading", timeout: 8) { testHarness.engine.crossfade.phase == .fading }
        await pause(for: 0.3)

        // Next pressed mid-blend: crossfade is for tracks running out, not for skips.
        XCTAssertTrue(testHarness.engine.skipToNext())
        XCTAssertEqual(testHarness.engine.currentItem?.id, third.id)
        XCTAssertEqual(testHarness.engine.crossfade.phase, .bailing)
        await waitUntil("bail finished", timeout: 2) { !testHarness.engine.isTransitioning }
        XCTAssertNil(testHarness.engine.deck(outgoing).current, "the old tail is gone")
        await waitUntil("third playing") { testHarness.engine.isPlaying }
        XCTAssertEqual(testHarness.engine.deck(testHarness.engine.activeDeckID).volume, 1)
    }

    func testASeekDuringTheFadeEndsIt() async throws {
        let first = try tone(4, name: "xfade-seek-1")
        let second = try tone(6, frequency: 550, name: "xfade-seek-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.crossfadeDuration = 2
        testHarness.engine.load(first, playWhenReady: true)
        await waitUntil("fading", timeout: 8) { testHarness.engine.crossfade.phase == .fading }
        testHarness.engine.seek(to: 3)
        await waitUntil("bail finished", timeout: 2) { !testHarness.engine.isTransitioning }
        XCTAssertEqual(testHarness.engine.currentItem?.id, second.id)
        XCTAssertEqual(testHarness.engine.deck(testHarness.engine.activeDeckID).volume, 1)
        await waitUntil("playing from the seek") { testHarness.engine.isPlaying && testHarness.engine.position > 3 }
    }

    func testPausingMidFadeParksBothDecks() async throws {
        let first = try tone(4, name: "xfade-pause-1")
        let second = try tone(6, frequency: 550, name: "xfade-pause-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.crossfadeDuration = 2.5
        testHarness.engine.load(first, playWhenReady: true)
        // Pause during real overlap, even when starting the incoming decoder takes longer than usual.
        guard
            await waitUntil(
                "both decks audible", timeout: 8,
                {
                    let firstDeck = testHarness.engine.deck(.deckA)
                    let secondDeck = testHarness.engine.deck(.deckB)
                    return testHarness.engine.crossfade.phase == .fading
                        && firstDeck.isPlaying && secondDeck.isPlaying
                        && firstDeck.volume > 0.05 && secondDeck.volume > 0.05
                })
        else { return }
        testHarness.engine.pause()
        await waitUntil("both decks stopped") {
            !testHarness.engine.deck(.deckA).isPlaying && !testHarness.engine.deck(.deckB).isPlaying
        }
        // A paused AVPlayer settles its reported position onto the audio it had rendered, which
        // moves the fade one last small step; after that it holds.
        await pause(for: 0.3)
        XCTAssertNil(testHarness.engine.tasks.ticker)
        let parked = (testHarness.engine.deck(.deckA).volume, testHarness.engine.deck(.deckB).volume)
        await pause(for: 0.5)
        XCTAssertEqual(testHarness.engine.crossfade.phase, .fading, "a pause parks the fade rather than ending it")
        XCTAssertEqual(testHarness.engine.deck(.deckA).volume, parked.0, accuracy: 0.03)
        XCTAssertEqual(testHarness.engine.deck(.deckB).volume, parked.1, accuracy: 0.03)

        testHarness.engine.play()
        await waitUntil("both decks running again") {
            testHarness.engine.deck(.deckA).isPlaying && testHarness.engine.deck(.deckB).isPlaying
        }
        await waitUntil("fade completes", timeout: 6) { !testHarness.engine.isTransitioning }
    }
}

/// A planner that always answers with the same spec, and remembers what it was asked.
@MainActor
final class FixedPlanner: TransitionPlanning {
    var spec: TransitionSpec?
    var contexts: [TransitionContext] = []

    init(spec: TransitionSpec?) {
        self.spec = spec
    }

    func transitionSpec(for context: TransitionContext) -> TransitionSpec? {
        contexts.append(context)
        return spec
    }
}

extension CrossfadePlaybackTests {
    func testAnAutomixSpecIsExecutedWithItsCueRateAndFilters() async throws {
        let first = try tone(5, name: "automix-1")
        let second = try tone(8, frequency: 550, name: "automix-2")
        let third = try tone(8, name: "automix-3")
        let testHarness = harness(queue: [first, second, third])
        let planner = FixedPlanner(spec: Self.automixFilterSpec)
        testHarness.engine.transitionPlanner = planner
        testHarness.engine.automixEnabled = true
        testHarness.engine.load(first, playWhenReady: true)
        let outgoing = testHarness.engine.activeDeckID
        let incoming: PlaybackDeckID = outgoing == .deckA ? .deckB : .deckA

        await waitUntil("window shown") { testHarness.engine.transitionWindow != nil }
        XCTAssertEqual(testHarness.engine.transitionWindow?.start ?? 0, 0.5, accuracy: 0.01)
        XCTAssertEqual(testHarness.engine.transitionWindow?.end ?? 0, 0.8, accuracy: 0.01)

        let samples = await sample(testHarness) {
            testHarness.engine.currentItem?.id == second.id && !testHarness.engine.isTransitioning
        }
        try assertAutomixBlend(
            samples, in: testHarness, decks: (out: outgoing, in: incoming), planner: planner,
            items: (first: first.id, second: second.id))
        planner.spec = nil
        await waitUntil("preload resumes") { testHarness.engine.active.queued?.item.id == third.id }
    }

    private static var automixFilterSpec: TransitionSpec {
        TransitionSpec(
            startTime: 2.5, overlap: 1.5, incomingCueTime: 1.0, incomingRate: 1.25,
            filters: .keyframes(
                incoming: [
                    TransitionFilterKeyframe(progress: 0, cutoffs: .init(lowPassHz: 20_000, highPassHz: 800)),
                    TransitionFilterKeyframe(progress: 1, cutoffs: .open)
                ],
                outgoing: [
                    TransitionFilterKeyframe(progress: 0, cutoffs: .open),
                    TransitionFilterKeyframe(progress: 1, cutoffs: .init(lowPassHz: 400, highPassHz: 20))
                ]
            ),
            markerVisible: true
        )
    }

    private func assertAutomixBlend(
        _ samples: [Sample], in testHarness: EngineHarness, decks: (out: PlaybackDeckID, in: PlaybackDeckID),
        planner: FixedPlanner, items: (first: String, second: String)
    ) throws {
        let outgoing = decks.out
        let incoming = decks.in
        let fading = samples.filter { $0.phase == .fading }
        XCTAssertFalse(fading.isEmpty)
        // A playing flag alone misses an outgoing clock frozen by a queue reconfiguration.
        let skew = fading.map { sample in
            let old = outgoing == .deckA ? sample.positionA : sample.positionB
            let new = incoming == .deckA ? sample.positionA : sample.positionB
            return abs((old - 2.5) - (new - 1) / 1.25)
        }
        XCTAssertLessThan(skew.max() ?? .infinity, 0.15)
        let incomingRates = fading.map { incoming == .deckA ? $0.rateA : $0.rateB }.filter { $0 > 0 }
        XCTAssertFalse(incomingRates.isEmpty)
        for rate in incomingRates { XCTAssertEqual(rate, 1.25, accuracy: 0.01) }
        let releaseRates = samples.filter { $0.phase == .releasingTempo }
            .map { incoming == .deckA ? $0.rateA : $0.rateB }
        XCTAssertTrue(releaseRates.contains { $0 > 1.05 && $0 < 1.20 })
        XCTAssertFalse(releaseRates.contains(0), "returning to native tempo must not pause the player")
        XCTAssertTrue(testHarness.engine.deck(incoming).player.automaticallyWaitsToMinimizeStalling)
        XCTAssertEqual(testHarness.engine.deck(incoming).player.defaultRate, 1, accuracy: 0.001)
        XCTAssertEqual(testHarness.delegate.changes.last?.reason, .crossfade)
        XCTAssertNil(testHarness.engine.transitionWindow, "the marker goes as the queue moves on")
        // The incoming track opened at its cue, not at 0:00 (~0.19 s time-pitch look-back).
        let incomingProcessor = try XCTUnwrap(testHarness.processors[incoming])
        let firstFrame = Double(try XCTUnwrap(incomingProcessor.framePositions.first)) / ToneFile.sampleRate
        XCTAssertGreaterThan(firstFrame, 0.65)
        XCTAssertLessThan(firstFrame, 1.1)
        XCTAssertTrue(incomingProcessor.filters.contains { $0.highPassHz > 100 })
        XCTAssertTrue(testHarness.processors[outgoing]?.filters.contains { $0.lowPassHz < 5_000 } == true)
        XCTAssertEqual(incomingProcessor.filters.last, .open)
        XCTAssertEqual(testHarness.processors[outgoing]?.filters.last, .open)
        XCTAssertFalse(planner.contexts.isEmpty)
        XCTAssertEqual(planner.contexts.first?.outgoing.id, items.first)
        XCTAssertEqual(planner.contexts.first?.incoming.id, items.second)
    }

    func testAPlanMarkedAsARealMixLightsTheScrubber() async throws {
        let first = try tone(4, name: "automix-real-1")
        let second = try tone(6, frequency: 550, name: "automix-real-2")
        let testHarness = harness(queue: [first, second])
        let planner = FixedPlanner(spec: TransitionSpec(startTime: 2.5, overlap: 1.2, incomingCueTime: 0.5))
        testHarness.engine.transitionPlanner = planner
        testHarness.engine.automixEnabled = true
        testHarness.engine.load(first, playWhenReady: true)
        await waitUntil("fading", timeout: 8) { testHarness.engine.crossfade.phase == .fading }
        XCTAssertTrue(testHarness.engine.isSmartMixInProgress)
        await waitUntil("done", timeout: 4) { !testHarness.engine.isTransitioning }
        XCTAssertFalse(testHarness.engine.isSmartMixInProgress)
        withExtendedLifetime(planner) {}
    }

    func testSeekingWhilePausedWakesOnlyTheCancellationRamp() async throws {
        let first = try tone(4, name: "parked-seek-1")
        let second = try tone(6, name: "parked-seek-2")
        let session = harness(queue: [first, second])
        defer { withExtendedLifetime(session) {} }
        let engine = session.engine
        engine.crossfadeDuration = 2
        engine.load(first, playWhenReady: true)
        await waitUntil("fading", timeout: 8) { engine.crossfade.phase == .fading }
        engine.pause()
        await waitUntil("parked") { !engine.isPlaying && engine.tasks.ticker == nil }
        engine.seek(to: 3)
        XCTAssertNotNil(engine.tasks.ticker)
        await waitUntil("ramp finished", timeout: 2) { !engine.isTransitioning }
        XCTAssertNil(engine.tasks.ticker)
        XCTAssertNil(engine.tasks.sampler)
        XCTAssertFalse(engine.playWhenReady)
        XCTAssertEqual(engine.active.volume, 1)
    }
}
