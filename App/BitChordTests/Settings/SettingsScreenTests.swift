import AudioCache
import BitChordCore
import SwiftUI
import XCTest

@testable import BitChord

/// PORTING §2.11 "Settings screen with search": the rows, their order, and the filter.
@MainActor
final class SettingsSearchTests: XCTestCase {
    private func ids(_ groups: [SettingsGroupSpec]) -> [SettingsRowID] { groups.flatMap { $0.rows.map(\.id) } }

    /// The PORTING done criterion.
    func testSearchingCrossfadeFindsTheSetting() {
        let groups = SettingsCatalog.groups(visibility: SettingsVisibility(), search: SettingsSearch("crossfade"))
        XCTAssertTrue(ids(groups).contains(.crossfade))
        // Automix answers too: "crossfade" is one of its keywords.
        XCTAssertTrue(ids(groups).contains(.automix))
        XCTAssertEqual(groups.map(\.header), [tr(.playback)])
    }

    func testSearchingForTheDirectSourceStreamFindsItByTitleOrByWhatItDoes() {
        for query in ["direct source", "lossless", "fallback"] {
            let groups = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(query))
            XCTAssertTrue(ids(groups).contains(.directSourceStream), query)
        }
    }

    func testAQueryIsTrimmedAndCaseInsensitive() {
        XCTAssertEqual(
            ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("  CROSSFADE "))),
            ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("crossfade"))))
    }

    func testABlankQueryShowsEveryGroupInAndroidsOrder() {
        let groups = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(""))
        XCTAssertEqual(
            groups.map(\.id),
            [
                "account", "audioQuality", "downloads", "playback", "appearance",
                "storage", "yourData", "miscellaneous", "language", "advanced"
            ])
        XCTAssertEqual(groups.first?.rows.map(\.id), [.account, .listenTogether])
        XCTAssertEqual(groups[1].rows.map(\.id), [.source, .onWifi, .onMobileData, .dolbyAtmos, .directSourceStream])
        XCTAssertEqual(groups[3].rows.last?.id, .equalizer)
        XCTAssertEqual(groups[5].rows.map(\.id), [.showCacheFolder, .songCacheLimit, .clearSongCache, .clearImageCache])
        XCTAssertEqual(
            groups[6].rows.map(\.id), [.replay, .workOutGenres, .googleDriveBackup, .exportData, .importData])
    }

    /// Searching a group's header turns up the group entire.
    func testAHeaderMatchesEveryRowUnderIt() {
        let groups = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(tr(.storage)))
        XCTAssertEqual(groups.first { $0.id == "storage" }?.rows.count, 4)
    }

    func testSleepTimerAndSpotifySearch() {
        let sleep = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("sleep timer"))
        XCTAssertTrue(ids(sleep).contains(.sleepTimerFadeOut))
        let disable = SettingsCatalog.groups(
            visibility: SettingsVisibility(animatedCanvas: true),
            search: SettingsSearch(tr(.disableSpotifyCanvas)))
        XCTAssertTrue(ids(disable).contains(.spotifyCanvas))
    }

    func testOfflineBackupSearch() {
        let groups = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("offline backup"))
        XCTAssertTrue(ids(groups).contains(.showCacheFolder))
    }

    func testSavedListSyncSettingsSearch() {
        let liked = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("liked"))
        XCTAssertTrue(ids(liked).contains(.autoDownloadLikedSongs))
        let playlists = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("downloaded playlists"))
        XCTAssertTrue(ids(playlists).contains(.autoSyncSavedPlaylists))
    }

    func testCrossfadeGoesWhileAutomixIsOn() {
        let groups = SettingsCatalog.groups(visibility: SettingsVisibility(automix: true), search: SettingsSearch(""))
        XCTAssertFalse(ids(groups).contains(.crossfade))
        XCTAssertTrue(ids(groups).contains(.automix))
        XCTAssertTrue(ids(groups).contains(.automixArtTransition))
        XCTAssertTrue(ids(groups).contains(.automixMiniArtTransition))
    }

    func testAutomixArtworkTransitionRowsFollowAutomixVisibilityAndAreSearchable() {
        let hidden = SettingsCatalog.groups(
            visibility: SettingsVisibility(automix: false), search: SettingsSearch("art transition"))
        XCTAssertEqual(ids(hidden), [.automix])

        let shown = SettingsCatalog.groups(
            visibility: SettingsVisibility(automix: true), search: SettingsSearch("art transition"))
        XCTAssertEqual(ids(shown), [.automix, .automixArtTransition, .automixMiniArtTransition])
        XCTAssertTrue(shown[0].rows[1].isSubRow)
        XCTAssertTrue(shown[0].rows[2].isSubRow)

        let miniOnly = SettingsCatalog.groups(
            visibility: SettingsVisibility(automix: true), search: SettingsSearch("mini-player"))
        XCTAssertTrue(ids(miniOnly).contains(.automixMiniArtTransition))
    }

    /// With animated covers off the Spotify row is gone, but its keyword still finds the switch
    /// that brings it back.
    func testAHiddenRowsKeywordFindsTheSwitchThatShowsIt() {
        let hidden = SettingsCatalog.groups(
            visibility: SettingsVisibility(animatedCanvas: false), search: SettingsSearch("spotify"))
        XCTAssertEqual(ids(hidden), [.animatedCoverArt])
        let shown = SettingsCatalog.groups(
            visibility: SettingsVisibility(animatedCanvas: true), search: SettingsSearch("spotify"))
        XCTAssertEqual(ids(shown), [.animatedCoverArt, .spotifyCanvas])
        XCTAssertTrue(shown[0].rows[1].isSubRow)
    }

    func testLyricsRowsFollowSyncedLyrics() {
        let off = ids(
            SettingsCatalog.groups(visibility: SettingsVisibility(syncedLyrics: false), search: SettingsSearch("")))
        XCTAssertFalse(off.contains(.lyricsSources))
        XCTAssertFalse(off.contains(.translationLanguage))
        let enabled = ids(
            SettingsCatalog.groups(visibility: SettingsVisibility(syncedLyrics: true), search: SettingsSearch("")))
        XCTAssertTrue(enabled.contains(.lyricsSources))
    }

    func testNothingMatchingLeavesNoGroups() {
        XCTAssertTrue(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("zzqx")).isEmpty)
    }

    /// Android-only rows (PORTING §3) are not offered on iOS.
    func testAndroidOnlyRowsAreNotListed() {
        for query in ["usb", "pcm", "refresh rate", "liquid glass", "music folder"] {
            XCTAssertTrue(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(query)).isEmpty, query)
        }
    }

    func testHomeVisibilitySettingsAreSearchable() {
        XCTAssertTrue(
            ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("recents")))
                .contains(.homeShowRecents))
        XCTAssertTrue(
            ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("top picks")))
                .contains(.homeShowTopPicks))
        XCTAssertTrue(
            ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("moods")))
                .contains(.homeShowMoods))
        XCTAssertTrue(
            ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("hide videos")))
                .contains(.homeHideVideos))
        XCTAssertTrue(
            ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("signature")))
                .contains(.artistSignature))
    }

    func testShowBestPartSettingIsSearchable() {
        for query in ["best part", "highlight", "chorus", "replay most"] {
            XCTAssertTrue(
                ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(query)))
                    .contains(.showBestPart), query)
        }
    }

    func testGoogleDriveBackupIsSearchable() {
        for query in ["google drive", "drive", "cloud", "backup", "devices"] {
            XCTAssertTrue(
                ids(SettingsCatalog.groups(visibility: .init(), search: SettingsSearch(query)))
                    .contains(.googleDriveBackup), query)
        }
    }

    func testTheScreenRendersFilteredAndUnfiltered() {
        let settings = makeSettingsTestSettings()
        let app = makeSettingsTestApp(settings: settings)
        settingsHostAndLayOut(NavigationStack { SettingsScreen() }.settingsTestEnvironment(app))
        settings.smartFadeEnabled = true
        settings.themeMode = .light
        settingsHostAndLayOut(
            NavigationStack { SettingsScreen() }.settingsTestEnvironment(app), size: CGSize(width: 820, height: 1180))
    }
}

