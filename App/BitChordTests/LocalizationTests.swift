import SwiftUI
import XCTest

@testable import BitChord

/// The string catalog is generated from the Android strings.xml files; these pin that the
/// conversion kept every language, plural rules and the in-app language override working.
final class LocalizationTests: XCTestCase {
    private var savedOverride: String?

    override func setUp() {
        super.setUp()
        savedOverride = LanguageBundle.override
    }

    override func tearDown() {
        LanguageBundle.override = savedOverride
        super.tearDown()
    }

    func testEnglishIsTheFallback() {
        LanguageBundle.override = "en"
        XCTAssertEqual(tr(.cancel), "Cancel")
        XCTAssertEqual(tr(.songCountPlural(1)), "1 song")
        XCTAssertEqual(tr(.songCountPlural(3)), "3 songs")
    }

    func testOverrideSwitchesLanguageWithoutRelaunch() {
        LanguageBundle.override = "de"
        XCTAssertEqual(tr(.cancel), "Abbrechen")
        LanguageBundle.override = "he"
        XCTAssertEqual(tr(.cancel), "ביטול")
    }

    func testRussianUsesAllPluralCategories() {
        LanguageBundle.override = "ru"
        XCTAssertEqual(tr(.songCountPlural(1)), "1 песня")
        XCTAssertEqual(tr(.songCountPlural(3)), "3 песни")
        XCTAssertEqual(tr(.songCountPlural(5)), "5 песен")
        XCTAssertEqual(tr(.playlistCount(1)), "1 плейлист")
        XCTAssertEqual(tr(.playlistCount(3)), "3 плейлиста")
        XCTAssertEqual(tr(.playlistCount(5)), "5 плейлистов")
        XCTAssertEqual(tr(.playlistOrderMovesCount(1)), "1 перемещение")
        XCTAssertEqual(tr(.playlistOrderMovesCount(3)), "3 перемещения")
        XCTAssertEqual(tr(.playlistOrderMovesCount(5)), "5 перемещений")
        XCTAssertEqual(tr(.replayYearPlayedTimes("3", count: 3)), "Прослушано 3 раза")
    }

    func testTextCountPluralsSelectOnTheNumberButPrintTheText() {
        LanguageBundle.override = "en"
        XCTAssertEqual(tr(.replayPlayCount("1", count: 1)), "1 play")
        XCTAssertEqual(tr(.replayPlayCount("1,234", count: 1_234)), "1,234 plays")
        LanguageBundle.override = "de"
        XCTAssertEqual(tr(.replayPlayCount("2", count: 2)), "2 Wiedergaben")
    }

    func testEveryShippedLanguageHasALocalizationBundle() {
        for code in LanguageBundle.supported {
            XCTAssertNotNil(Bundle.main.path(forResource: code, ofType: "lproj"), "missing \(code).lproj")
        }
    }

    func testHebrewMirrorsTheLayout() {
        LanguageBundle.override = "he"
        XCTAssertEqual(LanguageBundle.layoutDirection, .rightToLeft)
        LanguageBundle.override = "fr"
        XCTAssertEqual(LanguageBundle.layoutDirection, .leftToRight)
    }

    func testASystemLanguageTheAppDoesNotShipDoesNotMirrorTheEnglishFallback() {
        XCTAssertEqual(LanguageBundle.layoutDirection(override: nil, preferred: ["ar-SA"]), .leftToRight)
        XCTAssertEqual(LanguageBundle.layoutDirection(override: nil, preferred: ["fa", "he-IL"]), .rightToLeft)
        XCTAssertEqual(LanguageBundle.layoutDirection(override: "he", preferred: ["en-US"]), .rightToLeft)
    }

    func testUnsupportedOverrideFallsBackToSystem() {
        LanguageBundle.override = "xx"
        XCTAssertNil(LanguageBundle.override)
    }

