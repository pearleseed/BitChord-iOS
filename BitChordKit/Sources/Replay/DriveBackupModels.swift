import BitChordCore
import CryptoKit
import Foundation

// Ports data/backup/DriveBackup.kt, DriveApi.kt, and ReplaySync.kt model types so iOS and Android
// read and write the exact same `appDataFolder` partitions (`device-<id>.json.gz` and
// `replay-<id>-<month>.json.gz`).

/// How often this device syncs on its own.
public enum BackupFrequency: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case off = "OFF"
    case daily = "DAILY"
    case weekly = "WEEKLY"
    case monthly = "MONTHLY"

    public var id: String { rawValue }

    public var days: Int {
        switch self {
        case .off: return 0
        case .daily: return 1
        case .weekly: return 7
        case .monthly: return 30
        }
    }

    public var intervalMillis: Int64? {
        days > 0 ? Int64(days) * 86_400_000 : nil
    }
}

/// Who this install is as far as Google Drive sync is concerned.
public struct DeviceIdentity: Codable, Hashable, Sendable {
    public var installId: String
    public var deviceId: String?
    public var deviceName: String
    /// The manifest's Drive `modifiedTime` when this install adopted `deviceId`, or nil for one it created.
    public var adoptedManifestAt: String?

    public init(
        installId: String = "",
        deviceId: String? = nil,
        deviceName: String = "",
        adoptedManifestAt: String? = nil
    ) {
        self.installId = installId
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.adoptedManifestAt = adoptedManifestAt
    }
}

/// One device's record in Google Drive, written after its month files so peers never half-read a
/// sync cut off midway.
public struct DeviceManifest: Codable, Hashable, Sendable {
    public static let currentSchema = 1

    public var schema: Int
    public var deviceId: String
    public var name: String
    public var ownerInstall: String
    public var updatedAt: Int64
    public var versionName: String
    /// Month (`YYYY-MM`) -> SHA-256 hex of its canonical JSON bytes.
    public var months: [String: String]
    /// That device's settings, restored only when restoring as it. Never contains credentials.
    public var settings: [String: SettingValue]

    public init(
        schema: Int = DeviceManifest.currentSchema,
        deviceId: String,
        name: String = "",
        ownerInstall: String = "",
        updatedAt: Int64 = 0,
        versionName: String = "",
        months: [String: String] = [:],
        settings: [String: SettingValue] = [:]
    ) {
        self.schema = schema
        self.deviceId = deviceId
        self.name = name
        self.ownerInstall = ownerInstall
        self.updatedAt = updatedAt
        self.versionName = versionName
        self.months = months
        self.settings = settings
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schema = try container.decodeIfPresent(Int.self, forKey: .schema) ?? Self.currentSchema
        deviceId = try container.decode(String.self, forKey: .deviceId)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        ownerInstall = try container.decodeIfPresent(String.self, forKey: .ownerInstall) ?? ""
        updatedAt = try container.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        versionName = try container.decodeIfPresent(String.self, forKey: .versionName) ?? ""
        months = try container.decodeIfPresent([String: String].self, forKey: .months) ?? [:]
        settings = try container.decodeIfPresent([String: SettingValue].self, forKey: .settings) ?? [:]
    }

    /// Validates that the manifest is structurally sound and readable by this build.
    public func validate(expectedDeviceId: String? = nil) throws {
        guard schema >= 1, schema <= Self.currentSchema else {
            throw DriveAPIError.corruptArchive
        }
        guard !deviceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DriveAPIError.corruptArchive
        }
        if let expectedDeviceId, deviceId != expectedDeviceId {
            throw DriveAPIError.corruptArchive
        }
    }
}

/// A device found in Google Drive, for the device list and chooser.
public struct RemoteDevice: Hashable, Identifiable, Sendable {
    public var id: String { deviceId }
    public var deviceId: String
    public var name: String
    public var updatedAt: Int64
    public var months: Int
    public var sizeBytes: Int64
    public var manifest: DeviceManifest

    public init(
        deviceId: String,
        name: String,
        updatedAt: Int64,
        months: Int,
        sizeBytes: Int64,
        manifest: DeviceManifest
    ) {
        self.deviceId = deviceId
        self.name = name
        self.updatedAt = updatedAt
        self.months = months
        self.sizeBytes = sizeBytes
        self.manifest = manifest
    }
}

/// One file in Google Drive's hidden `appDataFolder`.
public struct DriveFile: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var md5: String?
    public var modifiedAt: String
    public var sizeBytes: Int64
    public var properties: [String: String]

    public init(
        id: String,
        name: String,
        md5: String? = nil,
        modifiedAt: String = "",
        sizeBytes: Int64 = 0,
        properties: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.md5 = md5
        self.modifiedAt = modifiedAt
        self.sizeBytes = sizeBytes
        self.properties = properties
    }
}

/// Profile returned by Google Drive `/about`.
public struct DriveUserProfile: Hashable, Sendable {
    public var email: String?
    public var name: String?

    public init(email: String?, name: String?) {
        self.email = email
        self.name = name
    }
}

