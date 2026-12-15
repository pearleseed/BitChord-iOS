import BitChordTestSupport
import XCTest

@testable import BitChordCore

extension AppSettingsTests {

    func testCredentialsGoToTheCredentialStoreNotUserDefaults() {
        let settings = makeSettings()
        settings.lastfmSessionKey = "secret-session"
        settings.lastfmApiKey = "secret-api-key"
        settings.lastfmSecret = "secret-lastfm-secret"
        settings.listenBrainzToken = "secret-token"
        settings.spotifySpdcToken = "secret-spdc"
        settings.spotifyLibraryToken = "secret-spotify-library"
        settings.googleDriveToken = "secret-google-drive"
        settings.setPaxSenixApiKey("secret-paxsenix")
        settings.discordToken = "secret-discord"
        settings.configureWebDAV(url: "https://x", username: "u", password: "secret-webdav")
        settings.configureSMB(host: "nas", share: "music", basePath: "", username: "u", password: "secret-smb")
        let expected = [
            "lastfm_session_key": "secret-session",
            "lastfm_api_key": "secret-api-key",
            "lastfm_secret": "secret-lastfm-secret",
            "listenbrainz_token": "secret-token",
            "spotify_spdc_token": "secret-spdc",
            "spotify_library_token": "secret-spotify-library",
            "google_drive_token": "secret-google-drive",
            "paxsenix_api_key": "secret-paxsenix",
            "discord_token": "secret-discord",
            "webdav_password": "secret-webdav",
            "smb_password": "secret-smb"
        ]
        XCTAssertEqual(expected.count, AppSettings.CredentialKey.allCases.count, "every credential key is covered")
        for (key, value) in expected {
            XCTAssertEqual(try credentials.string(forKey: key), value, key)
        }
        let stored = defaults.dictionaryRepresentation()
        for secret in expected.values {
            XCTAssertFalse(stored.values.contains { ($0 as? String) == secret }, "\(secret) leaked into UserDefaults")
        }
        settings.discordToken = ""
        XCTAssertNil(try credentials.string(forKey: "discord_token"), "an empty value forgets the credential")
    }

    func testBundledLastfmKeysApplyUntilTheUserSetsTheirOwn() {
        let bundled = AppSettings(
            defaults: defaults, credentials: credentials, bundledLastfmAPIKey: "build-key",
            bundledLastfmSecret: "build-secret")
        XCTAssertEqual(bundled.lastfmApiKey, "build-key")
        XCTAssertEqual(bundled.lastfmSecret, "build-secret")
        bundled.lastfmApiKey = "mine"
        XCTAssertEqual(
            AppSettings(defaults: defaults, credentials: credentials, bundledLastfmAPIKey: "build-key").lastfmApiKey,
            "mine")
    }

    // MARK: Normalisation

    func testRangesAreClamped() {
        let settings = makeSettings()
        settings.lyricsOffsetMs = 9_000
        XCTAssertEqual(settings.lyricsOffsetMs, 5_000)
        settings.lyricsOffsetMs = -9_000
        XCTAssertEqual(settings.lyricsOffsetMs, -5_000)
        settings.upgradeLengthSlackSeconds = 99
        XCTAssertEqual(settings.upgradeLengthSlackSeconds, 10)
        settings.crossfadeSeconds = 30
        XCTAssertEqual(settings.crossfadeSeconds, 12)
        settings.playbackSpeed = 3
        XCTAssertEqual(settings.playbackSpeed, 2)
        settings.equalizerToneX = 9
        settings.equalizerToneY = -9
        XCTAssertEqual([settings.equalizerToneX, settings.equalizerToneY], [5, -5])
        settings.equalizerBalance = 4
        XCTAssertEqual(settings.equalizerBalance, 1)
        settings.audioCacheLimitBytes = 1
        XCTAssertEqual(
            settings.audioCacheLimitBytes, AppSettings.defaultAudioCacheLimitBytes, "the floor is the default, not zero"
        )
        settings.audioCacheLimitBytes = .max
        XCTAssertEqual(settings.audioCacheLimitBytes, AppSettings.maxAudioCacheLimitBytes)
        XCTAssertEqual(makeSettings().lyricsOffsetMs, -5_000, "the clamped value is what persisted")
    }

    func testEqualizerBandsAreAlwaysSevenClampedGains() {
        let settings = makeSettings()
        settings.equalizerBands = [20, -20, 3]
        XCTAssertEqual(settings.equalizerBands, [12, -12, 3, 0, 0, 0, 0])
        settings.equalizerBands = Array(repeating: 1, count: 10)
        XCTAssertEqual(settings.equalizerBands, Array(repeating: 1, count: 7))
    }

    func testAStoredBandListOfTheWrongLengthIsPaddedNotRejected() {
        defaults.set("1.5,2.5", forKey: "equalizer_bands")
        XCTAssertEqual(makeSettings().equalizerBands, [1.5, 2.5, 0, 0, 0, 0, 0])
    }