    func testAutomixArtTransitionStringsResolveInEnglish() {
        LanguageBundle.override = "en"
        XCTAssertEqual(tr(.automixArtTransition), "Art transition")
        XCTAssertEqual(tr(.automixArtTransitionSubtitle), "Smoothly blends cover art between tracks during Automix.")
        XCTAssertEqual(tr(.automixMiniArtTransition), "Mini-player art transition")
        XCTAssertEqual(
            tr(.automixMiniArtTransitionSubtitle),
            "Shows artwork transitions in the mini-player during Automix.")
    }

    func testBestPartStringsResolveInEnglish() {
        LanguageBundle.override = "en"
        XCTAssertEqual(tr(.bestPart), "Best Part")
        XCTAssertEqual(tr(.showBestPart), "Best Part")
        XCTAssertEqual(
            tr(.showBestPartSubtitle),
            "An option in the song menu that skips to the part of the song people replay most")
    }

    func testAnnualReplayStringsAndPluralsResolveInEnglish() {
        LanguageBundle.override = "en"
        XCTAssertEqual(tr(.replayYearOpen("2026")), "Open your Replay 2026")
        XCTAssertEqual(tr(.replayYearBuilding), "Building your year…")
        XCTAssertEqual(tr(.replayYearBusiestStart), "Your biggest day was")
        XCTAssertEqual(tr(.replayYearClockStart), "You came alive around")
        XCTAssertEqual(tr(.replayYearNightOwl), "Night Owl")
        XCTAssertEqual(tr(.replayYearMinutesWord(count: 1)), "minute")
        XCTAssertEqual(tr(.replayYearMinutesWord(count: 42)), "minutes")
        XCTAssertEqual(tr(.replayYearPlayedTimes("1", count: 1)), "Played 1 time")
        XCTAssertEqual(tr(.replayYearPlayedTimes("12", count: 12)), "Played 12 times")
        XCTAssertEqual(tr(.replayYearSongsWord(count: 1)), "song")
        XCTAssertEqual(tr(.replayYearSongsWord(count: 5)), "songs")
        XCTAssertEqual(tr(.replayYearMute), "Mute the story")
        XCTAssertEqual(tr(.replayYearUnmute), "Unmute the story")
    }

    func testDriveBackupStringsResolveInEnglish() {
        LanguageBundle.override = "en"
        XCTAssertEqual(tr(.driveBackupTitle), "Google Drive backup")
        XCTAssertEqual(tr(.driveBackupRowSubtitle), "Back up and sync Replay across your devices")
        XCTAssertEqual(tr(.driveSyncNow), "Sync now")
        XCTAssertEqual(tr(.driveConnect), "Connect Google Drive")
        XCTAssertEqual(tr(.driveSignInAgain), "Sign in")
        XCTAssertEqual(tr(.driveFrequencyDaily), "Daily")
        XCTAssertEqual(tr(.driveFrequencyWeekly), "Weekly")
        XCTAssertEqual(tr(.driveFrequencyMonthly), "Monthly")
        XCTAssertEqual(tr(.driveOverCellular), "Sync over mobile data")
        XCTAssertEqual(tr(.driveDevicesTitle), "Back up or restore as")
        XCTAssertEqual(tr(.driveNewDevice), "Back up as a new device")
        XCTAssertEqual(tr(.driveRestoreAction), "Restore")
        XCTAssertEqual(tr(.driveRestoreConfirmTitle("Pixel 9")), "Restore as Pixel 9?")
        XCTAssertEqual(tr(.driveSyncUploading(Int32(2), Int32(5))), "Uploading month 2 of 5")
        XCTAssertEqual(tr(.driveSyncDownloading("iPad", Int32(1), Int32(3))), "Downloading from iPad · 1 of 3")
    }

