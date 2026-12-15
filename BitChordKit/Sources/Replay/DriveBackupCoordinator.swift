import BitChordCore
import Foundation
import Observation

/// Coordinates Google Drive backup state, authorization, device selection, scheduling, rollback-safe
/// restore, and sync execution.
///
/// Drive preferences live in a dedicated `UserDefaults` suite separate from `AppSettings` (matching
/// Android's `bitchord_drive_backup`), so restoring `AppSettings` never signs out Drive, changes
/// this device's identity, or resets its schedule.
///
/// Exposes clean `syncHandler`, `restoreHandler`, `removeDeviceHandler`, `onDisconnectPeersClear`,
/// `onOwnDeviceRemovedClearSynced`, and `hasSyncedLocalHistory` hooks so Task T46 plugs multi-device
/// `PeerListeningStore` + `ReplaySyncEngine` directly into the coordinator without replacing it.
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

    public private(set) var settings: DriveBackupSettings
    public private(set) var progress: DriveBackupProgress = .idle
    public private(set) var devices: DriveDevicesState = .unknown
    public private(set) var result: DriveBackupResult?
    public var isAvailable: Bool { auth.isAvailable }

    // MARK: - T46 Extension Hooks

    @ObservationIgnored public var syncHandler: SyncHandler?
    @ObservationIgnored public var restoreHandler: RestoreHandler?
    @ObservationIgnored public var removeDeviceHandler: RemoveDeviceHandler?
    @ObservationIgnored public var onDisconnectPeersClear: (@MainActor () -> Void)?
    @ObservationIgnored public var onOwnDeviceRemovedClearSynced: (@MainActor () -> Void)?
    @ObservationIgnored public var hasSyncedLocalHistory: (@MainActor () -> Bool)?
    @ObservationIgnored public var onStateChanged: (@MainActor () -> Void)?

    // MARK: - Dependencies

    @ObservationIgnored private let api: any DriveAPIClient
    @ObservationIgnored private let auth: any DriveAuthProviding
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let stats: ReplayListeningStats
    @ObservationIgnored private let appSettings: AppSettings
    @ObservationIgnored private let reloadSearchHistory: () -> Void
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let deviceNameProvider: () -> String
    @ObservationIgnored private let versionName: String
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var devicesGeneration: UInt64 = 0
    @ObservationIgnored private var accountGeneration: UInt64 = 0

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
        reloadSearchHistory: @escaping () -> Void = {},
        clock: @escaping () -> Date = { Date() },
        deviceNameProvider: @escaping () -> String = { "iPhone" },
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
        onDisconnectPeersClear = {
            engine.clearPeers()
        }
        onOwnDeviceRemovedClearSynced = {
            engine.clearSynced()
        }
        hasSyncedLocalHistory = {
            engine.hasSynced()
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

    // MARK: - Account

    public func beginSignIn() async throws -> DriveAuthOutcome {
        guard auth.isAvailable else {
            throw GoogleDriveOAuthError.oauthNotConfigured
        }
        return try await auth.authorize(accountHint: settings.account)
    }

    /// Invalidates a cached access token in the underlying auth provider (for example after a 401
    /// on `/about` during sign-in) so the next `beginSignIn()` refreshes or requests consent.
    public func clearCachedToken(_ token: String) async {
        await auth.clearToken(token)
    }

    /// Records the connected account after obtaining an access token, refreshes remote devices, and
    /// automatically creates this device's first partition when Drive is still empty.
    public func completeSignIn(accessToken: String, autoSyncFirstDevice: Bool = true) async throws {
        let profile = try await api.profile(accessToken: accessToken)
        guard let email = profile.email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty else {
            throw DriveAPIError.invalidResponse
        }
        accountGeneration &+= 1
        updateSettings { current in
            current.account = email
            current.accountName = profile.name
            if current.needsSignIn {
                current.lastError = nil
            }
            current.needsSignIn = false
        }
        await refreshDevices()
        if settings.needsDevice, case .loaded(let list) = devices, list.isEmpty {
            await chooseNewDevice(syncImmediately: autoSyncFirstDevice)
        }
    }

    /// Forgets the Drive account and revokes the grant best-effort. Leaves all files in Drive intact.
    public func disconnect() async {
        guard let account = settings.account else { return }
        accountGeneration &+= 1
        devicesGeneration &+= 1
        updateSettings { current in
            current = DriveBackupSettings(
                frequency: current.frequency,
                overCellular: current.overCellular,
                identity: current.identity
            )
        }
        devices = .unknown
        result = nil
        onDisconnectPeersClear?()
        await auth.revoke(account: account)
    }

    // MARK: - Devices

    public func refreshDevices() async {
        guard settings.account != nil else {
            devicesGeneration &+= 1
            devices = .unknown
            return
        }
        devicesGeneration &+= 1
        let generation = devicesGeneration
        let previous = devices
        devices = .checking
        do {
            let list = try await withToken { token in
                try await self.listRemoteDevices(token: token)
            }
            guard generation == devicesGeneration, settings.account != nil else { return }
            devices = .loaded(list)
        } catch is CancellationError {
            if generation == devicesGeneration {
                devices = previous == .checking ? .unknown : previous
            }
            return
        } catch {
            if generation == devicesGeneration {
                devices = .failed(Self.errorMessage(error))
            }
        }
    }

    /// Assigns this phone a new device partition and optionally kicks off its first sync.
    @discardableResult
    public func chooseNewDevice(syncImmediately: Bool = true) async -> DriveRunOutcome? {
        guard settings.identity.deviceId == nil else { return nil }
        let name = settings.identity.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        updateSettings { current in
            current.identity.deviceId = UUID().uuidString
            current.identity.deviceName = name.isEmpty ? self.defaultDeviceName() : name
            current.identity.adoptedManifestAt = nil
        }
        guard syncImmediately else { return nil }
        return await syncNow()
    }

    /// Explicitly restores this device as `device` when `confirmed` is true.
    ///
    /// Guarded by ``BackupRestorePolicy/mayReplace(validated:confirmed:)``: when `confirmed` is
    /// false, returns `nil` without modifying Drive or local data. Downloads and validates the
    /// manifest and every month payload before touching local stores, and uses rollback staging so
    /// a mid-apply error recovers the original `ReplayListeningStats` and `AppSettings`.
    @discardableResult
    public func restore(
        as device: RemoteDevice,
        confirmed: Bool,
        applyListening: (([ReplayStoredBucket]) throws -> Void)? = nil,
        applySettings: (([String: SettingValue]) throws -> Void)? = nil
    ) async -> DriveBackupResult? {
        guard BackupRestorePolicy.mayReplace(validated: true, confirmed: confirmed) else {
            return nil
        }
        guard !isRunning else { return nil }
        isRunning = true
        progress = .running(.preparing)

        do {
            let keepLocal = settings.identity.deviceId == nil || !(hasSyncedLocalHistory?() ?? false)
            let (adoptedIdentity, summary) = try await withToken { token in
                if let restoreHandler = self.restoreHandler, applyListening == nil, applySettings == nil {
                    return try await restoreHandler(token, self.settings.identity, device, keepLocal) {
                        [weak self] step in
                        Task { @MainActor [weak self] in
                            self?.progress = .running(step)
                        }
                    }
                }
                return try await self.performDefaultRestore(
                    token: token,
                    device: device,
                    confirmed: confirmed,
                    applyListening: applyListening,
                    applySettings: applySettings
                )
            }
            updateSettings { current in
                current.identity = adoptedIdentity
                current.forkedTo = nil
                current.lastError = nil
            }
            let outcome = DriveBackupResult.restored(summary: summary, device: device.name)
            result = outcome
            progress = .idle
            isRunning = false
            // Follow-up sync claims ownership of the device partition without overwriting `result`.
            _ = await runSync(push: true)
            return outcome
        } catch is CancellationError {
            progress = .idle
            isRunning = false
            return nil
        } catch is DriveNeedsSignInError {
            progress = .idle
            isRunning = false
            return nil
        } catch {
            let failure = DriveBackupResult.failed(message: Self.errorMessage(error), restoring: true)
            result = failure
            progress = .idle
            isRunning = false
            return failure
        }
    }

    /// Removes `device`'s backup files from Drive. If removing this device's own backup, switches
    /// `frequency` to `.off`, clears `lastSyncAt` / `adoptedManifestAt`, and keeps local Replay intact.
    public func remove(device: RemoteDevice) async {
        guard !isRunning else { return }
        isRunning = true
        let isMine = device.deviceId == settings.identity.deviceId
        defer { isRunning = false }

        do {
            try await withToken { token in
                if let removeDeviceHandler = self.removeDeviceHandler {
                    try await removeDeviceHandler(token, device)
                } else {
                    try await self.performDefaultRemove(token: token, device: device)
                }
            }
            if isMine {
                onOwnDeviceRemovedClearSynced?()
                updateSettings { current in
                    current.frequency = .off
                    current.lastSyncAt = 0
                    current.lastError = nil
                    current.identity.adoptedManifestAt = nil
                }
            }
            await refreshDevices()
        } catch is CancellationError {
            return
        } catch is DriveNeedsSignInError {
            return
        } catch {
            result = .failed(message: Self.errorMessage(error), restoring: false)
        }
    }

    // MARK: - Sync execution

    /// Runs a full push+pull sync and publishes its one-shot UI result.
    @discardableResult
    public func syncNow() async -> DriveRunOutcome {
        let outcome = await runSync(push: true)
        switch outcome {
        case .done(let uploaded, let downloaded):
            result = .synced(uploaded: uploaded, downloaded: downloaded)
        case .failed(let message, _):
            result = .failed(message: message, restoring: false)
        case .busy, .needsSignIn, .notReady:
            result = nil
        }
        return outcome
    }

    /// Runs one sync pass. With `push == false`, only pulls peer listening (used for foreground catch-up).
    @discardableResult
    public func runSync(push: Bool = true) async -> DriveRunOutcome {
        guard settings.account != nil else { return .needsSignIn }
        guard !settings.needsDevice else { return .notReady }
        guard !isRunning else { return .busy }

        let startedAccountGeneration = accountGeneration
        isRunning = true
        progress = .running(.preparing)
        defer {
            progress = .idle
            isRunning = false
        }

        do {
            let report = try await withToken { token in
                if let syncHandler = self.syncHandler {
                    return try await syncHandler(token, self.settings.identity, push) { [weak self] step in
                        Task { @MainActor [weak self] in
                            self?.progress = .running(step)
                        }
                    }
                }
                return try await self.performSingleDeviceSync(token: token, push: push)
            }
            guard settings.account != nil, accountGeneration == startedAccountGeneration else {
                if settings.account == nil {
                    onDisconnectPeersClear?()
                }
                return .needsSignIn
            }
            let nowMs = currentMillis()
            updateSettings { current in
                current.identity = report.identity
                current.lastPullAt = nowMs
                if push { current.lastSyncAt = nowMs }
                current.lastError = nil
                if let forked = report.forkedTo {
                    current.forkedTo = forked
                }
            }
            devicesGeneration &+= 1
            devices = .loaded(report.devices)
            return .done(uploaded: report.uploaded, downloaded: report.downloaded)
        } catch is CancellationError {
            if settings.account == nil {
                onDisconnectPeersClear?()
                return .needsSignIn
            }
            return .busy
        } catch is DriveNeedsSignInError {
            if settings.account == nil {
                onDisconnectPeersClear?()
            }
            return .needsSignIn
        } catch {
            guard settings.account != nil, accountGeneration == startedAccountGeneration else {
                if settings.account == nil {
                    onDisconnectPeersClear?()
                }
                return .needsSignIn
            }
            let message = Self.errorMessage(error)
            updateSettings { $0.lastError = message }
            let retryable: Bool
            if let apiError = error as? DriveAPIError {
                retryable = apiError.isRetryable
            } else if case GoogleDriveOAuthError.networkError = error {
                retryable = true
            } else {
                retryable = false
            }
            return .failed(message: message, retryable: retryable)
        }
    }

    // MARK: - Schedule & cellular rules

    /// Whether a scheduled background sync is due (`elapsed >= period / 2`, matching `DriveBackup.kt`).
    public func scheduledRunDue(now: Date? = nil) -> Bool {
        guard settings.account != nil,
            !settings.needsDevice,
            !settings.needsSignIn,
            settings.frequency != .off
        else { return false }
        let periodMs = Int64(settings.frequency.days) * 86_400_000
        let nowMs = millis(for: now ?? clock())
        return nowMs - settings.lastSyncAt >= periodMs / 2
    }

    /// Whether a background run should execute on the current network condition.
    public func shouldRunInBackground(isMetered: Bool, now: Date? = nil) -> Bool {
        if isMetered && !settings.overCellular {
            return false
        }
        return scheduledRunDue(now: now)
    }

    /// Whether a foreground catch-up pull is due (more than 12 hours since last pull).
    public func foregroundCatchUpDue(now: Date? = nil) -> Bool {
        guard settings.account != nil, !settings.needsDevice, !settings.needsSignIn else {
            return false
        }
        let nowMs = millis(for: now ?? clock())
        return nowMs - settings.lastPullAt >= Self.foregroundCatchUpMillis
    }

    /// Earliest date for the next `BGAppRefreshTask`, or nil when auto sync is off or not ready.
    public func nextScheduledDate(now: Date? = nil) -> Date? {
        guard settings.account != nil,
            !settings.needsDevice,
            !settings.needsSignIn,
            settings.frequency != .off
        else { return nil }
        let current = now ?? clock()
        let interval = TimeInterval(settings.frequency.days) * 86_400 / 2
        if settings.lastSyncAt <= 0 {
            return current.addingTimeInterval(min(interval, 6 * 3_600))
        }
        let target = Date(timeIntervalSince1970: TimeInterval(settings.lastSyncAt) / 1_000).addingTimeInterval(interval)
        return max(target, current.addingTimeInterval(15 * 60))
    }

    // MARK: - T45 Default single-device sync / restore / remove

    private func listRemoteDevices(token: String) async throws -> [RemoteDevice] {
        let listing = DriveListing(files: try await api.listAll(accessToken: token))
        return try await listing.remoteDevices(api: api, token: token)
    }

    private func performSingleDeviceSync(token: String, push: Bool) async throws -> DriveSyncReport {
        var me = settings.identity
        guard let deviceId = me.deviceId else {
            throw DriveAPIError.deviceMissing
        }
        var listing = DriveListing(files: try await api.listAll(accessToken: token))
        var uploaded = 0

        if push {
            let ownBuckets = stats.exportAll().sorted { $0.month < $1.month }
            let remoteOwn = listing.months[deviceId] ?? [:]
            var hashes: [String: String] = [:]

            for (index, bucket) in ownBuckets.enumerated() {
                try Task.checkCancellation()
                progress = .running(.uploading(done: index, total: ownBuckets.count))
                let encoded = try DriveBackupWire.encodeBucket(bucket)
                hashes[bucket.month] = encoded.hash
                _ = try await api.put(
                    accessToken: token,
                    name: DriveBackupWire.monthFileName(deviceId: deviceId, month: bucket.month),
                    data: encoded.compressed,
                    properties: [
                        DriveBackupWire.propertyKind: DriveBackupWire.kindReplay,
                        DriveBackupWire.propertyDeviceId: deviceId,
                        DriveBackupWire.propertyMonth: bucket.month
                    ],
                    existingId: remoteOwn[bucket.month]?.id
                )
                uploaded += 1
            }

            let localMonthSet = Set(hashes.keys)
            for (remoteMonth, file) in remoteOwn where !localMonthSet.contains(remoteMonth) {
                try await api.delete(accessToken: token, id: file.id)
            }

            progress = .running(.uploading(done: ownBuckets.count, total: ownBuckets.count))
            let manifest = DeviceManifest(
                schema: DeviceManifest.currentSchema,
                deviceId: deviceId,
                name: me.deviceName.isEmpty ? defaultDeviceName() : me.deviceName,
                ownerInstall: me.installId,
                updatedAt: currentMillis(),
                versionName: versionName,
                months: hashes,
                settings: appSettings.exportPrefs()
            )
            let manifestBytes = try DriveBackupWire.encodeManifest(manifest)
            let written = try await api.put(
                accessToken: token,
                name: DriveBackupWire.manifestFileName(deviceId: deviceId),
                data: manifestBytes,
                properties: [
                    DriveBackupWire.propertyKind: DriveBackupWire.kindDevice,
                    DriveBackupWire.propertyDeviceId: deviceId
                ],
                existingId: listing.manifests[deviceId]?.id
            )
            me.adoptedManifestAt = written.modifiedAt
            listing = DriveListing(files: try await api.listAll(accessToken: token))
        }

        let devices = try await listing.remoteDevices(api: api, token: token)
        return DriveSyncReport(identity: me, uploaded: uploaded, downloaded: 0, devices: devices)
    }

    private func performDefaultRestore(
        token: String,
        device: RemoteDevice,
        confirmed: Bool,
        applyListening: (([ReplayStoredBucket]) throws -> Void)?,
        applySettings: (([String: SettingValue]) throws -> Void)?
    ) async throws -> (identity: DeviceIdentity, summary: ReplayBackupFile.Summary) {
        let listing = DriveListing(files: try await api.listAll(accessToken: token))
        guard let manifestFile = listing.manifests[device.deviceId] else {
            throw DriveAPIError.deviceMissing
        }
        let manifestData = try await api.download(accessToken: token, id: manifestFile.id)
        let manifest = try DriveBackupWire.decodeManifest(manifestData, expectedDeviceId: device.deviceId)
        let monthFiles = listing.months[device.deviceId] ?? [:]
        let months = manifest.months.keys.filter { monthFiles[$0] != nil }.sorted()

        var decodedBuckets: [ReplayStoredBucket] = []
        decodedBuckets.reserveCapacity(months.count)
        for (index, month) in months.enumerated() {
            try Task.checkCancellation()
            progress = .running(.downloading(device: manifest.name, done: index, total: months.count))
            let file = monthFiles[month]!
            let compressed = try await api.download(accessToken: token, id: file.id, expectedBytes: file.sizeBytes)
            let bucket = try DriveBackupWire.decodeBucket(compressed)
            guard bucket.month == month else {
                throw DriveAPIError.corruptArchive
            }
            decodedBuckets.append(bucket)
        }

        progress = .running(.restoring)
        try BackupRestorePolicy.applyWithRollback(
            validated: true,
            confirmed: confirmed,
            listening: decodedBuckets,
            settingsValues: manifest.settings,
            stats: stats,
            settings: appSettings,
            reloadSearchHistory: reloadSearchHistory,
            applyListening: applyListening,
            applySettings: applySettings
        )

        var adopted = settings.identity
        adopted.deviceId = device.deviceId
        adopted.deviceName = manifest.name.isEmpty ? device.name : manifest.name
        adopted.adoptedManifestAt = manifestFile.modifiedAt

        let summary = ReplayBackupFile.Summary(
            months: decodedBuckets.count,
            settings: manifest.settings.count,
            from: manifest.versionName,
            at: String(manifest.updatedAt)
        )
        return (adopted, summary)
    }

    private func performDefaultRemove(token: String, device: RemoteDevice) async throws {
        let listing = DriveListing(files: try await api.listAll(accessToken: token))
        for file in listing.filesForRemoval(deviceId: device.deviceId) {
            try await api.delete(accessToken: token, id: file.id)
        }
    }

    // MARK: - Token plumbing

    private func withToken<T>(_ block: (String) async throws -> T) async throws -> T {
        let first = try await token()
        do {
            return try await block(first)
        } catch DriveAPIError.unauthorized {
            await auth.clearToken(first)
            let retryToken = try await token()
            return try await block(retryToken)
        }
    }

    private func token() async throws -> String {
        guard let account = settings.account else {
            throw DriveNeedsSignInError()
        }
        switch try await auth.authorize(accountHint: account) {
        case .granted(let accessToken):
            return accessToken
        case .needsConsent:
            if settings.account != nil {
                updateSettings { $0.needsSignIn = true }
            }
            throw DriveNeedsSignInError()
        }
    }

    // MARK: - Persistence

    private func currentMillis() -> Int64 {
        millis(for: clock())
    }

    private func millis(for date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded())
    }

    private func updateSettings(_ mutate: (inout DriveBackupSettings) -> Void) {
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

    private static func errorMessage(_ error: Error) -> String {
        let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return description.isEmpty ? String(describing: type(of: error)) : description
    }
}
