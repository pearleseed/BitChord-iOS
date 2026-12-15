import BitChordCore
import XCTest

@testable import Playback

/// Arms the standard 6 s crossfade on a 30 s track and starts it (handoff at 24 s).
@MainActor
func startStandardFade(
    _ host: FakeCrossfadeHost, _ controller: CrossfadeController, at position: TimeInterval = 24
) {
    host.deckA.position = 20
    controller.tick()
    host.deckB.isReadyToPlay = true
    host.deckA.position = position
    controller.tick()
}

func equalPower(_ progress: Double) -> (rise: Float, fall: Float) {
    (Float(sin(progress * .pi / 2)), Float(cos(progress * .pi / 2)))
}

@MainActor
final class CrossfadeTimingTests: XCTestCase {
    func testArmsFourSecondsBeforeTheFadeIsDue() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        host.deckA.position = 19.9
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(host.armed.isEmpty)

        host.deckA.position = 20
        controller.tick()
        XCTAssertEqual(controller.phase, .arming)
        XCTAssertEqual(host.armed.first?.item.id, "two")
        XCTAssertEqual(host.armed.first?.cue, 0)
        XCTAssertEqual(host.armed.first?.rate, 1)
        XCTAssertTrue(host.transitioning)
        XCTAssertEqual(host.deckB.volume, 0, "the incoming track arms silent")
        XCTAssertEqual(host.deckA.volume, 1)
    }

    func testFadeStartsAtTheFadePointOnceTheIncomingTrackIsReady() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 23.9
        controller.tick()
        XCTAssertEqual(controller.phase, .arming)
        XCTAssertEqual(host.handoffs, 0)

        host.deckA.position = 24
        controller.tick()
        XCTAssertEqual(controller.phase, .fading)
        XCTAssertEqual(host.handoffs, 1, "the session moves as the incoming track starts, not when the blend ends")
        XCTAssertTrue(host.active === host.deckB)
        XCTAssertTrue(host.deckB.playWhenReady)
        XCTAssertEqual(host.deckB.volume, 0)
    }

    func testWaitsForAnIncomingTrackThatIsNotReadyYet() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        host.deckA.position = 24.5
        controller.tick()
        XCTAssertEqual(controller.phase, .arming)
        host.deckB.isReadyToPlay = true
        controller.tick()
        XCTAssertEqual(controller.phase, .fading)
    }

    func testGivesUpOnAnIncomingTrackThatNeverGetsReady() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        host.now += 11.9
        controller.tick()
        XCTAssertEqual(controller.phase, .arming)
        host.now += 0.2
        controller.tick()
        XCTAssertEqual(controller.phase, .idle, "past the arm timeout the queue moves on plainly")
        XCTAssertEqual(host.deckB.retiredCount, 1)
        XCTAssertEqual(host.handoffs, 0)
        XCTAssertEqual(host.deckA.volume, 1)
        XCTAssertFalse(host.transitioning)
    }

    func testFadeLengthIsCappedAtAThirdOfTheOutgoingTrack() {
        let host = FakeCrossfadeHost.playing(duration: 12)
        let controller = CrossfadeController(host: host)
        host.deckA.position = 3.9
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        host.deckA.position = 4
        controller.tick()
        XCTAssertEqual(controller.phase, .arming, "a 6 s fade on a 12 s track is cut to 4 s, armed 4 s ahead")
        XCTAssertEqual(controller.currentSpec?.overlap, 4)
        XCTAssertEqual(CrossfadeController.fadeLength(configured: 12, duration: 240), 12)
        XCTAssertEqual(CrossfadeController.fadeLength(configured: 12, duration: 30), 10)
        XCTAssertEqual(CrossfadeController.fadeLength(configured: 6, duration: nil), 6)
    }

    func testNoCrossfadeWhenItIsOff() {
        let host = FakeCrossfadeHost.playing()
        host.crossfadeSeconds = 0
        let controller = CrossfadeController(host: host)
        for position in stride(from: 20.0, through: 29.9, by: 0.5) {
            host.deckA.position = position
            controller.tick()
        }
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(host.armed.isEmpty)
    }

    func testTickCadenceFollowsThePhase() {
        XCTAssertEqual(CrossfadeController.step(for: .idle), 0.25)
        XCTAssertEqual(CrossfadeController.step(for: .arming), 0.04)
        XCTAssertEqual(CrossfadeController.step(for: .fading), 0.03)
        XCTAssertEqual(CrossfadeController.step(for: .bailing), 0.015)
    }
}

