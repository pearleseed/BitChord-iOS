import SwiftUI
import XCTest

@testable import BitChord

extension PlayerDockTests {
    func frame(_ fraction: CGFloat, docks: Bool = true) -> DockFrame {
        DockFrame(fraction: fraction, travel: travel, mini: MiniArt(rect: mini, corner: 8), docks: docks)
    }

    private static let surfaces: [(name: String, shape: ArtworkShape)] = [
        ("card", ArtworkShape(corner: 8, castsShadow: true)),
        ("thumb", ArtworkShape(corner: 6, castsShadow: true)),
        ("landscape", ArtworkShape(corner: 10, castsShadow: true)),
        ("banner", ArtworkShape(corner: 0, castsShadow: false, dissolves: true))
    ]

    func testAtFullyOpenTheArtworkIsItsRestLookOnEverySurfaceDockingOrNot() {
        let pose = ArtworkPose(scale: 0.86, offset: CGSize(width: 12, height: -9))
        for (name, shape) in Self.surfaces {
            let rest = frame(1, docks: false).artwork(open: open, shape: shape, pose: pose)
            let docked = frame(1).artwork(open: open, shape: shape, pose: pose)
            XCTAssertEqual(docked, rest, name)
            XCTAssertEqual(rest.rect, open, name)
            XCTAssertEqual(rest.corner, shape.dissolves ? 0 : shape.corner, name)
            XCTAssertEqual(rest.shadow, shape.castsShadow ? 1 : 0, name)
            XCTAssertEqual(rest.dissolve, shape.dissolves ? 1 : 0, name)
            XCTAssertEqual(rest.scale, 0.86, name)
            XCTAssertEqual(rest.offset, pose.offset, name)
        }
    }

    func testOnTheMiniPlayerTheArtworkIsTheCoverAndNeverPassesBelowIt() {
        for (name, shape) in Self.surfaces {
            let start = frame(0).artwork(
                open: open, shape: shape, pose: ArtworkPose(scale: 0.86, offset: CGSize(width: 12, height: -9)))
            XCTAssertEqual(start.rect, mini, name)
            XCTAssertEqual(start.corner, 8, name)
            XCTAssertEqual(start.shadow, 0, name)
            XCTAssertEqual(start.scale, 1, name)
            XCTAssertEqual(start.offset, .zero, name)
            for step in 0...100 {
                let placed = frame(CGFloat(step) / 100).artwork(open: open, shape: shape, pose: .rest)
                XCTAssertLessThanOrEqual(
                    placed.rect.minY, mini.minY + 0.001, "\(name) went below the cover at \(step)%")
            }
        }
    }

    func testThePausedShrinkAndTheNudgeAreBlendedInByTheFraction() {
        let pose = ArtworkPose(scale: 0.8, offset: CGSize(width: 20, height: -10))
        let half = frame(0.5).artwork(open: open, shape: Self.surfaces[0].shape, pose: pose)
        XCTAssertEqual(half.scale, 0.9, accuracy: 0.0001)
        XCTAssertEqual(half.offset.width, 10, accuracy: 0.0001)
        XCTAssertEqual(half.offset.height, -5, accuracy: 0.0001)
    }

    func testTheBannerFirmsUpIntoACardAsItDocks() {
        let banner = ArtworkShape(corner: 0, castsShadow: true, dissolves: true)
        let half = frame(0.5).artwork(open: open, shape: banner, pose: .rest)
        XCTAssertEqual(half.dissolve, 0.5, accuracy: 0.0001)
        XCTAssertEqual(half.shadow, 0, accuracy: 0.0001, "a banner casts none until it is mostly a card")
        XCTAssertEqual(frame(0.25).artwork(open: open, shape: banner, pose: .rest).shadow, 0.125, accuracy: 0.0001)
    }

    func testTheRestOfThePlayerNeverFadesToNothingSoItKeepsReportingItsLayout() {
        XCTAssertEqual(frame(0).fade, 1.0 / 255, accuracy: 0.0001)
        XCTAssertEqual(frame(0.575).fade, 0.5, accuracy: 0.0001)
    }

    func testADockedPlayerWaitsOnScreenInvisibleButAPlainOneStartsBelowTheWindow() {
        XCTAssertEqual(frame(0).stageOffset, 0, "parked below the window it gets no layout")
        XCTAssertEqual(frame(0, docks: false).stageOffset, travel, "a plain slide must not flash")
        XCTAssertEqual(frame(0.01).stageOffset, 792, accuracy: 0.001)
    }

    func testWithoutACoverToDockIntoTheArtworkRidesThePlayersOwnSlide() {
        let placed = frame(0.25, docks: false).artwork(open: open, shape: Self.surfaces[0].shape, pose: .rest)
        XCTAssertEqual(placed.rect, open.offsetBy(dx: 0, dy: 600))
        XCTAssertEqual(placed.corner, 8)
    }

