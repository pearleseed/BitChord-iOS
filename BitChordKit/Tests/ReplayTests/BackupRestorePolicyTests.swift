import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import Replay

@Suite("Backup Restore Policy")
struct BackupRestorePolicyTests {
    @Test(
        "mayReplace requires both validation and confirmation",
        arguments: [
            (true, false, false),
            (false, true, false),
            (false, false, false),
            (true, true, true)
        ]
    )
    func mayReplaceMatrix(validated: Bool, confirmed: Bool, expected: Bool) {
        #expect(BackupRestorePolicy.mayReplace(validated: validated, confirmed: confirmed) == expected)
    }

    @Test(
        "Corrupt or unsupported archives fail restore without mutating local state",
        arguments: [
            Data("not json at all".utf8),
            Data("{}".utf8),
            Data(#"{"app":"otherapp","version":1,"versionName":"1.0"}"#.utf8),
            Data(#"{"app":"bitchord","version":99,"versionName":"9.9","exportedAt":"2026-08-14T10:00:00Z"}"#.utf8),
            Data([0x1f, 0x8b, 0x08, 0x00, 0xff, 0xff])
        ]
    )
    @MainActor
    func corruptArchiveCannotReplaceLocalState(payload: Data) throws {
        let dir = try TemporaryDirectory(prefix: "BackupPolicyCorrupt")
        defer { dir.remove() }
        let ephemeral = EphemeralDefaults(prefix: "BackupPolicyCorrupt")
        defer { ephemeral.removeAll() }

        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir.url), calendar: replayUTCCalendar())
        try stats.importAll([
            ReplayStoredBucket(
                month: "2026-08",
                tracks: [ReplayTrackEntry(id: "t1", title: "Original", artist: "Artist", ms: 60_000, plays: 1)],
                days: [1: 60_000]
            )
        ])

        let settings = AppSettings(defaults: ephemeral.defaults, credentials: InMemoryCredentialStore())
        settings.crossfadeSeconds = 5
        settings.themeMode = .light
        let beforeExport = try ReplayBackup.encode(
            versionName: "1.0",
            exportedAt: "2026-08-14T10:00:00Z",
            settings: settings.exportPrefs(),
            listening: stats.exportAll()
        )
        let beforeStats = try stats.exportAll()
        let beforePrefs = settings.exportPrefs()

        #expect(throws: Error.self) {
            try BackupRestorePolicy.restoreManualBackup(
                from: payload,
                stats: stats,
                settings: settings,
                applyListening: { _ in Issue.record("applyListening should not run for invalid archive") },
                applySettings: { _ in Issue.record("applySettings should not run for invalid archive") }
            )
        }