    func testFileImportAndExportStringsResolveInEnglish() {
        LanguageBundle.override = "en"
        XCTAssertEqual(tr(.filterNonMusicAudio), "Filter non-music audio")
        XCTAssertFalse(tr(.filterNonMusicAudioSubtitle).isEmpty)
        XCTAssertEqual(DownloadsText.exportToFiles, "Export to Files")
        XCTAssertEqual(DownloadsText.exportUnavailable, "Unavailable")
        XCTAssertEqual(DownloadsText.importFromFiles, "Import from Files")
        XCTAssertEqual(DownloadsText.exportedToFiles("Track.m4a"), "Exported Track.m4a")
        XCTAssertEqual(DownloadsText.localFileEmpty, "The file is empty")
        XCTAssertEqual(DownloadsText.localFileUnplayable, "Can't be played on this device")
        XCTAssertEqual(DownloadsText.localRejectionMessage(.emptyFile), "The file is empty")
        XCTAssertEqual(
            DownloadsText.localRejectionMessage(.unsupportedFormat(fileExtension: "dsf", reason: "DSF")),
            "Can't be played on this device")
        XCTAssertEqual(
            DownloadsText.localRejectionMessage(.truncatedOrUnreadable(reason: "truncated")),
            "Can't be played on this device")
        LanguageBundle.override = "de"
        XCTAssertEqual(DownloadsText.exportToFiles, "In Dateien exportieren")
        XCTAssertEqual(DownloadsText.importFromFiles, "Aus Dateien importieren")
        LanguageBundle.override = "he"
        XCTAssertEqual(DownloadsText.exportToFiles, "ייצא לקבצים")
    }

    func testVietnameseLocalizationCoversCatalogsExtensionsAndCategories() {
        XCTAssertEqual(SharedStrings.languageOverrideKey, LanguageBundle.preferenceKey)
        LanguageBundle.override = "vi"

        XCTAssertEqual(tr(.settings), "Cài đặt")
        XCTAssertEqual(tr(.openLyrics), "Lời bài hát")
        XCTAssertEqual(tr(.listenTogether), "Nghe cùng nhau")
        XCTAssertEqual(tr(.equalizerPreset), "Cấu hình")
        XCTAssertEqual(tr(.audioPipeline), "Đường dẫn âm thanh")
        XCTAssertEqual(tr(.autoLiked), "Bài hát đã thích")
        XCTAssertEqual(tr(.settingsSearchHint), "Tìm trong cài đặt")
        XCTAssertEqual(tr(.backupErrorNotBitchord), "Tệp này không giống bản sao lưu BitChord")
        XCTAssertEqual(tr(.settingsCatAudioAutomix), "Âm thanh & Automix")
        XCTAssertEqual(tr(.settingsCatDownloadsStorage), "Tải xuống & bộ nhớ")
        XCTAssertEqual(BrowseStrings.topResult, "Kết quả hàng đầu")
        XCTAssertEqual(BrowseStrings.filterLabel(.all), "Tất cả")
        XCTAssertEqual(BrowseStrings.filterLabel(.videos), "Video")
        XCTAssertEqual(BrowseStrings.sectionMore, "Thêm")
        XCTAssertEqual(DownloadsText.exportToFiles, "Xuất ra Tệp")
    }