@MainActor
final class CrossfadeCurveTests: XCTestCase {
    func testEqualPowerGainsHoldConstantPowerAcrossTheFade() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        startStandardFade(host, controller)
        for position in [0.0, 1.5, 3, 4.5] {
            host.deckB.position = position
            controller.tick()
            let expected = equalPower(position / 6)
            XCTAssertEqual(host.deckB.volume, expected.rise, accuracy: 0.0001, "incoming at \(position)s")
            XCTAssertEqual(host.deckA.volume, expected.fall, accuracy: 0.0001, "outgoing at \(position)s")
            let power = host.deckA.volume * host.deckA.volume + host.deckB.volume * host.deckB.volume
            XCTAssertEqual(power, 1, accuracy: 0.0001, "no dip in the middle of the blend")
        }
        host.deckB.position = 6
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.deckB.volume, 1)
        XCTAssertEqual(host.deckA.retiredCount, 1, "the outgoing deck goes back in the drawer")
        XCTAssertEqual(host.deckA.volume, 1, "retired at full volume, ready to be the next incoming deck")
        XCTAssertNotNil(controller.timeSinceTransition())
    }

    func testFadeTightensForAShortIncomingTrack() {
        let host = FakeCrossfadeHost.playing(incoming: 9)
        let controller = CrossfadeController(host: host)
        startStandardFade(host, controller)
        host.deckB.position = 1.5
        controller.tick()
        XCTAssertEqual(host.deckB.volume, equalPower(0.5).rise, accuracy: 0.0001, "a 9 s track caps the span at 3 s")
        host.deckB.position = 3
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
    }

    func testAFadeIntoATrackOpenedPastItsSilentIntroRunsFromWhereItOpened() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        // Skip silence opened the standby past a 2 s silent intro instead of at the spec's cue of 0.
        host.deckB.position = 2
        host.deckB.isReadyToPlay = true
        host.deckA.position = 24
        controller.tick()
        XCTAssertEqual(controller.phase, .fading)
        controller.tick()
        XCTAssertEqual(
            host.deckB.volume, 0, accuracy: 0.0001, "the fade starts at its start, not a third of the way in")
        host.deckB.position = 5
        controller.tick()
        XCTAssertEqual(host.deckB.volume, equalPower(0.5).rise, accuracy: 0.0001)
        XCTAssertEqual(host.deckA.volume, equalPower(0.5).fall, accuracy: 0.0001)
    }

    func testAPauseParksTheFadeAndTakesTheOtherDeckWithIt() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        startStandardFade(host, controller)
        host.deckA.playWhenReady = true
        host.deckB.position = 3
        controller.tick()
        let parked = (host.deckA.volume, host.deckB.volume)

        host.deckB.playWhenReady = false
        controller.tick()
        XCTAssertFalse(host.deckA.playWhenReady, "the outgoing half follows the session's pause")
        host.now += 30
        controller.tick()
        XCTAssertEqual(host.deckA.volume, parked.0)
        XCTAssertEqual(host.deckB.volume, parked.1)
        XCTAssertEqual(controller.phase, .fading)

        host.deckB.playWhenReady = true
        controller.syncTransport()
        XCTAssertTrue(host.deckA.playWhenReady)
    }

    func testTheOutgoingTrackEndingFinishesTheFade() {
        let host = FakeCrossfadeHost.playing()
        let controller = CrossfadeController(host: host)
        startStandardFade(host, controller)
        host.deckB.position = 2
        controller.tick()
        host.deckA.hasEnded = true
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.deckB.volume, 1)
    }
}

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

    func testStartFadePublishesFadingBeforeHandoffAndPreservesReentrantBail() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.planner = StubPlanner(
            spec: TransitionSpec(
                startTime: 22, overlap: 8, incomingRate: 1.03,
                filters: .ride(TransitionFilterRide(style: .djFilter, filterSweep: 1))))
        let controller = CrossfadeController(host: host)

        var phaseDuringHandoff: TransitionHandoffPhase?
        var mixInProgressDuringHandoff: Bool?
        host.onHandOffToStandby = { [unowned host] in
            phaseDuringHandoff = host.handoff?.phase
            mixInProgressDuringHandoff = host.mixInProgress
        }

        host.deckA.position = 18
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 22
        controller.tick()

        XCTAssertEqual(phaseDuringHandoff, .fading)
        XCTAssertEqual(mixInProgressDuringHandoff, true)
        XCTAssertEqual(controller.phase, .fading)
        XCTAssertTrue(host.mixInProgress)
        XCTAssertEqual(host.handoff?.phase, .fading)

        // If `handOffToStandby()` synchronously bails via `onSkipRequested()`, the cancellation
        // must survive `startFade()` returning instead of being overwritten back to `.fading`.
        let bailHost = FakeCrossfadeHost.playing()
        bailHost.automixActive = true
        bailHost.planner = StubPlanner(
            spec: TransitionSpec(
                startTime: 22, overlap: 8, incomingRate: 1.03,
                filters: .ride(TransitionFilterRide(style: .djFilter, filterSweep: 1))))
        let bailController = CrossfadeController(host: bailHost)

        var phaseBeforeReentrantBail: TransitionHandoffPhase?
        var mixBeforeReentrantBail: Bool?
        bailHost.onHandOffToStandby = { [unowned bailHost, unowned bailController] in
            phaseBeforeReentrantBail = bailHost.handoff?.phase
            mixBeforeReentrantBail = bailHost.mixInProgress
            bailController.onSkipRequested()
        }

        bailHost.deckA.position = 18
        bailController.tick()
        bailHost.deckB.isReadyToPlay = true
        bailHost.deckA.position = 22
        bailController.tick()

        XCTAssertEqual(phaseBeforeReentrantBail, .fading)
        XCTAssertEqual(mixBeforeReentrantBail, true)
        XCTAssertFalse(bailHost.mixInProgress)
        XCTAssertEqual(bailHost.handoff?.phase, .cancelled)
        XCTAssertEqual(bailController.phase, .bailing)
    }
}
