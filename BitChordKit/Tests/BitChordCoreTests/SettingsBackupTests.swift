import BitChordTestSupport
import XCTest

@testable import BitChordCore

/// Settings export/import, the half of Backup.kt that Core owns.
@MainActor
final class SettingsBackupTests: XCTestCase {
    /// The part of Android's BackupFile these tests read.
    private struct BackupFile: Decodable {
        let settings: [String: SettingValue]
    }

    private let fixtures = FixtureLoader(bundle: .module)

    private func makeSettings(
        _ defaults: UserDefaults, _ credentials: CredentialStoring = InMemoryCredentialStore()
    ) -> AppSettings {
        AppSettings(defaults: defaults, credentials: credentials)
    }

    func testExportThenImportRestoresSettingsOnAnotherDevice() {
        let source = makeSettings(makeEphemeralDefaults())
        source.audioQualityCellular = .low
        source.crossfadeSeconds = 8
        source.equalizerBalance = 0.25
        source.audioCacheLimitBytes = 4 * 1_024 * 1_024 * 1_024
        source.themeMode = .system
        source.lyricsSources = [.genius]
        source.togglePinnedPlaylist("VLPL9")

        let target = makeSettings(makeEphemeralDefaults())
        let applied = target.importPrefs(source.exportPrefs())
        XCTAssertGreaterThan(applied, 0)
        XCTAssertEqual(target.audioQualityCellular, .low)
        XCTAssertEqual(target.crossfadeSeconds, 8)
        XCTAssertEqual(target.equalizerBalance, 0.25)
        XCTAssertEqual(target.audioCacheLimitBytes, 4 * 1_024 * 1_024 * 1_024)
        XCTAssertEqual(target.themeMode, .system)
        XCTAssertEqual(target.lyricsSources, [.genius])
        XCTAssertEqual(target.pinnedPlaylists, ["VLPL9"])
    }

    func testExportedValuesCarryTheirTypes() {
        let settings = makeSettings(makeEphemeralDefaults())
        settings.autoplay = false
        settings.crossfadeSeconds = 3
        settings.audioCacheLimitBytes = 1_024 * 1_024 * 1_024
        settings.scrobbleDelayPercent = 0.5
        settings.themeMode = .light
        let exported = settings.exportPrefs()
        XCTAssertEqual(exported["autoplay"], .bool(false))
        XCTAssertEqual(exported["crossfade_seconds"], .int(3))
        XCTAssertEqual(exported["audio_cache_limit_bytes"], .long(1_024 * 1_024 * 1_024))
        XCTAssertEqual(exported["scrobble_delay_percent"], .float(0.5))
        XCTAssertEqual(exported["theme_mode"], .string("LIGHT"))
    }

    func testEveryKindOfSettingIsExported() {
        // A key declared with the wrong kind would silently fall out of every backup.
        let defaults = makeEphemeralDefaults()
        let settings = makeSettings(defaults)
        settings.audioQualityWifi = .high
        settings.lyricsOffsetMs = 100
        settings.playbackSpeed = 1.25
        settings.audioCacheLimitBytes = 1_024 * 1_024 * 1_024
        settings.discordStatus = "dnd"
        settings.hideVolumeBar = true
        let exported = settings.exportPrefs()
        for key in AppSettings.Key.allCases where !key.isDeviceLocal {
            if defaults.object(forKey: key.rawValue) != nil {
                XCTAssertNotNil(exported[key.rawValue], "\(key.rawValue) is stored but not exported (wrong kind?)")
            }
        }
    }

    func testCredentialsAndDeviceLocalKeysAreNeverExported() {
        let settings = makeSettings(makeEphemeralDefaults())
        settings.lastfmSessionKey = "session"
        settings.listenBrainzToken = "token"
        settings.spotifySpdcToken = "spdc"
        settings.spotifyLibraryToken = "spotify-lib"
        settings.setSpotifyLibraryToken("spotify-lib-scoped", for: "acct-a:p-personal")
        settings.googleDriveToken = "drive-secret-token"
        settings.setPaxSenixApiKey("pax")
        settings.discordToken = "discord"
        settings.configureSMB(host: "h", share: "s", basePath: "", username: "u", password: "pw")
        _ = settings.consumeVersionUpdate(currentVersionCode: 5)
        settings.keepDiagnosticLog = false
        let exported = settings.exportPrefs()
        for key in AppSettings.CredentialKey.allCases {
            XCTAssertNil(exported[key.rawValue], "\(key.rawValue) must not leave the device")
        }
        XCTAssertNil(exported["last_version_code"])
        XCTAssertNil(exported["keep_diagnostic_log"], "the log file belongs to this device")
        XCTAssertEqual(exported["smb_host"], .string("h"))
        let values = exported.values.compactMap(\.stringValue)
        XCTAssertFalse(
            values.contains("session") || values.contains("pw") || values.contains("discord")
                || values.contains("spotify-lib") || values.contains("spotify-lib-scoped")
                || values.contains("drive-secret-token")
        )
    }

