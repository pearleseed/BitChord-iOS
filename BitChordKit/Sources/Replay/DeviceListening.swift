import BitChordCore
import CryptoKit
import Foundation
import os

// Ports data/stats/BucketMath.kt and data/stats/PeerListening.kt, plus the idempotent
// multi-device merge helper (`DeviceListening`).

/// Pure multi-device Replay merge helpers.
public enum DeviceListening {
    /// Combines this device's local listening minutes with a peer device's latest synced snapshot.
    ///
    /// Peer snapshots are stored per device and replaced wholesale on every sync rather than
    /// folded into local totals, so `oldPeer` is replaced by `latestPeer` and repeating a sync
    /// (`oldPeer == latestPeer`) is idempotent.
    public static func mergedMinutes(local: Int, oldPeer: Int, latestPeer: Int) -> Int {
        max(0, local) + max(0, latestPeer)
    }
}

/// Counter arithmetic and deterministic serialization for monthly listening buckets.
///
/// Mirrors Android's `BucketMath.kt` while preserving iOS's `dayTracks` per-day track totals.
public enum ReplayBucketMath {
    /// Adds two monthly buckets for the same calendar month without mutating either input.
    public static func plus(_ lhs: ReplayStoredBucket, _ rhs: ReplayStoredBucket) -> ReplayStoredBucket {
        precondition(lhs.month == rhs.month, "Can't add \(lhs.month) to \(rhs.month)")

        let tracks = mergeTracks(lhs.tracks + rhs.tracks)
        let artists = mergeArtists(lhs.artists + rhs.artists)
        let albums = mergeAlbums(lhs.albums + rhs.albums)
        let hours = (0..<24).map { index in
            let left = index < lhs.hours.count ? lhs.hours[index] : 0
            let right = index < rhs.hours.count ? rhs.hours[index] : 0
            return left + right
        }

        var days = lhs.days
        for (day, milliseconds) in rhs.days {
            days[day, default: 0] += milliseconds
        }

        let dayTracks = addDayTracks(lhs.dayTracks, rhs.dayTracks)

        return ReplayStoredBucket(
            version: max(lhs.version, rhs.version),
            month: lhs.month,
            tracks: tracks,
            artists: artists,
            albums: albums,
            hours: hours,
            days: days,
            dayTracks: dayTracks
        )
    }

    /// Entry-by-entry subtraction (`lhs - rhs`) clamped at zero, dropping entries reduced to zero.
    public static func minus(_ lhs: ReplayStoredBucket, _ rhs: ReplayStoredBucket) -> ReplayStoredBucket {
        precondition(lhs.month == rhs.month, "Can't subtract \(rhs.month) from \(lhs.month)")

        let oldTracks = Dictionary(uniqueKeysWithValues: mergeTracks(rhs.tracks).map { ($0.id, $0) })
        let oldArtists = Dictionary(uniqueKeysWithValues: mergeArtists(rhs.artists).map { (artistKey($0), $0) })
        let oldAlbums = Dictionary(uniqueKeysWithValues: mergeAlbums(rhs.albums).map { (albumKey($0), $0) })

        let tracks: [ReplayTrackEntry] = mergeTracks(lhs.tracks).compactMap { entry in
            guard let old = oldTracks[entry.id] else {
                return (entry.milliseconds > 0 || entry.plays > 0) ? entry : nil
            }
            var remaining = entry
            remaining.milliseconds = max(0, remaining.milliseconds - old.milliseconds)
            remaining.plays = max(0, remaining.plays - old.plays)
            return (remaining.milliseconds > 0 || remaining.plays > 0) ? remaining : nil
        }

        let artists: [ReplayNameEntry] = mergeArtists(lhs.artists).compactMap { entry in
            subtractNameEntry(entry, old: oldArtists[artistKey(entry)])
        }

        let albums: [ReplayNameEntry] = mergeAlbums(lhs.albums).compactMap { entry in
            subtractNameEntry(entry, old: oldAlbums[albumKey(entry)])
        }

        let hours = (0..<24).map { index in
            let left = index < lhs.hours.count ? lhs.hours[index] : 0
            let right = index < rhs.hours.count ? rhs.hours[index] : 0
            return max(0, left - right)
        }

        var days: [Int: Int64] = [:]
        for (day, milliseconds) in lhs.days {
            let remaining = milliseconds - (rhs.days[day] ?? 0)
            if remaining > 0 {
                days[day] = remaining
            }
        }

        let dayTracks = subtractDayTracks(lhs.dayTracks, rhs.dayTracks)

        return ReplayStoredBucket(
            version: lhs.version,
            month: lhs.month,
            tracks: tracks,
            artists: artists,
            albums: albums,
            hours: hours,
            days: days,
            dayTracks: dayTracks
        )
    }

