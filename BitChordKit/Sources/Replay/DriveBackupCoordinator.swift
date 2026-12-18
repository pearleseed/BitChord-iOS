import BitChordCore
import Foundation
import Observation

/// Coordinates Google Drive backup state, authorization, device selection, scheduling, rollback-safe
/// restore, and sync execution.
///
/// Drive preferences live in a dedicated `UserDefaults` suite separate from `AppSettings` (matching
/// Android's `bitchord_drive_backup`), so restoring `AppSettings` never signs out Drive, changes
/// this device's identity, or resets its schedule.
@MainActor
@Observable
public final class DriveBackupCoordinator {
    /// Dedicated suite name used by the live app (mirrors Android's `bitchord_drive_backup`).
    nonisolated public static let standardSuiteName = "bitchord_drive_backup"

    /// Cheap check for whether a Google Drive account is currently stored in `defaults`, avoiding
    /// eager coordinator / `URLSession` / Replay store creation for unconnected users.
    nonisolated public static func hasStoredAccount(
        defaults: UserDefaults? = UserDefaults(suiteName: standardSuiteName)
    ) -> Bool {
        guard let account = defaults?.string(forKey: PrefKey.account) else { return false }
        return !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// How stale other devices' listening may be before a foreground catch-up pull runs (12 h).
    public static let foregroundCatchUpMillis: Int64 = 12 * 3_600 * 1_000

    public typealias SyncHandler =
        @MainActor (
            _ token: String,
            _ identity: DeviceIdentity,
            _ push: Bool,
            _ onStep: @escaping @Sendable (DriveSyncStep) -> Void
        ) async throws -> DriveSyncReport

    public typealias RestoreHandler =
        @MainActor (
            _ token: String,
            _ identity: DeviceIdentity,
            _ device: RemoteDevice,
            _ keepLocal: Bool,
            _ onStep: @escaping @Sendable (DriveSyncStep) -> Void
        ) async throws -> (identity: DeviceIdentity, summary: ReplayBackupFile.Summary)

    public typealias RemoveDeviceHandler =
        @MainActor (
            _ token: String,
            _ device: RemoteDevice
        ) async throws -> Void

    // MARK: - Observable state

    public internal(set) var settings: DriveBackupSettings
    public internal(set) var progress: DriveBackupProgress = .idle
    public internal(set) var devices: DriveDevicesState = .unknown
    public internal(set) var result: DriveBackupResult?
    public var isAvailable: Bool { auth.isAvailable }

    // MARK: - Extension Hooks

    @ObservationIgnored public var syncHandler: SyncHandler?
    @ObservationIgnored public var restoreHandler: RestoreHandler?
    @ObservationIgnored public var removeDeviceHandler: RemoveDeviceHandler?
    @ObservationIgnored public var onDisconnectPeersClear: (@MainActor () -> Void)?
    @ObservationIgnored public var onOwnDeviceRemovedClearSynced: (@MainActor () -> Void)?
    @ObservationIgnored public var hasSyncedLocalHistory: (@Sendable () async -> Bool)?
    @ObservationIgnored public var onStateChanged: (@MainActor () -> Void)?
    @ObservationIgnored private(set) weak var attachedEngine: ReplaySyncEngine?

    // MARK: - Dependencies

    @ObservationIgnored let api: any DriveAPIClient
    @ObservationIgnored let auth: any DriveAuthProviding
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let stats: ReplayListeningStats
    @ObservationIgnored let appSettings: AppSettings
    @ObservationIgnored let reloadSearchHistory: @MainActor @Sendable () -> Void
    @ObservationIgnored let clock: @MainActor @Sendable () -> Date
    @ObservationIgnored let deviceNameProvider: @MainActor @Sendable () -> String
    @ObservationIgnored let versionName: String
    @ObservationIgnored var isRunning = false
    @ObservationIgnored var devicesGeneration: UInt64 = 0
    @ObservationIgnored var accountGeneration: UInt64 = 0

    // MARK: - Keys (verbatim from DriveBackup.kt)

    private enum PrefKey {
        static let account = "account"
        static let accountName = "account_name"
        static let frequency = "frequency"
        static let overCellular = "over_cellular"
        static let lastSyncAt = "last_sync_at"
        static let lastPullAt = "last_pull_at"
        static let lastError = "last_error"
        static let needsSignIn = "needs_sign_in"
        static let installId = "install_id"
        static let deviceId = "device_id"
        static let deviceName = "device_name"
        static let adoptedManifestAt = "adopted_manifest_at"
        static let forkedTo = "forked_to"
    }

    public init(
        api: any DriveAPIClient,
        auth: any DriveAuthProviding,
        defaults: UserDefaults,
        stats: ReplayListeningStats,
        appSettings: AppSettings,
        peers: PeerListeningStore? = nil,
        syncedDirectory: URL? = nil,
        reloadSearchHistory: @escaping @MainActor @Sendable () -> Void = {},
        clock: @escaping @MainActor @Sendable () -> Date = { Date() },
        deviceNameProvider: @escaping @MainActor @Sendable () -> String = { "iPhone" },
        versionName: String = "1.0"
    ) {
        self.api = api
        self.auth = auth
        self.defaults = defaults
        self.stats = stats
        self.appSettings = appSettings
        self.reloadSearchHistory = reloadSearchHistory
        self.clock = clock
        self.deviceNameProvider = deviceNameProvider
        self.versionName = versionName
        self.settings = Self.readSettings(from: defaults)
        if self.settings.identity.installId.isEmpty {
            updateSettings { current in
                current.identity.installId = UUID().uuidString
            }
        }
        if let peers {
            let engine = ReplaySyncEngine(
                api: api,
                stats: stats,
                peers: peers,
                appSettings: appSettings,
                syncedDirectory: syncedDirectory ?? ReplaySyncEngine.standardSyncedDirectory(),
                reloadSearchHistory: reloadSearchHistory,
                clock: clock,
                deviceNameProvider: deviceNameProvider,
                versionName: versionName
            )
            attachSyncEngine(engine)
        }
    }

    /// Wires a multi-device ``ReplaySyncEngine`` into this coordinator's sync, restore, remove,
    /// disconnect, and synced-snapshot hooks.
    public func attachSyncEngine(_ engine: ReplaySyncEngine) {
        attachedEngine = engine
        syncHandler = { [weak self] token, identity, push, onStep in
            try await engine.sync(
                token: token,
                identity: identity,
                push: push,
                onStep: onStep,
                onFork: { forkedIdentity, forkedName in
                    // Persist immediately after local stats are shrunk to the unsynced delta so
                    // any subsequent upload failure or 401 retry never triggers a second fork.
                    guard let self, self.settings.account != nil else { return }
                    self.updateSettings { current in
                        current.identity = forkedIdentity
                        current.forkedTo = forkedName
                    }
                }
            )
        }
        restoreHandler = { token, identity, device, keepLocal, onStep in
            try await engine.restoreAs(
                token: token,
                identity: identity,
                device: device,
                keepLocal: keepLocal,
                confirmed: true,
                onStep: onStep
            )
        }
        removeDeviceHandler = { token, device in
            try await engine.remove(token: token, device: device)
        }
        onDisconnectPeersClear = nil
        onOwnDeviceRemovedClearSynced = nil
        hasSyncedLocalHistory = {
            await engine.hasSynced()
        }
    }

    public func defaultDeviceName() -> String {
        let name = deviceNameProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "iPhone" : String(name.prefix(60))
    }

    // MARK: - Settings mutations

    public func setFrequency(_ frequency: BackupFrequency) {
        updateSettings { $0.frequency = frequency }
    }

    public func setOverCellular(_ enabled: Bool) {
        updateSettings { $0.overCellular = enabled }
    }

    /// Renames this device (trimmed and capped at 60 characters); ignored when blank.
    public func rename(_ name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !trimmed.isEmpty else { return }
        updateSettings { $0.identity.deviceName = trimmed }
    }

    public func clearResult() {
        result = nil
    }

    public func dismissForkNotice() {
        updateSettings { $0.forkedTo = nil }
    }

    // MARK: - Persistence helpers

    func currentMillis() -> Int64 {
        millis(for: clock())
    }

    func millis(for date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }

    func updateSettings(_ mutate: (inout DriveBackupSettings) -> Void) {
        var next = settings
        mutate(&next)
        settings = next
        Self.writeSettings(next, to: defaults)
        onStateChanged?()
    }

    private static func readSettings(from defaults: UserDefaults) -> DriveBackupSettings {
        let frequency = defaults.string(forKey: PrefKey.frequency).flatMap(BackupFrequency.init(rawValue:)) ?? .daily
        let lastSync = (defaults.object(forKey: PrefKey.lastSyncAt) as? NSNumber)?.int64Value ?? 0
        let lastPull = (defaults.object(forKey: PrefKey.lastPullAt) as? NSNumber)?.int64Value ?? 0
        return DriveBackupSettings(
            account: defaults.string(forKey: PrefKey.account),
            accountName: defaults.string(forKey: PrefKey.accountName),
            frequency: frequency,
            overCellular: defaults.bool(forKey: PrefKey.overCellular),
            lastSyncAt: lastSync,
            lastPullAt: lastPull,
            lastError: defaults.string(forKey: PrefKey.lastError),
            needsSignIn: defaults.bool(forKey: PrefKey.needsSignIn),
            identity: DeviceIdentity(
                installId: defaults.string(forKey: PrefKey.installId) ?? "",
                deviceId: defaults.string(forKey: PrefKey.deviceId),
                deviceName: defaults.string(forKey: PrefKey.deviceName) ?? "",
                adoptedManifestAt: defaults.string(forKey: PrefKey.adoptedManifestAt)
            ),
            forkedTo: defaults.string(forKey: PrefKey.forkedTo)
        )
    }

    private static func writeSettings(_ settings: DriveBackupSettings, to defaults: UserDefaults) {
        defaults.set(settings.account, forKey: PrefKey.account)
        defaults.set(settings.accountName, forKey: PrefKey.accountName)
        defaults.set(settings.frequency.rawValue, forKey: PrefKey.frequency)
        defaults.set(settings.overCellular, forKey: PrefKey.overCellular)
        defaults.set(settings.lastSyncAt, forKey: PrefKey.lastSyncAt)
        defaults.set(settings.lastPullAt, forKey: PrefKey.lastPullAt)
        defaults.set(settings.lastError, forKey: PrefKey.lastError)
        defaults.set(settings.needsSignIn, forKey: PrefKey.needsSignIn)
        defaults.set(settings.identity.installId, forKey: PrefKey.installId)
        defaults.set(settings.identity.deviceId, forKey: PrefKey.deviceId)
        defaults.set(settings.identity.deviceName, forKey: PrefKey.deviceName)
        defaults.set(settings.identity.adoptedManifestAt, forKey: PrefKey.adoptedManifestAt)
        defaults.set(settings.forkedTo, forKey: PrefKey.forkedTo)
    }

    static func errorMessage(_ error: Error) -> String {
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? String(describing: type(of: error)) : description
    }
}
