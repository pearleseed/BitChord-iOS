import SwiftUI
import XCTest

@testable import BitChord

extension PlayerDockTests {

    func testTheTopEdgeDissolvesEarlyInEachMoveAndIsClearBeforeItLands() {
        let band = PlayerDockMotion.edgeBand(travel: travel)
        func edge(_ moved: CGFloat) -> CGFloat { PlayerDockMotion.edge(moved, travel: travel) }
        XCTAssertEqual(edge(0), 0)
        XCTAssertEqual(edge(1), 0)
        XCTAssertGreaterThan(edge(0.03), 0, "up as soon as it moves")
        XCTAssertEqual(edge(0.3), band, accuracy: 0.001)
        XCTAssertLessThan(edge(0.04), band / 6, "a small drag took the handle and caption away")
        XCTAssertLessThan(edge(0.85), band / 2, "mostly clear before it lands")
        for moved in stride(from: 0.3, to: 0.95, by: 0.05) as StrideTo<CGFloat> {
            XCTAssertEqual(
                edge(moved) - edge(moved + 0.05), band * 0.05 / 0.7, accuracy: 0.01,
                "the sheet's visible edge keeps one speed up to the top, at \(moved)")
        }

        // Both ways: the band follows the move, not the position.
        let (dock, clock) = makeDock()
        dock.open()
        dock.playerDidAppear()
        run(dock, clock, until: { dock.fraction > 0.3 })
        XCTAssertGreaterThan(dock.frame(miniOn: .home).edge, band * 0.8, "opening, early on")
        run(dock, clock, until: { dock.fraction == 1 })
        XCTAssertEqual(dock.frame(miniOn: .home).edge, 0, "at rest, crisp")
        dock.close()
        run(dock, clock, until: { dock.fraction < 0.7 })
        XCTAssertGreaterThan(dock.frame(miniOn: .home).edge, band * 0.8, "closing, early on")

        // A finger's move too, whichever end it starts from.
        let (pulled, _) = makeDock()
        pulled.hold(offset: travel * 0.7)
        XCTAssertEqual(
            pulled.frame(miniOn: .home).edge, band, accuracy: 0.001, "pulled up 30% of the way from the mini player")
        let (dragged, draggedClock) = makeDock()
        dragged.open()
        dragged.playerDidAppear()
        run(dragged, draggedClock, until: { dragged.fraction == 1 })
        dragged.hold(offset: travel * 0.3)
        XCTAssertEqual(
            dragged.frame(miniOn: .home).edge, band, accuracy: 0.001, "dragged down 30% of the way from open")

        // Let go near the top: the short slide that finishes the open carries on clearing the band
        // instead of starting it over.
        let (released, releasedClock) = makeDock()
        released.hold(offset: travel * 0.05)
        let before = released.frame(miniOn: .home).edge
        released.open()
        releasedClock.tick(released)
        XCTAssertLessThanOrEqual(released.frame(miniOn: .home).edge, before + 1, "no flash on letting go")

        // Let go short, so it falls back: the band carries on from where it was and clears as it lands.
        let (short, shortClock) = makeDock()
        short.hold(offset: travel * 0.7)
        let held = short.frame(miniOn: .home).edge
        XCTAssertEqual(held, band, accuracy: 0.001, "30% of the way up: full")
        short.close()
        shortClock.tick(short)
        XCTAssertEqual(short.frame(miniOn: .home).edge, held, accuracy: band * 0.1, "no drop as it turns back")
        run(short, shortClock, until: { short.fraction < 0.05 })
        let falling = short.frame(miniOn: .home).edge
        short.hold(offset: (1 - short.fraction) * travel)
        XCTAssertEqual(
            short.frame(miniOn: .home).edge, falling, accuracy: band * 0.05, "caught while falling back: no pop")
        short.close()
        run(short, shortClock, until: { !short.isPresented })

        // Caught by a finger near the top of an open: still heading up, the band stays nearly clear.
        let (caught, caughtClock) = makeDock()
        caught.open()
        caught.playerDidAppear()
        run(caught, caughtClock, until: { caught.fraction > 0.95 })
        let beforeCatch = caught.frame(miniOn: .home).edge
        caught.hold(offset: (1 - caught.fraction) * travel)
        XCTAssertEqual(caught.frame(miniOn: .home).edge, beforeCatch, accuracy: band * 0.05, "no jump at the catch")

        // A close from fully open is a new trip, not a turn back: the band comes up as usual.
        let (fresh, freshClock) = makeDock()
        fresh.open()
        fresh.playerDidAppear()
        run(fresh, freshClock, until: { fresh.fraction == 1 })
        fresh.close()
        run(fresh, freshClock, until: { fresh.fraction < 0.7 })
        XCTAssertGreaterThan(fresh.frame(miniOn: .home).edge, band * 0.8)
    }