    func testImportReplacesRatherThanMerges() {
        let settings = makeSettings(makeEphemeralDefaults())
        settings.crossfadeSeconds = 5
        settings.hideVolumeBar = true
        settings.importPrefs(["theme_mode": .string("LIGHT")])
        XCTAssertEqual(settings.themeMode, .light)
        XCTAssertEqual(settings.crossfadeSeconds, 0, "a setting absent from the backup returns to its default")
        XCTAssertFalse(settings.hideVolumeBar)
    }

    func testImportKeepsCredentialsAndDeviceLocalState() {
        let defaults = makeEphemeralDefaults()
        let credentials = InMemoryCredentialStore()
        let settings = makeSettings(defaults, credentials)
        settings.lastfmSessionKey = "session"
        settings.googleDriveToken = "drive-token-keep"
        _ = settings.consumeVersionUpdate(currentVersionCode: 7)
        settings.importPrefs([
            "last_version_code": .int(1),
            "lastfm_session_key": .string("attacker"),
            "google_drive_token": .string("attacker-drive")
        ])
        XCTAssertEqual(settings.lastfmSessionKey, "session")
        XCTAssertEqual(settings.googleDriveToken, "drive-token-keep")
        XCTAssertEqual(defaults.integer(forKey: "last_version_code"), 7)
        XCTAssertNil(defaults.object(forKey: "lastfm_session_key"))
        XCTAssertNil(defaults.object(forKey: "google_drive_token"))
    }

    /// A backup written by the Android app restores here: typed values, Android-only keys skipped,
    /// device-local keys ignored, search history carried along.
    func testRestoresABackupWrittenByAndroid() throws {
        let file = try fixtures.decode(BackupFile.self, from: "android_backup.json")
        XCTAssertEqual(file.settings["from_a_newer_build"], .unsupported(type: "double"))
        XCTAssertEqual(file.settings["downloaded_tracks"], .stringSet(["dQw4w9WgXcQ"]))

        let defaults = makeEphemeralDefaults()
        let appSettings = makeSettings(defaults)
        appSettings.importPrefs(file.settings)

        XCTAssertEqual(appSettings.audioQualityWifi, .high)
        XCTAssertEqual(appSettings.audioQualityCellular, .low)
        XCTAssertEqual(appSettings.downloadQuality, .standard)
        XCTAssertFalse(appSettings.wifiOnlyDownloads)
        XCTAssertFalse(appSettings.autoDownloadLikedSongs)
        XCTAssertFalse(appSettings.autoSyncSavedPlaylists)
        XCTAssertFalse(appSettings.automixArtTransition)
        XCTAssertFalse(appSettings.automixMiniArtTransition)
        XCTAssertTrue(appSettings.showBestPart)
        XCTAssertEqual(appSettings.crossfadeSeconds, 6)
        XCTAssertEqual(appSettings.equalizerBalance, 0.25)
        XCTAssertEqual(appSettings.equalizerBands, [6, 4, 1.5, 0, 0, 0, 0])
        XCTAssertEqual(appSettings.audioCacheLimitBytes, 1_073_741_824)
        XCTAssertEqual(appSettings.playbackSpeed, 1.0)
        XCTAssertEqual(appSettings.repeatMode, .all)
        XCTAssertFalse(appSettings.autoplay)
        XCTAssertEqual(appSettings.themeMode, .light)
        XCTAssertEqual(appSettings.lyricsSources, [.lrcLib, .genius])
        XCTAssertEqual(appSettings.detailSongSort(for: "MPREb_abc"), .titleDesc)
        XCTAssertEqual(appSettings.pinnedPlaylists, ["VLPL1", "VLPL2"])
        XCTAssertEqual(appSettings.scrobbleDelayPercent, 0.75)
        XCTAssertNil(defaults.object(forKey: "output_pcm_mode"), "Android-only settings are not imported")
        XCTAssertNil(defaults.object(forKey: "downloaded_tracks"))
        XCTAssertNil(defaults.object(forKey: "last_version_code"))

        let history = SearchHistory(defaults: defaults)
        XCTAssertEqual(history.recent.map(\.id), ["MPREb_abc"])
    }