    /// True when the bucket holds no listening time or tracks.
    public static func isEmpty(_ bucket: ReplayStoredBucket) -> Bool {
        bucket.tracks.isEmpty
            && bucket.hours.allSatisfy { $0 == 0 }
            && bucket.days.values.allSatisfy { $0 == 0 }
    }

    /// Deterministic sorted-key JSON encoding so identical monthly totals always hash identically.
    public static func canonicalBytes(_ bucket: ReplayStoredBucket) throws -> Data {
        var normalized = bucket
        normalized.tracks.sort { $0.id < $1.id }
        normalized.artists.sort {
            let lhsKey = artistKey($0)
            let rhsKey = artistKey($1)
            return lhsKey != rhsKey ? lhsKey < rhsKey : $0.name < $1.name
        }
        normalized.albums.sort {
            let lhsKey = albumKey($0)
            let rhsKey = albumKey($1)
            return lhsKey != rhsKey ? lhsKey < rhsKey : $0.name < $1.name
        }
        return try DriveBackupWire.canonicalJSON(normalized)
    }

    /// Decodes a canonical JSON monthly bucket and validates its `YYYY-MM` month key.
    public static func decode(_ data: Data) throws -> ReplayStoredBucket {
        let bucket: ReplayStoredBucket
        do {
            bucket = try JSONDecoder().decode(ReplayStoredBucket.self, from: data)
        } catch {
            throw DriveAPIError.corruptArchive
        }
        guard ReplayMonth(key: bucket.month) != nil else {
            throw DriveAPIError.corruptArchive
        }
        return bucket
    }

    /// Lowercase hex SHA-256 digest of `data`.
    public static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Keying & Helpers

    static func artistKey(_ entry: ReplayNameEntry) -> String {
        (replayLeadArtist(of: entry.name) ?? entry.name).lowercased()
    }

    static func albumKey(_ entry: ReplayNameEntry) -> String {
        replayAlbumKey(name: entry.name, artist: entry.sub ?? "")
    }

    private static func mergeTracks(_ entries: [ReplayTrackEntry]) -> [ReplayTrackEntry] {
        var order: [String] = []
        var byId: [String: ReplayTrackEntry] = [:]
        for entry in entries {
            if var existing = byId[entry.id] {
                existing.absorb(entry)
                byId[entry.id] = existing
            } else {
                order.append(entry.id)
                byId[entry.id] = entry
            }
        }
        return order.compactMap { byId[$0] }
    }

    private static func mergeArtists(_ entries: [ReplayNameEntry]) -> [ReplayNameEntry] {
        var order: [String] = []
        var byKey: [String: ReplayNameEntry] = [:]
        for entry in entries {
            let lead = replayLeadArtist(of: entry.name) ?? entry.name
            var normalized = entry
            normalized.name = lead
            let key = lead.lowercased()
            if var existing = byKey[key] {
                existing.absorb(normalized)
                byKey[key] = existing
            } else {
                order.append(key)
                byKey[key] = normalized
            }
        }
        return order.compactMap { byKey[$0] }
    }

    private static func mergeAlbums(_ entries: [ReplayNameEntry]) -> [ReplayNameEntry] {
        var order: [String] = []
        var byKey: [String: ReplayNameEntry] = [:]
        for entry in entries {
            let key = albumKey(entry)
            if var existing = byKey[key] {
                existing.absorb(entry)
                byKey[key] = existing
            } else {
                order.append(key)
                byKey[key] = entry
            }
        }
        return order.compactMap { byKey[$0] }
    }

    private static func subtractNameEntry(_ entry: ReplayNameEntry, old: ReplayNameEntry?) -> ReplayNameEntry? {
        guard let old else {
            return (entry.milliseconds > 0 || entry.plays > 0) ? entry : nil
        }
        var remaining = entry
        remaining.milliseconds = max(0, remaining.milliseconds - old.milliseconds)
        remaining.plays = max(0, remaining.plays - old.plays)
        return (remaining.milliseconds > 0 || remaining.plays > 0) ? remaining : nil
    }

    private static func addDayTracks(
        _ lhs: [Int: [String: Int64]]?,
        _ rhs: [Int: [String: Int64]]?
    ) -> [Int: [String: Int64]]? {
        guard lhs != nil || rhs != nil else { return nil }
        var merged = lhs ?? [:]
        for (day, tracksById) in rhs ?? [:] {
            var existing = merged[day] ?? [:]
            for (trackId, milliseconds) in tracksById {
                existing[trackId, default: 0] += milliseconds
            }
            merged[day] = existing
        }
        return merged.isEmpty ? nil : merged
    }

