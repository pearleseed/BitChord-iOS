import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class PlayerDockTests: XCTestCase {
    let mini = CGRect(x: 28, y: 700, width: 40, height: 40)
    let open = CGRect(x: 30, y: 120, width: 330, height: 330)
    let travel: CGFloat = 800

}

extension PlayerDockTests {

    func testAppMotionPreferenceCanOnlyReduceSystemMotion() {
        var environment = EnvironmentValues()
        XCTAssertEqual(environment.prefersReducedMotion, environment.accessibilityReduceMotion)
        environment.reduceAppAnimation = true
        XCTAssertTrue(environment.prefersReducedMotion)
        environment.reduceAppAnimation = false
        XCTAssertEqual(environment.prefersReducedMotion, environment.accessibilityReduceMotion)
    }

    func testTheArtworkStartsOnTheCoverEndsInItsPlaceAndLandsOnTheCoverAtZeroSpeed() {
        func rect(_ progress: CGFloat) -> CGRect {
            PlayerDockMotion.rect(open: open, mini: mini, t: progress, travel: travel)
        }
        XCTAssertEqual(rect(1), open)
        XCTAssertEqual(rect(0), mini)
        let delta = mini.minY - open.minY
        XCTAssertLessThan(abs(rect(0.01).minY - mini.minY), 0.001 * delta)
        for step in 0...100 {
            XCTAssertLessThanOrEqual(
                rect(CGFloat(step) / 100).minY, mini.minY + 0.001, "it went below the cover at \(step)%")
        }
    }

    func testTheArtworkArrivesWithTheSheetRatherThanCatchingUpWithIt() {
        func height(_ progress: CGFloat) -> CGFloat {
            PlayerDockMotion.rect(open: open, mini: mini, t: progress, travel: travel).minY
        }
        func slot(_ progress: CGFloat) -> CGFloat { open.minY + (1 - progress) * travel }
        for progress in [0.55, 0.7, 0.8, 0.9, 0.95] as [CGFloat] {
            XCTAssertEqual(height(progress), slot(progress), accuracy: 0.02 * travel, "at \(progress)")
        }
        XCTAssertEqual(height(1) - height(0.99), slot(1) - slot(0.99), accuracy: 0.02, "the same speed on arrival")
    }

    func testAPullIsFullyOpenBeforeTheFingerReachesTheTopAndStaysSmoothOnTheWay() {
        let dock = PlayerDock(reduced: { false }, drivesFrames: false)
        dock.travel = 834
        let start: CGFloat = 780
        func hold(fingerAt vertical: CGFloat) -> CGFloat {
            dock.hold(offset: PlayerDockMotion.pullOffset(vertical - start, from: start, travel: dock.travel))
            return dock.fraction
        }
        XCTAssertEqual(hold(fingerAt: start), 0, accuracy: 0.001)
        XCTAssertEqual(hold(fingerAt: PlayerDockMotion.pullTopMargin), 1, accuracy: 0.001)
        XCTAssertEqual(hold(fingerAt: 40), 1, "a finger going on up keeps it open")
        var last: CGFloat = 0
        for vertical in stride(from: start, through: PlayerDockMotion.pullTopMargin, by: -1) {
            let now = hold(fingerAt: vertical)
            XCTAssertLessThan(now - last, 2 / dock.travel, "no jump with the finger at \(vertical)")
            last = now
        }
    }

    func testTheArtworkFollowsOnlyAsMuchOfThePlayersTravelAsItCanLandWith() {
        let below = open.offsetBy(dx: 0, dy: 900)
        let halfway = PlayerDockMotion.rect(open: below, mini: mini, t: 0.5, travel: travel)
        XCTAssertEqual(halfway.minY, (mini.minY + below.minY) / 2, accuracy: 0.001)
    }

    func testTheRestOfThePlayerIsGoneWithAFifthOfTheWayToGo() {
        XCTAssertEqual(PlayerDockMotion.fade(0), 0)
        XCTAssertEqual(PlayerDockMotion.fade(0.15), 0)
        XCTAssertEqual(PlayerDockMotion.fade(0.575), 0.5, accuracy: 0.0001)
        XCTAssertEqual(PlayerDockMotion.fade(1), 1)
    }

    func testTheBarRisesLessThanTheFingerTravels() {
        XCTAssertEqual(PlayerDockMotion.pullLift(0), 0)
        XCTAssertEqual(PlayerDockMotion.pullLift(72), 29.82, accuracy: 0.01)
        XCTAssertLessThan(PlayerDockMotion.pullLift(400), 400 / 2)
    }