/// PORTING §2.11 "Theme": System / Light / Dark, reduce animation and blur, full-screen cover art.
@MainActor
final class SettingsThemeTests: XCTestCase {
    func testTheThemeRowOffersSystemLightAndDarkAndLightForcesLight() {
        XCTAssertEqual(ThemeMode.allCases.map(\.settingsLabel), [tr(.system), tr(.light), tr(.dark)])
        let settings = makeSettingsTestSettings()
        settings.themeMode = .light
        XCTAssertEqual(settings.themeMode.colorScheme, .light)
        settings.themeMode = .system
        XCTAssertNil(settings.themeMode.colorScheme)
    }

    func testTheAppearanceGroupCarriesTheThemeSwitches() {
        let appearance = SettingsCatalog.allGroups(visibility: .init()).first { $0.id == "appearance" }!.rows.map(\.id)
        XCTAssertEqual(Array(appearance.prefix(4)), [.theme, .reduceAnimation, .reduceDynamicBlur, .fullScreenCoverArt])
    }

    func testTheScreenRendersInDarkAndLight() {
        for mode in [ThemeMode.light, .dark] {
            let settings = makeSettingsTestSettings()
            settings.themeMode = mode
            let app = makeSettingsTestApp(settings: settings)
            settingsHostAndLayOut(
                NavigationStack { SettingsScreen() }
                    .settingsTestEnvironment(app)
                    .preferredColorScheme(mode.colorScheme))
        }
    }
}

