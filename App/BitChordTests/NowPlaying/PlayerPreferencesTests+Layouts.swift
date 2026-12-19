import BitChordCore
import SwiftUI
import XCTest

@testable import BitChord

extension PlayerPreferencesTests {
    func testFontSelectionPreservesSystemDefaultAndAppliesDesigns() {
        let settings = makeSettingsTestSettings()
        XCTAssertEqual(settings.appFont, .system)
        XCTAssertEqual(AppFontChoice.system.fontDesign, .default)
        XCTAssertEqual(AppFontChoice.rounded.fontDesign, .rounded)
        XCTAssertEqual(AppFontChoice.serif.fontDesign, .serif)
        XCTAssertEqual(AppFontChoice.monospaced.fontDesign, .monospaced)

        for choice in AppFontChoice.allCases {
            settings.appFont = choice
            let app = makeNowPlayingApp(settings: settings)
            let host = hostAndLayOut(AppShell(model: app), size: CGSize(width: 393, height: 852))
            assertRendered(host, "AppShell should render for font \(choice.rawValue)")
            host.view.window?.isHidden = true
        }
    }

    func testSimpleAndStatusBarPlayerLayoutsAcrossSmallLandscapeAndLargeText() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        var song = try harness.playerSong("pp-layout", seconds: 180)
        song.isVideo = true
        harness.player.play([song])
        await waitUntil("song loaded") { harness.player.currentSong != nil }

        let previousScreen = AppSettings.shared.lastPlayerScreen
        AppSettings.shared.lastPlayerScreen = .main
        addTeardownBlock { @MainActor in AppSettings.shared.lastPlayerScreen = previousScreen }

        let layouts: [(name: String, size: CGSize)] = [
            ("small-portrait", CGSize(width: 320, height: 568)),
            ("large-portrait", CGSize(width: 440, height: 956)),
            ("landscape-se", CGSize(width: 667, height: 375)),
            ("landscape-modern", CGSize(width: 844, height: 390))
        ]
        for simple in [false, true] {
            harness.settings.simplePlayerLayout = simple
            harness.settings.hidePlayerStatusBar = simple
            harness.settings.squareVideoThumbnails = !simple
            for layout in layouts {
                try await verifyPlayerLayout(layout, simple: simple, app: app, harness: harness)
            }
        }
    }

    private func verifyPlayerLayout(
        _ layout: (name: String, size: CGSize), simple: Bool, app: AppModel, harness: PlayerHarness
    ) async throws {
        let host = hostInScene(
            NowPlayingScreen()
                .nowPlayingEnvironment(app: app, harness: harness)
                .environment(\.dynamicTypeSize, .xxLarge),
            test: self,
            size: layout.size
        )
        await waitUntil("player controls rendered for \(layout.name) simple=\(simple)") {
            let ids = Self.allAccessibilityIdentifiers(in: host.view)
            return ids.contains("nowPlaying.playPause") && ids.contains("nowPlaying.lyrics")
        }
        let ids = Self.allAccessibilityIdentifiers(in: host.view)
        for required in [
            "nowPlaying.title", "nowPlaying.artist", "nowPlaying.playPause",
            "nowPlaying.previous", "nowPlaying.next", "nowPlaying.scrubber",
            "nowPlaying.more", "nowPlaying.lyrics", "nowPlaying.queue", "nowPlaying.output"
        ] {
            XCTAssertTrue(ids.contains(required), "Missing \(required) on \(layout.name) simple=\(simple)")
        }
        let bounds = CGRect(origin: .zero, size: layout.size).insetBy(dx: -2, dy: -2)
        for label in [tr(.play), tr(.pause), tr(.openLyrics), tr(.upNext)] {
            if let frame = Self.accessibilityFrames(in: host.view, labelled: label).first {
                XCTAssertGreaterThan(frame.width, 0, "\(label) collapsed on \(layout.name)")
                XCTAssertGreaterThan(frame.height, 0, "\(label) collapsed on \(layout.name)")
                XCTAssertTrue(bounds.contains(frame), "\(frame) outside \(bounds) for \(label) on \(layout.name)")
            }
        }
    }

    func testSettingsSearchDiscoversAllEightPlayerPresentationSettings() {
        let expectations: [(query: String, row: SettingsRowID)] = [
            ("total", .showTotalTime),
            ("remaining", .showTotalTime),
            ("lyrics preview", .showLyricsPreview),
            ("status bar", .hidePlayerStatusBar),
            ("party shortcut", .showPartyShortcut),
            ("simple", .simplePlayerLayout),
            ("square", .squareVideoThumbnails),
            ("header artwork", .showDetailArtwork),
            ("font", .appFont)
        ]
        for (query, expectedRow) in expectations {
            let found = SettingsCatalog.groups(visibility: SettingsVisibility(), search: SettingsSearch(query))
                .flatMap { $0.rows.map(\.id) }
            XCTAssertTrue(found.contains(expectedRow), "Query '\(query)' did not match \(expectedRow)")
        }
    }

    static func allAccessibilityIdentifiers(in view: UIView) -> Set<String> {
        var result: Set<String> = []
        let selector = NSSelectorFromString("accessibilityIdentifier")
        func visit(_ element: Any) {
            if let uiView = element as? UIView {
                if let id = uiView.accessibilityIdentifier, !id.isEmpty { result.insert(id) }
                for subview in uiView.subviews { visit(subview) }
            }
            if let nsObject = element as? NSObject {
                if let id = (nsObject as? UIAccessibilityIdentification)?.accessibilityIdentifier, !id.isEmpty {
                    result.insert(id)
                } else if nsObject.responds(to: selector),
                    let id = nsObject.perform(selector)?.takeUnretainedValue() as? String,
                    !id.isEmpty
                {
                    result.insert(id)
                }
                for child in nsObject.accessibilityElements ?? [] { visit(child) }
            }
        }
        visit(view)
        return result
    }

    static func allAccessibilityValues(in view: UIView) -> [String] {
        var values: [String] = []
        func visit(_ element: Any) {
            if let nsObject = element as? NSObject {
                if let value = nsObject.accessibilityValue, !value.isEmpty {
                    values.append(value)
                }
                for child in nsObject.accessibilityElements ?? [] { visit(child) }
            }
            if let uiView = element as? UIView {
                for subview in uiView.subviews { visit(subview) }
            }
        }
        visit(view)
        return values
    }

    static func accessibilityFrames(in view: UIView, labelled label: String) -> [CGRect] {
        var found: [CGRect] = []
        func walk(_ element: Any) {
            if let accessibility = element as? NSObject,
                accessibility.isAccessibilityElement,
                accessibility.accessibilityLabel == label
            {
                found.append(accessibility.accessibilityFrame)
            }
            if let uiView = element as? UIView {
                for subview in uiView.subviews { walk(subview) }
            }
            if let accessibility = element as? NSObject,
                let children = accessibility.accessibilityElements
            {
                for child in children { walk(child) }
            }
        }
        walk(view)
        return found
    }
}