    func testABannerThatSettlesMidFlightSwapsInOnlyAtRest() {
        let (dock, clock) = makeDock()
        dock.open()
        dock.reportBanner(false)
        dock.playerDidAppear()
        clock.tick(dock)
        clock.tick(dock)
        dock.reportBanner(true)
        XCTAssertFalse(dock.isBanner(live: true), "the banner swapped in under a flying sleeve")
        run(dock, clock, until: { dock.fraction == 1 })
        XCTAssertTrue(dock.isBanner(live: true))
        XCTAssertFalse(dock.isBanner(live: false))

        // The close that follows starts from the banner on screen, not the sleeve latched before.
        dock.close()
        clock.tick(dock)
        clock.tick(dock)
        XCTAssertTrue(dock.isMoving)
        XCTAssertTrue(dock.isBanner(live: true), "the close snapped the banner to the sleeve")
        dock.reportBanner(true) // what the player reports as the trip starts
        dock.reportBanner(false) // and a change mid-trip is held off
        XCTAssertTrue(dock.isBanner(live: false))
    }

    func testTheBannerRisesOverThePlayerOnlyOnceThePlayerHasFadedOut() {
        let (dock, _) = makeDock()
        dock.hold(offset: travel * 0.95)
        XCTAssertTrue(dock.bannerOverPlayer, "the player is invisible here")
        for held in [0.2, 0.5, 0.9, 0.99] as [CGFloat] {
            dock.hold(offset: travel * (1 - held))
            XCTAssertTrue(dock.isMoving)
            XCTAssertFalse(dock.bannerOverPlayer, "the handle and scrim vanished at \(held)")
        }
        dock.hold(offset: 0)
        XCTAssertFalse(dock.bannerOverPlayer)
    }

    func testTheBannersClipIsOverItsStillOnlyNearTheMiniCover() {
        XCTAssertEqual(PlayerDockMotion.clipFade(0.05), 0)
        XCTAssertGreaterThan(PlayerDockMotion.clipFade(0.1), 0)
        XCTAssertEqual(PlayerDockMotion.clipFade(0.2), 1, accuracy: 0.0001, "a double exposure across the trip")
        XCTAssertEqual(PlayerDockMotion.clipFade(1), 1)
    }

    func testTheArtworksSizeLeavesItsRestWithNoSpeed() {
        func width(_ progress: CGFloat) -> CGFloat {
            PlayerDockMotion.rect(open: open, mini: mini, t: progress, travel: travel).width
        }
        XCTAssertEqual(width(1), open.width)
        XCTAssertEqual(width(0), mini.width)
        XCTAssertLessThan(open.width - width(0.95), 0.003 * open.width, "an inset card as soon as the sheet moved")
        for step in 1...100 {
            XCTAssertGreaterThanOrEqual(width(CGFloat(step) / 100), width(CGFloat(step - 1) / 100))
        }
    }

    func testTheNerdStatsAreDrawnOnlyWhereTheyAreWhileTheArtworkFliesAway() {
        XCTAssertFalse(
            frame(0.5).showsStats, "the stats hung at the open place while the sleeve flew to the mini cover")
        XCTAssertFalse(frame(0).showsStats)
        XCTAssertTrue(frame(1).showsStats)
        XCTAssertTrue(frame(0.5, docks: false).showsStats, "a plain slide carries the stats with the artwork")
    }

    func testTheCoverStandsAsideOnlyOnceThePlayerIsOnScreenAndAwayFromTheMiniPlayer() {
        let (dock, clock) = makeDock()
        XCTAssertFalse(dock.coversMiniArt)
        dock.open()
        XCTAssertFalse(dock.coversMiniArt, "at fraction 0 the cover is the artwork")
        dock.playerDidAppear()
        clock.tick(dock)
        XCTAssertFalse(dock.coversMiniArt)
        clock.tick(dock)
        XCTAssertTrue(dock.coversMiniArt)
        run(dock, clock, until: { dock.fraction == 1 })
        dock.close()
        run(dock, clock, until: { !dock.isPresented })
        XCTAssertFalse(dock.coversMiniArt)

        let pulled = makeDock().0
        pulled.hold(offset: 400)
        XCTAssertFalse(pulled.coversMiniArt, "a pull before the player is attached left a hole")
        pulled.playerDidAppear()
        XCTAssertTrue(pulled.coversMiniArt)

        let (calm, _) = makeDock(reduced: { true })
        calm.open()
        calm.playerDidAppear()
        XCTAssertFalse(calm.coversMiniArt, "Reduce animation never hides the cover")
    }

    func testADragOnTheOpenPlayerThatTheSystemCancelsSettlesBackOpen() {
        let (dock, clock) = makeDock()
        dock.open()
        dock.playerDidAppear()
        run(dock, clock, until: { dock.fraction == 1 })

        dock.hold(offset: 300)
        XCTAssertEqual(dock.fraction, 0.625, accuracy: 0.0001)
        dock.abandonHold(settlingOpen: true)
        run(dock, clock, until: { dock.fraction == 1 })
        XCTAssertTrue(dock.isPresented)

        dock.hold(offset: 0)
        dock.open(velocity: 0)
        dock.abandonHold(settlingOpen: true)
        XCTAssertEqual(dock.fraction, 1, "a decided release was undone by the cancel fallback")
    }
}