    private static func subtractDayTracks(
        _ lhs: [Int: [String: Int64]]?,
        _ rhs: [Int: [String: Int64]]?
    ) -> [Int: [String: Int64]]? {
        guard let lhs else { return nil }
        var remaining: [Int: [String: Int64]] = [:]
        for (day, tracksById) in lhs {
            let oldTracks = rhs?[day] ?? [:]
            var dayRemaining: [String: Int64] = [:]
            for (trackId, milliseconds) in tracksById {
                let left = milliseconds - (oldTracks[trackId] ?? 0)
                if left > 0 {
                    dayRemaining[trackId] = left
                }
            }
            if !dayRemaining.isEmpty {
                remaining[day] = dayRemaining
            }
        }
        return remaining.isEmpty ? nil : remaining
    }
}

// MARK: - PeerListeningStore

/// Errors raised when a peer listening store receives an unsafe device ID or invalid month key.
public enum PeerListeningError: Error, Hashable, LocalizedError, Sendable {
    case invalidDeviceId(String)
    case invalidMonthKey(String)

    public var errorDescription: String? {
        switch self {
        case .invalidDeviceId(let id):
            return "Invalid peer device id: \(id)"
        case .invalidMonthKey(let month):
            return "Invalid peer month key: \(month)"
        }
    }
}

/// Index metadata held for one remote peer device in ``PeerListeningStore``.
public struct PeerListeningRecord: Codable, Hashable, Sendable {
    public var deviceId: String
    public var name: String
    /// When that peer last synced, from its Drive manifest (Unix epoch ms).
    public var updatedAt: Int64
    /// Month (`YYYY-MM`) -> Drive MD5/checksum of the locally held copy, to skip unchanged downloads.
    public var months: [String: String]

    public init(
        deviceId: String,
        name: String = "",
        updatedAt: Int64 = 0,
        months: [String: String] = [:]
    ) {
        self.deviceId = deviceId
        self.name = name
        self.updatedAt = updatedAt
        self.months = months
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceId = try container.decode(String.self, forKey: .deviceId)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        updatedAt = try container.decodeIfPresent(Int64.self, forKey: .updatedAt) ?? 0
        months = try container.decodeIfPresent([String: String].self, forKey: .months) ?? [:]
    }
}

/// Per-device storage for *other* devices' synced listening, strictly isolated from local
/// `ReplayListeningStats` storage so peer listening is never folded into local buckets or
/// re-uploaded to Drive.
///
/// Layout:
/// ```
/// <root>/<deviceId>/index.json     — PeerListeningRecord (name, updatedAt, month -> md5)
/// <root>/<deviceId>/<YYYY-MM>.json — that device's canonical monthly ReplayStoredBucket JSON
/// ```
public final class PeerListeningStore: Sendable {
    private static let indexFileName = "index.json"

    public let directory: URL
    private let lock = OSAllocatedUnfairLock<Void>()

    public init(directory: URL) {
        self.directory = directory
    }

    /// Default production directory under `Application Support/BitChord/Replay/ListeningPeers`.
    public static func standard() -> PeerListeningStore {
        PeerListeningStore(directory: JSONFileStore.applicationSupport("Replay/ListeningPeers").directory)
    }

    /// Strict path-safety check: non-empty and free of `/`, `\`, or `.`.
    public static func isValidDeviceId(_ deviceId: String) -> Bool {
        let trimmed = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == deviceId else { return false }
        return !deviceId.contains { $0 == "/" || $0 == "\\" || $0 == "." }
    }

    /// Every peer device with an index file currently held locally.
    public func peers() -> [PeerListeningRecord] {
        lock.withLock {
            peerDirectoriesLocked().compactMap { readIndexLocked(in: $0) }
        }
    }

    /// Union of every calendar month any peer device holds listening in.
    public func months() -> Set<ReplayMonth> {
        var result: Set<ReplayMonth> = []
        for peer in peers() {
            for key in peer.months.keys {
                if let month = ReplayMonth(key: key) {
                    result.insert(month)
                }
            }
        }
        return result
    }

