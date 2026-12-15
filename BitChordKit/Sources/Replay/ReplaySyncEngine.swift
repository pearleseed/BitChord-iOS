import BitChordCore
import Foundation

// Ports data/backup/ReplaySync.kt: SyncPlanner and ReplaySync multi-device partition sync engine.

/// Pure sync planning logic with no I/O, porting `SyncPlanner` from `ReplaySync.kt`.
public enum ReplaySyncPlanner {
    public struct PushPlan: Hashable, Sendable {
        public var upload: [String]
        public var delete: [String]

        public init(upload: [String], delete: [String]) {
            self.upload = upload
            self.delete = delete
        }
    }

    public struct PullPlan: Hashable, Sendable {
        public var download: [String]
        public var drop: [String]

        public init(download: [String], drop: [String]) {
            self.download = download
            self.drop = drop
        }
    }

    /// Months of this device to upload (changed since last uploaded, or missing from Drive) and
    /// remote months to delete (pruned locally, still present in Drive).
    public static func push(
        local: [String: String],
        synced: [String: String],
        remote: Set<String>
    ) -> PushPlan {
        let upload =
            local
            .filter { month, hash in synced[month] != hash || !remote.contains(month) }
            .keys
            .sorted()
        let delete = remote.subtracting(local.keys).sorted()
        return PushPlan(upload: upload, delete: delete)
    }

    /// One peer device's months to fetch (listed in its manifest, present in Drive, and changed
    /// since the copy held locally) and months to drop (held locally but no longer listed/present).
    public static func pull(
        listed: Set<String>,
        remoteMd5: [String: String?],
        held: [String: String]
    ) -> PullPlan {
        let available = listed.filter { remoteMd5.keys.contains($0) }
        let download =
            available
            .filter { month in
                guard let heldMd5 = held[month] else { return true }
                return Optional(heldMd5) != (remoteMd5[month] ?? nil)
            }
            .sorted()
        let drop = Set(held.keys).subtracting(available).sorted()
        return PullPlan(download: download, drop: drop)
    }

    /// Whether another install has restored as this device since this install created or adopted it.
    public static func supersededBy(
        identity: DeviceIdentity,
        manifest: DeviceManifest?,
        manifestAt: String?
    ) -> Bool {
        guard let manifest, !manifest.ownerInstall.isEmpty else { return false }
        return manifest.ownerInstall != identity.installId && manifestAt != identity.adoptedManifestAt
    }
}

/// Multi-device Google Drive Replay sync engine, porting `ReplaySync.kt`.
///
/// Each device owns and writes only its own partition (`replay-<deviceId>-<month>.json.gz` +
/// `device-<deviceId>.json.gz`) from `ReplayListeningStats.exportAll()`. Every other device's
/// partition is downloaded into `PeerListeningStore` and merged only when Replay is read.
@MainActor
public final class ReplaySyncEngine {
    private let api: any DriveAPIClient
    private let stats: ReplayListeningStats
    private let peers: PeerListeningStore
    private let appSettings: AppSettings
    public let syncedDirectory: URL
    private let reloadSearchHistory: () -> Void
    private let clock: () -> Date
    private let deviceNameProvider: () -> String
    private let versionName: String

    public init(
        api: any DriveAPIClient,
        stats: ReplayListeningStats,
        peers: PeerListeningStore,
        appSettings: AppSettings,
        syncedDirectory: URL = ReplaySyncEngine.standardSyncedDirectory(),
        reloadSearchHistory: @escaping () -> Void = {},
        clock: @escaping () -> Date = { Date() },
        deviceNameProvider: @escaping () -> String = { "iPhone" },
        versionName: String = "1.0"
    ) {
        self.api = api
        self.stats = stats
        self.peers = peers
        self.appSettings = appSettings
        self.syncedDirectory = syncedDirectory
        self.reloadSearchHistory = reloadSearchHistory
        self.clock = clock
        self.deviceNameProvider = deviceNameProvider
        self.versionName = versionName
    }

    /// Default production directory under `Application Support/BitChord/Replay/ListeningSynced`.
    nonisolated public static func standardSyncedDirectory() -> URL {
        JSONFileStore.applicationSupport("Replay/ListeningSynced").directory
    }

    // MARK: - Sync

