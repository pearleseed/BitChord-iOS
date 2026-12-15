import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Replay

final class BackupRestorePolicyTests: XCTestCase {
    func testCancelBeforeReplace() {
        XCTAssertEqual(BackupRestorePolicy.mayReplace(validated: true, confirmed: false), false)
    }

    func testUnvalidatedOrCorruptArchiveCannotReplaceEvenWhenConfirmed() {
        XCTAssertEqual(BackupRestorePolicy.mayReplace(validated: false, confirmed: true), false)
        XCTAssertEqual(BackupRestorePolicy.mayReplace(validated: false, confirmed: false), false)
        XCTAssertEqual(BackupRestorePolicy.mayReplace(validated: true, confirmed: true), true)
    }

    func testCorruptArchiveCannotReplaceLocalState() async throws {
        let dir = try makeTemporaryDirectory()
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir), calendar: replayUTCCalendar())
        try stats.importAll([
            ReplayStoredBucket(
                month: "2026-08",
                tracks: [ReplayTrackEntry(id: "t1", title: "Original", artist: "Artist", ms: 60_000, plays: 1)],
                days: [1: 60_000]
            )
        ])

        let (beforeExport, beforePrefs) = try await MainActor.run { () -> (Data, [String: SettingValue]) in
            let defaults = self.makeEphemeralDefaults()
            let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
            settings.crossfadeSeconds = 5
            settings.themeMode = .light
            let exported = try ReplayBackup.encode(
                versionName: "1.0",
                exportedAt: "2026-08-14T10:00:00Z",
                settings: settings.exportPrefs(),
                listening: stats.exportAll()
            )
            // Corrupt JSON, foreign app, newer schema, and empty JSON must all fail without mutating local state.
            let badPayloads = [
                Data("not json at all".utf8),
                Data("{}".utf8),
                Data(#"{"app":"otherapp","version":1,"versionName":"1.0"}"#.utf8),
                Data(#"{"app":"bitchord","version":99,"versionName":"9.9","exportedAt":"2026-08-14T10:00:00Z"}"#.utf8),
                Data([0x1f, 0x8b, 0x08, 0x00, 0xff, 0xff]) // truncated gzip garbage
            ]
            for bad in badPayloads {
                XCTAssertThrowsError(
                    try BackupRestorePolicy.restoreManualBackup(
                        from: bad,
                        confirmed: true,
                        stats: stats,
                        settings: settings
                    )
                )
            }
            let afterExport = try ReplayBackup.encode(
                versionName: "1.0",
                exportedAt: "2026-08-14T10:00:00Z",
                settings: settings.exportPrefs(),
                listening: stats.exportAll()
            )
            XCTAssertEqual(afterExport, exported)
            XCTAssertEqual(settings.crossfadeSeconds, 5)
            XCTAssertEqual(settings.themeMode, .light)
            return (exported, settings.exportPrefs())
        }
        XCTAssertFalse(beforeExport.isEmpty)
        XCTAssertEqual(beforePrefs["crossfade_seconds"], .int(5))
    }

    func testCancelledManualRestoreLeavesExportedContentsIdentical() async throws {
        let dir = try makeTemporaryDirectory()
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir), calendar: replayUTCCalendar())
        try stats.importAll([
            ReplayStoredBucket(
                month: "2026-08",
                tracks: [ReplayTrackEntry(id: "t1", title: "Stay", artist: "Artist", ms: 90_000, plays: 2)],
                days: [5: 90_000]
            )
        ])

        let incoming = try ReplayBackup.encode(
            versionName: "2.0",
            exportedAt: "2026-09-01T00:00:00Z",
            settings: ["crossfade_seconds": .int(11), "theme_mode": .string("DARK")],
            listening: [
                ReplayStoredBucket(
                    month: "2026-09",
                    tracks: [ReplayTrackEntry(id: "t2", title: "Incoming", artist: "Other", ms: 30_000, plays: 1)],
                    days: [1: 30_000]
                )
            ]
        )

        try await MainActor.run {
            let defaults = self.makeEphemeralDefaults()
            let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
            settings.crossfadeSeconds = 3
            settings.themeMode = .light

            let before = try ReplayBackup.encode(
                versionName: "1.0",
                exportedAt: "2026-08-14T10:00:00Z",
                settings: settings.exportPrefs(),
                listening: stats.exportAll()
            )

            XCTAssertThrowsError(
                try BackupRestorePolicy.restoreManualBackup(
                    from: incoming,
                    confirmed: false,
                    stats: stats,
                    settings: settings
                )
            ) { error in
                XCTAssertEqual(error as? BackupRestoreError, .notConfirmed)
            }

            let after = try ReplayBackup.encode(
                versionName: "1.0",
                exportedAt: "2026-08-14T10:00:00Z",
                settings: settings.exportPrefs(),
                listening: stats.exportAll()
            )
            XCTAssertEqual(after, before)
            XCTAssertEqual(settings.crossfadeSeconds, 3)
            XCTAssertEqual(settings.themeMode, .light)
            XCTAssertEqual(stats.exportAll().map(\.month), ["2026-08"])
        }
    }

    func testStagedRollbackRecoversStatsAndSettingsWhenApplyFailsMidWay() async throws {
        enum SimulatedFailure: Error, Equatable { case diskFull }

        let dir = try makeTemporaryDirectory()
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir), calendar: replayUTCCalendar())
        let originalBuckets = [
            ReplayStoredBucket(
                month: "2026-08",
                tracks: [ReplayTrackEntry(id: "orig", title: "Keep Me", artist: "Band", ms: 120_000, plays: 3)],
                days: [2: 120_000]
            )
        ]
        try stats.importAll(originalBuckets)

        let incoming = try ReplayBackup.encode(
            versionName: "2.1",
            exportedAt: "2026-09-01T00:00:00Z",
            settings: ["crossfade_seconds": .int(9), "theme_mode": .string("DARK")],
            listening: [
                ReplayStoredBucket(
                    month: "2026-09",
                    tracks: [ReplayTrackEntry(id: "new", title: "Replaced", artist: "Other", ms: 45_000, plays: 1)],
                    days: [9: 45_000]
                )
            ]
        )

        try await MainActor.run {
            let defaults = self.makeEphemeralDefaults()
            let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
            settings.crossfadeSeconds = 4
            settings.themeMode = .light

            // Case 1: Listening applies first, then settings apply throws -> stats must roll back.
            XCTAssertThrowsError(
                try BackupRestorePolicy.restoreManualBackup(
                    from: incoming,
                    confirmed: true,
                    stats: stats,
                    settings: settings,
                    applySettings: { _ in throw SimulatedFailure.diskFull }
                )
            ) { error in
                XCTAssertEqual(error as? SimulatedFailure, .diskFull)
            }
            XCTAssertEqual(stats.exportAll().map(\.month), ["2026-08"])
            XCTAssertEqual(stats.exportAll().first?.tracks.first?.id, "orig")
            XCTAssertEqual(settings.crossfadeSeconds, 4)
            XCTAssertEqual(settings.themeMode, .light)

            // Case 2: Listening apply throws partway after mutating stats -> stats and settings stay rolled back.
            XCTAssertThrowsError(
                try BackupRestorePolicy.restoreManualBackup(
                    from: incoming,
                    confirmed: true,
                    stats: stats,
                    settings: settings,
                    applyListening: { incomingBuckets in
                        try stats.importAll(incomingBuckets)
                        throw SimulatedFailure.diskFull
                    }
                )
            ) { error in
                XCTAssertEqual(error as? SimulatedFailure, .diskFull)
            }
            XCTAssertEqual(stats.exportAll().map(\.month), ["2026-08"])
            XCTAssertEqual(stats.exportAll().first?.tracks.first?.id, "orig")
            XCTAssertEqual(settings.crossfadeSeconds, 4)
            XCTAssertEqual(settings.themeMode, .light)
        }
    }

    func testManualBackupExcludesAllCredentialKeysIncludingGoogleDriveToken() async throws {
        let dir = try makeTemporaryDirectory()
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir), calendar: replayUTCCalendar())
        try await MainActor.run {
            let defaults = self.makeEphemeralDefaults()
            let settings = AppSettings(defaults: defaults, credentials: InMemoryCredentialStore())
            settings.googleDriveToken = "drive-refresh-secret-token"
            settings.lastfmSessionKey = "lastfm-secret"
            settings.discordToken = "discord-secret"
            settings.crossfadeSeconds = 6

            let data = try ReplayBackup.encode(
                versionName: "1.0",
                exportedAt: "2026-08-14T10:00:00Z",
                settings: settings.exportPrefs(),
                listening: stats.exportAll()
            )
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(text.contains("drive-refresh-secret-token"))
            XCTAssertFalse(text.contains("google_drive_token"))
            XCTAssertFalse(text.contains("lastfm-secret"))
            XCTAssertFalse(text.contains("discord-secret"))
        }
    }
}
