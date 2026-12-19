import BitChordCore
import XCTest

@testable import Playback

@MainActor
final class CrossfadeInterruptionTests: XCTestCase {
    func testASkipWhileArmingDiscardsTheStandbySilently() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        controller.onSkipRequested()
        XCTAssertEqual(controller.phase, .idle, "nothing was audible, so there is no ramp to run")
        XCTAssertEqual(host.deckB.retiredCount, 1)
        XCTAssertEqual(host.deckA.volume, 1)
        XCTAssertEqual(host.handoffs, 0)
    }

    func testASkipAfterTheHandoffRampsTheOutgoingTrackAway() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        startStandardFade(host, controller)
        host.deckB.position = 3
        controller.tick()
        let from = host.deckA.volume
        controller.onSkipRequested()
        XCTAssertEqual(controller.phase, .bailing)
        XCTAssertEqual(host.deckB.volume, 1, "the track the session is on comes up at once")
        XCTAssertFalse(host.mixInProgress)

        host.now += CrossfadeController.bailDuration / 2
        controller.tick()
        XCTAssertEqual(host.deckA.volume, from * equalPower(0.5).fall, accuracy: 0.001)
        host.now += CrossfadeController.bailDuration
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.deckA.retiredCount, 1)
    }

    func testASeekDuringTheFadeEndsIt() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        startStandardFade(host, controller)
        controller.onSeek()
        XCTAssertEqual(controller.phase, .bailing)
    }

    func testPausingWhileArmedAbandonsTheTransition() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        host.deckA.playWhenReady = false
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.deckB.retiredCount, 1)
    }

    func testAQueueChangeWhileArmingBailsButTheSameNextItemDoesNot() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        controller.onUpcomingChanged(to: "two")
        XCTAssertEqual(controller.phase, .arming, "an append further down the queue doesn't change the incoming track")
        controller.onUpcomingChanged(to: "three")
        XCTAssertEqual(controller.phase, .idle)
    }

    func testArmFailureAndErrorsBail() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        controller.onArmFailed(itemID: "other")
        XCTAssertEqual(controller.phase, .arming)
        controller.onArmFailed(itemID: "two")
        XCTAssertEqual(controller.phase, .idle)

        controller.tick()
        XCTAssertEqual(controller.phase, .arming)
        controller.onError()
        XCTAssertEqual(controller.phase, .idle)

        controller.tick()
        controller.onActiveAdvanced()
        XCTAssertEqual(controller.phase, .idle, "the session deck moved on by itself before the standby was ready")
    }

    func testSwitchingCrossfadeOffMidFadeFinishesIt() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        startStandardFade(host, controller)
        host.deckB.position = 1
        controller.tick()
        host.crossfadeSeconds = 0
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.deckB.volume, 1)
    }

    func testABailOpensBothFilters() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.planner = StubPlanner(
            spec: TransitionSpec(
                startTime: 22, overlap: 8, filters: .ride(TransitionFilterRide(style: .djFilter, filterSweep: 1))))
        let controller = CrossfadeController(host: host)
        host.deckA.position = 18
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 22
        controller.tick()
        host.deckB.position = 2
        controller.tick()
        XCTAssertFalse(host.deckA.filter.isOpen)
        controller.onSkipRequested()
        XCTAssertTrue(host.deckA.filter.isOpen)
        XCTAssertTrue(host.deckB.filter.isOpen)
    }

    func testSeekDuringSmartFilteredFadeBailsOpensFiltersAndRetiresOutgoingDeck() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.planner = StubPlanner(
            spec: TransitionSpec(
                startTime: 22, overlap: 8, incomingRate: 1.03,
                filters: .ride(TransitionFilterRide(style: .djFilter, filterSweep: 1))))
        let controller = CrossfadeController(host: host)
        host.deckA.position = 18
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 22
        controller.tick()
        host.deckB.position = 2
        controller.tick()
        XCTAssertEqual(controller.phase, .fading)
        XCTAssertFalse(host.deckA.filter.isOpen)

        controller.onSeek()
        XCTAssertEqual(controller.phase, .bailing)
        XCTAssertFalse(host.mixInProgress)
        XCTAssertEqual(host.deckB.volume, 1)
        XCTAssertTrue(host.deckA.filter.isOpen)
        XCTAssertTrue(host.deckB.filter.isOpen)
        XCTAssertEqual(host.handoff?.phase, .cancelled)
        XCTAssertEqual(host.handoff?.progress, 0.0)
        XCTAssertEqual(host.handoff?.elapsedMs, 0)

        host.now += CrossfadeController.bailDuration
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.deckA.retiredCount, 1)
    }

    func testHandoffPublishesMonotonicIDsAndBoundedProgress() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.planner = StubPlanner(spec: TransitionSpec(startTime: 22, overlap: 8))
        let controller = CrossfadeController(host: host)

        host.deckA.position = 18
        controller.tick()
        XCTAssertEqual(host.handoff?.id, 1)
        XCTAssertEqual(host.handoff?.phase, .armed)
        XCTAssertEqual(host.handoff?.progress, 0.0)

        host.deckB.isReadyToPlay = true
        host.deckA.position = 22
        controller.tick()
        host.deckB.position = 0.01
        controller.tick()
        XCTAssertEqual(host.handoff?.id, 1)
        XCTAssertEqual(host.handoff?.phase, .fading)
        XCTAssertEqual(host.handoff?.outgoingTrackID, "one")
        XCTAssertEqual(host.handoff?.incomingTrackID, "two")

        host.deckB.position = 2
        controller.tick()
        let firstProgress = host.handoff?.progress ?? -1
        XCTAssertEqual(firstProgress, 0.25, accuracy: 0.02)

        host.deckB.position = 6
        controller.tick()
        let secondProgress = host.handoff?.progress ?? -1
        XCTAssertGreaterThan(secondProgress, firstProgress)
        XCTAssertLessThanOrEqual(secondProgress, 1.0)

        host.deckB.position = 8
        controller.tick()
        XCTAssertEqual(host.handoff?.id, 1)
        XCTAssertEqual(host.handoff?.phase, .completed)
        XCTAssertEqual(host.handoff?.progress, 1.0)

        // Idle skip clears a previously completed handoff, and a subsequent transition gets id 2.
        controller.onSkipRequested()
        XCTAssertNil(host.handoff)

        host.upcoming = FakeCrossfadeHost.item("three", duration: 30)
        host.upcomingDuration = 30
        host.deckB.position = 18
        controller.tick()
        XCTAssertEqual(host.handoff?.id, 2)
        XCTAssertEqual(host.handoff?.phase, .armed)
    }

    func testSkipAndAutomixSwitchOffEmitCancelledHandoff() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.planner = StubPlanner(spec: TransitionSpec(startTime: 22, overlap: 8))
        let controller = CrossfadeController(host: host)

        host.deckA.position = 18
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 22
        controller.tick()
        host.deckB.position = 4
        controller.tick()
        XCTAssertEqual(host.handoff?.phase, .fading)

        controller.onSkipRequested()
        XCTAssertEqual(host.handoff?.phase, .cancelled)
        XCTAssertEqual(host.handoff?.progress, 0.0)
        XCTAssertEqual(host.handoff?.elapsedMs, 0)

        // Switching Automix off mid-fade also cancels the handoff with zero progress.
        let secondHost = FakeCrossfadeHost.playing()
        secondHost.automixActive = true
        secondHost.planner = StubPlanner(spec: TransitionSpec(startTime: 22, overlap: 8))
        let secondController = CrossfadeController(host: secondHost)
        secondHost.deckA.position = 18
        secondController.tick()
        secondHost.deckB.isReadyToPlay = true
        secondHost.deckA.position = 22
        secondController.tick()
        secondHost.deckB.position = 3
        secondController.tick()
        secondHost.automixActive = false
        secondController.tick()
        XCTAssertEqual(secondHost.handoff?.phase, .cancelled)
        XCTAssertEqual(secondHost.handoff?.progress, 0.0)
    }
}

