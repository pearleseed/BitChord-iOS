import BitChordCore
import Lyrics
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

extension NowPlayingScreenTests {

    // MARK: Render

    func testThePlayerRendersOnEverySurface() async throws {
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        var song = try harness.song("np-render", seconds: 8)
        song.albumName = "An Album"
        song.isExplicit = true
        harness.player.play([song], source: QueueSource(title: "An Album", type: .browse, id: "MPREb_x"))
        await waitUntil("a song is current") { harness.player.currentSong != nil }

        for screen in LastPlayerScreen.allCases {
            harness.settings.lastPlayerScreen = screen
            AppSettings.shared.lastPlayerScreen = screen
            assertRendered(
                hostAndLayOut(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness)), "on \(screen)")
        }
        AppSettings.shared.lastPlayerScreen = .main
    }

    /// The song menu's "Add to playlist" and "Lyrics offset" ask the router for an app sheet. The
    /// app's sheets hang off the tab view under the full-screen player, so the player takes the
    /// request and shows the sheet over itself; left on the router it would never be seen.
    func testASheetTheAppAsksForWhileThePlayerIsUpShowsOverThePlayer() async throws {
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        harness.player.play([try harness.playerSong("np-sheet")])
        await waitUntil("a song is current") { harness.player.currentSong != nil }
        app.router.nowPlaying.open()
        AppSettings.shared.lastPlayerScreen = .main
        let host = hostInScene(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness), test: self)
        try await Task.sleep(for: .milliseconds(300))

        app.router.present(.lyricsOffset)
        await waitUntil("the player took the request") { app.router.sheet == nil }
        await waitUntil("the sheet is up over the player") { host.presentedViewController != nil }
    }

    // MARK: Closing

    /// Closing is one motion: the player carries on down off the window with the tabs showing
    /// above it, and only then does the cover go, with no slide of its own. It used to be handed to
    /// UIKit's dismiss slide, which started over from the cover's own frame on a curve of its own,
    /// wherever the finger had left the player. A drag can't be sent from a test; the handle's
    /// close button runs the same `close()` a released drag does, from an offset of 0.
    func testClosingCarriesThePlayerOffTheWindowBeforeTheCoverGoesWithoutASlideOfItsOwn() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        let app = makeAppModel(self, settings: harness.settings)
        harness.player.play([try harness.playerSong("np-close")])
        await waitUntil("a song is current") { harness.player.currentSong != nil }
        AppSettings.shared.lastPlayerScreen = .main
        let host = hostInScene(RootTabView().nowPlayingEnvironment(app: app, harness: harness), test: self)
        let window = try XCTUnwrap(host.view.window)
        // Light tabs, so they can be told apart from the dark player in a frame.
        window.overrideUserInterfaceStyle = .light
        let handle = try await openPlayersHandle(host: host, router: app.router)
        let rest = handle.accessibilityFrame.minY

        XCTAssertTrue(handle.accessibilityActivate())
        var coverSlid: CGFloat = 0
        var animatedDismissal = false
        var lastWhileUp = rest
        var movedBackUp = false
        var midway: UIImage?
        let deadline = Date().addingTimeInterval(3)
        while let cover = host.presentedViewController, Date() < deadline {
            coverSlid = max(coverSlid, abs(cover.view.layer.presentation()?.frame.minY ?? 0))
            if cover.isBeingDismissed, cover.transitionCoordinator?.isAnimated == true { animatedDismissal = true }
            let top = handle.accessibilityFrame.minY
            if app.router.nowPlaying.isPresented {
                if top < lastWhileUp - 0.5 { movedBackUp = true }
                lastWhileUp = top
                if midway == nil, top > window.bounds.height / 3 {
                    midway = windowFrame(window, "np-close-midway")
                }
            }
            try await Task.sleep(for: .milliseconds(8))
        }

        XCTAssertNil(host.presentedViewController, "the player never went")
        XCTAssertFalse(app.router.nowPlaying.isPresented)
        XCTAssertEqual(coverSlid, 0, accuracy: 0.5, "the cover slid on its own instead of the player carrying on")
        XCTAssertFalse(animatedDismissal, "the cover went with an animation of its own")
        XCTAssertGreaterThanOrEqual(
            lastWhileUp - rest, window.bounds.height - 1, "the cover went while the player was still on the window")
        XCTAssertFalse(movedBackUp, "the player moved back up on its way off")
        let frame = try XCTUnwrap(midway, "the player never got a third of the way down while it was up")
        // Above the player: the tabs, under a scrim that has thinned, not the player's dark floor.
        XCTAssertGreaterThan(
            frame.brightness(at: CGPoint(x: 20, y: 30)), 0.6, "the tabs don't show above the player as it leaves")
        windowFrame(window, "np-close-after")

        // Reopened, the player is back at rest under the finger, not where the last one left off.
        let reopened = try await openPlayersHandle(host: host, router: app.router)
        XCTAssertEqual(reopened.accessibilityFrame.minY, rest, accuracy: 0.5)
    }

    /// Opens the player over the tabs and returns its handle's close button once it is drawn.
    private func openPlayersHandle(host: UIViewController, router: AppRouter) async throws -> NSObject {
        router.nowPlaying.open()
        await waitUntil("the player is up") { host.presentedViewController.map { !$0.isBeingPresented } ?? false }
        await waitUntil("the player has risen") { router.nowPlaying.fraction == 1 }
        let cover = try XCTUnwrap(host.presentedViewController)
        var handle: NSObject?
        await waitUntil("the handle is drawn") {
            handle = cover.view.accessibilityElement(labeled: L10n.close)
            return handle != nil
        }
        return try XCTUnwrap(handle)
    }

    /// What the window shows right now, cover and all (``uiSnapshot`` draws only the view it is
    /// handed), written to `$UI_SNAPSHOT_DIR` as ``uiSnapshot`` does.
    @discardableResult
    func windowFrame(_ window: UIWindow, _ name: String) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.preferredRange = .standard // 8 bits a channel, which `brightness(at:)` reads
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        if let dir = ProcessInfo.processInfo.environment["UI_SNAPSHOT_DIR"], !dir.isEmpty {
            try? image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
        return image
    }

    // MARK: Lyric strip

    func testTheStripMarksTheIntroAndBreaksAsInstrumental() {
        let lines = [LyricLine(timeMs: 10_000, text: "first"), LyricLine(timeMs: 20_000, text: "second")]
        XCTAssertTrue(
            PlayerLyricLine.isInstrumental(lines, positionMs: 4_000, offsetMs: 0), "before the first sung line")
        XCTAssertEqual(PlayerLyricLine.text(lines, positionMs: 4_000, offsetMs: 0), L10n.instrumental)
        XCTAssertFalse(PlayerLyricLine.isInstrumental(lines, positionMs: 12_000, offsetMs: 0))
        XCTAssertEqual(PlayerLyricLine.text(lines, positionMs: 12_000, offsetMs: 0), "first")
    }

    /// A gap line between two sung ones is the break: the strip says "Instrumental" there and
    /// goes back to the words when the next line starts.
    func testTheStripMarksABreakBetweenSungLinesAsInstrumental() {
        let lines = [
            LyricLine(timeMs: 10_000, text: "first"), LyricLine(timeMs: 15_000, text: ""),
            LyricLine(timeMs: 20_000, text: "second")
        ]
        XCTAssertTrue(PlayerLyricLine.isInstrumental(lines, positionMs: 16_000, offsetMs: 0))
        XCTAssertEqual(PlayerLyricLine.text(lines, positionMs: 16_000, offsetMs: 0), L10n.instrumental)
        XCTAssertFalse(PlayerLyricLine.isInstrumental(lines, positionMs: 21_000, offsetMs: 0))
        XCTAssertEqual(PlayerLyricLine.text(lines, positionMs: 21_000, offsetMs: 0), "second")
    }
}

extension UIView {
    /// The accessibility element (not a view) labelled `label`, anywhere under this view.
    func accessibilityElement(labeled label: String) -> NSObject? {
        func find(_ element: Any) -> NSObject? {
            if let object = element as? NSObject {
                if object.accessibilityLabel == label, !(object is UIView) { return object }
                for child in object.accessibilityElements ?? [] {
                    if let found = find(child) { return found }
                }
            }
            if let view = element as? UIView {
                for child in view.subviews {
                    if let found = find(child) { return found }
                }
            }
            return nil
        }
        return find(self)
    }
}

extension UIImage {
    /// The mean of the red, green and blue of the pixel at `point` (in points), 0…1.
    fileprivate func brightness(at point: CGPoint) -> CGFloat {
        guard let image = cgImage, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else {
            return 0
        }
        let horizontal = min(Int(point.x * scale), image.width - 1)
        let vertical = min(Int(point.y * scale), image.height - 1)
        let pixel = bytes + vertical * image.bytesPerRow + horizontal * image.bitsPerPixel / 8
        // BGRA or RGBA alike: the first three bytes are the colour.
        return CGFloat(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / (3 * 255)
    }
}
