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
        XCTAssertEqual(tr(.showBestPart), "Best Part button")
        XCTAssertEqual(
            tr(.showBestPartSubtitle),
            "A button on the artwork that skips to the part of the song people replay most")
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
}