    func testALetGoNearTheTopSettlesOverFramesInsteadOfJumping() {
        let (dock, clock) = makeDock()
        dock.hold(offset: travel * 0.02)
        let before = dock.fraction
        dock.open(velocity: -5000) // the spike a finger hands over at lift-off
        clock.tick(dock)
        clock.tick(dock)
        XCTAssertLessThan(dock.fraction - before, (1 - before) * 0.6, "not the whole way in two frames")
        run(dock, clock, until: { dock.fraction == 1 })

        // A flick from midway keeps its speed.
        let (flicked, flickedClock) = makeDock()
        flicked.hold(offset: travel * 0.5)
        flicked.open(velocity: -2000)
        flickedClock.tick(flicked)
        flickedClock.tick(flicked)
        XCTAssertGreaterThan(flicked.fraction, 0.5 + 2000.0 / travel / 60, "carried at about the finger's speed")
    }

    func testAFingerReachingTheWindowsEdgeHasMovedThePlayerTheWholeWay() {
        // A pull up from a mini player 55 pt above the bottom: the finger at the top is fully open.
        let start = travel - 55
        XCTAssertEqual(
            travel + PlayerDockMotion.reach(-start, from: start, toward: 0, travel: travel), 0, accuracy: 0.001)
        // A drag down from the handle 40 pt below the top: the finger at the bottom is closed.
        XCTAssertEqual(
            PlayerDockMotion.reach(travel - 40, from: 40, toward: travel, travel: travel), travel, accuracy: 0.001)
        // Halfway is still about halfway, and a finger that starts at the edge is followed 1:1.
        XCTAssertEqual(
            PlayerDockMotion.reach(-100, from: start, toward: 0, travel: travel), -100 * travel / start, accuracy: 0.001
        )
        XCTAssertEqual(PlayerDockMotion.reach(-100, from: travel, toward: 0, travel: travel), -100)
    }

    func testTheEdgeBandFollowsTheWindowAndStaysReadableInShortOnes() {
        XCTAssertEqual(
            PlayerDockMotion.edgeBand(travel: 852), 852 * 0.21, accuracy: 0.001, "a 6.1-inch phone: about 180")
        XCTAssertEqual(PlayerDockMotion.edgeBand(travel: 393), 96, "a phone on its side keeps the floor")
        XCTAssertEqual(PlayerDockMotion.edgeBand(travel: 1366), 260, "a 12.9-inch iPad stops at the ceiling")
    }

    func testAPlayerThatMovesIsFlaggedMovingOnlyBetweenTheMiniPlayerAndOpen() {
        let (dock, clock) = makeDock()
        XCTAssertFalse(dock.isMoving)
        dock.open()
        dock.playerDidAppear()
        clock.tick(dock)
        clock.tick(dock)
        XCTAssertTrue(dock.isMoving)
        run(dock, clock, until: { dock.fraction == 1 })
        XCTAssertFalse(dock.isMoving)
        dock.close()
        clock.tick(dock)
        clock.tick(dock)
        XCTAssertTrue(dock.isMoving)
        run(dock, clock, until: { !dock.isPresented })
        XCTAssertFalse(dock.isMoving)
    }

    func testClosingTwiceRunsOneSlideAndDropsTheCoverOnlyOnceTheMiniPlayerIsReached() {
        let (dock, clock) = makeDock()
        dock.open()
        dock.playerDidAppear()
        run(dock, clock, until: { dock.fraction == 1 })

        dock.close()
        clock.tick(dock)
        clock.tick(dock)
        let afterTwoFrames = dock.fraction
        dock.close()
        XCTAssertEqual(dock.fraction, afterTwoFrames, "the second close started the slide over")
        var wentWhileUp = false
        run(
            dock, clock,
            until: {
                if !dock.isPresented, dock.fraction != 0 { wentWhileUp = true }
                return !dock.isPresented
            })
        XCTAssertFalse(wentWhileUp)
        XCTAssertEqual(dock.fraction, 0)
    }