    /// Runs one full sync pass. With `push == true`, uploads changed local months and this device's
    /// manifest first; then pulls every other device's changed months into `PeerListeningStore`.
    public func sync(
        token: String,
        identity: DeviceIdentity,
        push: Bool,
        onStep: @escaping @Sendable (DriveSyncStep) -> Void
    ) async throws -> DriveSyncReport {
        onStep(.preparing)
        var me = identity
        guard let deviceId = me.deviceId else {
            throw DriveAPIError.deviceMissing
        }

        var listing = DriveListing(files: try await api.listAll(accessToken: token))
        var forkedTo: String?

        // Another install restored as this device since this install last synced. Keep only the
        // unsynced local delta (local - lastSynced) under a newly forked device partition.
        if let ownManifestFile = listing.manifests[deviceId] {
            let ownManifest = try await readManifestIfValid(
                token: token,
                file: ownManifestFile,
                expectedDeviceId: deviceId
            )
            if ReplaySyncPlanner.supersededBy(
                identity: me,
                manifest: ownManifest,
                manifestAt: ownManifestFile.modifiedAt
            ) {
                let unsynced: [ReplayStoredBucket] = stats.exportAll().compactMap { month in
                    let left: ReplayStoredBucket
                    if let before = readSyncedBucket(month: month.month), before.month == month.month {
                        left = ReplayBucketMath.minus(month, before)
                    } else {
                        left = month
                    }
                    return ReplayBucketMath.isEmpty(left) ? nil : left
                }
                try replaceLocalStatsWithRollback(unsynced)
                clearSynced()
                let trimmed = me.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
                let baseName = trimmed.isEmpty ? defaultDeviceName() : trimmed
                let forkedName = "\(baseName) (2)"
                me.deviceId = UUID().uuidString
                me.deviceName = forkedName
                me.adoptedManifestAt = nil
                forkedTo = forkedName
            }
        }

        let myId = me.deviceId!
        var uploaded = 0

        if push {
            let ownBuckets = stats.exportAll()
            var canonicalByMonth: [String: Data] = [:]
            var hashes: [String: String] = [:]
            for bucket in ownBuckets {
                let bytes = try ReplayBucketMath.canonicalBytes(bucket)
                canonicalByMonth[bucket.month] = bytes
                hashes[bucket.month] = ReplayBucketMath.hash(bytes)
            }

            let remoteOwn = listing.months[myId] ?? [:]
            var syncedHashes: [String: String] = [:]
            for month in hashes.keys {
                if let hash = readSyncedHash(month: month) {
                    syncedHashes[month] = hash
                }
            }

            let plan = ReplaySyncPlanner.push(
                local: hashes,
                synced: syncedHashes,
                remote: Set(remoteOwn.keys)
            )

            for (index, month) in plan.upload.enumerated() {
                try Task.checkCancellation()
                onStep(.uploading(done: index, total: plan.upload.count))
                guard let rawBytes = canonicalByMonth[month] else { continue }
                let compressed = try DriveGzip.compress(rawBytes)
                _ = try await api.put(
                    accessToken: token,
                    name: DriveBackupWire.monthFileName(deviceId: myId, month: month),
                    data: compressed,
                    properties: [
                        DriveBackupWire.propertyKind: DriveBackupWire.kindReplay,
                        DriveBackupWire.propertyDeviceId: myId,
                        DriveBackupWire.propertyMonth: month
                    ],
                    existingId: remoteOwn[month]?.id
                )
                // Persisted per month right after upload so an interrupted sync resumes cleanly.
                try writeSynced(month: month, data: rawBytes)
                uploaded += 1
            }

            for month in plan.delete {
                try Task.checkCancellation()
                if let file = remoteOwn[month] {
                    try await api.delete(accessToken: token, id: file.id)
                }
                removeSynced(month: month)
            }

            // Manifest written last so peers never read a month list ahead of its month files.
            onStep(.uploading(done: plan.upload.count, total: plan.upload.count))
            let trimmedName = me.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            let manifest = DeviceManifest(
                schema: DeviceManifest.currentSchema,
                deviceId: myId,
                name: trimmedName.isEmpty ? defaultDeviceName() : trimmedName,
                ownerInstall: me.installId,
                updatedAt: currentMillis(),
                versionName: versionName,
                months: hashes,
                settings: appSettings.exportPrefs()
            )
            let manifestBytes = try DriveBackupWire.encodeManifest(manifest)
            let written = try await api.put(
                accessToken: token,
                name: DriveBackupWire.manifestFileName(deviceId: myId),
                data: manifestBytes,
                properties: [
                    DriveBackupWire.propertyKind: DriveBackupWire.kindDevice,
                    DriveBackupWire.propertyDeviceId: myId
                ],
                existingId: listing.manifests[myId]?.id
            )
            me.adoptedManifestAt = written.modifiedAt
            listing = DriveListing(files: try await api.listAll(accessToken: token))
        }

        let devices = try await remoteDevices(token: token, listing: listing)
        let downloaded = try await pull(
            token: token,
            listing: listing,
            devices: devices,
            myId: myId,
            onStep: onStep
        )
        return DriveSyncReport(
            identity: me,
            uploaded: uploaded,
            downloaded: downloaded,
            devices: devices,
            forkedTo: forkedTo
        )
    }

