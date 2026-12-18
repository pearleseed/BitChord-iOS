import BitChordTestSupport
import XCTest

@testable import BitChordCore

@MainActor
final class AppSettingsTests: XCTestCase {
    var defaults: UserDefaults!
    var credentials: InMemoryCredentialStore!

    override func setUp() async throws {
        defaults = makeEphemeralDefaults()
        credentials = InMemoryCredentialStore()
    }

}

extension AppSettingsTests {

    func makeSettings() -> AppSettings {
        AppSettings(defaults: defaults, credentials: credentials)
    }

    // MARK: Defaults

    func testLetterByLetterLyricsDefaultsOnAndPreservesAnExplicitOffSetting() {
        let settings = makeSettings()
        XCTAssertTrue(settings.letterByLetterLyrics)
        settings.letterByLetterLyrics = false
        XCTAssertFalse(makeSettings().letterByLetterLyrics)
        XCTAssertEqual(settings.exportPrefs()["letter_by_letter_lyrics"], .bool(false))
    }

    func testLoudnessPresetMigratesAndRoundTripsThroughBackups() {
        defaults.set(false, forKey: "loudness_normalization")
        let settings = makeSettings()
        XCTAssertEqual(settings.loudnessMode, .off)

        settings.loudnessMode = .quiet
        let backup = settings.exportPrefs()
        XCTAssertEqual(backup["loudness_normalization"], .bool(true))
        XCTAssertEqual(backup["loudness_normalization_mode"], .string("quiet"))
        _ = settings.importPrefs(["loudness_normalization": .bool(true)])
        XCTAssertEqual(settings.loudnessMode, .normal)
        _ = settings.importPrefs(backup)
        XCTAssertEqual(settings.loudnessMode, .quiet)
    }

    func testAFreshInstallHasTheAppDefaults() {
        let settings = makeSettings()
        XCTAssertEqual(settings.audioQualityWifi, .lossless)
        XCTAssertEqual(settings.audioQualityCellular, .lossless)
        XCTAssertEqual(settings.downloadQuality, .lossless)
        XCTAssertTrue(settings.wifiOnlyDownloads)
        XCTAssertFalse(settings.autoDownloadLikedSongs)
        XCTAssertFalse(settings.autoSyncSavedPlaylists)
        XCTAssertEqual(settings.upgradeLengthSlackSeconds, 3)
        XCTAssertEqual(settings.crossfadeSeconds, 0)
        XCTAssertFalse(settings.smartFadeEnabled)
        XCTAssertEqual(settings.automixPerformanceMode, .balanced)
        XCTAssertFalse(settings.skipSilence)
        XCTAssertTrue(settings.loudnessNormalization)
        XCTAssertTrue(settings.dolbyAtmos)
        XCTAssertFalse(settings.spatialAudio)
        XCTAssertEqual(settings.playbackSpeed, 1.0)
        XCTAssertTrue(settings.autoplay)
        XCTAssertFalse(settings.shuffleEnabled)
        XCTAssertEqual(settings.repeatMode, .off)
        XCTAssertFalse(settings.swipeToPlayNext)
        XCTAssertFalse(settings.dontRepeatSuggestions)
        XCTAssertFalse(settings.preferMusicOnly)
        XCTAssertTrue(settings.smartVersionAlignment)
        XCTAssertEqual(settings.audioCacheLimitBytes, 512 * 1_024 * 1_024)
        XCTAssertFalse(settings.equalizerEnabled)
        XCTAssertEqual(settings.equalizerMode, .dynamic)
        XCTAssertEqual(settings.equalizerToneX, 0)
        XCTAssertEqual(settings.equalizerToneY, 0)
        XCTAssertFalse(settings.equalizerFocused)
        XCTAssertEqual(settings.equalizerBalance, 0)
        XCTAssertEqual(settings.equalizerBands, Array(repeating: 0, count: 7))
    }

