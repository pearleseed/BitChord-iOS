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
        settings.filterNonMusicAudio = false
        settings.onboardingCompleted = true
        settings.onboardingDisplayName = "Maya"
        settings.homeShowRecents = false
        settings.homeShowTopPicks = false
        settings.homeShowMoods = false
        settings.homeHideVideos = true
        settings.artistSignatureEnabled = true
        settings.artistSignatureApiUrl = "https://signatures.example.com/api"
        settings.showTotalTime = true
        settings.showLyricsPreview = false
        settings.showBestPart = false
        settings.hidePlayerStatusBar = true
        settings.showPartyShortcut = false
        settings.simplePlayerLayout = true
        settings.squareVideoThumbnails = false
        settings.showDetailArtwork = false
        settings.appFont = .rounded
        let backup = reopen().exportPrefs()
        XCTAssertEqual(backup["show_cache_folder"], .bool(false))
        XCTAssertEqual(backup["disable_spotify_canvas"], .bool(true))
        XCTAssertEqual(backup["sleep_timer_fade_out"], .bool(true))
        XCTAssertEqual(backup["auto_download_liked_songs"], .bool(true))
        XCTAssertEqual(backup["auto_sync_saved_playlists"], .bool(true))
        XCTAssertEqual(backup["filter_non_music_audio"], .bool(false))
        XCTAssertEqual(backup["onboarding_display_name"], .string("Maya"))
        XCTAssertEqual(backup["home_show_recents"], .bool(false))
        XCTAssertEqual(backup["home_show_top_picks"], .bool(false))
        XCTAssertEqual(backup["home_show_moods"], .bool(false))
        XCTAssertEqual(backup["home_hide_videos"], .bool(true))
        XCTAssertEqual(backup["artist_signature_enabled"], .bool(true))
        XCTAssertEqual(backup["artist_signature_api_url"], .string("https://signatures.example.com/api"))
        XCTAssertEqual(backup["show_total_time"], .bool(true))
        XCTAssertEqual(backup["show_lyrics_preview"], .bool(false))
        XCTAssertEqual(backup["show_best_part"], .bool(false))
        XCTAssertEqual(backup["hide_player_status_bar"], .bool(true))
        XCTAssertEqual(backup["show_party_shortcut"], .bool(false))
        XCTAssertEqual(backup["simple_player_layout"], .bool(true))
        XCTAssertEqual(backup["square_video_thumbnails"], .bool(false))
        XCTAssertEqual(backup["show_detail_artwork"], .bool(false))
        XCTAssertEqual(backup["app_font"], .string("ROUNDED"))
        XCTAssertNil(backup["onboarding_completed"])
        _ = settings.importPrefs(["prioritize_spotify_canvas": .bool(true)])
        XCTAssertTrue(settings.showCacheFolder)
        XCTAssertFalse(settings.disableSpotifyCanvas)
        XCTAssertFalse(settings.sleepTimerFadeOut)
        XCTAssertFalse(settings.autoDownloadLikedSongs)
        XCTAssertFalse(settings.autoSyncSavedPlaylists)
        XCTAssertTrue(settings.filterNonMusicAudio)
        XCTAssertEqual(settings.onboardingDisplayName, "")
        XCTAssertTrue(settings.homeShowRecents)
        XCTAssertTrue(settings.homeShowTopPicks)
        XCTAssertTrue(settings.homeShowMoods)
        XCTAssertFalse(settings.homeHideVideos)
        XCTAssertFalse(settings.artistSignatureEnabled)
        XCTAssertEqual(settings.artistSignatureApiUrl, "")
        XCTAssertFalse(settings.showTotalTime)
        XCTAssertTrue(settings.showLyricsPreview)
        XCTAssertTrue(settings.showBestPart)
        XCTAssertFalse(settings.hidePlayerStatusBar)
        XCTAssertTrue(settings.showPartyShortcut)
        XCTAssertFalse(settings.simplePlayerLayout)
        XCTAssertTrue(settings.squareVideoThumbnails)
        XCTAssertTrue(settings.showDetailArtwork)
        XCTAssertEqual(settings.appFont, .system)
        XCTAssertTrue(settings.onboardingCompleted, "device-local completion survives importPrefs")
        _ = settings.importPrefs(backup)
        XCTAssertTrue(settings.disableSpotifyCanvas)
        XCTAssertTrue(settings.prioritizeSpotifyCanvas)
        XCTAssertTrue(settings.sleepTimerFadeOut)
        XCTAssertFalse(settings.showCacheFolder)
        XCTAssertTrue(settings.autoDownloadLikedSongs)
        XCTAssertTrue(settings.autoSyncSavedPlaylists)
        XCTAssertFalse(settings.filterNonMusicAudio)
        XCTAssertEqual(settings.onboardingDisplayName, "Maya")
        XCTAssertFalse(settings.homeShowRecents)
        XCTAssertFalse(settings.homeShowTopPicks)
        XCTAssertFalse(settings.homeShowMoods)
        XCTAssertTrue(settings.homeHideVideos)
        XCTAssertTrue(settings.artistSignatureEnabled)
        XCTAssertEqual(settings.artistSignatureApiUrl, "https://signatures.example.com/api")
        XCTAssertTrue(settings.showTotalTime)
        XCTAssertFalse(settings.showLyricsPreview)
        XCTAssertFalse(settings.showBestPart)
        XCTAssertTrue(settings.hidePlayerStatusBar)
        XCTAssertFalse(settings.showPartyShortcut)
        XCTAssertTrue(settings.simplePlayerLayout)
        XCTAssertFalse(settings.squareVideoThumbnails)
        XCTAssertFalse(settings.showDetailArtwork)
        XCTAssertEqual(settings.appFont, .rounded)
    }

    func testHomeCustomizationPersistenceAndBackup() {
        let defaults = makeEphemeralDefaults()
        func reopen() -> AppSettings { AppSettings(defaults: defaults, credentials: InMemoryCredentialStore()) }
        let settings = reopen()
        settings.homeSectionOrder = [.discover, .mixes, .quickPicks]
        settings.homeHiddenContentTypes = [.artists, .highlights]
        let backup = reopen().exportPrefs()
        XCTAssertEqual(
            backup["home_section_order"],
            .string("discover,mixes,quickPicks,recents,library,playlists,albums,artists"))
        XCTAssertEqual(backup["home_hidden_content_types"], .string("artists,highlights"))
        _ = settings.importPrefs(["prioritize_spotify_canvas": .bool(true)])
        XCTAssertEqual(settings.homeSectionOrder, HomeSectionKind.defaultOrder)
        XCTAssertTrue(settings.homeHiddenContentTypes.isEmpty)
        _ = settings.importPrefs(backup)
        XCTAssertEqual(
            settings.homeSectionOrder,
            [.discover, .mixes, .quickPicks, .recents, .library, .playlists, .albums, .artists])
        XCTAssertEqual(settings.homeHiddenContentTypes, [.artists, .highlights])
    }
}
