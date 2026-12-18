import XCTest

/// Offline UI, navigation, and accessibility audit smoke suite for modernized BitChord surfaces.
/// Runs with `-uitesting` and zero network dependencies.
@MainActor
final class OfflineModernizationUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launchApp(extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uitesting", "-offlineCatalog", "-AppleLanguages", "(en)"] + extraArguments
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        return app
    }

    private func selectTab(index: Int, in app: XCUIApplication) {
        let tabButton = app.tabBars.buttons.element(boundBy: index)
        XCTAssertTrue(tabButton.waitForExistence(timeout: 15), "Tab \(index) missing")
        tabButton.tap()
    }

    func testOfflineSettingsSearchAndControls() {
        let app = launchApp()
        defer { app.terminate() }

        let accountButton = app.buttons["topBar.account"]
        XCTAssertTrue(accountButton.waitForExistence(timeout: 10), "Account/Settings button missing")
        accountButton.tap()

        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), "Settings search field did not appear")
        searchField.tap()
        searchField.typeText("equalizer")
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'equalizer'")).firstMatch
                .waitForExistence(timeout: 5))

        XCTAssertEqual(app.alerts.count, 0, "Unexpected alert while searching settings offline")
    }

    func testOfflineBackupControls() {
        let app = launchApp()
        defer { app.terminate() }
        let account = app.buttons["topBar.account"]
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("backup")
        XCTAssertTrue(app.buttons["settings.export"].waitForExistence(timeout: 5))
        let restore = app.buttons["settings.import"]
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        restore.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5) || app.sheets.firstMatch.exists)
    }

    func testOfflineLibraryDownloadsAndSearchReachable() {
        let app = launchApp()
        defer { app.terminate() }

        // Library tab is index 2; Search tab is index 3.
        selectTab(index: 2, in: app)
        XCTAssertTrue(app.buttons["topBar.account"].waitForExistence(timeout: 10))

        openLibraryFolder("Downloads", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["screen.downloads.downloads"].waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        selectTab(index: 3, in: app)
        let nativeSearchField = app.searchFields.firstMatch
        let searchField =
            nativeSearchField.waitForExistence(timeout: 4)
            ? nativeSearchField
            : app.textFields["search.field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), "Search tab field missing offline")
        XCTAssertEqual(app.alerts.count, 0, "Unexpected network error alert offline")
    }

    private func openLibraryFolder(_ title: String, in app: XCUIApplication) {
        let card = app.buttons.matching(identifier: "libraryCard")
            .matching(NSPredicate(format: "label BEGINSWITH[c] %@", title)).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5), title)
        card.tap()
    }

    func testOfflineLocalMusic() {
        let app = launchApp()
        defer { app.terminate() }
        selectTab(index: 2, in: app)
        openLibraryFolder("Local music", in: app)
        // An empty folder immediately presents Files. Leave the user's files untouched.
        XCTAssertTrue(app.descendants(matching: .any)["screen.downloads.localMusic"].waitForExistence(timeout: 8))
    }

    func testAccessibilityAuditAcrossPrimaryTabsDefaultDynamicType() throws {
        let app = launchApp()
        defer { app.terminate() }

        try auditTabs(in: app)
    }

    func testAccessibilityAuditAcrossPrimaryTabsAX3DynamicType() throws {
        let app = launchApp(
            extraArguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityExtraLarge"]
        )
        defer { app.terminate() }

        try auditTabs(in: app)
    }

    private func auditTabs(in app: XCUIApplication) throws {
        continueAfterFailure = true
        for tabIndex in 0..<4 {
            selectTab(index: tabIndex, in: app)
            if tabIndex == 3, app.keyboards.firstMatch.waitForExistence(timeout: 2) {
                // Dismiss system QuickType controls before auditing the app's search UI.
                let message = app.descendants(matching: .any)["browse.message"].firstMatch
                let searchField = app.searchFields.firstMatch
                if message.exists {
                    message.tap()
                } else if app.buttons["Close"].firstMatch.exists {
                    app.buttons["Close"].firstMatch.tap()
                } else if searchField.exists {
                    searchField.typeText("\n")
                }
                XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            }
            if #available(iOS 17.0, *) {
                try app.performAccessibilityAudit { issue in
                    if issue.auditType == .textClipped, issue.element?.elementType == .searchField {
                        return true
                    }
                    print("Audit finding \(issue.compactDescription) on \(issue.element?.label ?? "unknown")")
                    return false
                }
            }
        }
    }
}