    func testClosingAPlayerThatIsNotOnTheWindowDropsTheCoverAtOnce() {
        let (dock, _) = makeDock()
        dock.open()
        XCTAssertTrue(dock.isPresented)
        dock.close()
        XCTAssertFalse(dock.isPresented, "a cover at 0 has nothing to carry down")

        let unmeasured = PlayerDock(reduced: { false }, drivesFrames: false)
        unmeasured.open()
        unmeasured.close()
        XCTAssertFalse(unmeasured.isPresented)
    }

    func testAFingerOnThePlayerStopsTheSlideAndTheReleaseTakesItFromThere() {
        let (dock, clock) = makeDock()
        dock.open()
        dock.playerDidAppear()
        run(dock, clock, until: { dock.fraction == 1 })

        dock.close()
        clock.tick(dock)
        clock.tick(dock)
        dock.hold(offset: 200)
        XCTAssertEqual(dock.fraction, 0.75, accuracy: 0.0001)
        clock.tick(dock)
        XCTAssertEqual(dock.fraction, 0.75, accuracy: 0.0001, "the slide carried on under the finger")

        dock.open(velocity: 0)
        run(dock, clock, until: { dock.fraction == 1 })
        XCTAssertTrue(dock.isPresented, "a close the finger interrupted went through anyway")
    }

    func testPullingFromTheMiniPlayerRaisesTheCoverUnderTheFingerAndAReleaseBelowHalfDocksAgain() {
        let (dock, clock) = makeDock()
        dock.hold(offset: 700)
        XCTAssertTrue(dock.isPresented)
        XCTAssertEqual(dock.fraction, 0.125, accuracy: 0.0001)
        dock.hold(offset: 500)
        XCTAssertEqual(dock.fraction, 0.375, accuracy: 0.0001)

        dock.close()
        run(dock, clock, until: { !dock.isPresented })
        XCTAssertEqual(dock.fraction, 0)
    }

    func testUnderReduceAnimationThePlayerSlidesButNothingDocksOrPulls() {
        let (dock, clock) = makeDock(reduced: { true })
        XCTAssertFalse(dock.allowsPull)
        dock.hold(offset: 700)
        XCTAssertFalse(dock.isPresented, "a pull started under Reduce animation")

        dock.open()
        dock.playerDidAppear()
        var frames = 0
        run(
            dock, clock,
            until: {
                if dock.fraction != 1 { frames += 1 }
                return dock.fraction == 1
            })
        XCTAssertLessThan(frames, 15, "Reduce animation should land near 0.2 s, not run the full spring")
        XCTAssertGreaterThan(frames, 3, "the stage didn't slide")
        let frame = dock.frame(miniOn: .home)
        XCTAssertFalse(frame.docks)
        XCTAssertEqual(frame.artworkProgress, 1)
        XCTAssertFalse(dock.isMoving)
    }

    func testTurningTheWindowMidFlightKeepsTheShareOfTheWayGone() {
        let (dock, _) = makeDock()
        dock.hold(offset: 400)
        XCTAssertEqual(dock.frame(miniOn: .home).stageOffset, 400, accuracy: 0.001)
        dock.travel = 400
        XCTAssertEqual(dock.frame(miniOn: .home).stageOffset, 200, accuracy: 0.001)
    }

    func testOnlyTheSelectedTabsCoverIsTheFarEnd() {
        let (dock, _) = makeDock()
        let other = MiniArt(rect: CGRect(x: 28, y: 650, width: 40, height: 40), corner: 8)
        dock.reportMiniArt(other, on: .library)
        XCTAssertEqual(dock.frame(miniOn: .home).mini?.rect, mini)
        XCTAssertEqual(dock.frame(miniOn: .library).mini?.rect, other.rect)
    }
}

extension PlayerDockTests {
    func testAHoldTheGestureNeverReleasedDocksTheCoverAndADecidedReleaseIsLeftAlone() {
        let (dock, clock) = makeDock()
        dock.hold(offset: 700)
        XCTAssertTrue(dock.isPresented)
        dock.abandonHold()
        run(dock, clock, until: { !dock.isPresented })

        dock.hold(offset: 300)
        dock.open()
        dock.abandonHold()
        dock.playerDidAppear()
        run(dock, clock, until: { dock.fraction == 1 })
        XCTAssertTrue(dock.isPresented, "a released open was undone by the cancel fallback")
    }
}