        #expect(try stats.exportAll() == beforeStats)
        #expect(settings.exportPrefs() == beforePrefs)
        #expect(settings.crossfadeSeconds == 5)
        #expect(settings.themeMode == .light)
        #expect(!beforeExport.isEmpty)
        #expect(beforePrefs["crossfade_seconds"] == .int(5))
    }

    @Test("Cancelled manual restore leaves exported contents identical")
    @MainActor
    func cancelledManualRestoreLeavesExportedContentsIdentical() throws {
        let dir = try TemporaryDirectory(prefix: "BackupPolicyCancel")
        defer { dir.remove() }
        let ephemeral = EphemeralDefaults(prefix: "BackupPolicyCancel")
        defer { ephemeral.removeAll() }

        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir.url), calendar: replayUTCCalendar())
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

        let settings = AppSettings(defaults: ephemeral.defaults, credentials: InMemoryCredentialStore())
        settings.crossfadeSeconds = 3
        settings.themeMode = .light

        let before = try ReplayBackup.encode(
            versionName: "1.0",
            exportedAt: "2026-08-14T10:00:00Z",
            settings: settings.exportPrefs(),
            listening: stats.exportAll()
        )

        #expect(throws: BackupRestoreError.notConfirmed) {
            try BackupRestorePolicy.restoreManualBackup(
                from: incoming, confirmed: false, stats: stats, settings: settings)
        }

        let after = try ReplayBackup.encode(
            versionName: "1.0",
            exportedAt: "2026-08-14T10:00:00Z",
            settings: settings.exportPrefs(),
            listening: stats.exportAll()
        )
        #expect(after == before)
        #expect(settings.crossfadeSeconds == 3)
        #expect(settings.themeMode == .light)
        #expect(try stats.exportAll().map(\.month) == ["2026-08"])
    }

    private struct SeededState {
        let stats: ReplayListeningStats
        let ephemeral: EphemeralDefaults
        let settings: AppSettings
        let incoming: Data
    }

    @MainActor
    private func seedStatsAndSettings(in dir: URL) throws -> SeededState {
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir), calendar: replayUTCCalendar())
        try stats.importAll([
            ReplayStoredBucket(
                month: "2026-08",
                tracks: [ReplayTrackEntry(id: "orig", title: "Keep Me", artist: "Band", ms: 120_000, plays: 3)],
                days: [2: 120_000]
            )
        ])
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
        let ephemeral = EphemeralDefaults(prefix: "BackupPolicyRollback")
        let settings = AppSettings(defaults: ephemeral.defaults, credentials: InMemoryCredentialStore())
        settings.crossfadeSeconds = 4
        settings.themeMode = .light
        return SeededState(stats: stats, ephemeral: ephemeral, settings: settings, incoming: incoming)
    }

    @Test("Staged rollback recovers stats and settings when apply fails mid-way")
    @MainActor
    func stagedRollbackRecoversStatsAndSettingsWhenApplyFailsMidWay() throws {
        enum SimulatedFailure: Error, Equatable { case diskFull }

        let dir = try TemporaryDirectory(prefix: "BackupPolicyRollback")
        defer { dir.remove() }
        let seeded = try seedStatsAndSettings(in: dir.url)
        defer { seeded.ephemeral.removeAll() }
        let stats = seeded.stats
        let settings = seeded.settings
        let incoming = seeded.incoming

        #expect(throws: SimulatedFailure.diskFull) {
            try BackupRestorePolicy.restoreManualBackup(
                from: incoming,
                confirmed: true,
                stats: stats,
                settings: settings,
                applySettings: { _ in throw SimulatedFailure.diskFull }
            )
        }
        #expect(try stats.exportAll().map(\.month) == ["2026-08"])
        #expect(try stats.exportAll().first?.tracks.first?.id == "orig")
        #expect(settings.crossfadeSeconds == 4 && settings.themeMode == .light)

        #expect(throws: SimulatedFailure.diskFull) {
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
        }
        #expect(try stats.exportAll().map(\.month) == ["2026-08"])
        #expect(try stats.exportAll().first?.tracks.first?.id == "orig")
        #expect(settings.crossfadeSeconds == 4 && settings.themeMode == .light)
    }

    @Test("Manual backup excludes all credential keys including Google Drive token")
    @MainActor
    func manualBackupExcludesAllCredentialKeysIncludingGoogleDriveToken() throws {
        let dir = try TemporaryDirectory(prefix: "BackupPolicyCreds")
        defer { dir.remove() }
        let ephemeral = EphemeralDefaults(prefix: "BackupPolicyCreds")
        defer { ephemeral.removeAll() }

        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir.url), calendar: replayUTCCalendar())
        let settings = AppSettings(defaults: ephemeral.defaults, credentials: InMemoryCredentialStore())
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
        #expect(!text.contains("drive-refresh-secret-token"))
        #expect(!text.contains("google_drive_token"))
        #expect(!text.contains("lastfm-secret"))
        #expect(!text.contains("discord-secret"))
    }

    @Test("Oversized backup import is rejected before decode or mutation")
    @MainActor
    func oversizedBackupImportIsRejectedBeforeDecodeOrMutation() throws {
        try BackupRestorePolicy.validateImportSize(BackupRestorePolicy.maximumImportBytes)
        let overLimit = BackupRestorePolicy.maximumImportBytes + 1
        let oversized = Data(repeating: 0x7b, count: overLimit)
        let dir = try TemporaryDirectory(prefix: "BackupPolicySize")
        defer { dir.remove() }
        let ephemeral = EphemeralDefaults(prefix: "BackupPolicySize")
        defer { ephemeral.removeAll() }

        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir.url), calendar: replayUTCCalendar())
        let settings = AppSettings(defaults: ephemeral.defaults, credentials: InMemoryCredentialStore())
        #expect(
            throws: BackupRestoreError.fileTooLarge(bytes: overLimit, limit: BackupRestorePolicy.maximumImportBytes)
        ) {
            try BackupRestorePolicy.restoreManualBackup(from: oversized, stats: stats, settings: settings)
        }
    }
}
