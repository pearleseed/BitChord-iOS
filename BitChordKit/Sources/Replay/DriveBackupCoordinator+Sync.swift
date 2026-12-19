import BitChordCore
import Foundation

extension DriveBackupCoordinator {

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
                    await clearPeersOnDisconnect()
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
                await clearPeersOnDisconnect()
                return .needsSignIn
            }
            return .busy
        } catch is DriveNeedsSignInError {
            if settings.account == nil {
                await clearPeersOnDisconnect()
            }
            return .needsSignIn
        } catch {
            guard settings.account != nil, accountGeneration == startedAccountGeneration else {
                if settings.account == nil {
                    await clearPeersOnDisconnect()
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
            !settings.needsSignIn,
            !settings.needsDevice,
            let intervalMillis = settings.frequency.intervalMillis
        else { return false }
        let currentMs = millis(for: now ?? clock())
        return currentMs - settings.lastSyncAt >= intervalMillis / 2
    }

    public func shouldRunInBackground(isMetered: Bool, now: Date? = nil) -> Bool {
        guard settings.overCellular || !isMetered else { return false }
        return scheduledRunDue(now: now)
    }

    /// Whether a foreground pull is due (`lastPullAt` absent or older than 12 hours).
    public func foregroundCatchUpDue(now: Date? = nil) -> Bool {
        guard settings.account != nil, !settings.needsSignIn, !settings.needsDevice else { return false }
        let currentMs = millis(for: now ?? clock())
        return settings.lastPullAt <= 0 || currentMs - settings.lastPullAt >= Self.foregroundCatchUpMillis
    }

    public func nextScheduledDate(from now: Date? = nil) -> Date? {
        guard settings.account != nil,
            !settings.needsSignIn,
            !settings.needsDevice,
            let intervalMillis = settings.frequency.intervalMillis
        else { return nil }
        let halfInterval = TimeInterval(intervalMillis / 2) / 1_000
        let current = now ?? clock()
        let dueAt =
            settings.lastSyncAt > 0
            ? Date(timeIntervalSince1970: TimeInterval(settings.lastSyncAt) / 1_000 + halfInterval)
            : current
        return max(current, dueAt)
    }

    // MARK: - Off-MainActor Single-Device Sync & Restore Workers

    func performSingleDeviceSync(token: String, push: Bool) async throws -> DriveSyncReport {
        guard settings.identity.deviceId != nil else {
            throw DriveAPIError.deviceMissing
        }
        let me = settings.identity
        let exportedSettings = push ? appSettings.exportPrefs() : [:]
        let resolvedDeviceName = me.deviceName.isEmpty ? defaultDeviceName() : me.deviceName
        let updatedAt = currentMillis()
        let versionName = self.versionName
        let api = self.api
        let stats = self.stats
        let onStep: @Sendable (DriveSyncStep) -> Void = { [weak self] step in
            Task { @MainActor [weak self] in
                self?.progress = .running(step)
            }
        }
        return try await Self.executeSingleDeviceSyncOffMain(
            api: api,
            stats: stats,
            token: token,
            identity: me,
            push: push,
            deviceName: resolvedDeviceName,
            updatedAt: updatedAt,
            versionName: versionName,
            exportedSettings: exportedSettings,
            onStep: onStep
        )
    }

    nonisolated private static func executeSingleDeviceSyncOffMain(
        api: any DriveAPIClient,
        stats: ReplayListeningStats,
        token: String,
        identity: DeviceIdentity,
        push: Bool,
        deviceName: String,
        updatedAt: Int64,
        versionName: String,
        exportedSettings: [String: SettingValue],
        onStep: @escaping @Sendable (DriveSyncStep) -> Void
    ) async throws -> DriveSyncReport {
        var me = identity
        guard let deviceId = me.deviceId else {
            throw DriveAPIError.deviceMissing
        }
        var listing = DriveListing(files: try await api.listAll(accessToken: token))
        var uploaded = 0

        if push {
            let (ownBuckets, removed) = try stats.pushSnapshot()
            let remoteOwn = listing.months[deviceId] ?? [:]
            let expired = ReplaySyncPlanner.expired(local: Set(ownBuckets.map(\.month)), remote: Set(remoteOwn.keys))
            var hashes: [String: String] = [:]
            if let file = listing.manifests[deviceId] {
                let bytes = try await api.download(accessToken: token, id: file.id)
                let previous = try DriveBackupWire.decodeManifest(bytes, expectedDeviceId: deviceId)
                hashes = ReplaySyncPlanner.retained(previous: previous.months, removed: removed, expired: expired)
            }

            for (index, bucket) in ownBuckets.enumerated() {
                try Task.checkCancellation()
                onStep(.uploading(done: index, total: ownBuckets.count))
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

            onStep(.uploading(done: ownBuckets.count, total: ownBuckets.count))
            let manifest = DeviceManifest(
                schema: DeviceManifest.currentSchema,
                deviceId: deviceId,
                name: deviceName,
                ownerInstall: me.installId,
                updatedAt: updatedAt,
                versionName: versionName,
                months: hashes,
                settings: exportedSettings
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
            for month in expired {
                try Task.checkCancellation()
                if let file = remoteOwn[month] {
                    try await api.delete(accessToken: token, id: file.id)
                }
            }
            listing = DriveListing(files: try await api.listAll(accessToken: token))
        }

        let devices = try await listing.remoteDevices(api: api, token: token)
        return DriveSyncReport(identity: me, uploaded: uploaded, downloaded: 0, devices: devices)
    }

    func performDefaultRestore(
        token: String,
        device: RemoteDevice,
        confirmed: Bool,
        applyListening: (@MainActor ([ReplayStoredBucket]) throws -> Void)?,
        applySettings: (@MainActor ([String: SettingValue]) throws -> Void)?
    ) async throws -> (identity: DeviceIdentity, summary: ReplayBackupFile.Summary) {
        let onStep: @Sendable (DriveSyncStep) -> Void = { [weak self] step in
            Task { @MainActor [weak self] in
                self?.progress = .running(step)
            }
        }
        let downloaded = try await Self.downloadAndDecodeRestoreOffMain(
            api: api,
            token: token,
            deviceId: device.deviceId,
            onStep: onStep
        )

        progress = .running(.restoring)
        try await BackupRestorePolicy.restoreOffMain(
            confirmed: confirmed,
            listening: downloaded.buckets,
            settingsValues: downloaded.manifest.settings,
            stats: stats,
            settings: appSettings,
            reloadSearchHistory: reloadSearchHistory,
            applyListening: applyListening,
            applySettings: applySettings
        )

        var adopted = settings.identity
        adopted.deviceId = device.deviceId
        adopted.deviceName = downloaded.manifest.name.isEmpty ? device.name : downloaded.manifest.name
        adopted.adoptedManifestAt = downloaded.manifestModifiedAt

        let summary = ReplayBackupFile.Summary(
            months: downloaded.buckets.count,
            settings: downloaded.manifest.settings.count,
            from: downloaded.manifest.versionName,
            at: String(downloaded.manifest.updatedAt)
        )
        return (adopted, summary)
    }

    nonisolated private static func downloadAndDecodeRestoreOffMain(
        api: any DriveAPIClient,
        token: String,
        deviceId: String,
        onStep: @escaping @Sendable (DriveSyncStep) -> Void
    ) async throws -> (manifest: DeviceManifest, manifestModifiedAt: String?, buckets: [ReplayStoredBucket]) {
        let listing = DriveListing(files: try await api.listAll(accessToken: token))
        guard let manifestFile = listing.manifests[deviceId] else {
            throw DriveAPIError.deviceMissing
        }
        let manifestData = try await api.download(accessToken: token, id: manifestFile.id)
        let manifest = try DriveBackupWire.decodeManifest(manifestData, expectedDeviceId: deviceId)
        let monthFiles = listing.months[deviceId] ?? [:]
        let months = manifest.months.keys.sorted()

        var decodedBuckets: [ReplayStoredBucket] = []
        decodedBuckets.reserveCapacity(months.count)
        for (index, month) in months.enumerated() {
            try Task.checkCancellation()
            onStep(.downloading(device: manifest.name, done: index, total: months.count))
            guard let file = monthFiles[month] else {
                throw DriveAPIError.corruptArchive
            }
            let compressed = try await api.download(accessToken: token, id: file.id, expectedBytes: file.sizeBytes)
            let bucket = try DriveBackupWire.decodeBucket(compressed, expectedHash: manifest.months[month])
            guard bucket.month == month else {
                throw DriveAPIError.corruptArchive
            }
            decodedBuckets.append(bucket)
        }
        return (manifest, manifestFile.modifiedAt, decodedBuckets)
    }
}
