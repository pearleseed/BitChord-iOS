import BitChordCore
import Foundation

extension DriveBackupCoordinator {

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
        await clearPeersOnDisconnect()
        await auth.revoke(account: account)
    }

    func clearPeersOnDisconnect() async {
        if let attachedEngine {
            await attachedEngine.clearPeers()
        }
        onDisconnectPeersClear?()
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
        applyListening: (@MainActor ([ReplayStoredBucket]) throws -> Void)? = nil,
        applySettings: (@MainActor ([String: SettingValue]) throws -> Void)? = nil
    ) async -> DriveBackupResult? {
        guard BackupRestorePolicy.mayReplace(validated: true, confirmed: confirmed) else {
            return nil
        }
        guard !isRunning else { return nil }
        isRunning = true
        progress = .running(.preparing)

        do {
            let hasSynced = await (hasSyncedLocalHistory?() ?? false)
            let keepLocal = settings.identity.deviceId == nil || !hasSynced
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
                if let attachedEngine {
                    await attachedEngine.clearSynced()
                }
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

    // MARK: - Token & listing helpers

    private func listRemoteDevices(token: String) async throws -> [RemoteDevice] {
        let listing = DriveListing(files: try await api.listAll(accessToken: token))
        return try await listing.remoteDevices(api: api, token: token)
    }

    private func performDefaultRemove(token: String, device: RemoteDevice) async throws {
        let listing = DriveListing(files: try await api.listAll(accessToken: token))
        for file in listing.filesForRemoval(deviceId: device.deviceId) {
            try await api.delete(accessToken: token, id: file.id)
        }
    }

    func withToken<T>(_ block: (String) async throws -> T) async throws -> T {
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
}
