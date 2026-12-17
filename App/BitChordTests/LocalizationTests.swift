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
        XCTAssertEqual(L10n.cancel, "Cancel")
        XCTAssertEqual(L10n.songCountPlural(1), "1 song")
        XCTAssertEqual(L10n.songCountPlural(3), "3 songs")
    }

    func testOverrideSwitchesLanguageWithoutRelaunch() {
        LanguageBundle.override = "de"
        XCTAssertEqual(L10n.cancel, "Abbrechen")
        LanguageBundle.override = "he"
        XCTAssertEqual(L10n.cancel, "ביטול")
    }

    func testRussianUsesAllPluralCategories() {
        LanguageBundle.override = "ru"
        XCTAssertEqual(L10n.songCountPlural(1), "1 песня")
        XCTAssertEqual(L10n.songCountPlural(3), "3 песни")
        XCTAssertEqual(L10n.songCountPlural(5), "5 песен")
    }

    func testTextCountPluralsSelectOnTheNumberButPrintTheText() {
        LanguageBundle.override = "en"
        XCTAssertEqual(L10n.replayPlayCount(1, formatted: "1"), "1 play")
        XCTAssertEqual(L10n.replayPlayCount(1_234, formatted: "1,234"), "1,234 plays")
        LanguageBundle.override = "de"
        XCTAssertEqual(L10n.replayPlayCount(2, formatted: "2"), "2 Wiedergaben")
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
        XCTAssertEqual(L10n.automixArtTransition, "Art transition")
        XCTAssertEqual(L10n.automixArtTransitionSubtitle, "Smoothly blends cover art between tracks during Automix.")
        XCTAssertEqual(L10n.automixMiniArtTransition, "Mini-player art transition")
        XCTAssertEqual(
            L10n.automixMiniArtTransitionSubtitle,
            "Shows artwork transitions in the mini-player during Automix.")
    }

    func testBestPartStringsResolveInEnglish() {
        LanguageBundle.override = "en"
        XCTAssertEqual(L10n.bestPart, "Best Part")
        XCTAssertEqual(L10n.showBestPart, "Best Part button")
        XCTAssertEqual(
            L10n.showBestPartSubtitle,
            "A button on the artwork that skips to the part of the song people replay most")
    }

    func testAnnualReplayStringsAndPluralsResolveInEnglish() {
        LanguageBundle.override = "en"
        XCTAssertEqual(L10n.replayYearOpen("2026"), "Open your Replay 2026")
        XCTAssertEqual(L10n.replayYearBuilding, "Building your year…")
        XCTAssertEqual(L10n.replayYearBusiestStart, "Your biggest day was")
        XCTAssertEqual(L10n.replayYearClockStart, "You came alive around")
        XCTAssertEqual(L10n.replayYearNightOwl, "Night Owl")
        XCTAssertEqual(L10n.replayYearMinutesWord(1), "minute")
        XCTAssertEqual(L10n.replayYearMinutesWord(42), "minutes")
        XCTAssertEqual(L10n.replayYearPlayedTimes(1, formatted: "1"), "Played 1 time")
        XCTAssertEqual(L10n.replayYearPlayedTimes(12, formatted: "12"), "Played 12 times")
        XCTAssertEqual(L10n.replayYearSongsWord(1), "song")
        XCTAssertEqual(L10n.replayYearSongsWord(5), "songs")
        XCTAssertEqual(L10n.replayYearMute, "Mute the story")
        XCTAssertEqual(L10n.replayYearUnmute, "Unmute the story")
    }

    func testDriveBackupStringsResolveInEnglish() {
        LanguageBundle.override = "en"
        XCTAssertEqual(L10n.driveBackupTitle, "Google Drive backup")
        XCTAssertEqual(L10n.driveBackupRowSubtitle, "Back up and sync Replay across your devices")
        XCTAssertEqual(L10n.driveSyncNow, "Sync now")
        XCTAssertEqual(L10n.driveConnect, "Connect Google Drive")
        XCTAssertEqual(L10n.driveSignInAgain, "Sign in")
        XCTAssertEqual(L10n.driveFrequencyDaily, "Daily")
        XCTAssertEqual(L10n.driveFrequencyWeekly, "Weekly")
        XCTAssertEqual(L10n.driveFrequencyMonthly, "Monthly")
        XCTAssertEqual(L10n.driveOverCellular, "Sync over mobile data")
        XCTAssertEqual(L10n.driveDevicesTitle, "Back up or restore as")
        XCTAssertEqual(L10n.driveNewDevice, "Back up as a new device")
        XCTAssertEqual(L10n.driveRestoreAction, "Restore")
        XCTAssertEqual(L10n.driveRestoreConfirmTitle("Pixel 9"), "Restore as Pixel 9?")
        XCTAssertEqual(L10n.driveSyncUploading(2, 5), "Uploading month 2 of 5")
        XCTAssertEqual(L10n.driveSyncDownloading("iPad", 1, 3), "Downloading from iPad · 1 of 3")
    }

    func testFileImportAndExportStringsResolveInEnglish() {
        LanguageBundle.override = "en"
        XCTAssertEqual(L10n.filterNonMusicAudio, "Filter non-music audio")
        XCTAssertFalse(L10n.filterNonMusicAudioSubtitle.isEmpty)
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
    }
}
