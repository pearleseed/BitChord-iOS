import UIKit
import XCTest

/// End-to-end flows against the real app. Part of the BitChordE2E test plan, not the default
/// gate: they need the network and a live YouTube Music.
@MainActor
final class LaunchUITests: XCTestCase {
    func testAppLaunches() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    @MainActor
    func testPhoneWindowUsesTheFullPortraitDisplay() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))

        let display = XCUIScreen.main.screenshot().image.size
        let windowSize = window.frame.size
        XCTAssertGreaterThan(windowSize.width, 0)
        XCTAssertEqual(
            windowSize.height / max(windowSize.width, 1),
            display.height / max(display.width, 1), accuracy: 0.03)
    }
}