    func testFreshAppearanceAndLyricsDefaults() {
        let settings = makeSettings()
        XCTAssertEqual(settings.themeMode, .dark)
        XCTAssertFalse(settings.showNerdStats)
        XCTAssertTrue(settings.keepDiagnosticLog, "the log is on until the owner turns it off")
        XCTAssertFalse(settings.reduceAnimation)
        XCTAssertFalse(settings.reduceDynamicBlur)
        XCTAssertFalse(settings.hideVolumeBar)
        XCTAssertTrue(settings.showQueueHistory)
        XCTAssertFalse(settings.hideSongStatus)
        XCTAssertTrue(settings.fullBleedArtwork)
        XCTAssertFalse(settings.legacyMeshGradient)
        XCTAssertEqual(settings.lastPlayerScreen, .main)
        XCTAssertTrue(settings.animatedCanvas)
        XCTAssertFalse(settings.canvasOverCellular)
        XCTAssertTrue(settings.spotifyCanvasAutoHide)
        XCTAssertFalse(settings.prioritizeSpotifyCanvas)
        XCTAssertEqual(settings.directSourceStream, .off)
        XCTAssertTrue(settings.syncedLyrics)
        XCTAssertTrue(settings.lyricsBlur)
        XCTAssertEqual(settings.lyricsOffsetMs, 0)
        XCTAssertEqual(settings.translationLanguage, "")
        XCTAssertEqual(settings.lyricsSources, LyricsSource.defaultEnabled)
        XCTAssertEqual(settings.lyricsSourceOrder, LyricsSource.allCases)
        XCTAssertFalse(settings.prioritizeSyllableSync)
        XCTAssertEqual(settings.paxSenixApiKey, "")
    }

    func testFreshLibraryAndIntegrationsDefaults() {
        let settings = makeSettings()
        XCTAssertTrue(settings.replayGenres)
        XCTAssertEqual(settings.localMusicSort, .titleAsc)
        XCTAssertEqual(settings.downloadedMusicSort, .titleAsc)
        XCTAssertEqual(settings.localMusicViewType, .list)
        XCTAssertEqual(settings.downloadedMusicViewType, .list)
        XCTAssertEqual(settings.homeRecentsViewType, .list)
        XCTAssertEqual(settings.librarySort, .default)
        XCTAssertTrue(settings.detailSongSorts.isEmpty)
        XCTAssertTrue(settings.pinnedPlaylists.isEmpty)
        XCTAssertFalse(settings.isWebDAVConfigured)
        XCTAssertFalse(settings.isSMBConfigured)
        XCTAssertFalse(settings.lastfmEnabled)
        XCTAssertFalse(settings.lastfmScrobbleEnabled)
        XCTAssertFalse(settings.lastfmNowPlaying)
        XCTAssertEqual(settings.scrobbleMinDuration, 30)
        XCTAssertEqual(settings.scrobbleDelayPercent, 0.5)
        XCTAssertEqual(settings.scrobbleDelaySeconds, 180)
        XCTAssertFalse(settings.listenBrainzEnabled)
        XCTAssertEqual(settings.discordToken, "")
        XCTAssertTrue(settings.discordRpcEnabled)
        XCTAssertFalse(settings.discordUseDetails)
        XCTAssertTrue(settings.discordShowAudioQuality)
        XCTAssertEqual(settings.discordStatus, "online")
        XCTAssertEqual(settings.discordActivityType, "listening")
        XCTAssertTrue(settings.discordButton1Visible)
        XCTAssertTrue(settings.discordButton2Visible)
        XCTAssertFalse(settings.discordInfoDismissed)
    }

    func testAFreshInstallRecordsTheDownloadQualityOnlyOnExplicitMigration() {
        let settings = makeSettings()
        XCTAssertEqual(settings.downloadQuality, .lossless)
        XCTAssertNil(defaults.string(forKey: "audio_quality_download"), "reading settings must not write defaults")
        settings.runLaunchMigrations()
        XCTAssertEqual(defaults.string(forKey: "audio_quality_download"), "LOSSLESS")
    }

    func testAnExistingDownloadQualityChoiceIsKeptThroughTheMigration() {
        defaults.set("STANDARD", forKey: "audio_quality_download")
        let settings = makeSettings()
        XCTAssertEqual(settings.downloadQuality, .standard)
        XCTAssertEqual(defaults.string(forKey: "audio_quality_download"), "STANDARD")
    }
}