    func testADragOnTheMiniPlayerIsDecidedOnceAsAPullASwipeOrAScroll() {
        func axis(_ horizontal: CGFloat, _ vertical: CGFloat, pull: Bool = true) -> PlayerDockMotion.MiniAxis {
            PlayerDockMotion.miniAxis(CGSize(width: horizontal, height: vertical), pullAllowed: pull)
        }
        XCTAssertEqual(axis(10, -20), .pull)
        XCTAssertEqual(axis(-10, -20), .pull)
        XCTAssertEqual(axis(31, -20), .swipe)
        XCTAssertEqual(axis(5, 20), .scroll)
        XCTAssertEqual(axis(10, -20, pull: false), .scroll, "a pull the app doesn't allow is the page's scroll")
    }

    func testAReleasedPullOpensAboveHalfWayUnlessFlickedBack() {
        func release(offset: CGFloat, release: CGFloat = 0, average: CGFloat = 0) -> (opens: Bool, velocity: CGFloat) {
            PlayerDockMotion.pullRelease(
                offset: offset, travel: travel, releaseVelocity: release, averageVelocity: average)
        }
        XCTAssertTrue(release(offset: 300).opens)
        XCTAssertFalse(release(offset: 500).opens)
        XCTAssertFalse(release(offset: 720, release: 500).opens, "a flick down from 10% open closes")
        XCTAssertTrue(release(offset: 100, release: 500, average: -700).opens, "the faster of the two speeds decides")
        let lifted = release(offset: 600, release: 0, average: -600)
        XCTAssertTrue(lifted.opens, "a zero lift-off speed doesn't hide a fast pull")
        XCTAssertEqual(lifted.velocity, -600)
    }

    func testTheSpringSettlesWithoutOvershootAndStaysInsideTheUnitRange() throws {
        let threshold = 0.5 / travel
        var previous: CGFloat = 0
        var settledAt: TimeInterval?
        for frame in 0...120 {
            let elapsed = TimeInterval(frame) / 120
            let state = PlayerDockMotion.spring(from: 0, to: 1, velocity: 0, elapsed: elapsed, threshold: threshold)
            XCTAssertGreaterThanOrEqual(state.value, previous - 0.000_001, "it went back at \(elapsed) s")
            XCTAssertLessThanOrEqual(state.value, 1)
            previous = state.value
            if state.settled, settledAt == nil { settledAt = elapsed }
        }
        XCTAssertLessThan(try XCTUnwrap(settledAt), 0.8)

        for frame in 0...60 {
            let state = PlayerDockMotion.spring(
                from: 0.9, to: 1, velocity: 40, elapsed: TimeInterval(frame) / 60, threshold: threshold)
            XCTAssertTrue((0...1).contains(state.value))
        }
    }

    func testTheFrameHoldsAtFullyOpenWhileNotDockingAndScalesTheStageAndScrimWithTheFraction() {
        let art = MiniArt(rect: mini, corner: 8)
        var frame = DockFrame(fraction: 0.25, travel: travel, mini: art, docks: true)
        XCTAssertEqual(frame.artworkProgress, 0.25)
        XCTAssertEqual(frame.stageOffset, 600, accuracy: 0.001)
        XCTAssertEqual(frame.scrim, 0.08, accuracy: 0.0001)
        frame.docks = false
        XCTAssertEqual(frame.artworkProgress, 1, "without a cover to dock into nothing fades")
        XCTAssertEqual(frame.fade, 1)
        XCTAssertEqual(frame.stageOffset, 600, accuracy: 0.001, "the stage still slides")
    }

    @MainActor
    final class Clock {
        var now: CFTimeInterval = 100
        func tick(_ dock: PlayerDock) {
            now += 1.0 / 60
            dock.step(to: now)
        }
    }

    func makeDock(reduced: @escaping @MainActor () -> Bool = { false }) -> (PlayerDock, Clock) {
        let dock = PlayerDock(reduced: reduced, drivesFrames: false)
        dock.travel = travel
        dock.reportMiniArt(MiniArt(rect: mini, corner: 8), on: .home)
        return (dock, Clock())
    }

    /// Steps until `done`, failing if it takes more than two seconds of frames.
    func run(
        _ dock: PlayerDock, _ clock: Clock, until done: () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) {
        for _ in 0..<120 where !done() { clock.tick(dock) }
        XCTAssertTrue(done(), "still moving after two seconds", file: file, line: line)
    }

    func testOpeningRaisesTheCoverAtZeroAndRisesOnlyOncePlayerIsOnScreen() {
        let (dock, clock) = makeDock()
        dock.open()
        XCTAssertTrue(dock.isPresented)
        XCTAssertEqual(dock.fraction, 0)
        clock.tick(dock)
        XCTAssertEqual(dock.fraction, 0, "it moved before the player had appeared")

        dock.playerDidAppear()
        var fractions: [CGFloat] = []
        run(
            dock, clock,
            until: {
                if fractions.last != 1 { fractions.append(dock.fraction) }
                return dock.fraction == 1
            })
        XCTAssertEqual(fractions, fractions.sorted(), "an open never goes back")
        XCTAssertGreaterThan(fractions.count, 10, "it jumped instead of sliding")
    }
}
