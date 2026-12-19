import AVFoundation
import XCTest

@testable import Playback

@MainActor
final class AutomixContinuityTests: XCTestCase {
    func testBlendFollowsOutgoingBeatsAndReleasesTempoGradually() {
        for rate in [0.96, 1.04] {
            let host = FakeCrossfadeHost.playing(duration: 90, incoming: 90)
            host.automixActive = true
            host.planner = StubPlanner(
                spec: TransitionSpec(
                    startTime: 60, overlap: 12, incomingCueTime: 10, incomingRate: rate))
            let controller = CrossfadeController(host: host)
            host.deckA.position = 56
            controller.tick()
            host.deckB.isReadyToPlay = true
            host.deckA.position = 60
            controller.tick()
            host.deckB.position = 10 + 6 * rate
            controller.tick()
            XCTAssertEqual(host.handoff?.elapsedMs, 6000)
            XCTAssertEqual(host.deckB.volume, equalPower(0.5).rise, accuracy: 0.001)
            host.deckB.position = 10 + 12 * rate + 0.001
            controller.tick()
            XCTAssertEqual(host.handoff?.phase, .completed)
            XCTAssertEqual(host.deckB.rate, Float(rate))
            host.deckB.position += 1
            host.now += 1
            controller.tick()
            XCTAssertEqual(host.deckB.rate, Float((rate + 1) / 2), accuracy: 0.001)
            host.deckB.position += 1
            host.now += 1
            controller.tick()
            XCTAssertEqual(host.deckB.rate, 1)
            XCTAssertEqual(controller.phase, .idle)
        }
    }

    func testNoHandoffBeforeIncomingMediaMoves() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 24
        controller.tick()
        XCTAssertTrue(host.deckB.playWhenReady)
        XCTAssertEqual(host.handoffs, 0)
        XCTAssertEqual(host.deckA.volume, 1)
        host.deckB.position = 0.03
        controller.tick()
        XCTAssertEqual(host.handoffs, 1)
        XCTAssertGreaterThan(host.deckB.volume, 0)
    }

    func testScheduledStartKeepsOldQueueUntilPlaybackAndDoesNotTrainLatency() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        let controller = CrossfadeController(host: host)
        controller.startLatency = 0.12
        host.deckA.position = 20
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckB.canSchedule = true
        host.deckA.position = 23.7
        controller.tick()
        XCTAssertEqual(host.deckB.scheduledPosition, 24)
        XCTAssertEqual(host.handoffs, 0)
        host.now += 0.33
        host.deckA.position = 24.03
        host.deckB.position = 0.03
        controller.tick()
        XCTAssertEqual(host.handoffs, 1)
        XCTAssertEqual(controller.startLatency, 0.12)
    }

    func testStalledStartLeavesOldDeckPlaying() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 24
        controller.tick()
        host.now += 2
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.handoffs, 0)
        XCTAssertTrue(host.deckA.isPlaying)
        XCTAssertEqual(host.deckA.volume, 1)
        XCTAssertEqual(host.deckB.retiredCount, 1)
    }

    func testEarlyEndRestoresGainAndSeekCancelsTempoRelease() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.planner = StubPlanner(spec: TransitionSpec(startTime: 24, overlap: 6, incomingRate: 0.96))
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 24
        controller.tick()
        host.deckB.position = 2
        controller.tick()
        host.deckA.hasEnded = true
        controller.tick()
        XCTAssertEqual(host.deckB.volume, 1)
        XCTAssertEqual(controller.phase, .releasingTempo)
        host.deckB.playWhenReady = false
        host.now += 5
        controller.tick()
        XCTAssertEqual(host.deckB.rate, 0.96)
        XCTAssertFalse(controller.needsTicks(playWhenReady: false))
        controller.onSeek()
        XCTAssertEqual(host.deckB.rate, 1)
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.deckA.retiredCount, 1)
    }

    func testLateStartTightensFadeToRemainingWindow() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 24
        controller.tick()
        host.deckA.position = 24.53
        host.deckB.position = 0.03
        controller.tick()
        XCTAssertEqual(host.handoff?.lengthMs, 5500)
        host.deckB.position = 5.501
        controller.tick()
        XCTAssertEqual(host.handoff?.phase, .completed)
    }

    func testNonZeroInitialIncomingGainIsAppliedBeforeStart() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.planner = StubPlanner(
            spec: TransitionSpec(
                startTime: 24, overlap: 6,
                incomingGain: .keyframes([
                    TransitionGainKeyframe(progress: 0, gain: 0.35),
                    TransitionGainKeyframe(progress: 1, gain: 1)
                ])))
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 24
        controller.tick()
        XCTAssertTrue(host.deckB.playWhenReady)
        XCTAssertEqual(host.deckB.volume, 0.35, accuracy: 0.001)
    }

    func testApplyVolumeFallbackClearsTapFadeMode() {
        let deck = PlaybackDeck(id: .deckA, processor: nil)
        deck.fadingThroughTap = true
        deck.volume = 0.4
        XCTAssertFalse(deck.fadingThroughTap)
        XCTAssertEqual(deck.player.volume, 0.4, accuracy: 0.001)
    }
}
