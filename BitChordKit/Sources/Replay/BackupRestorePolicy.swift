import BitChordCore
import Foundation

/// Errors thrown by ``BackupRestorePolicy`` when a restore is declined or cannot be applied.
public enum BackupRestoreError: Error, Hashable, LocalizedError, Sendable {
    case incompleteHistory
    case rollbackFailed
    case notConfirmed
    case notValidated
    case fileTooLarge(bytes: Int, limit: Int)

    public var errorDescription: String? {
        switch self {
        case .incompleteHistory:
            return "Listening history could not be read or saved completely. Please retry."
        case .rollbackFailed:
            return "Listening history recovery failed. The recovery copy was retained on this device."
        case .notConfirmed:
            return "Restore was cancelled before replacing local data"
        case .notValidated:
            return "Backup could not be validated"
        case .fileTooLarge(_, let limit):
            let megabytes = limit / (1024 * 1024)
            return "Backup file exceeds the \(megabytes) MB size limit"
        }
    }
}

/// Guards destructive backup restores behind explicit validation and user confirmation, and stages
/// a rollback copy of local listening history and preferences so mid-restore failures never leave
/// partial or corrupted local state.
public enum BackupRestorePolicy {
    public static let maximumImportBytes = 32 * 1024 * 1024

    public static func validateImportSize(_ byteCount: Int) throws {
        guard byteCount <= maximumImportBytes else {
            throw BackupRestoreError.fileTooLarge(bytes: byteCount, limit: maximumImportBytes)
        }
    }

    /// Returns true only when the backup archive has been validated and the user explicitly
    /// confirmed replacing local state.
    public static func mayReplace(validated: Bool, confirmed: Bool) -> Bool {
        validated && confirmed
    }

    private static func validateListening(_ buckets: [ReplayStoredBucket]) throws {
        var seen = Set<String>()
        for bucket in buckets {
            guard ReplayMonth(key: bucket.month)?.key == bucket.month, seen.insert(bucket.month).inserted else {
                throw BackupRestoreError.notValidated
            }
        }
    }

    /// Validates, confirms, and applies a manual JSON backup with rollback safety.
    ///
    /// Invalid or corrupt payloads throw `ReplayBackupError` before touching local state. If
    /// `confirmed` is false, throws `BackupRestoreError.notConfirmed` without mutating anything.
    /// If applying listening or settings throws mid-way, restores the staged rollback copy first.
    @MainActor
    @discardableResult
    public static func restoreManualBackup(
        from data: Data,
        confirmed: Bool = true,
        stats: ReplayListeningStats,
        settings: AppSettings,
        reloadSearchHistory: (@MainActor () -> Void)? = nil,
        applyListening: (@MainActor ([ReplayStoredBucket]) throws -> Void)? = nil,
        applySettings: (@MainActor ([String: SettingValue]) throws -> Void)? = nil
    ) throws -> ReplayBackupFile.Summary {
        try validateImportSize(data.count)
        let file = try ReplayBackup.decode(data)
        try applyWithRollback(
            validated: true,
            confirmed: confirmed,
            listening: file.listening,
            settingsValues: file.settings,
            stats: stats,
            settings: settings,
            reloadSearchHistory: reloadSearchHistory,
            applyListening: applyListening,
            applySettings: applySettings
        )
        return file.summary
    }

    /// Applies already-validated listening buckets and preference values with a staged rollback
    /// snapshot of local `ReplayListeningStats` and `AppSettings`.
    ///
    /// Keychain credentials and device-local settings (including Google Drive backup state stored
    /// in its dedicated `UserDefaults` suite) are untouched by both apply and rollback.
    @MainActor
    public static func applyWithRollback(
        validated: Bool,
        confirmed: Bool,
        listening: [ReplayStoredBucket],
        settingsValues: [String: SettingValue],
        stats: ReplayListeningStats,
        settings: AppSettings,
        reloadSearchHistory: (@MainActor () -> Void)? = nil,
        applyListening: (@MainActor ([ReplayStoredBucket]) throws -> Void)? = nil,
        applySettings: (@MainActor ([String: SettingValue]) throws -> Void)? = nil
    ) throws {
        guard validated else { throw BackupRestoreError.notValidated }
        guard mayReplace(validated: validated, confirmed: confirmed) else {
            throw BackupRestoreError.notConfirmed
        }

        try validateListening(listening)
        let stagedSettings = settings.exportPrefs()
        do {
            try stats.withRecovery { _ in
                if let applyListening {
                    try applyListening(listening)
                } else {
                    try stats.importAll(listening)
                }
                if let applySettings {
                    try applySettings(settingsValues)
                } else {
                    settings.importPrefs(settingsValues)
                }
            }
        } catch {
            settings.importPrefs(stagedSettings)
            reloadSearchHistory?()
            throw error
        }
        reloadSearchHistory?()
    }

    /// Production imports only need the main actor for the nonthrowing preference update.
    @MainActor
    public static func restoreOffMain(
        confirmed: Bool,
        listening: [ReplayStoredBucket],
        settingsValues: [String: SettingValue],
        stats: ReplayListeningStats,
        settings: AppSettings,
        reloadSearchHistory: (@MainActor () -> Void)? = nil,
        applyListening: (@MainActor ([ReplayStoredBucket]) throws -> Void)? = nil,
        applySettings: (@MainActor ([String: SettingValue]) throws -> Void)? = nil,
        expectedLocal: [ReplayStoredBucket]? = nil
    ) async throws {
        guard confirmed else { throw BackupRestoreError.notConfirmed }
        if applyListening != nil || applySettings != nil {
            try applyWithRollback(
                validated: true, confirmed: true, listening: listening, settingsValues: settingsValues,
                stats: stats, settings: settings, reloadSearchHistory: reloadSearchHistory,
                applyListening: applyListening, applySettings: applySettings
            )
            return
        }
        try await Task.detached(priority: .userInitiated) {
            try validateListening(listening)
            try stats.withRecovery(expectedLocal: expectedLocal) { _ in
                try stats.importAll(listening)
            }
        }.value
        settings.importPrefs(settingsValues)
        reloadSearchHistory?()
    }
}