    func testNowPlayingNeedsScrobblingOn() {
        let settings = makeSettings()
        settings.lastfmNowPlaying = true
        XCTAssertFalse(settings.lastfmNowPlaying, "refused while scrobbling is off")
        settings.lastfmScrobbleEnabled = true
        settings.lastfmNowPlaying = true
        XCTAssertTrue(settings.lastfmNowPlaying)
        settings.lastfmScrobbleEnabled = false
        XCTAssertFalse(settings.lastfmNowPlaying, "turning scrobbling off turns now-playing off")
        XCTAssertFalse(makeSettings().lastfmNowPlaying)
    }

    func testNetworkLibraryFieldsAreNormalised() {
        let settings = makeSettings()
        settings.configureWebDAV(url: "  https://dav.example.com/music///  ", username: " me ", password: " secret ")
        XCTAssertEqual(settings.webdavUrl, "https://dav.example.com/music")
        XCTAssertEqual(settings.webdavUsername, "me")
        XCTAssertEqual(settings.webdavPassword, " secret ", "passwords are kept as typed")
        XCTAssertTrue(settings.isWebDAVConfigured)
        settings.configureSMB(
            host: " nas.local ", share: " /music/ ", basePath: "/a/b/", username: " me ", password: "pw")
        XCTAssertEqual(
            [settings.smbHost, settings.smbShare, settings.smbBasePath, settings.smbUsername],
            ["nas.local", "music", "a/b", "me"])
        XCTAssertTrue(settings.isSMBConfigured)
        settings.clearWebDAV()
        settings.clearSMB()
        XCTAssertFalse(settings.isWebDAVConfigured)
        XCTAssertFalse(settings.isSMBConfigured)
        XCTAssertEqual(settings.smbPassword, "")
    }

    func testPaxSenixKeyDropsAPastedBearerPrefix() {
        let settings = makeSettings()
        settings.setPaxSenixApiKey("  Bearer abc123 ")
        XCTAssertEqual(settings.paxSenixApiKey, "abc123")
        settings.setPaxSenixApiKey("bearer  xyz")
        XCTAssertEqual(settings.paxSenixApiKey, "xyz")
        settings.setPaxSenixApiKey("plain")
        XCTAssertEqual(settings.paxSenixApiKey, "plain")
    }

    func testClearingDiscordForgetsTokenAndProfile() {
        let settings = makeSettings()
        settings.discordToken = "t"
        settings.setDiscordAccount(username: "u", name: "n", avatar: nil)
        settings.clearDiscordAccount()
        XCTAssertEqual(
            [settings.discordToken, settings.discordUsername, settings.discordName, settings.discordAvatar],
            ["", "", "", ""])
    }

    // MARK: Pins and sorts

    func testPinningIsCappedAtFiveAndRefusesRatherThanEvicts() {
        let settings = makeSettings()
        for index in 1...5 { XCTAssertTrue(settings.togglePinnedPlaylist("VLPL\(index)")) }
        XCTAssertFalse(settings.togglePinnedPlaylist("VLPL6"), "a sixth pin is refused")
        XCTAssertEqual(settings.pinnedPlaylists, (1...5).map { "VLPL\($0)" }, "pin order is kept")
        XCTAssertFalse(settings.togglePinnedPlaylist("VLPL3"), "toggling a pinned one unpins it")
        XCTAssertEqual(settings.pinnedPlaylists, ["VLPL1", "VLPL2", "VLPL4", "VLPL5"])
        XCTAssertEqual(makeSettings().pinnedPlaylists, ["VLPL1", "VLPL2", "VLPL4", "VLPL5"])
    }

    func testDetailSortsReadAndroidsEncoding() {
        defaults.set(
            "MPREb_abc=TITLE_DESC,=TITLE_ASC,VLPL1=NOT_A_SORT,VLPL2=DATE_ADDED_ASC", forKey: "detail_song_sorts")
        XCTAssertEqual(makeSettings().detailSongSorts, ["MPREb_abc": .titleDesc, "VLPL2": .dateAddedAsc])
    }

    // MARK: Lyrics sources

    func testLyricsSourcesDefaultToEnabledSourcesInDeclarationOrder() {
        let settings = makeSettings()
        XCTAssertEqual(
            settings.enabledLyricsSourcesInOrder, LyricsSource.allCases.filter(LyricsSource.defaultEnabled.contains))
        settings.syncedLyrics = false
        XCTAssertTrue(settings.enabledLyricsSourcesInOrder.isEmpty)
    }

    func testASourceAddedByAnUpgradeIsEnabledNotSilentlyOff() {
        // An old build saved a choice from the legacy list and never wrote the "seen" key.
        defaults.set("LRCLIB,GENIUS", forKey: "lyrics_sources")
        let settings = makeSettings()
        XCTAssertTrue(settings.lyricsSources.contains(.lrcLib))
        XCTAssertFalse(settings.lyricsSources.contains(.kuGou), "a legacy source left out was switched off on purpose")
        XCTAssertTrue(settings.lyricsSources.contains(.biniLyrics), "a source the user never saw is enabled")
        XCTAssertTrue(settings.lyricsSources.contains(.unison))
    }