    // MARK: - Restore As

    /// Restores this device as `device`: validates manifest and all listed months before touching
    /// local stores, optionally merges unsynced local listens using counter-by-counter max when
    /// `keepLocal` is true, applies with rollback safety, resets `listening-synced` to the remote
    /// buckets, and removes the adopted device from `PeerListeningStore`.
    public func restoreAs(
        token: String,
        identity: DeviceIdentity,
        device: RemoteDevice,
        keepLocal: Bool,
        confirmed: Bool = true,
        applyListening: (([ReplayStoredBucket]) throws -> Void)? = nil,
        applySettings: (([String: SettingValue]) throws -> Void)? = nil,
        onStep: @escaping @Sendable (DriveSyncStep) -> Void
    ) async throws -> (identity: DeviceIdentity, summary: ReplayBackupFile.Summary) {
        guard BackupRestorePolicy.mayReplace(validated: true, confirmed: confirmed) else {
            throw BackupRestoreError.notConfirmed
        }

        let listing = DriveListing(files: try await api.listAll(accessToken: token))
        guard let manifestFile = listing.manifests[device.deviceId] else {
            throw DriveAPIError.deviceMissing
        }
        let manifestData = try await api.download(accessToken: token, id: manifestFile.id)
        let manifest = try DriveBackupWire.decodeManifest(manifestData, expectedDeviceId: device.deviceId)
        let monthFiles = listing.months[device.deviceId] ?? [:]
        let months = manifest.months.keys.filter { monthFiles[$0] != nil }.sorted()

        var remoteByMonth: [String: ReplayStoredBucket] = [:]
        for (index, month) in months.enumerated() {
            try Task.checkCancellation()
            onStep(.downloading(device: manifest.name, done: index, total: months.count))
            let file = monthFiles[month]!
            let compressed = try await api.download(accessToken: token, id: file.id, expectedBytes: file.sizeBytes)
            let bucket = try DriveBackupWire.decodeBucket(compressed)
            guard bucket.month == month else {
                throw DriveAPIError.corruptArchive
            }
            remoteByMonth[month] = bucket
        }

        onStep(.restoring)
        let localByMonth: [String: ReplayStoredBucket] =
            keepLocal
            ? Dictionary(stats.exportAll().map { ($0.month, $0) }, uniquingKeysWith: { _, latest in latest })
            : [:]

        let allMonths = Set(remoteByMonth.keys).union(localByMonth.keys).sorted()
        let combined: [ReplayStoredBucket] = allMonths.compactMap { month in
            switch (remoteByMonth[month], localByMonth[month]) {
            case (let remote?, let local?):
                // Counter-by-counter max (`remote + max(0, local - remote)`) prevents double
                // counting overlapping reinstall copies while preserving newly played local listens.
                return ReplayBucketMath.plus(remote, ReplayBucketMath.minus(local, remote))
            case (let remote?, nil):
                return remote
            case (nil, let local?):
                return local
            case (nil, nil):
                return nil
            }
        }

        try BackupRestorePolicy.applyWithRollback(
            validated: true,
            confirmed: confirmed,
            listening: combined,
            settingsValues: manifest.settings,
            stats: stats,
            settings: appSettings,
            reloadSearchHistory: reloadSearchHistory,
            applyListening: applyListening,
            applySettings: applySettings
        )

        // Reset synced snapshots to what came down from Drive so the follow-up push uploads any
        // extra listens retained by `keepLocal`.
        clearSynced()
        for (month, bucket) in remoteByMonth {
            if let bytes = try? ReplayBucketMath.canonicalBytes(bucket) {
                try? writeSynced(month: month, data: bytes)
            }
        }
        peers.removeDevice(device.deviceId)
        stats.peersChanged()

        var adopted = identity
        adopted.deviceId = device.deviceId
        adopted.deviceName = manifest.name.isEmpty ? device.name : manifest.name
        adopted.adoptedManifestAt = manifestFile.modifiedAt

        let summary = ReplayBackupFile.Summary(
            months: combined.count,
            settings: manifest.settings.count,
            from: manifest.versionName,
            at: String(manifest.updatedAt)
        )
        return (adopted, summary)
    }

