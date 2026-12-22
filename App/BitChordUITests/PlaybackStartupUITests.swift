import XCTest

/// Run on a fresh, signed-out simulator. The second pass keeps the same process and caches.
@MainActor
final class PlaybackStartupUITests: XCTestCase {
    func testTwentySearchHitsStartWithinThreeSeconds() {
        let app = XCUIApplication()
        app.launchArguments = ["-uitesting", "-playbackStartup"]
        app.launch()
        defer { app.terminate() }
        let search = app.tabBars.buttons.element(boundBy: 3)
        guard search.waitForExistence(timeout: 15) else { return XCTFail("Search unavailable") }
        search.tap()
        let row = app.descendants(matching: .any).matching(identifier: "songRow").firstMatch
        guard row.waitForExistence(timeout: 40) else { return XCTFail("No signed-out sample of 20 songs") }

        var ids: [String] = []
        var report = ""
        for pass in ["cold", "warm"] {
            var times: [Double] = []
            for index in 0..<20 {
                let id = app.staticTexts["startup.id"].label
                if pass == "cold" { ids.append(id) } else { XCTAssertEqual(id, ids[index]) }
                row.tap()
                let result = app.staticTexts["startup.elapsed"]
                let seconds = result.waitForExistence(timeout: 10) ? Double(result.label) : nil
                let line = "\(pass) sample-\(index) \(seconds.map { String($0) } ?? "timeout")"
                print(line)
                report += line + "\n"
                times.append(seconds ?? .infinity)
                app.buttons["startup.next"].tap()
            }
            times.sort()
            let summary = "\(pass) median \((times[9] + times[10]) / 2) p95 \(times[18]) max \(times[19])"
            print(summary)
            report += summary + "\n"
            XCTAssertLessThanOrEqual(times[19], 3, summary)
        }
        let attachment = XCTAttachment(string: report)
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(Set(ids).count, 20)
    }
}