/// PORTING §2.1 "Audio quality per network" (the settings side) and §2.6 "Download settings".
@MainActor
final class SettingsQualityTests: XCTestCase {
    func testTheCeilingInForceFollowsTheConnection() {
        let settings = makeSettingsTestSettings()
        settings.audioQualityWifi = .lossless
        settings.audioQualityCellular = .low
        XCTAssertEqual(SourcesModel.ceiling(settings: settings, metered: true), .low)
        XCTAssertEqual(SourcesModel.ceiling(settings: settings, metered: false), .lossless)
        // Offline reads as Wi-Fi, as Android's nullable metered flag did.
        XCTAssertEqual(SourcesModel.ceiling(settings: settings, metered: nil), .lossless)
        XCTAssertEqual(settings.effectiveAudioQuality(for: .cellular), .low)
        XCTAssertEqual(AudioQuality.low.maxKbps, 64)
    }

    func testTheQualitySheetsListBestFirstWithTheirCost() {
        XCTAssertEqual(
            AudioQuality.allCases.reversed().map(\.settingsLabel), [tr(.lossless), tr(.high), tr(.medium), tr(.low)])
        XCTAssertEqual(
            DownloadQuality.allCases.reversed().map(\.settingsLabel), [tr(.lossless), tr(.high), tr(.standard)])
        XCTAssertTrue(tr(.qualityHourly(AudioQuality.low.detail, AudioQuality.low.hourly)).contains("29 MB/hr"))
    }

    func testWifiOnlyDownloadsWaitOnCellularAndSitsUnderDownloadQuality() {
        let settings = makeSettingsTestSettings()
        settings.wifiOnlyDownloads = true
        XCTAssertFalse(settings.downloadsAllowed(on: .cellular))
        XCTAssertTrue(settings.downloadsAllowed(on: .wifi))
        let downloads = SettingsCatalog.allGroups(visibility: .init()).first { $0.id == "downloads" }!
        XCTAssertEqual(
            downloads.rows.map(\.id),
            [
                .downloadQuality, .downloadWifiOnly, .autoDownloadLikedSongs, .autoSyncSavedPlaylists,
                .filterNonMusicAudio
            ])
        XCTAssertTrue(downloads.rows[1].isSubRow)
        XCTAssertFalse(downloads.rows[2].isSubRow)
        XCTAssertFalse(downloads.rows[3].isSubRow)
        XCTAssertFalse(downloads.rows[4].isSubRow)

        let filterMatches = SettingsCatalog.groups(visibility: .init(), search: SettingsSearch("recordings"))
            .flatMap(\.rows).map(\.id)
        XCTAssertTrue(filterMatches.contains(.filterNonMusicAudio))
    }

    func testThePickerSheetRenders() {
        settingsHostAndLayOut(
            SettingsChoiceSheet(
                symbol: "wifi", title: tr(.audioQuality), subtitle: tr(.audioQualityConnection(tr(.wifi))),
                options: AudioQuality.allCases.map {
                    SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.detail)
                },
                selected: .lossless, onSelect: { _ in }))
    }
}

/// PORTING §2.11 "Storage controls".
final class SongCacheLimitTests: XCTestCase {
    func testTheSliderRunsFrom512MBTo10GBIn512MBNotches() {
        XCTAssertEqual(SongCacheLimit.minMB, 512)
        XCTAssertEqual(SongCacheLimit.maxMB, 10_240)
        XCTAssertEqual(SongCacheLimit.stepMB, 512)
        XCTAssertEqual(SongCacheLimit.bytes(ofMegabytes: 20_000), AppSettings.maxAudioCacheLimitBytes)
        XCTAssertEqual(SongCacheLimit.bytes(ofMegabytes: 1), AppSettings.defaultAudioCacheLimitBytes)
    }

    func testSizesReadNaturally() {
        XCTAssertEqual(SongCacheLimit.format(megabytes: 512), "512 MB")
        XCTAssertEqual(SongCacheLimit.format(megabytes: 2_048), "2 GB")
        XCTAssertEqual(SongCacheLimit.format(megabytes: 2_560), "2.5 GB")
    }

    @MainActor
    func testALargeLimitWarns() {
        XCTAssertEqual(SongCacheLimit.subtitle(megabytes: 2_048), tr(.songCacheLimitSubtitle))
        XCTAssertEqual(SongCacheLimit.subtitle(megabytes: 4_096), tr(.songCacheLargeSubtitle("4 GB")))
    }

    /// What the slider writes is what the song cache then enforces.
    @MainActor
    func testTheLimitSettingIsWhatTheCacheFollows() async throws {
        let settings = makeSettingsTestSettings()
        let cache = try AudioStreamCache(
            configuration: .init(
                directory: makeTemporaryDirectory(self).appending(path: "cache"),
                minimumFreeBytes: 0, availableCapacity: { _ in nil }))
        let follower = cache.followLimit(of: settings)
        defer { follower.cancel() }

        let wanted = SongCacheLimit.bytes(ofMegabytes: 3_072)
        XCTAssertNotEqual(wanted, AppSettings.defaultAudioCacheLimitBytes)
        settings.audioCacheLimitBytes = wanted
        await pollAsync(timeout: 5, step: .milliseconds(25)) { await cache.usage().limitBytes == wanted }
        let limit = await cache.usage().limitBytes
        XCTAssertEqual(limit, wanted)
    }
}