    // MARK: - Remove & Disconnect Helpers

    /// Deletes `device`'s months and manifest from Drive and removes it from `PeerListeningStore`.
    public func remove(token: String, device: RemoteDevice) async throws {
        let listing = DriveListing(files: try await api.listAll(accessToken: token))
        for file in (listing.months[device.deviceId] ?? [:]).values {
            try await api.delete(accessToken: token, id: file.id)
        }
        if let manifestFile = listing.manifests[device.deviceId] {
            try await api.delete(accessToken: token, id: manifestFile.id)
        }
        peers.removeDevice(device.deviceId)
        stats.peersChanged()
    }

    /// Clears all locally held peer data (used on Google Drive disconnect).
    public func clearPeers() {
        peers.clear()
        stats.peersChanged()
    }

    /// Forgets all last-uploaded snapshots (used when removing own device or forking).
    public func clearSynced() {
        try? FileManager.default.removeItem(at: syncedDirectory)
    }

    /// Whether this install has uploaded any monthly snapshot under its current device partition.
    public func hasSynced() -> Bool {
        guard
            let names = try? FileManager.default.contentsOfDirectory(
                atPath: syncedDirectory.path(percentEncoded: false)
            )
        else {
            return false
        }
        return names.contains { $0.hasSuffix(".json") }
    }

    // MARK: - Pull & Listing Plumbing

    private struct DriveListing {
        let manifests: [String: DriveFile]
        let months: [String: [String: DriveFile]]

        init(files: [DriveFile]) {
            var manifests: [String: DriveFile] = [:]
            var months: [String: [String: DriveFile]] = [:]
            for file in files {
                let kind = file.properties[DriveBackupWire.propertyKind]
                guard let deviceId = file.properties[DriveBackupWire.propertyDeviceId], !deviceId.isEmpty else {
                    continue
                }
                if kind == DriveBackupWire.kindDevice {
                    manifests[deviceId] = file
                } else if kind == DriveBackupWire.kindReplay,
                    let month = file.properties[DriveBackupWire.propertyMonth], !month.isEmpty
                {
                    months[deviceId, default: [:]][month] = file
                }
            }
            self.manifests = manifests
            self.months = months
        }
    }

    private func readManifestIfValid(
        token: String,
        file: DriveFile,
        expectedDeviceId: String
    ) async throws -> DeviceManifest? {
        let data: Data
        do {
            data = try await api.download(accessToken: token, id: file.id)
        } catch DriveAPIError.httpError(code: 404, _) {
            return nil
        }
        do {
            return try DriveBackupWire.decodeManifest(data, expectedDeviceId: expectedDeviceId)
        } catch DriveAPIError.corruptArchive {
            return nil
        }
    }