/// Fine-grained step reported while a Drive sync or restore is running.
public enum DriveSyncStep: Hashable, Sendable {
    case preparing
    case uploading(done: Int, total: Int)
    case downloading(device: String, done: Int, total: Int)
    case restoring
}

/// Current progress for the Drive backup screen.
public enum DriveBackupProgress: Hashable, Sendable {
    case idle
    case running(DriveSyncStep)
}

/// State of the Drive remote device listing.
public enum DriveDevicesState: Hashable, Sendable {
    case unknown
    case checking
    case loaded([RemoteDevice])
    case failed(String)
}

/// One-shot result of the last screen-initiated sync or restore.
public enum DriveBackupResult: Hashable, Sendable {
    case synced(uploaded: Int, downloaded: Int)
    case restored(summary: ReplayBackupFile.Summary, device: String)
    case failed(message: String, restoring: Bool)
}

/// Errors raised by Google Drive API calls or archive decoding.
public enum DriveAPIError: Error, Hashable, LocalizedError, Sendable {
    case unauthorized
    case httpError(code: Int, message: String)
    case networkError(String)
    case invalidResponse
    case corruptArchive
    case deviceMissing

    /// Whether retrying later is sensible (transient transport/5xx error vs refusal/corruption).
    public var isRetryable: Bool {
        if case .networkError = self { return true }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "Google Drive refused the sign-in"
        case .httpError(_, let message):
            return message
        case .networkError(let message):
            return message
        case .invalidResponse:
            return "Google Drive returned an unexpected reply"
        case .corruptArchive:
            return "That backup archive is corrupt or unreadable"
        case .deviceMissing:
            return "That device is no longer in Google Drive"
        }
    }
}

/// Raised internally when Google Drive authorization has been revoked or requires interactive consent.
public struct DriveNeedsSignInError: Error, Hashable, LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { "Sign in to Google Drive again to continue" }
}

/// Persisted Google Drive backup settings stored in a dedicated `UserDefaults` suite separate from
/// `AppSettings`, so restoring `AppSettings` never signs out Drive, changes identity, or resets schedule.
public struct DriveBackupSettings: Hashable, Sendable {
    public var account: String?
    public var accountName: String?
    public var frequency: BackupFrequency
    public var overCellular: Bool
    public var lastSyncAt: Int64
    public var lastPullAt: Int64
    public var lastError: String?
    public var needsSignIn: Bool
    public var identity: DeviceIdentity
    public var forkedTo: String?

    public init(
        account: String? = nil,
        accountName: String? = nil,
        frequency: BackupFrequency = .daily,
        overCellular: Bool = false,
        lastSyncAt: Int64 = 0,
        lastPullAt: Int64 = 0,
        lastError: String? = nil,
        needsSignIn: Bool = false,
        identity: DeviceIdentity = DeviceIdentity(installId: ""),
        forkedTo: String? = nil
    ) {
        self.account = account
        self.accountName = accountName
        self.frequency = frequency
        self.overCellular = overCellular
        self.lastSyncAt = lastSyncAt
        self.lastPullAt = lastPullAt
        self.lastError = lastError
        self.needsSignIn = needsSignIn
        self.identity = identity
        self.forkedTo = forkedTo
    }

    /// Connected to a Google account, but not yet assigned a device partition.
    public var needsDevice: Bool {
        account != nil && identity.deviceId == nil
    }
}

/// Result returned by a sync engine run (shared between T45 single-device sync and T46 peer sync).
public struct DriveSyncReport: Hashable, Sendable {
    public var identity: DeviceIdentity
    public var uploaded: Int
    public var downloaded: Int
    public var devices: [RemoteDevice]
    public var forkedTo: String?

    public init(
        identity: DeviceIdentity,
        uploaded: Int,
        downloaded: Int,
        devices: [RemoteDevice],
        forkedTo: String? = nil
    ) {
        self.identity = identity
        self.uploaded = uploaded
        self.downloaded = downloaded
        self.devices = devices
        self.forkedTo = forkedTo
    }
}

/// Outcome of a coordinator `runSync(push:)` invocation.
public enum DriveRunOutcome: Hashable, Sendable {
    case done(uploaded: Int, downloaded: Int)
    case failed(message: String, retryable: Bool)
    case needsSignIn
    case notReady
    case busy
}

/// File naming, `appProperties` keys, and canonical JSON encoding shared by T45 and T46.
public enum DriveBackupWire {
    public static let legacyFileName = "bitchord-backup.json.gz"
    public static let propertyKind = "kind"
    public static let kindDevice = "device"
    public static let kindReplay = "replay"
    public static let propertyDeviceId = "deviceId"
    public static let propertyMonth = "month"

    public static func manifestFileName(deviceId: String) -> String {
        "device-\(deviceId).json.gz"
    }

    public static func monthFileName(deviceId: String, month: String) -> String {
        "replay-\(deviceId)-\(month).json.gz"
    }

    public static func canonicalJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func encodeManifest(_ manifest: DeviceManifest) throws -> Data {
        try DriveGzip.compress(try canonicalJSON(manifest))
    }