    func testBrowseCatalogResolvesAllKeysAcrossEveryShippedLanguage() {
        let browseKeys = [
            "home_content_albums", "home_content_artists", "home_content_discover",
            "home_content_highlights", "home_content_playlists", "home_content_songs",
            "home_controls_content_types", "home_controls_reorder", "home_controls_reset_order",
            "home_controls_section_order", "home_controls_visibility",
            "home_discover_afternoon_subtitle", "home_discover_afternoon_title",
            "home_discover_evening_subtitle", "home_discover_evening_title",
            "home_discover_eyebrow", "home_discover_morning_subtitle", "home_discover_morning_title",
            "home_discover_night_subtitle", "home_discover_night_title",
            "home_discover_surprise_me", "home_discover_weekend_subtitle", "home_discover_weekend_title",
            "home_section_albums", "home_section_artists", "home_section_discover",
            "home_section_library", "home_section_mixes", "home_section_playlists",
            "home_section_quick_picks", "home_section_recents",
            "home_weekly_active_days", "home_weekly_axis_day", "home_weekly_axis_minutes",
            "home_weekly_eyebrow", "home_weekly_minutes", "home_weekly_peak", "home_weekly_title",
            "search_filter_all", "search_filter_videos", "search_section_more", "search_top_result"
        ]
        for code in LanguageBundle.supported {
            LanguageBundle.override = code
            for key in browseKeys {
                let value = BrowseStrings.tr(key)
                XCTAssertFalse(value.isEmpty, "\(code):\(key)")
                XCTAssertNotEqual(value, key, "\(code):\(key)")
            }
            XCTAssertFalse(BrowseStrings.weeklyAxisDay.isEmpty, code)
            XCTAssertFalse(BrowseStrings.weeklyAxisMinutes.isEmpty, code)
            XCTAssertTrue(BrowseStrings.weeklyMinutes(12).contains("12"), code)
            XCTAssertTrue(BrowseStrings.weeklyActiveDays(4).contains("4"), code)
            XCTAssertTrue(BrowseStrings.weeklyPeak("Mon").contains("Mon"), code)
        }
        LanguageBundle.override = "ja"
        XCTAssertEqual(BrowseStrings.weeklyAxisDay, "曜日")
        XCTAssertEqual(BrowseStrings.weeklyAxisMinutes, "分")
    }

    func testControlCenterStringsResolveFromAppBundleAcrossLocalesAndExtensionExists() throws {
        struct ControlStringCase {
            let key: StaticString
            let fallback: String.LocalizationValue
            let english: String
            let german: String
        }
        let keys: [ControlStringCase] = [
            ControlStringCase(
                key: "widget_play_pause", fallback: "Play / Pause",
                english: "Play / Pause", german: "Wiedergabe / Pause"),
            ControlStringCase(
                key: "widget_control_play_pause_description", fallback: "Play or pause the current track.",
                english: "Play or pause the current track.", german: "Aktuellen Titel abspielen oder pausieren."),
            ControlStringCase(
                key: "widget_control_next_description", fallback: "Skip to the next track.",
                english: "Skip to the next track.", german: "Zum nächsten Titel springen."),
            ControlStringCase(
                key: "widget_control_like_description", fallback: "Like or unlike the current track.",
                english: "Like or unlike the current track.",
                german: "Gefällt-mir-Markierung für den aktuellen Titel umschalten.")
        ]
        for entry in keys {
            var enResource = SharedStrings.resource(entry.key, defaultValue: entry.fallback)
            enResource.locale = Locale(identifier: "en")
            XCTAssertEqual(String(localized: enResource), entry.english)

            var deResource = SharedStrings.resource(entry.key, defaultValue: entry.fallback)
            deResource.locale = Locale(identifier: "de")
            XCTAssertEqual(String(localized: deResource), entry.german)
        }
        for (locale, expected) in [
            ("en", "Play / Pause"), ("de", "Wiedergabe / Pause"),
            ("vi", "Phát / Tạm dừng"), ("he", "הפעלה / השהיה"), ("ja", "再生 / 一時停止")
        ] {
            var resource = SharedStrings.resource("widget_play_pause", defaultValue: "Play / Pause")
            resource.locale = Locale(identifier: locale)
            XCTAssertEqual(String(localized: resource), expected, locale)
        }
        LanguageBundle.override = "vi"
        XCTAssertEqual(SharedStrings.widgetPlayPause, "Phát / Tạm dừng")

        if let plugInsURL = Bundle.main.builtInPlugInsURL {
            let widgetAppex = plugInsURL.appendingPathComponent("BitChordWidgetExtension.appex")
            XCTAssertTrue(FileManager.default.fileExists(atPath: widgetAppex.path))
        }
        let bundle = SharedStrings.appBundle
        XCTAssertNotNil(bundle.path(forResource: "de", ofType: "lproj"))
    }
}