extension CrossfadeInterruptionTests {
    func testStartFadePublishesFadingBeforeHandoffAndPreservesReentrantBail() {
        var phaseDuringHandoff: TransitionHandoffPhase?
        var mixInProgressDuringHandoff: Bool?
        let (host, controller) = armAndStartAutomix { host, _ in
            phaseDuringHandoff = host.handoff?.phase
            mixInProgressDuringHandoff = host.mixInProgress
        }
        XCTAssertEqual(phaseDuringHandoff, .fading)
        XCTAssertEqual(mixInProgressDuringHandoff, true)
        XCTAssertEqual(controller.phase, .fading)
        XCTAssertTrue(host.mixInProgress)
        XCTAssertEqual(host.handoff?.phase, .fading)

        // If `handOffToStandby()` synchronously bails via `onSkipRequested()`, the cancellation
        // must survive `startFade()` returning instead of being overwritten back to `.fading`.
        var phaseBeforeReentrantBail: TransitionHandoffPhase?
        var mixBeforeReentrantBail: Bool?
        let (bailHost, bailController) = armAndStartAutomix { host, controller in
            phaseBeforeReentrantBail = host.handoff?.phase
            mixBeforeReentrantBail = host.mixInProgress
            controller.onSkipRequested()
        }
        XCTAssertEqual(phaseBeforeReentrantBail, .fading)
        XCTAssertEqual(mixBeforeReentrantBail, true)
        XCTAssertFalse(bailHost.mixInProgress)
        XCTAssertEqual(bailHost.handoff?.phase, .cancelled)
        XCTAssertEqual(bailController.phase, .bailing)
    }

    private func armAndStartAutomix(
        onHandoff: @escaping @MainActor (FakeCrossfadeHost, CrossfadeController) -> Void
    ) -> (FakeCrossfadeHost, CrossfadeController) {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.planner = StubPlanner(
            spec: TransitionSpec(
                startTime: 22, overlap: 8, incomingRate: 1.03,
                filters: .ride(TransitionFilterRide(style: .djFilter, filterSweep: 1))))
        let controller = CrossfadeController(host: host)
        host.onHandOffToStandby = { [unowned host, unowned controller] in onHandoff(host, controller) }
        host.deckA.position = 18
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 22
        controller.tick()
        host.deckB.position = 0.01
        controller.tick()
        return (host, controller)
    }
}