    func testAutomixArtworkTransitionSettingsRoundTripIndependently() {
        let source = makeSettings(makeEphemeralDefaults())
        XCTAssertFalse(source.automixArtTransition)
        XCTAssertFalse(source.automixMiniArtTransition)

        source.smartFadeEnabled = true
        source.automixArtTransition = true
        source.automixMiniArtTransition = false

        let exportedFirst = source.exportPrefs()
        XCTAssertEqual(exportedFirst["automix_art_transition"], .bool(true))
        XCTAssertEqual(exportedFirst["automix_mini_art_transition"], .bool(false))

        let targetFirst = makeSettings(makeEphemeralDefaults())
        targetFirst.importPrefs(exportedFirst)
        XCTAssertTrue(targetFirst.automixArtTransition)
        XCTAssertFalse(targetFirst.automixMiniArtTransition)

        source.automixArtTransition = false
        source.automixMiniArtTransition = true
        let targetSecond = makeSettings(makeEphemeralDefaults())
        targetSecond.importPrefs(source.exportPrefs())
        XCTAssertFalse(targetSecond.automixArtTransition)
        XCTAssertTrue(targetSecond.automixMiniArtTransition)

        // Old backup lacking both keys resets them safely to false.
        targetSecond.importPrefs(["smart_fade_enabled": .bool(true)])
        XCTAssertTrue(targetSecond.smartFadeEnabled)
        XCTAssertFalse(targetSecond.automixArtTransition)
        XCTAssertFalse(targetSecond.automixMiniArtTransition)
    }

    func testShowBestPartRoundTripsAndDefaultsToTrueWhenMissingFromOldBackup() {
        let source = makeSettings(makeEphemeralDefaults())
        XCTAssertTrue(source.showBestPart)

        source.showBestPart = false
        let exported = source.exportPrefs()
        XCTAssertEqual(exported["show_best_part"], .bool(false))

        let restored = makeSettings(makeEphemeralDefaults())
        restored.importPrefs(exported)
        XCTAssertFalse(restored.showBestPart)

        // Old backup missing show_best_part restores the default (true).
        restored.importPrefs(["theme_mode": .string("DARK")])
        XCTAssertTrue(restored.showBestPart)
    }

    func testSettingValueEncodesAsAndroidsPrefValue() throws {
        let values: [String: SettingValue] = [
            "b": .bool(true), "i": .int(-3), "l": .long(10_737_418_240), "f": .float(0.5),
            "s": .string("x"), "set": .stringSet(["b", "a"])
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(repairingUTF8: try encoder.encode(values))
        XCTAssertEqual(
            json,
            #"""
            {"b":{"type":"bool","value":"true"},"f":{"type":"float","value":"0.5"},"i":{"type":\#
            "int","value":"-3"},"l":{"type":"long","value":"10737418240"},"s":{"type":"string",\#
            "value":"x"},"set":{"type":"stringSet","values":["a","b"]}}
            """#
        )
        XCTAssertEqual(try JSONDecoder().decode([String: SettingValue].self, from: Data(json.utf8)), values)
    }

    func testMalformedValuesDecodeAsUnsupportedAndAreSkipped() throws {
        let json =
            #"""
            {"autoplay":{"type":"bool","value":"yes"},"crossfade_seconds":{"type":"int","value":\#
            "x"},"theme_mode":{"type":"string"}}
            """#
        let values = try JSONDecoder().decode([String: SettingValue].self, from: Data(json.utf8))
        XCTAssertEqual(values["autoplay"], .unsupported(type: "bool"))
        let settings = makeSettings(makeEphemeralDefaults())
        XCTAssertEqual(settings.importPrefs(values), 0)
        XCTAssertTrue(settings.autoplay)
    }

    func testNumericTypesAreCoercedToTheKeysKind() {
        let settings = makeSettings(makeEphemeralDefaults())
        settings.importPrefs([
            "crossfade_seconds": .long(4), "audio_cache_limit_bytes": .int(1_073_741_824), "playback_speed": .int(2)
        ])
        XCTAssertEqual(settings.crossfadeSeconds, 4)
        XCTAssertEqual(settings.audioCacheLimitBytes, 1_073_741_824)
        XCTAssertEqual(settings.playbackSpeed, 2)
    }

    func testBackupKeysListEveryConfigurationKeyButNotDeviceState() {
        XCTAssertTrue(AppSettings.backupKeys.contains("search_history"))
        XCTAssertTrue(AppSettings.backupKeys.contains("audio_quality_wifi"))
        XCTAssertFalse(AppSettings.backupKeys.contains("last_version_code"))
        XCTAssertFalse(AppSettings.backupKeys.contains("lastfm_session_key"))
    }
}