    public static func decodeManifest(_ compressedData: Data, expectedDeviceId: String? = nil) throws -> DeviceManifest
    {
        let raw = try DriveGzip.decompress(compressedData)
        let manifest: DeviceManifest
        do {
            manifest = try JSONDecoder().decode(DeviceManifest.self, from: raw)
        } catch {
            throw DriveAPIError.corruptArchive
        }
        try manifest.validate(expectedDeviceId: expectedDeviceId)
        return manifest
    }

    public static func encodeBucket(_ bucket: ReplayStoredBucket) throws -> (
        canonical: Data, compressed: Data, hash: String
    ) {
        let canonical = try ReplayBucketMath.canonicalBytes(bucket)
        let compressed = try DriveGzip.compress(canonical)
        return (canonical, compressed, ReplayBucketMath.hash(canonical))
    }

    public static func decodeBucket(_ compressedData: Data, expectedHash: String? = nil) throws -> ReplayStoredBucket {
        let raw = try DriveGzip.decompress(compressedData)
        if let expectedHash, ReplayBucketMath.hash(raw) != expectedHash { throw DriveAPIError.corruptArchive }
        let bucket: ReplayStoredBucket
        do {
            bucket = try JSONDecoder().decode(ReplayStoredBucket.self, from: raw)
        } catch {
            throw DriveAPIError.corruptArchive
        }
        guard ReplayMonth(key: bucket.month) != nil else {
            throw DriveAPIError.corruptArchive
        }
        return bucket
    }
}

/// Groups a raw Google Drive `appDataFolder` file listing into per-device manifests and monthly files.
internal struct DriveListing: Sendable {
    let manifests: [String: DriveFile]
    let months: [String: [String: DriveFile]]
    let allFilesByDevice: [String: [DriveFile]]

    init(files: [DriveFile]) {
        var manifests: [String: DriveFile] = [:]
        var months: [String: [String: DriveFile]] = [:]
        var allFilesByDevice: [String: [DriveFile]] = [:]
        for file in files {
            let kind = file.properties[DriveBackupWire.propertyKind]
            guard let deviceId = file.properties[DriveBackupWire.propertyDeviceId], !deviceId.isEmpty else {
                continue
            }
            allFilesByDevice[deviceId, default: []].append(file)
            if kind == DriveBackupWire.kindDevice {
                if let existing = manifests[deviceId] {
                    if Self.isNewer(file, than: existing) {
                        manifests[deviceId] = file
                    }
                } else {
                    manifests[deviceId] = file
                }
            } else if kind == DriveBackupWire.kindReplay,
                let month = file.properties[DriveBackupWire.propertyMonth], !month.isEmpty
            {
                if let existing = months[deviceId]?[month] {
                    if Self.isNewer(file, than: existing) {
                        months[deviceId, default: [:]][month] = file
                    }
                } else {
                    months[deviceId, default: [:]][month] = file
                }
            }
        }
        self.manifests = manifests
        self.months = months
        self.allFilesByDevice = allFilesByDevice
    }

    /// All Drive files tagged with `deviceId`, ordered with non-manifest files before manifests
    /// so a mid-remove failure leaves the device visible for retry.
    func filesForRemoval(deviceId: String) -> [DriveFile] {
        (allFilesByDevice[deviceId] ?? []).sorted { lhs, rhs in
            let lhsIsManifest = lhs.properties[DriveBackupWire.propertyKind] == DriveBackupWire.kindDevice
            let rhsIsManifest = rhs.properties[DriveBackupWire.propertyKind] == DriveBackupWire.kindDevice
            if lhsIsManifest != rhsIsManifest { return !lhsIsManifest }
            return lhs.id < rhs.id
        }
    }

    private static func isNewer(_ candidate: DriveFile, than existing: DriveFile) -> Bool {
        if let candidateDate = parsedModifiedDate(candidate.modifiedAt),
            let existingDate = parsedModifiedDate(existing.modifiedAt)
        {
            if candidateDate != existingDate {
                return candidateDate > existingDate
            }
            return candidate.id > existing.id
        }
        if candidate.modifiedAt != existing.modifiedAt {
            return candidate.modifiedAt > existing.modifiedAt
        }
        return candidate.id > existing.id
    }

    private static func parsedModifiedDate(_ value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        if let withFraction = try? Date(
            value,
            strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .colon)
        ) {
            return withFraction
        }
        return try? Date(value, strategy: .iso8601)
    }

    static func readManifestIfValid(
        api: any DriveAPIClient,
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

    func remoteDevices(api: any DriveAPIClient, token: String) async throws -> [RemoteDevice] {
        var result: [RemoteDevice] = []
        for (deviceId, manifestFile) in manifests {
            try Task.checkCancellation()
            guard
                let manifest = try await Self.readManifestIfValid(
                    api: api,
                    token: token,
                    file: manifestFile,
                    expectedDeviceId: deviceId
                )
            else {
                continue
            }
            let monthFiles = months[deviceId] ?? [:]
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
}
