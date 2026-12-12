import BitChordCore
import XCTest

@testable import Playback

@MainActor
final class CrossfadeRuleTests: XCTestCase {
    func testRepeatOneNeverCrossfadesATrackIntoItself() {
        let host = FakeCrossfadeHost.playing()
        host.upcoming = FakeCrossfadeHost.item("one", duration: 30)
        let controller = CrossfadeController(host: host)
        host.deckA.position = 25
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(host.window)
    }

    func testNoTransitionsInAListenTogetherParty() {
        let host = FakeCrossfadeHost.playing()
        host.transitionsSuspended = true
        let controller = CrossfadeController(host: host)
        host.deckA.position = 25
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
    }

    func testNothingQueuedOrNotPlayingMeansNothingToArm() {
        let host = FakeCrossfadeHost.playing()
        host.upcoming = nil
        let controller = CrossfadeController(host: host)
        host.deckA.position = 25
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)

        host.upcoming = FakeCrossfadeHost.item("two", duration: 30)
        host.deckA.playWhenReady = false
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
    }

    func testSleepAfterTrackFadesTheTrackOutInsteadOfTransitioning() {
        let host = FakeCrossfadeHost.playing()
        host.sleepsAfterCurrentTrack = true
        let controller = CrossfadeController(host: host)
        host.deckA.position = 20
        controller.tick()
        XCTAssertEqual(controller.phase, .idle, "no arm lead: nothing is being loaded")
        host.deckA.position = 24
        controller.tick()
        XCTAssertEqual(controller.phase, .sleepFade)
        XCTAssertTrue(host.armed.isEmpty, "no second decoder for a track that will never play")
        host.deckA.position = 27
        controller.tick()
        XCTAssertEqual(host.deckA.volume, equalPower(0.5).fall, accuracy: 0.001)
        host.deckA.position = 30
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.sleepFadesFinished, 1)
        XCTAssertFalse(host.deckA.playWhenReady)
        XCTAssertEqual(host.deckA.volume, 1)
    }

    func testTurningTheSleepTimerOffMidFadeRestoresTheVolume() {
        let host = FakeCrossfadeHost.playing()
        host.sleepsAfterCurrentTrack = true
        let controller = CrossfadeController(host: host)
        host.deckA.position = 25
        controller.tick()
        host.deckA.position = 27
        controller.tick()
        XCTAssertLessThan(host.deckA.volume, 1)
        host.sleepsAfterCurrentTrack = false
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.deckA.volume, 1)
        XCTAssertEqual(host.sleepFadesFinished, 0)
    }

    func testTheTrackEndingBeforeTheFadeOutHandsTheVolumeBackAtOnce() {
        let host = FakeCrossfadeHost.playing()
        host.sleepsAfterCurrentTrack = true
        let controller = CrossfadeController(host: host)
        host.deckA.position = 25
        controller.tick()
        host.deckA.position = 27
        controller.tick()
        XCTAssertEqual(controller.phase, .sleepFade)
        XCTAssertLessThan(host.deckA.volume, 1)
        // The engine saw the track end first and spent the timer; no tick in between.
        host.sleepsAfterCurrentTrack = false
        controller.onSleepTimerCleared()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.deckA.volume, 1)
        XCTAssertFalse(controller.isTransitioning)
    }
}

@MainActor
final class AutomixExecutionTests: XCTestCase {
    func testAPlannedTransitionIsExecutedAsSpecified() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.crossfadeSeconds = 0
        host.playbackSpeed = 1.25
        let spec = TransitionSpec(
            startTime: 20,
            overlap: 8,
            incomingCueTime: 30,
            incomingRate: 1.05,
            filters: .ride(TransitionFilterRide(style: .djFilter, filterSweep: 1)),
            markerVisible: true
        )
        let planner = StubPlanner(spec: spec)
        host.planner = planner
        host.upcomingDuration = 200
        let controller = CrossfadeController(host: host)

