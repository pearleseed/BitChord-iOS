import BitChordTestSupport
import XCTest

@testable import BitChordCore

extension AppSettingsTests {

    // MARK: Persistence

    func testEverySettingSurvivesARelaunch() {
        let settings = makeSettings()
        settings.audioQualityWifi = .high
        settings.audioQualityCellular = .low
        settings.upgradeLengthSlackSeconds = 7
        settings.downloadQuality = .standard
        settings.wifiOnlyDownloads = false
        settings.autoDownloadLikedSongs = true
        settings.autoSyncSavedPlaylists = true
        settings.filterNonMusicAudio = false
        settings.crossfadeSeconds = 6
        settings.smartFadeEnabled = true
        settings.automixPerformanceMode = .performance
        settings.automixArtTransition = true
        settings.automixMiniArtTransition = true
        settings.skipSilence = true
        settings.loudnessNormalization = false
        settings.dolbyAtmos = false
        settings.spatialAudio = true
        settings.playbackSpeed = 1.5
        settings.autoplay = false
        settings.shuffleEnabled = true
        settings.repeatMode = .all
        settings.swipeToPlayNext = true
        settings.dontRepeatSuggestions = true
        settings.preferMusicOnly = true
        settings.smartVersionAlignment = false
        settings.audioCacheLimitBytes = 2 * 1_024 * 1_024 * 1_024
        settings.equalizerEnabled = true
        settings.equalizerMode = .manual
        settings.equalizerToneX = 3
        settings.equalizerToneY = -2
        settings.equalizerFocused = true
        settings.equalizerBalance = -0.5
        settings.equalizerBands = [6, 4, 1.5, 0, 0, 0, 0]
        settings.themeMode = .light
        settings.showNerdStats = true
        settings.showBestPart = false
        settings.reduceAnimation = true
        settings.reduceDynamicBlur = true
        settings.hideVolumeBar = true
        settings.showQueueHistory = false
        settings.hideSongStatus = true
        settings.fullBleedArtwork = false
        settings.legacyMeshGradient = true
        settings.lastPlayerScreen = .lyrics
        settings.animatedCanvas = false
        settings.canvasOverCellular = true
        settings.spotifyCanvasAutoHide = false
        settings.prioritizeSpotifyCanvas = true
        settings.directSourceStream = .queueOnly
        settings.syncedLyrics = false
        settings.lyricsBlur = false
        settings.lyricsOffsetMs = 500
        settings.translationLanguage = "es"
        settings.lyricsSources = [.lrcLib, .genius]
        settings.lyricsSourceOrder = [.genius] + LyricsSource.allCases.filter { $0 != .genius }
        settings.prioritizeSyllableSync = true
        settings.setPaxSenixApiKey("key")
        settings.replayGenres = false
        settings.localMusicSort = .dateAdded
        settings.downloadedMusicSort = .titleDesc
        settings.localMusicViewType = .grid
        settings.downloadedMusicViewType = .grid
        settings.homeRecentsViewType = .grid
        settings.librarySort = .titleAsc
        settings.setDetailSongSort(.dateAddedDesc, for: "VLPL1")
        settings.togglePinnedPlaylist("VLPL1")
        settings.configureWebDAV(url: "https://dav.example.com/music", username: "me", password: "pw")
        settings.configureSMB(host: "nas.local", share: "music", basePath: "flac", username: "me", password: "pw2")
        settings.lastfmEnabled = true
        settings.lastfmUsername = "user"
        settings.lastfmSessionKey = "session"
        settings.lastfmApiKey = "api"
        settings.lastfmSecret = "secret"
        settings.lastfmEndpoint = "https://libre.fm/2.0/"
        settings.lastfmScrobbleEnabled = true
        settings.lastfmNowPlaying = true
        settings.lastfmPrimaryArtistOnly = true
        settings.scrobbleMinDuration = 45
        settings.scrobbleDelayPercent = 0.75
        settings.scrobbleDelaySeconds = 240
        settings.listenBrainzEnabled = true
        settings.listenBrainzToken = "lb"
        settings.listenBrainzPrimaryArtistOnly = true
        settings.spotifySpdcToken = "spdc"
        settings.spotifyLibraryToken = "spotify-lib"
        settings.setSpotifyLibraryToken("spotify-lib-a", for: "acct-a:p-personal")
        settings.discordToken = "discord"
        settings.setDiscordAccount(username: "u", name: "N", avatar: "a")
        settings.discordRpcEnabled = false
        settings.discordUseDetails = true
        settings.discordShowAudioQuality = false
        settings.discordAdvancedMode = true
        settings.discordStatus = "idle"
        settings.discordActivityType = "playing"
        settings.discordActivityName = "Music"
        settings.discordButton1Text = "Listen"
        settings.discordButton1Visible = false
        settings.discordButton2Text = "App"
        settings.discordButton2Visible = false
        settings.discordInfoDismissed = true

        let restored = makeSettings()
        XCTAssertEqual(restored.audioQualityWifi, .high)
        XCTAssertEqual(restored.audioQualityCellular, .low)
        XCTAssertEqual(restored.upgradeLengthSlackSeconds, 7)
        XCTAssertEqual(restored.downloadQuality, .standard)
        XCTAssertFalse(restored.wifiOnlyDownloads)
        XCTAssertTrue(restored.autoDownloadLikedSongs)
        XCTAssertTrue(restored.autoSyncSavedPlaylists)
        XCTAssertFalse(restored.filterNonMusicAudio)
        XCTAssertEqual(restored.crossfadeSeconds, 6)
        XCTAssertTrue(restored.smartFadeEnabled)
        XCTAssertEqual(restored.automixPerformanceMode, .performance)
        XCTAssertTrue(restored.automixArtTransition)
        XCTAssertTrue(restored.automixMiniArtTransition)
        XCTAssertTrue(restored.skipSilence)
        XCTAssertFalse(restored.loudnessNormalization)
        XCTAssertFalse(restored.dolbyAtmos)
        XCTAssertTrue(restored.spatialAudio)
        XCTAssertEqual(restored.playbackSpeed, 1.5)
        XCTAssertFalse(restored.autoplay)
        XCTAssertTrue(restored.shuffleEnabled)
        XCTAssertEqual(restored.repeatMode, .all)
        XCTAssertTrue(restored.swipeToPlayNext)
        XCTAssertTrue(restored.dontRepeatSuggestions)
        XCTAssertTrue(restored.preferMusicOnly)
        XCTAssertFalse(restored.smartVersionAlignment)
        XCTAssertEqual(restored.audioCacheLimitBytes, 2 * 1_024 * 1_024 * 1_024)
        XCTAssertTrue(restored.equalizerEnabled)
        XCTAssertEqual(restored.equalizerMode, .manual)
        XCTAssertEqual(restored.equalizerToneX, 3)
        XCTAssertEqual(restored.equalizerToneY, -2)
        XCTAssertTrue(restored.equalizerFocused)
        XCTAssertEqual(restored.equalizerBalance, -0.5)
        XCTAssertEqual(restored.equalizerBands, [6, 4, 1.5, 0, 0, 0, 0])
        XCTAssertEqual(restored.themeMode, .light)
        XCTAssertTrue(restored.showNerdStats)
        XCTAssertFalse(restored.showBestPart)
        XCTAssertTrue(restored.reduceAnimation)
        XCTAssertTrue(restored.reduceDynamicBlur)
        XCTAssertTrue(restored.hideVolumeBar)
        XCTAssertFalse(restored.showQueueHistory)
        XCTAssertTrue(restored.hideSongStatus)
        XCTAssertFalse(restored.fullBleedArtwork)
        XCTAssertTrue(restored.legacyMeshGradient)
        XCTAssertEqual(restored.lastPlayerScreen, .lyrics)
        XCTAssertFalse(restored.animatedCanvas)
        XCTAssertTrue(restored.canvasOverCellular)
        XCTAssertFalse(restored.spotifyCanvasAutoHide)
        XCTAssertTrue(restored.prioritizeSpotifyCanvas)
        XCTAssertEqual(restored.directSourceStream, .queueOnly)
        XCTAssertFalse(restored.syncedLyrics)
        XCTAssertFalse(restored.lyricsBlur)
        XCTAssertEqual(restored.lyricsOffsetMs, 500)
        XCTAssertEqual(restored.translationLanguage, "es")
        XCTAssertEqual(restored.lyricsSources, [.lrcLib, .genius])
        XCTAssertEqual(restored.lyricsSourceOrder.first, .genius)
        XCTAssertEqual(restored.lyricsSourceOrder.count, LyricsSource.allCases.count)
        XCTAssertTrue(restored.prioritizeSyllableSync)
        XCTAssertEqual(restored.paxSenixApiKey, "key")
        XCTAssertFalse(restored.replayGenres)
        XCTAssertEqual(restored.localMusicSort, .dateAdded)
        XCTAssertEqual(restored.downloadedMusicSort, .titleDesc)
        XCTAssertEqual(restored.localMusicViewType, .grid)
        XCTAssertEqual(restored.downloadedMusicViewType, .grid)
        XCTAssertEqual(restored.homeRecentsViewType, .grid)
        XCTAssertEqual(restored.librarySort, .titleAsc)
        XCTAssertEqual(restored.detailSongSort(for: "VLPL1"), .dateAddedDesc)
        XCTAssertEqual(restored.detailSongSort(for: "never-touched"), .default)
        XCTAssertEqual(restored.pinnedPlaylists, ["VLPL1"])
        XCTAssertEqual(restored.webdavUrl, "https://dav.example.com/music")
        XCTAssertEqual(restored.webdavUsername, "me")
        XCTAssertEqual(restored.webdavPassword, "pw")
        XCTAssertEqual(restored.smbHost, "nas.local")
        XCTAssertEqual(restored.smbShare, "music")
        XCTAssertEqual(restored.smbBasePath, "flac")
        XCTAssertEqual(restored.smbUsername, "me")
        XCTAssertEqual(restored.smbPassword, "pw2")
        XCTAssertTrue(restored.lastfmEnabled)
        XCTAssertEqual(restored.lastfmUsername, "user")
        XCTAssertEqual(restored.lastfmSessionKey, "session")
        XCTAssertEqual(restored.lastfmApiKey, "api")
        XCTAssertEqual(restored.lastfmSecret, "secret")
        XCTAssertEqual(restored.lastfmEndpoint, "https://libre.fm/2.0/")
        XCTAssertTrue(restored.lastfmScrobbleEnabled)
        XCTAssertTrue(restored.lastfmNowPlaying)
        XCTAssertTrue(restored.lastfmPrimaryArtistOnly)
        XCTAssertEqual(restored.scrobbleMinDuration, 45)
        XCTAssertEqual(restored.scrobbleDelayPercent, 0.75)
        XCTAssertEqual(restored.scrobbleDelaySeconds, 240)
        XCTAssertTrue(restored.listenBrainzEnabled)
        XCTAssertEqual(restored.listenBrainzToken, "lb")
        XCTAssertTrue(restored.listenBrainzPrimaryArtistOnly)
        XCTAssertEqual(restored.spotifySpdcToken, "spdc")
        XCTAssertEqual(restored.spotifyLibraryToken, "spotify-lib")
        XCTAssertEqual(restored.spotifyLibraryToken(for: "acct-a:p-personal"), "spotify-lib-a")
        XCTAssertEqual(restored.spotifyLibraryToken(for: "acct-a:p-brand"), "")
        XCTAssertEqual(restored.discordToken, "discord")
        XCTAssertEqual(restored.discordUsername, "u")
        XCTAssertEqual(restored.discordName, "N")
        XCTAssertEqual(restored.discordAvatar, "a")
        XCTAssertFalse(restored.discordRpcEnabled)
        XCTAssertTrue(restored.discordUseDetails)
        XCTAssertFalse(restored.discordShowAudioQuality)
        XCTAssertTrue(restored.discordAdvancedMode)
        XCTAssertEqual(restored.discordStatus, "idle")
        XCTAssertEqual(restored.discordActivityType, "playing")
        XCTAssertEqual(restored.discordActivityName, "Music")
        XCTAssertEqual(restored.discordButton1Text, "Listen")
        XCTAssertFalse(restored.discordButton1Visible)
        XCTAssertEqual(restored.discordButton2Text, "App")
        XCTAssertFalse(restored.discordButton2Visible)
        XCTAssertTrue(restored.discordInfoDismissed)
    }

    func testValuesAreStoredUnderAndroidsKeysAndTypes() {
        let settings = makeSettings()
        settings.audioQualityCellular = .medium
        settings.repeatMode = .one
        settings.equalizerBands = [1, 2, 3, 4, 5, 6, 7]
        settings.lyricsSourceOrder = LyricsSource.allCases
        XCTAssertEqual(defaults.string(forKey: "audio_quality_cellular"), "MEDIUM")
        XCTAssertEqual(defaults.integer(forKey: "repeat_mode"), 1)
        XCTAssertEqual(defaults.string(forKey: "equalizer_bands"), "1.0,2.0,3.0,4.0,5.0,6.0,7.0")
        XCTAssertEqual(defaults.string(forKey: "lyrics_source_order")?.hasPrefix("BINI_LYRICS,BETTER_LYRICS,"), true)
    }
}
