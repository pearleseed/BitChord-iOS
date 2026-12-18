import BitChordCore
import InnerTube
import Lyrics
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class PlayerPreferencesTests: XCTestCase {
    func testTransportCentersAndTouchTargetsOnNarrowAndWidePhones() async throws {
        await enableAccessibilityTree()
        for width: CGFloat in [320, 393, 440] {
            let row = PlayerTransportRow(
                isPlaying: false, isLoading: false, previousEnabled: true, nextEnabled: true,
                onPrevious: {}, onPlayPause: {}, onNext: {})
                .padding(.horizontal, NowPlayingLayout.gutter)
            let host = hostInScene(row, test: self, size: CGSize(width: width, height: 200))
            _ = await renderedLabelsSettling(host)
            let frames = try [tr(.widgetPrevious), tr(.play), tr(.widgetNext)].map { label in
                try XCTUnwrap(Self.accessibilityFrames(in: host.view, labelled: label).first)
            }
            let interval = min(108, (width - 2 * NowPlayingLayout.gutter - 60) / 2)
            XCTAssertEqual(frames[1].midX, width / 2, accuracy: 1)
            XCTAssertEqual(frames[1].midX - frames[0].midX, interval, accuracy: 1)
            XCTAssertEqual(frames[2].midX - frames[1].midX, interval, accuracy: 1)
            for frame in frames {
                XCTAssertGreaterThanOrEqual(min(frame.width, frame.height), 44)
            }
        }
    }

    func testRemainingVersusTotal() {
        XCTAssertEqual(PlayerPreferences.displaySeconds(duration: 240, position: 60, total: true), 240)
        XCTAssertEqual(PlayerPreferences.displaySeconds(duration: 240, position: 60, total: false), 180)
        XCTAssertEqual(PlayerPreferences.displaySeconds(duration: 240, position: 300, total: false), 0)
        XCTAssertEqual(PlayerPreferences.displaySeconds(duration: 240, position: -10, total: false), 240)
        XCTAssertEqual(PlayerPreferences.displaySeconds(duration: 0, position: 10, total: true), 0)
        XCTAssertEqual(PlayerPreferences.displaySeconds(duration: -15, position: 10, total: false), 0)

        XCTAssertEqual(PlayerPreferences.trailingLabel(duration: 240, fraction: 0.25, showTotal: true), "4:00")
        XCTAssertEqual(PlayerPreferences.trailingLabel(duration: 240, fraction: 0.25, showTotal: false), "-3:00")
        XCTAssertEqual(PlayerPreferences.trailingLabel(duration: 240, fraction: 1.5, showTotal: false), "-0:00")
        XCTAssertEqual(PlayerPreferences.trailingLabel(duration: 0, fraction: 0.25, showTotal: true), "--:--")
    }

    func testScrubberViewSwitchesBetweenRemainingAndTotalTime() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        harness.player.play([try harness.playerSong("pp-time", seconds: 200)])
        await waitUntil("song loaded") { harness.player.currentSong != nil && harness.player.duration > 0 }
        harness.player.seek(to: 50)
        await waitUntil("seek lands near 50s") { harness.player.position >= 49 }

        let scrub = PlayerScrub()
        harness.settings.showTotalTime = false
        let remainingHost = hostInScene(
            PlayerScrubberView(scrub: scrub, showTotalTime: false)
                .nowPlayingEnvironment(app: app, harness: harness)
                .background(Color.black),
            test: self
        )
        _ = await renderedLabelsSettling(remainingHost)
        let remainingValues = Self.allAccessibilityValues(in: remainingHost.view)
        XCTAssertTrue(
            remainingValues.contains(where: { $0.contains("-") }),
            "Expected negative remaining value in \(remainingValues)"
        )

        harness.settings.showTotalTime = true
        let totalHost = hostInScene(
            PlayerScrubberView(scrub: scrub, showTotalTime: true)
                .nowPlayingEnvironment(app: app, harness: harness)
                .background(Color.black),
            test: self
        )
        _ = await renderedLabelsSettling(totalHost)
        let totalValues = Self.allAccessibilityValues(in: totalHost.view)
        let expectedTotal = PlayerTime.format(harness.player.duration)
        XCTAssertTrue(
            totalValues.contains(where: { $0.contains(expectedTotal) && !$0.contains("-\(expectedTotal)") }),
            "Expected total time \(expectedTotal) in \(totalValues)"
        )
    }

    func testLyricsPreviewAndSimpleLayoutPoliciesKeepLyricsPanelReachable() async throws {
        XCTAssertTrue(
            PlayerPreferences.showsLyricPreview(syncedLyrics: true, showLyricsPreview: true, simpleLayout: false))
        XCTAssertFalse(
            PlayerPreferences.showsLyricPreview(syncedLyrics: true, showLyricsPreview: false, simpleLayout: false))
        XCTAssertFalse(
            PlayerPreferences.showsLyricPreview(syncedLyrics: true, showLyricsPreview: true, simpleLayout: true))
        XCTAssertFalse(
            PlayerPreferences.showsLyricPreview(syncedLyrics: false, showLyricsPreview: true, simpleLayout: false))

        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        harness.settings.showLyricsPreview = false
        harness.settings.simplePlayerLayout = true
        let app = makeNowPlayingApp(settings: harness.settings)
        harness.player.play([try harness.playerSong("pp-lyrics")])
        await waitUntil("a song is current") { harness.player.currentSong != nil }

        let previousScreen = AppSettings.shared.lastPlayerScreen
        AppSettings.shared.lastPlayerScreen = .main
        addTeardownBlock { @MainActor in AppSettings.shared.lastPlayerScreen = previousScreen }

        let host = hostInScene(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness), test: self)
        _ = await renderedLabelsSettling(host)
        let ids = Self.allAccessibilityIdentifiers(in: host.view)
        XCTAssertFalse(ids.contains("nowPlaying.lyricStrip"), "Inline lyric preview should be hidden")
        XCTAssertTrue(ids.contains("nowPlaying.lyrics"), "Lyrics button must remain reachable")
        XCTAssertTrue(ids.contains("nowPlaying.queue"), "Queue button must remain reachable")
    }

    func testPartyShortcutHidesOnlyWhenDisabledAndNotInParty() async {
        XCTAssertTrue(PlayerPreferences.showsPartyShortcut(setting: true, inParty: false))
        XCTAssertTrue(PlayerPreferences.showsPartyShortcut(setting: true, inParty: true))
        XCTAssertFalse(PlayerPreferences.showsPartyShortcut(setting: false, inParty: false))
        XCTAssertTrue(PlayerPreferences.showsPartyShortcut(setting: false, inParty: true))

        await enableAccessibilityTree()
        let panes = PlayerPaneState()

        let hiddenHost = hostInScene(
            PlayerActionRow(
                panes: panes,
                shuffleEnabled: false,
                repeatMode: .off,
                autoplayEnabled: true,
                party: PlayerPartyBadge(inParty: false, members: 0, hostFirstName: nil),
                showPartyShortcut: false,
                onToggleLyrics: {},
                onToggleQueue: {},
                onToggleShuffle: {},
                onCycleRepeat: {},
                onToggleAutoplay: {},
                onOpenOutput: {},
                onParty: {}
            )
            .background(Color.black),
            test: self,
            size: CGSize(width: 393, height: 120)
        )
        _ = await renderedLabelsSettling(hiddenHost)
        let hiddenIds = Self.allAccessibilityIdentifiers(in: hiddenHost.view)
        XCTAssertTrue(hiddenIds.contains("nowPlaying.output"))
        XCTAssertFalse(hiddenIds.contains("nowPlaying.party"))

        let inPartyHost = hostInScene(
            PlayerActionRow(
                panes: panes,
                shuffleEnabled: false,
                repeatMode: .off,
                autoplayEnabled: true,
                party: PlayerPartyBadge(inParty: true, members: 3, hostFirstName: "Maya"),
                showPartyShortcut: false,
                onToggleLyrics: {},
                onToggleQueue: {},
                onToggleShuffle: {},
                onCycleRepeat: {},
                onToggleAutoplay: {},
                onOpenOutput: {},
                onParty: {}
            )
            .background(Color.black),
            test: self,
            size: CGSize(width: 393, height: 120)
        )
        _ = await renderedLabelsSettling(inPartyHost)
        let inPartyIds = Self.allAccessibilityIdentifiers(in: inPartyHost.view)
        XCTAssertTrue(inPartyIds.contains("nowPlaying.output"))
        XCTAssertTrue(inPartyIds.contains("nowPlaying.party"))
    }

    func testSquareVideoThumbnailsAndAudioSquareBehavior() async {
        XCTAssertEqual(
            PlayerPreferences.thumbnailAspectRatio(isVideo: true, squareVideoThumbnails: true), 1.0, accuracy: 0.001)
        XCTAssertEqual(
            PlayerPreferences.thumbnailAspectRatio(isVideo: true, squareVideoThumbnails: false),
            16.0 / 9.0,
            accuracy: 0.001
        )
        XCTAssertEqual(
            PlayerPreferences.thumbnailAspectRatio(isVideo: false, squareVideoThumbnails: false),
            1.0,
            accuracy: 0.001
        )

        let widescreenSleeve = PlayerPreferences.sleeveSize(
            availableWidth: 320,
            availableHeight: 400,
            isVideo: true,
            squareVideoThumbnails: false
        )
        XCTAssertEqual(widescreenSleeve.width / widescreenSleeve.height, 16.0 / 9.0, accuracy: 0.03)

        let squareVideoSleeve = PlayerPreferences.sleeveSize(
            availableWidth: 320,
            availableHeight: 400,
            isVideo: true,
            squareVideoThumbnails: true
        )
        XCTAssertEqual(squareVideoSleeve.width, squareVideoSleeve.height, accuracy: 0.5)

        let audioSleeve = PlayerPreferences.sleeveSize(
            availableWidth: 320,
            availableHeight: 400,
            isVideo: false,
            squareVideoThumbnails: false
        )
        XCTAssertEqual(audioSleeve.width, audioSleeve.height, accuracy: 0.5)

        let settings = makeSettingsTestSettings()
        settings.squareVideoThumbnails = false
        let videoCard = ShelfItem(
            title: "Live Video",
            subtitle: "Video • Artist",
            thumbnailUrl: nil,
            videoId: "vid1",
            browseId: nil,
            isVideo: true
        )
        let audioCard = ShelfItem(
            title: "Audio Track",
            subtitle: "Song • Artist",
            thumbnailUrl: nil,
            videoId: "aud1",
            browseId: nil,
            isVideo: false
        )

        let videoHost = hostAndLayOut(
            HomeShelfCard(item: videoCard).environment(settings),
            size: CGSize(width: 200, height: 260)
        )
        let audioHost = hostAndLayOut(
            HomeShelfCard(item: audioCard).environment(settings),
            size: CGSize(width: 200, height: 260)
        )
        assertRendered(videoHost)
        assertRendered(audioHost)
        XCTAssertLessThan(
            videoHost.sizeThatFits(in: CGSize(width: 200, height: 400)).height,
            audioHost.sizeThatFits(in: CGSize(width: 200, height: 400)).height)
    }

    func testDetailArtworkHiddenKeepsCompactHeaderAndActionsReachable() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.songPages[CollectionsFixtures.albumId] = CollectionsFixtures.albumPage
        service.artistPages[CollectionsFixtures.artistId] = CollectionsFixtures.artistPage
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        model.settings.showDetailArtwork = false
        let harness = PlayerHarness(test: self)

        let albumHost = await host(
            AlbumPlaylistScreen(browseId: CollectionsFixtures.albumId, seed: nil),
            model: model,
            player: harness.player,
            inScene: true,
            settle: 0.6
        )
        await waitUntil("compact album header loaded") {
            let ids = Self.allAccessibilityIdentifiers(in: albumHost.view)
            return ids.contains("detail.title") && ids.contains("detail.play") && ids.contains("detail.shuffle")
        }
        let albumIds = Self.allAccessibilityIdentifiers(in: albumHost.view)
        XCTAssertTrue(albumIds.contains("detail.title"))
        XCTAssertTrue(albumIds.contains("detail.play"))
        XCTAssertTrue(albumIds.contains("detail.shuffle"))
        XCTAssertTrue(albumIds.contains("detail.more"))

        let artistHost = await host(
            ArtistScreen(browseId: CollectionsFixtures.artistId, seed: nil)
                .environment(\.dynamicTypeSize, .accessibility3),
            model: model,
            player: harness.player,
            inScene: true,
            settle: 0.6
        )
        await waitUntil("compact artist header loaded at accessibility3") {
            let ids = Self.allAccessibilityIdentifiers(in: artistHost.view)
            return ids.contains("detail.title") && ids.contains("detail.play") && ids.contains("detail.shuffle")
        }
        let artistIds = Self.allAccessibilityIdentifiers(in: artistHost.view)
        XCTAssertTrue(artistIds.contains("detail.title"))
        XCTAssertFalse(artistIds.contains("detail.titleArtwork"))
        XCTAssertTrue(artistIds.contains("detail.play"))
        XCTAssertTrue(artistIds.contains("detail.shuffle"))
        XCTAssertTrue(artistIds.contains("artist.subscribe"))
    }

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
                        XCTAssertTrue(
                            bounds.contains(frame), "\(frame) outside \(bounds) for \(label) on \(layout.name)")
                    }
                }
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

    private static func allAccessibilityIdentifiers(in view: UIView) -> Set<String> {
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

    private static func allAccessibilityValues(in view: UIView) -> [String] {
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

    private static func accessibilityFrames(in view: UIView, labelled label: String) -> [CGRect] {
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
