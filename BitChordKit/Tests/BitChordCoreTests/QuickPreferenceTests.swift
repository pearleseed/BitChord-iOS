import BitChordCore
import BitChordTestSupport
import XCTest

@MainActor
final class QuickPreferenceTests: XCTestCase {
    func testRelaunchRestoreAndLegacyDefaults() async {
        let defaults = makeEphemeralDefaults()
        func reopen() -> AppSettings { AppSettings(defaults: defaults, credentials: InMemoryCredentialStore()) }
        let settings = reopen()
        settings.prioritizeSpotifyCanvas = true
        settings.showCacheFolder = false
        settings.disableSpotifyCanvas = true
        settings.sleepTimerFadeOut = true
        settings.autoDownloadLikedSongs = true
        settings.autoSyncSavedPlaylists = true
        settings.onboardingCompleted = true
        settings.onboardingDisplayName = "Maya"
        let backup = reopen().exportPrefs()
        XCTAssertEqual(backup["show_cache_folder"], .bool(false))
        XCTAssertEqual(backup["disable_spotify_canvas"], .bool(true))
        XCTAssertEqual(backup["sleep_timer_fade_out"], .bool(true))
        XCTAssertEqual(backup["auto_download_liked_songs"], .bool(true))
        XCTAssertEqual(backup["auto_sync_saved_playlists"], .bool(true))
        XCTAssertEqual(backup["onboarding_display_name"], .string("Maya"))
        XCTAssertNil(backup["onboarding_completed"])
        _ = settings.importPrefs(["prioritize_spotify_canvas": .bool(true)])
        XCTAssertTrue(settings.showCacheFolder)
        XCTAssertFalse(settings.disableSpotifyCanvas)
        XCTAssertFalse(settings.sleepTimerFadeOut)
        XCTAssertFalse(settings.autoDownloadLikedSongs)
        XCTAssertFalse(settings.autoSyncSavedPlaylists)
        XCTAssertEqual(settings.onboardingDisplayName, "")
        XCTAssertTrue(settings.onboardingCompleted, "device-local completion survives importPrefs")
        _ = settings.importPrefs(backup)
        XCTAssertTrue(settings.disableSpotifyCanvas)
        XCTAssertTrue(settings.prioritizeSpotifyCanvas)
        XCTAssertTrue(settings.sleepTimerFadeOut)
        XCTAssertFalse(settings.showCacheFolder)
        XCTAssertTrue(settings.autoDownloadLikedSongs)
        XCTAssertTrue(settings.autoSyncSavedPlaylists)
        XCTAssertEqual(settings.onboardingDisplayName, "Maya")
    }
}