    private func remoteDevices(token: String, listing: DriveListing) async throws -> [RemoteDevice] {
        var result: [RemoteDevice] = []
        for (deviceId, manifestFile) in listing.manifests {
            try Task.checkCancellation()
            guard
                let manifest = try await readManifestIfValid(
                    token: token,
                    file: manifestFile,
                    expectedDeviceId: deviceId
                )
            else {
                continue
            }
            let monthFiles = listing.months[deviceId] ?? [:]
            let presentMonths = manifest.months.keys.filter { monthFiles[$0] != nil }.count
            let totalSize = monthFiles.values.reduce(manifestFile.sizeBytes) { $0 + $1.sizeBytes }
            result.append(
                RemoteDevice(
                    deviceId: deviceId,
                    name: manifest.name,
                    updatedAt: manifest.updatedAt,
                    months: presentMonths,
                    sizeBytes: totalSize,
                    manifest: manifest
                )
            )
        }
        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func pull(
        token: String,
        listing: DriveListing,
        devices: [RemoteDevice],
        myId: String,
        onStep: @escaping @Sendable (DriveSyncStep) -> Void
    ) async throws -> Int {
        var downloaded = 0
        var changed = false

        let held = Dictionary(peers.peers().map { ($0.deviceId, $0) }, uniquingKeysWith: { _, latest in latest })
        let remoteIds = Set(devices.map(\.deviceId))

        // Drop peers gone from Drive or now owned by this install (prevents resurrection/double-count).
        for peerId in held.keys where peerId == myId || !remoteIds.contains(peerId) {
            peers.removeDevice(peerId)
            changed = true
        }

        for device in devices where device.deviceId != myId {
            guard PeerListeningStore.isValidDeviceId(device.deviceId) else { continue }
            let files = listing.months[device.deviceId] ?? [:]
            let remoteMd5: [String: String?] = files.mapValues(\.md5)
            let plan = ReplaySyncPlanner.pull(
                listed: Set(device.manifest.months.keys),
                remoteMd5: remoteMd5,
                held: held[device.deviceId]?.months ?? [:]
            )
            try? peers.touch(deviceId: device.deviceId, name: device.name, updatedAt: device.updatedAt)

            for (index, month) in plan.download.enumerated() {
                try Task.checkCancellation()
                onStep(.downloading(device: device.name, done: index, total: plan.download.count))
                guard let file = files[month] else { continue }
                let compressed = try await api.download(accessToken: token, id: file.id, expectedBytes: file.sizeBytes)
                // Validate decode before storing so an unreadable peer month never breaks Replay.
                if let raw = try? DriveGzip.decompress(compressed),
                    let decoded = try? ReplayBucketMath.decode(raw),
                    decoded.month == month
                {
                    try peers.putMonth(
                        deviceId: device.deviceId,
                        name: device.name,
                        updatedAt: device.updatedAt,
                        month: month,
                        data: raw,
                        md5: file.md5 ?? ""
                    )
                    downloaded += 1
                    changed = true
                }
            }

            for month in plan.drop {
                peers.removeMonth(deviceId: device.deviceId, month: month)
                changed = true
            }
        }

        if changed {
            stats.peersChanged()
        }
        return downloaded
    }

    // MARK: - Last-Uploaded Snapshots & Helpers

    private func syncedFileURL(for month: String) -> URL {
        syncedDirectory.appending(path: "\(month).json", directoryHint: .notDirectory)
    }

    private func readSyncedBucket(month: String) -> ReplayStoredBucket? {
        guard ReplayMonth(key: month) != nil,
            let data = try? Data(contentsOf: syncedFileURL(for: month))
        else { return nil }
        return try? ReplayBucketMath.decode(data)
    }

    private func readSyncedHash(month: String) -> String? {
        guard ReplayMonth(key: month) != nil,
            let data = try? Data(contentsOf: syncedFileURL(for: month))
        else { return nil }
        return ReplayBucketMath.hash(data)
    }

    private func writeSynced(month: String, data: Data) throws {
        guard ReplayMonth(key: month) != nil else { return }
        try FileManager.default.createDirectory(at: syncedDirectory, withIntermediateDirectories: true)
        try data.write(to: syncedFileURL(for: month), options: [.atomic])
    }

    private func removeSynced(month: String) {
        guard ReplayMonth(key: month) != nil else { return }
        try? FileManager.default.removeItem(at: syncedFileURL(for: month))
    }

    private func replaceLocalStatsWithRollback(_ buckets: [ReplayStoredBucket]) throws {
        let staged = stats.exportAll()
        do {
            try stats.importAll(buckets)
        } catch {
            try? stats.importAll(staged)
            throw error
        }
    }

    private func defaultDeviceName() -> String {
        let trimmed = deviceNameProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "iPhone" : String(trimmed.prefix(60))
    }

    private func currentMillis() -> Int64 {
        Int64((clock().timeIntervalSince1970 * 1_000).rounded())
    }
}
