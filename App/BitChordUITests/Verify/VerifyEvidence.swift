import XCTest

/// Helpers for the verification drives in this folder, which run in the `BitChordE2E` test plan.
/// Each `capture` keeps a named screenshot in the result bundle, even when the test passes, so a
/// run can be checked by eye in Xcode's test report. Name steps "1-launched", "2-…" so they sort in order.
extension XCTestCase {
    @MainActor
    func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The app as a user starts it for a verification drive: `-uitesting` gives an empty queue, and
    /// `arguments` adds a demo mode or deep open (the screens under `Features/` read them, mostly in
    /// `*DebugLaunch.swift` and `*DemoService.swift`).
    @MainActor
    func launchForVerify(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // Another drive may have left the queue or lyrics open.
        app.launchArguments = ["-uitesting", "-last_player_screen", "MAIN"] + arguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "the app did not come to the front")
        return app
    }
}