        host.deckA.position = 15.9
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.window?.start ?? 0, 20.0 / 30, accuracy: 0.0001)
        XCTAssertEqual(host.window?.end ?? 0, 28.0 / 30, accuracy: 0.0001)
        let context = planner.contexts.last
        XCTAssertEqual(context?.outgoing.id, "one")
        XCTAssertEqual(context?.incoming.id, "two")
        XCTAssertEqual(context?.position, 15.9)
        XCTAssertEqual(context?.duration, 30)
        XCTAssertEqual(context?.incomingDuration, 200)
        XCTAssertEqual(
            context?.fallbackOverlap, CrossfadeController.defaultSmartFallback, "crossfade at Off falls back to 6 s")

        host.deckA.position = 16
        controller.tick()
        XCTAssertEqual(controller.phase, .arming)
        XCTAssertEqual(host.armed.first?.cue, 30, "the incoming track opens at its mix-in point")
        XCTAssertEqual(
            host.armed.first?.rate ?? 0, 1.25 * 1.05, accuracy: 0.0001,
            "the beatmatch stretch stacks on the listener's speed")

        host.deckB.isReadyToPlay = true
        host.deckA.position = 19.9
        controller.tick()
        XCTAssertEqual(controller.phase, .arming)
        host.deckA.position = 20
        controller.tick()
        XCTAssertEqual(controller.phase, .fading)
        XCTAssertTrue(host.mixInProgress, "a cued, stretched, filtered transition is a real mix")
        XCTAssertNil(host.window)

        host.deckB.position = 34
        controller.tick()
        let half = equalPower(0.5)
        XCTAssertEqual(host.deckB.volume, half.rise, accuracy: 0.001, "progress runs from the cue, not from zero")
        XCTAssertEqual(host.deckA.volume, half.fall, accuracy: 0.001)
        XCTAssertLessThan(
            host.deckA.filter.lowPassHz, TransitionFilterCutoffs.openHz, "the outgoing track rides a closing low-pass")
        XCTAssertGreaterThan(
            host.deckB.filter.highPassHz, TransitionFilterCutoffs.offHz, "the incoming track arrives high-passed")

        host.deckB.position = 38
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(host.deckB.rate, 1.25, "the stretch is undone when the blend finishes")
        XCTAssertTrue(host.deckB.filter.isOpen)
        XCTAssertFalse(host.mixInProgress)
    }

    func testANilSpecMeansNoTransition() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.planner = StubPlanner(spec: nil)
        let controller = CrossfadeController(host: host)
        for position in stride(from: 20.0, through: 29.9, by: 0.5) {
            host.deckA.position = position
            controller.tick()
        }
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertNil(host.window)
    }

    func testWithoutAPlannerAutomixFallsBackToASixSecondFade() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.crossfadeSeconds = 0
        let controller = CrossfadeController(host: host)
        host.deckA.position = 19.9
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        host.deckA.position = 20
        controller.tick()
        XCTAssertEqual(controller.phase, .arming)
        XCTAssertEqual(controller.currentSpec?.overlap, 6)
    }

    func testVideoRowsNeverGetAutomix() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.current = FakeCrossfadeHost.item("one", duration: 30, videoOrigin: true)
        let planner = StubPlanner(spec: TransitionSpec(startTime: 20, overlap: 8))
        host.planner = planner
        let controller = CrossfadeController(host: host)
        host.deckA.position = 25
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(planner.contexts.isEmpty)
    }

    func testTurningAutomixOffMidTransitionFinishesItButAStandardFadeIgnoresIt() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.crossfadeSeconds = 0
        host.planner = StubPlanner(spec: TransitionSpec(startTime: 22, overlap: 8))
        let controller = CrossfadeController(host: host)
        host.deckA.position = 18
        controller.tick()
        host.deckB.isReadyToPlay = true
        host.deckA.position = 22
        controller.tick()
        XCTAssertEqual(controller.phase, .fading)
        host.deckB.position = 1
        controller.tick()
        XCTAssertEqual(controller.phase, .fading, "crossfade at Off doesn't read as the fade being switched off")
        host.automixActive = false
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)

        let standard = FakeCrossfadeHost.playing()
        let other = CrossfadeController(host: standard)
        startStandardFade(standard, other)
        standard.automixActive = false
        standard.deckB.position = 1
        other.tick()
        XCTAssertEqual(other.phase, .fading)
    }

    func testTurningAutomixOffTakesItsMarkerOffTheScrubber() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.crossfadeSeconds = 0
        host.planner = StubPlanner(spec: TransitionSpec(startTime: 20, overlap: 8, markerVisible: true))
        let controller = CrossfadeController(host: host)
        host.deckA.position = 10
        controller.tick()
        XCTAssertNotNil(host.window)

        host.automixActive = false
        controller.tick()
        XCTAssertNil(host.window, "no transition is coming, so none is marked")
    }

    func testTurningAutomixOffWhilePausedTakesItsMarkerOffTheScrubber() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.crossfadeSeconds = 0
        host.planner = StubPlanner(spec: TransitionSpec(startTime: 20, overlap: 8, markerVisible: true))
        let controller = CrossfadeController(host: host)
        host.deckA.position = 10
        controller.tick()
        XCTAssertNotNil(host.window)

        host.deckA.playWhenReady = false
        host.automixActive = false
        controller.tick()
        XCTAssertNil(host.window, "the marker doesn't wait for play to resume")
    }

    func testASleepTimerFadesOutFromThePlannedStart() {
        let host = FakeCrossfadeHost.playing()
        host.automixActive = true
        host.sleepsAfterCurrentTrack = true
        host.planner = StubPlanner(spec: TransitionSpec(startTime: 22, overlap: 8))
        let controller = CrossfadeController(host: host)
        host.deckA.position = 21.9
        controller.tick()
        XCTAssertEqual(controller.phase, .idle)
        host.deckA.position = 22
        controller.tick()
        XCTAssertEqual(controller.phase, .sleepFade)
    }
}