    /// Every peer device's copy of `monthKey` (`YYYY-MM`), requiring a valid `index.json` entry
    /// and skipping unreadable or corrupt files.
    public func buckets(for monthKey: String) -> [ReplayStoredBucket] {
        guard ReplayMonth(key: monthKey) != nil else { return [] }
        return lock.withLock {
            peerDirectoriesLocked().compactMap { dir -> ReplayStoredBucket? in
                guard let index = readIndexLocked(in: dir), index.months[monthKey] != nil else {
                    return nil
                }
                let fileURL = dir.appending(path: "\(monthKey).json", directoryHint: .notDirectory)
                guard let data = try? Data(contentsOf: fileURL) else { return nil }
                guard let bucket = try? ReplayBucketMath.decode(data), bucket.month == monthKey else {
                    return nil
                }
                return bucket
            }
        }
    }

    /// Atomically replaces `deviceId`'s copy of `month` and updates its `index.json`.
    public func putMonth(
        deviceId: String,
        name: String,
        updatedAt: Int64,
        month: String,
        data: Data,
        md5: String
    ) throws {
        guard Self.isValidDeviceId(deviceId) else {
            throw PeerListeningError.invalidDeviceId(deviceId)
        }
        guard ReplayMonth(key: month) != nil else {
            throw PeerListeningError.invalidMonthKey(month)
        }
        try lock.withLock {
            let dir = try deviceDirectoryLocked(deviceId, create: true)
            let fileURL = dir.appending(path: "\(month).json", directoryHint: .notDirectory)
            try data.write(to: fileURL, options: [.atomic])
            var index = readIndexLocked(in: dir) ?? PeerListeningRecord(deviceId: deviceId)
            index.name = name
            index.updatedAt = updatedAt
            index.months[month] = md5
            try writeIndexLocked(index, in: dir)
        }
    }

    /// Updates `deviceId`'s name and `updatedAt` timestamp without altering its held months.
    public func touch(deviceId: String, name: String, updatedAt: Int64) throws {
        guard Self.isValidDeviceId(deviceId) else {
            throw PeerListeningError.invalidDeviceId(deviceId)
        }
        try lock.withLock {
            let dir = try deviceDirectoryLocked(deviceId, create: true)
            var index = readIndexLocked(in: dir) ?? PeerListeningRecord(deviceId: deviceId)
            index.name = name
            index.updatedAt = updatedAt
            try writeIndexLocked(index, in: dir)
        }
    }

    /// Drops `month` for `deviceId` (file + index entry).
    public func removeMonth(deviceId: String, month: String) {
        guard Self.isValidDeviceId(deviceId), ReplayMonth(key: month) != nil else { return }
        lock.withLock {
            let dir = directory.appending(path: deviceId, directoryHint: .isDirectory)
            let fileURL = dir.appending(path: "\(month).json", directoryHint: .notDirectory)
            try? FileManager.default.removeItem(at: fileURL)
            if var index = readIndexLocked(in: dir) {
                index.months.removeValue(forKey: month)
                try? writeIndexLocked(index, in: dir)
            }
        }
    }

    /// Removes all stored data for `deviceId`.
    public func removeDevice(_ deviceId: String) {
        guard Self.isValidDeviceId(deviceId) else { return }
        lock.withLock {
            let dir = directory.appending(path: deviceId, directoryHint: .isDirectory)
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Removes any peer subdirectory whose name is not in `keptDeviceIds` (including orphan or
    /// corrupt subdirectories missing a valid `index.json`). Returns `true` if any directory was removed.
    @discardableResult
    public func pruneDevices(keeping keptDeviceIds: Set<String>) -> Bool {
        lock.withLock {
            var removed = false
            for dir in peerDirectoriesLocked() where !keptDeviceIds.contains(dir.lastPathComponent) {
                if (try? FileManager.default.removeItem(at: dir)) != nil {
                    removed = true
                }
            }
            return removed
        }
    }

    /// Removes all stored peer devices (used on Google Drive disconnect).
    public func clear() {
        lock.withLock {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - Plumbing

    private func deviceDirectoryLocked(_ deviceId: String, create: Bool) throws -> URL {
        let dir = directory.appending(path: deviceId, directoryHint: .isDirectory)
        if create {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func peerDirectoriesLocked() -> [URL] {
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else {
            return []
        }
        return
            urls
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func readIndexLocked(in dir: URL) -> PeerListeningRecord? {
        let indexURL = dir.appending(path: Self.indexFileName, directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: indexURL) else { return nil }
        return try? JSONDecoder().decode(PeerListeningRecord.self, from: data)
    }

    private func writeIndexLocked(_ record: PeerListeningRecord, in dir: URL) throws {
        let data = try DriveBackupWire.canonicalJSON(record)
        let indexURL = dir.appending(path: Self.indexFileName, directoryHint: .notDirectory)
        try data.write(to: indexURL, options: [.atomic])
    }
}