    func testASourceSwitchedOffAfterSeeingItStaysOff() {
        let settings = makeSettings()
        settings.lyricsSources = Set(LyricsSource.allCases).subtracting([.biniLyrics])
        XCTAssertFalse(makeSettings().lyricsSources.contains(.biniLyrics))
    }

    func testTheSourceOrderDropsUnknownNamesAndAppendsNewSources() {
        defaults.set("GENIUS,GONE_PROVIDER,LRCLIB", forKey: "lyrics_source_order")
        let order = makeSettings().lyricsSourceOrder
        XCTAssertEqual(Array(order.prefix(2)), [.genius, .lrcLib])
        XCTAssertEqual(order.count, LyricsSource.allCases.count)
        XCTAssertEqual(Array(order.dropFirst(2)), LyricsSource.allCases.filter { $0 != .genius && $0 != .lrcLib })
    }

    func testResettingLyricsSourcesLeavesSyncedLyricsAlone() {
        let settings = makeSettings()
        settings.syncedLyrics = false
        settings.lyricsSources = [.genius]
        settings.lyricsSourceOrder = [.genius]
        settings.prioritizeSyllableSync = true
        settings.resetLyricsSourceSettings()
        XCTAssertEqual(settings.lyricsSources, LyricsSource.defaultEnabled)
        XCTAssertEqual(settings.lyricsSourceOrder, LyricsSource.allCases)
        XCTAssertFalse(settings.prioritizeSyllableSync)
        XCTAssertFalse(settings.syncedLyrics)
    }
}

extension AppSettingsTests {

    // MARK: Migrations

    func testASingleLegacyCeilingAppliesToBothConnections() {
        defaults.set("LOW", forKey: "audio_quality")
        let settings = makeSettings()
        XCTAssertEqual(settings.audioQualityWifi, .low)
        XCTAssertEqual(settings.audioQualityCellular, .low)
        XCTAssertNil(defaults.object(forKey: "audio_quality"))
    }

    /// Direct source stream was a switch before Queue only, and still is on Android: on keeps
    /// waiting for the sources (Always), off stays Off, on a relaunch and from a backup made
    /// before the change or on Android.
    func testTheOldDirectSourceSwitchBecomesAlwaysOrOff() {
        defaults.set(true, forKey: "direct_source_stream")
        XCTAssertEqual(makeSettings().directSourceStream, .always)
        XCTAssertEqual(defaults.string(forKey: "direct_source_stream_mode"), "ALWAYS")

        let settings = makeSettings()
        settings.importPrefs(["direct_source_stream": .bool(false)])
        XCTAssertEqual(settings.directSourceStream, .off)
        settings.importPrefs(["direct_source_stream": .bool(true)])
        XCTAssertEqual(settings.directSourceStream, .always)
    }

    /// Android's switch is kept written, on for Always only, so a backup restores there; the
    /// three-way choice wins over it here.
    func testTheDirectSourceChoiceKeepsAndroidsSwitchInStep() {
        let settings = makeSettings()
        settings.directSourceStream = .always
        XCTAssertEqual(defaults.object(forKey: "direct_source_stream") as? Bool, true)
        settings.directSourceStream = .queueOnly
        XCTAssertEqual(defaults.object(forKey: "direct_source_stream") as? Bool, false)
        XCTAssertEqual(makeSettings().directSourceStream, .queueOnly)
    }

    func testUnknownStoredEnumValuesFallBackToDefaults() {
        defaults.set("ULTRA", forKey: "audio_quality_wifi")
        defaults.set("NEON", forKey: "theme_mode")
        defaults.set(7, forKey: "repeat_mode")
        let settings = makeSettings()
        XCTAssertEqual(settings.audioQualityWifi, .lossless)
        XCTAssertEqual(settings.themeMode, .dark)
        XCTAssertEqual(settings.repeatMode, .off)
    }

    func testVersionUpdateIsReportedOncePerUpgrade() {
        let settings = makeSettings()
        XCTAssertTrue(
            settings.consumeVersionUpdate(currentVersionCode: 10),
            "no build on record is an update: 0.9.0 never recorded one, and its caches are still there")
        XCTAssertFalse(settings.consumeVersionUpdate(currentVersionCode: 10))
        XCTAssertTrue(settings.consumeVersionUpdate(currentVersionCode: 11))
        XCTAssertFalse(settings.consumeVersionUpdate(currentVersionCode: 11))
        XCTAssertTrue(
            settings.consumeVersionUpdate(currentVersionCode: 9),
            "a downgrade installed over a newer build didn't write its caches either")
        XCTAssertFalse(settings.consumeVersionUpdate(currentVersionCode: 9))
    }

    // MARK: Observation

    func testAssigningASettingNotifiesObservers() {
        let settings = makeSettings()
        let changed = expectation(description: "observer notified")
        withObservationTracking {
            _ = settings.crossfadeSeconds
        } onChange: {
            changed.fulfill()
        }
        settings.crossfadeSeconds = 4
        wait(for: [changed], timeout: 1)
    }
}
