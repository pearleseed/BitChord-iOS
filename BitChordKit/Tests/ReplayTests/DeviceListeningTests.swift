import BitChordCore
import BitChordTestSupport
import CryptoKit
import Foundation
import XCTest

@testable import Replay

// MARK: - Shared Offline Multi-Device Drive Fake

private actor SharedFakeDriveAPI: DriveAPIClient {
    struct StoredFile {
        var file: DriveFile
        var data: Data
    }

    var userProfile = DriveUserProfile(email: "listener@example.com", name: "Listener")
    var filesById: [String: StoredFile] = [:]
    var reverseListOrder = false
    var nextId = 1
    var clockTick = 1
    var putCallCount = 0
    var failOnPutAttempt: Int?
    var failPutError: Error = DriveAPIError.networkError("Connection lost mid-upload")
    var failOnDownloadMonth: String?
    var failDownloadError: Error = DriveAPIError.networkError("Connection lost mid-pull")
    var putNames: [String] = []

    private func nextTimestamp() -> String {
        let tick = clockTick
        clockTick += 1
        let sec = tick % 60
        let min = (tick / 60) % 60
        return String(format: "2026-08-01T00:%02d:%02dZ", min, sec)
    }

    private static func checksum(of data: Data) -> String {
        SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func setFailOnPutAttempt(_ attempt: Int?, error: Error = DriveAPIError.networkError("Connection lost")) {
        failOnPutAttempt = attempt
        failPutError = error
    }

    func setFailOnDownloadMonth(_ month: String?, error: Error = DriveAPIError.networkError("Dropped mid-pull")) {
        failOnDownloadMonth = month
        failDownloadError = error
    }

    func resetPutTracking() {
        putCallCount = 0
        putNames = []
    }

    func setReverseListOrder(_ reversed: Bool) {
        reverseListOrder = reversed
    }

    func seedRawFile(_ file: DriveFile, data: Data) {
        filesById[file.id] = StoredFile(file: file, data: data)
    }

    func allStoredFiles() -> [(file: DriveFile, data: Data)] {
        filesById.values.map { ($0.file, $0.data) }
    }

    func storedData(named name: String) -> Data? {
        filesById.values
            .filter { $0.file.name == name }
            .max(by: { $0.file.modifiedAt < $1.file.modifiedAt })?
            .data
    }

    func profile(accessToken: String) async throws -> DriveUserProfile {
        userProfile
    }

    func listAll(accessToken: String) async throws -> [DriveFile] {
        let files: [DriveFile] = filesById.values.map(\.file)
        let sorted = files.sorted { lhs, rhs in
            lhs.name == rhs.name ? lhs.id < rhs.id : lhs.name < rhs.name
        }
        return reverseListOrder ? Array(sorted.reversed()) : sorted
    }

    func put(
        accessToken: String,
        name: String,
        data: Data,
        properties: [String: String],
        existingId: String?
    ) async throws -> DriveFile {
        putCallCount += 1
        putNames.append(name)
        if let failAt = failOnPutAttempt, putCallCount == failAt {
            failOnPutAttempt = nil
            throw failPutError
        }
        let id =
            existingId
            ?? {
                let value = "file-\(nextId)"
                nextId += 1
                return value
            }()
        let file = DriveFile(
            id: id,
            name: name,
            md5: Self.checksum(of: data),
            modifiedAt: nextTimestamp(),
            sizeBytes: Int64(data.count),
            properties: properties
        )
        filesById[id] = StoredFile(file: file, data: data)
        return file
    }

    func download(
        accessToken: String,
        id: String,
        expectedBytes: Int64,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> Data {
        guard let stored = filesById[id] else {
            throw DriveAPIError.httpError(code: 404, message: "Not found")
        }
        if let failMonth = failOnDownloadMonth,
            stored.file.properties[DriveBackupWire.propertyMonth] == failMonth
        {
            failOnDownloadMonth = nil
            throw failDownloadError
        }
        onProgress?(Int64(stored.data.count), Int64(stored.data.count))
        return stored.data
    }

    func delete(accessToken: String, id: String) async throws {
        filesById.removeValue(forKey: id)
    }
}

private final class StaticDriveAuth: DriveAuthProviding, @unchecked Sendable {
    var isAvailable: Bool = true
    var token: String = "drive-access-token"

    func authorize(accountHint: String?) async throws -> DriveAuthOutcome {
        .granted(accessToken: token)
    }

    func clearToken(_ token: String) async {}
    func revoke(account: String) async {}
}

// MARK: - DeviceListeningTests

final class DeviceListeningTests: XCTestCase {
    @MainActor
    private struct DeviceRig {
        let name: String
        let coordinator: DriveBackupCoordinator
        let stats: ReplayListeningStats
        let peers: PeerListeningStore
        let syncedDir: URL
        let appSettings: AppSettings
        let driveDefaults: UserDefaults
        let calendar: Calendar
    }

    @MainActor
    private func makeDevice(
        name: String,
        drive: SharedFakeDriveAPI,
        now: Date = replayUTCDate(2026, 8, 15, 12)
    ) throws -> DeviceRig {
        let root = try makeTemporaryDirectory()
        let listeningDir = root.appending(path: "Listening", directoryHint: .isDirectory)
        let peersDir = root.appending(path: "ListeningPeers", directoryHint: .isDirectory)
        let syncedDir = root.appending(path: "ListeningSynced", directoryHint: .isDirectory)
        let calendar = replayUTCCalendar()
        let peers = PeerListeningStore(directory: peersDir)
        let stats = ReplayListeningStats(
            store: JSONFileStore(directory: listeningDir),
            peers: peers,
            now: { now },
            calendar: calendar
        )
        let appDefaults = makeEphemeralDefaults()
        let driveDefaults = makeEphemeralDefaults()
        let appSettings = AppSettings(defaults: appDefaults, credentials: InMemoryCredentialStore())
        let coordinator = DriveBackupCoordinator(
            api: drive,
            auth: StaticDriveAuth(),
            defaults: driveDefaults,
            stats: stats,
            appSettings: appSettings,
            peers: peers,
            syncedDirectory: syncedDir,
            clock: { now },
            deviceNameProvider: { name },
            versionName: "1.6"
        )
        return DeviceRig(
            name: name,
            coordinator: coordinator,
            stats: stats,
            peers: peers,
            syncedDir: syncedDir,
            appSettings: appSettings,
            driveDefaults: driveDefaults,
            calendar: calendar
        )
    }

    private func makeSong(
        id: String,
        title: String,
        artist: String = "Artist",
        album: String? = "Album"
    ) -> Song {
        Song(videoId: id, title: title, artist: artist, albumName: album)
    }

    // MARK: - Required Verbatim & Core Merge Interface

    @MainActor func testBrokenMonthAbortsBeforeAnyDriveMutation() async throws {
        let drive = SharedFakeDriveAPI()
        let h = try makeDevice(name: "Phone", drive: drive)
        try h.stats.importAll([ReplayStoredBucket(month: "2026-07"), ReplayStoredBucket(month: "2026-08")])
        try await h.coordinator.completeSignIn(accessToken: "tok")
        let db = try XCTUnwrap(h.stats.openDatabase())
        let puts = await drive.putCallCount
        let before = await drive.filesById.mapValues(\.data)
        try db.execute("UPDATE replay_months SET payload = X'00' WHERE month_key = '2026-07'")
        if case .failed = await h.coordinator.syncNow() {} else { XCTFail("Expected incomplete snapshot") }
        let after = await drive.filesById.mapValues(\.data)
        let total = await drive.putCallCount
        XCTAssertEqual(total, puts)
        XCTAssertTrue(before == after)
    }

    func testSecondSyncIsIdempotent() {
        XCTAssertEqual(DeviceListening.mergedMinutes(local: 20, oldPeer: 10, latestPeer: 10), 30)
    }

    func testMergedMinutesReplacesPriorPeerSnapshotWithoutDoubleCounting() {
        XCTAssertEqual(DeviceListening.mergedMinutes(local: 20, oldPeer: 0, latestPeer: 10), 30)
        XCTAssertEqual(DeviceListening.mergedMinutes(local: 20, oldPeer: 10, latestPeer: 15), 35)
        XCTAssertEqual(DeviceListening.mergedMinutes(local: 20, oldPeer: 10, latestPeer: 0), 20)
    }

    // MARK: - ReplayBucketMath

    func testBucketMathPlusMinusIsEmptyAndCanonicalHash() throws {
        var hoursA = Array(repeating: Int64(0), count: 24)
        hoursA[9] = 120_000
        var hoursB = Array(repeating: Int64(0), count: 24)
        hoursB[9] = 60_000
        hoursB[21] = 180_000

        let bucketA = ReplayStoredBucket(
            month: "2026-08",
            tracks: [
                ReplayTrackEntry(
                    id: "t1", title: "Alpha", artist: "Lead feat. Guest", ms: 120_000, plays: 2, last: 100
                ),
                ReplayTrackEntry(id: "t2", title: "Beta", artist: "Solo", ms: 60_000, plays: 1, last: 200)
            ],
            artists: [
                ReplayNameEntry(name: "Lead feat. Guest", ms: 120_000, plays: 2),
                ReplayNameEntry(name: "Solo", ms: 60_000, plays: 1)
            ],
            albums: [
                ReplayNameEntry(name: "Record", sub: "Lead", ms: 120_000, plays: 2)
            ],
            hours: hoursA,
            days: [14: 180_000],
            dayTracks: [14: ["t1": 120_000, "t2": 60_000]]
        )

        let bucketB = ReplayStoredBucket(
            month: "2026-08",
            tracks: [
                ReplayTrackEntry(
                    id: "t1", title: "Alpha", artist: "Lead", album: "Record", art: "https://img/a", ms: 60_000,
                    plays: 1, last: 300),
                ReplayTrackEntry(id: "t3", title: "Gamma", artist: "Other", ms: 180_000, plays: 3, last: 400)
            ],
            artists: [
                ReplayNameEntry(name: "lead", id: "UC_LEAD", ms: 60_000, plays: 1),
                ReplayNameEntry(name: "Other", ms: 180_000, plays: 3)
            ],
            albums: [
                ReplayNameEntry(name: "record", sub: "lead", art: "https://img/alb", ms: 60_000, plays: 1)
            ],
            hours: hoursB,
            days: [14: 60_000, 15: 180_000],
            dayTracks: [14: ["t1": 60_000], 15: ["t3": 180_000]]
        )

        let sum = ReplayBucketMath.plus(bucketA, bucketB)
        XCTAssertEqual(sum.month, "2026-08")
        XCTAssertEqual(sum.tracks.first(where: { $0.id == "t1" })?.milliseconds, 180_000)
        XCTAssertEqual(sum.tracks.first(where: { $0.id == "t1" })?.plays, 3)
        XCTAssertEqual(sum.tracks.first(where: { $0.id == "t1" })?.album, "Record")
        XCTAssertEqual(sum.tracks.first(where: { $0.id == "t1" })?.art, "https://img/a")
        XCTAssertEqual(sum.tracks.count, 3)
        // Lead artist coalesced across "Lead feat. Guest" and "lead".
        XCTAssertEqual(sum.artists.count, 3)
        XCTAssertEqual(sum.artists.first(where: { $0.name.lowercased() == "lead" })?.milliseconds, 180_000)
        XCTAssertEqual(sum.artists.first(where: { $0.name.lowercased() == "lead" })?.id, "UC_LEAD")
        // Album coalesced via replayAlbumKey case-insensitively.
        XCTAssertEqual(sum.albums.count, 1)
        XCTAssertEqual(sum.albums.first?.milliseconds, 180_000)
        XCTAssertEqual(sum.hours[9], 180_000)
        XCTAssertEqual(sum.hours[21], 180_000)
        XCTAssertEqual(sum.days, [14: 240_000, 15: 180_000])
        XCTAssertEqual(sum.dayTracks?[14]?["t1"], 180_000)
        XCTAssertEqual(sum.dayTracks?[14]?["t2"], 60_000)
        XCTAssertEqual(sum.dayTracks?[15]?["t3"], 180_000)

        // Subtraction recovers exact delta and clamps/drops zeroed entries.
        let diff = ReplayBucketMath.minus(sum, bucketA)
        XCTAssertEqual(diff.tracks.map(\.id).sorted(), ["t1", "t3"])
        XCTAssertEqual(diff.tracks.first(where: { $0.id == "t1" })?.milliseconds, 60_000)
        XCTAssertEqual(diff.tracks.first(where: { $0.id == "t1" })?.plays, 1)
        XCTAssertNil(diff.tracks.first(where: { $0.id == "t2" }))
        XCTAssertEqual(diff.hours[9], 60_000)
        XCTAssertEqual(diff.hours[21], 180_000)
        XCTAssertEqual(diff.days, [14: 60_000, 15: 180_000])
        XCTAssertEqual(diff.dayTracks?[14], ["t1": 60_000])
        XCTAssertEqual(diff.dayTracks?[15], ["t3": 180_000])

        // Subtracting self produces an empty bucket.
        let zero = ReplayBucketMath.minus(bucketA, bucketA)
        XCTAssertTrue(ReplayBucketMath.isEmpty(zero))
        XCTAssertNil(zero.dayTracks)

        // Canonical bytes and hash are deterministic regardless of track ordering.
        var reordered = bucketA
        reordered.tracks.reverse()
        reordered.artists.reverse()
        let bytes1 = try ReplayBucketMath.canonicalBytes(bucketA)
        let bytes2 = try ReplayBucketMath.canonicalBytes(reordered)
        XCTAssertEqual(bytes1, bytes2)
        XCTAssertEqual(ReplayBucketMath.hash(bytes1), ReplayBucketMath.hash(bytes2))
        XCTAssertEqual(ReplayBucketMath.hash(bytes1).count, 64)
        let decoded = try ReplayBucketMath.decode(bytes1)
        XCTAssertEqual(decoded.month, "2026-08")
        XCTAssertEqual(decoded.tracks.count, 2)
    }

    // MARK: - PeerListeningStore

    func testPeerListeningStorePathSafetyAtomicStorageAndCorruptTolerance() throws {
        let dir = try makeTemporaryDirectory()
        let store = PeerListeningStore(directory: dir)

        let bucket = ReplayStoredBucket(
            month: "2026-08",
            tracks: [ReplayTrackEntry(id: "t1", title: "Peer Song", artist: "Artist", ms: 120_000, plays: 2)],
            days: [5: 120_000]
        )
        let bytes = try ReplayBucketMath.canonicalBytes(bucket)

        // Reject unsafe device IDs.
        for badId in ["", "   ", "../outside", "a/b", "a\\b", "dot.id", ".."] {
            XCTAssertThrowsError(
                try store.putMonth(
                    deviceId: badId, name: "Bad", updatedAt: 1, month: "2026-08", data: bytes, md5: "m1"
                )
            )
            XCTAssertThrowsError(try store.touch(deviceId: badId, name: "Bad", updatedAt: 1))
        }

        // Valid write, read, touch, removeMonth, removeDevice, clear.
        try store.putMonth(
            deviceId: "peer-1", name: "iPad", updatedAt: 100, month: "2026-08", data: bytes, md5: "md5-1"
        )
        XCTAssertEqual(store.peers().count, 1)
        XCTAssertEqual(store.peers().first?.name, "iPad")
        XCTAssertEqual(store.peers().first?.months, ["2026-08": "md5-1"])
        XCTAssertEqual(store.months(), [ReplayMonth(year: 2026, month: 8)])
        XCTAssertEqual(store.buckets(for: "2026-08").count, 1)

        try store.touch(deviceId: "peer-1", name: "iPad Pro", updatedAt: 200)
        XCTAssertEqual(store.peers().first?.name, "iPad Pro")
        XCTAssertEqual(store.peers().first?.updatedAt, 200)
        XCTAssertEqual(store.peers().first?.months, ["2026-08": "md5-1"])

        // Corrupt peer month file is ignored on read without crashing.
        let corruptPeerDir = dir.appending(path: "peer-corrupt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: corruptPeerDir, withIntermediateDirectories: true)
        try Data("not valid json".utf8).write(to: corruptPeerDir.appending(path: "2026-08.json"))
        XCTAssertEqual(store.buckets(for: "2026-08").count, 1)

        store.removeMonth(deviceId: "peer-1", month: "2026-08")
        XCTAssertTrue(store.buckets(for: "2026-08").isEmpty)
        XCTAssertTrue(store.peers().first?.months.isEmpty == true)

        store.removeDevice("peer-1")
        XCTAssertTrue(store.peers().isEmpty)

        try store.putMonth(
            deviceId: "peer-2", name: "Mac", updatedAt: 300, month: "2026-07", data: bytes, md5: "md5-2"
        )
        store.clear()
        XCTAssertTrue(store.peers().isEmpty)
        XCTAssertTrue(store.months().isEmpty)
    }

    // MARK: - ReplayListeningStats Read-Time Merging & Local Export Invariant

    func testReplayListeningStatsMergesPeersInSummaryAndYearWithoutPollutingLocalExport() throws {
        let root = try makeTemporaryDirectory()
        let peers = PeerListeningStore(directory: root.appending(path: "Peers", directoryHint: .isDirectory))
        let cal = replayUTCCalendar()
        let today = replayUTCDate(2026, 8, 20, 10)
        let stats = ReplayListeningStats(
            store: JSONFileStore(directory: root.appending(path: "Local", directoryHint: .isDirectory)),
            peers: peers,
            now: { today },
            calendar: cal
        )

        // Local listens on Aug 14: Song A = 3 min (180s), Song B = 2 min (120s).
        let songA = makeSong(id: "a", title: "Song A", artist: "Artist A", album: "Album A")
        let songB = makeSong(id: "b", title: "Song B", artist: "Artist B", album: "Album B")
        stats.record(songA, playedMs: 180_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 14, 10))
        stats.record(songB, playedMs: 120_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 14, 11))
        stats.flush()

        let localOnlySummary = stats.summary(for: .thisYear, today: today)
        XCTAssertEqual(localOnlySummary.totalMs, 300_000)
        XCTAssertEqual(localOnlySummary.songs.first?.song.videoId, "a")

        // Peer listened on Aug 14 to Song B = 4 min (240s), and in July to Song C = 5 min (300s).
        let peerAug = ReplayStoredBucket(
            month: "2026-08",
            tracks: [
                ReplayTrackEntry(
                    id: "b", title: "Song B", artist: "Artist B", album: "Album B", ms: 240_000, plays: 2
                )
            ],
            artists: [ReplayNameEntry(name: "Artist B", ms: 240_000, plays: 2)],
            albums: [ReplayNameEntry(name: "Album B", sub: "Artist B", ms: 240_000, plays: 2)],
            days: [14: 240_000],
            dayTracks: [14: ["b": 240_000]]
        )
        let peerJul = ReplayStoredBucket(
            month: "2026-07",
            tracks: [
                ReplayTrackEntry(
                    id: "c", title: "Song C", artist: "Artist C", album: "Album C", ms: 300_000, plays: 3
                )
            ],
            artists: [ReplayNameEntry(name: "Artist C", ms: 300_000, plays: 3)],
            albums: [ReplayNameEntry(name: "Album C", sub: "Artist C", ms: 300_000, plays: 3)],
            days: [5: 300_000],
            dayTracks: [5: ["c": 300_000]]
        )
        try peers.putMonth(
            deviceId: "peer-ipad", name: "iPad", updatedAt: 100, month: "2026-08",
            data: try ReplayBucketMath.canonicalBytes(peerAug), md5: "m-aug"
        )
        try peers.putMonth(
            deviceId: "peer-ipad", name: "iPad", updatedAt: 100, month: "2026-07",
            data: try ReplayBucketMath.canonicalBytes(peerJul), md5: "m-jul"
        )
        stats.peersChanged()

        // Summary reflects combined local + peer listening across union of months.
        let mergedYear = stats.summary(for: .thisYear, today: today)
        XCTAssertEqual(mergedYear.totalMs, 840_000)
        XCTAssertEqual(mergedYear.songs.first?.song.videoId, "b") // 120k local + 240k peer = 360k > 300k
        XCTAssertEqual(stats.allMonths().map(\.key), ["2026-07", "2026-08"])
        XCTAssertEqual(stats.months().map(\.key), ["2026-08"])

        // Annual year(_:) merges peers into summary, monthTops, and busiestDaySong.
        let yearData = stats.year(2026)
        XCTAssertEqual(yearData.summary.totalMs, 840_000)
        XCTAssertEqual(yearData.monthTops.map(\.month.key), ["2026-07", "2026-08"])
        XCTAssertEqual(yearData.monthTops.first(where: { $0.month.key == "2026-07" })?.song.song.videoId, "c")
        XCTAssertEqual(yearData.monthTops.first(where: { $0.month.key == "2026-08" })?.song.song.videoId, "b")
        XCTAssertEqual(yearData.monthTops.first(where: { $0.month.key == "2026-08" })?.song.milliseconds, 360_000)
        XCTAssertEqual(yearData.summary.busiestDay, "2026-08-14")
        XCTAssertEqual(yearData.summary.busiestDayMs, 540_000)
        // Song B had 120k local + 240k peer = 360k on Aug 14 vs Song A's 180k -> Song B wins busiestDaySong!
        XCTAssertEqual(yearData.busiestDaySong?.videoId, "b")

        // CRITICAL INVARIANT: exportAll() exports ONLY local listening (never peer months or peer plays).
        let exported = try stats.exportAll()
        XCTAssertEqual(exported.map(\.month), ["2026-08"])
        XCTAssertEqual(exported.first?.tracks.first(where: { $0.id == "b" })?.milliseconds, 120_000)
        XCTAssertNil(exported.first?.tracks.first(where: { $0.id == "c" }))
    }

    // MARK: - ReplaySyncPlanner

    @MainActor
    func testRetentionDeletesOnlyAfterManifestCommit() async throws {
        let drive = SharedFakeDriveAPI()
        let phone = try makeDevice(name: "Phone", drive: drive)
        let start = ReplayMonth(year: 2023, month: 1)
        try phone.stats.importAll(
            (0..<ReplayListeningStats.keepMonths).map {
                ReplayStoredBucket(month: start.advanced(by: $0).key)
            })
        try await phone.coordinator.completeSignIn(accessToken: "tok")
        let id = try XCTUnwrap(phone.coordinator.settings.identity.deviceId)
        let name = DriveBackupWire.manifestFileName(deviceId: id)
        let oldest = DriveBackupWire.monthFileName(deviceId: id, month: start.key)
        let previous = await drive.storedData(named: name)
        phone.stats.record(
            makeSong(id: "new", title: "New"), playedMs: 123, countsAsPlay: true,
            at: replayUTCDate(2026, 1, 1, 12))
        await drive.resetPutTracking()
        await drive.setFailOnPutAttempt(2)
        if case .failed = await phone.coordinator.syncNow() {} else { XCTFail("Expected interrupted manifest") }
        let after = await drive.storedData(named: name)
        let retained = await drive.storedData(named: oldest)
        XCTAssertNotNil(previous)
        XCTAssertEqual(previous, after)
        XCTAssertNotNil(retained)
        _ = await phone.coordinator.syncNow()
        let pruned = await drive.storedData(named: oldest)
        XCTAssertNil(pruned)
    }

    func testSyncPlannerPushPullAndSupersession() {
        let pushPlan = ReplaySyncPlanner.push(
            local: ["2026-06": "h6", "2026-07": "h7-new", "2026-08": "h8"],
            synced: ["2026-06": "h6", "2026-07": "h7-old"],
            remote: ["2026-05", "2026-06", "2026-07"]
        )
        XCTAssertEqual(pushPlan.upload, ["2026-07", "2026-08"])
        XCTAssertTrue(pushPlan.delete.isEmpty)
        let previous = ["2026-05": "hash"]
        XCTAssertEqual(ReplaySyncPlanner.retained(previous: previous, removed: [], expired: []), previous)
        XCTAssertTrue(ReplaySyncPlanner.retained(previous: previous, removed: ["2026-05"], expired: []).isEmpty)

        // Missing from remote even though synced hash matches -> must re-upload.
        let reuploadPlan = ReplaySyncPlanner.push(
            local: ["2026-06": "h6"],
            synced: ["2026-06": "h6"],
            remote: []
        )
        XCTAssertEqual(reuploadPlan.upload, ["2026-06"])

        let pullPlan = ReplaySyncPlanner.pull(
            listed: ["2026-06", "2026-07", "2026-08", "2026-09"],
            remoteMd5: ["2026-06": "m6", "2026-07": "m7-new", "2026-08": nil],
            held: ["2026-05": "m5", "2026-06": "m6", "2026-07": "m7-old"]
        )
        XCTAssertEqual(pullPlan.download, ["2026-07", "2026-08"])
        XCTAssertEqual(pullPlan.drop, ["2026-05"])

        let identity = DeviceIdentity(
            installId: "inst-A", deviceId: "dev-1", deviceName: "Phone A", adoptedManifestAt: "t1"
        )
        let ownManifest = DeviceManifest(deviceId: "dev-1", ownerInstall: "inst-A")
        let otherManifest = DeviceManifest(deviceId: "dev-1", ownerInstall: "inst-B")

        XCTAssertFalse(ReplaySyncPlanner.supersededBy(identity: identity, manifest: nil, manifestAt: nil))
        XCTAssertFalse(ReplaySyncPlanner.supersededBy(identity: identity, manifest: ownManifest, manifestAt: "t2"))
        // Adopted manifest at same timestamp is NOT superseded (this install just restored it and hasn't pushed yet).
        XCTAssertFalse(ReplaySyncPlanner.supersededBy(identity: identity, manifest: otherManifest, manifestAt: "t1"))
        // Different owner AND different timestamp -> superseded!
        XCTAssertTrue(ReplaySyncPlanner.supersededBy(identity: identity, manifest: otherManifest, manifestAt: "t2"))
    }

    // MARK: - Phase 16 Acceptance: Multi-Device Sync, Restore, Fork, Remove, Interrupted, Rename, Secrets

    @MainActor
    func testTwoInstallationsSyncTwiceInEitherOrderAreIdempotentAndUploadLocalOnly() async throws {
        let drive = SharedFakeDriveAPI()
        let phoneA = try makeDevice(name: "Phone A", drive: drive)
        let phoneB = try makeDevice(name: "Phone B", drive: drive)

        let song1 = makeSong(id: "s1", title: "Track 1", artist: "Band")
        let song2 = makeSong(id: "s2", title: "Track 2", artist: "Band")
        phoneA.stats.record(song1, playedMs: 1_200_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 10, 10)) // 20m
        phoneB.stats.record(song2, playedMs: 600_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 11, 12)) // 10m

        // Phone A signs in first (auto-creates device and syncs).
        try await phoneA.coordinator.completeSignIn(accessToken: "tok")
        // Phone B signs in, sees Phone A, chooses new device and syncs.
        try await phoneB.coordinator.completeSignIn(accessToken: "tok")
        XCTAssertTrue(phoneB.coordinator.settings.needsDevice)
        let bFirst = await phoneB.coordinator.chooseNewDevice(syncImmediately: true)
        XCTAssertEqual(bFirst, .done(uploaded: 1, downloaded: 1))

        // Phone A syncs again to pull Phone B.
        let aSecond = await phoneA.coordinator.syncNow()
        XCTAssertEqual(aSecond, .done(uploaded: 0, downloaded: 1))

        let today = replayUTCDate(2026, 8, 15, 12)
        XCTAssertEqual(phoneA.stats.summary(for: .allTime, today: today).minutes, 30)
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 30)

        // Syncing twice more in either order is completely idempotent (0 uploaded, 0 downloaded).
        let aThird = await phoneA.coordinator.syncNow()
        let bSecond = await phoneB.coordinator.syncNow()
        let bThird = await phoneB.coordinator.syncNow()
        XCTAssertEqual(aThird, .done(uploaded: 0, downloaded: 0))
        XCTAssertEqual(bSecond, .done(uploaded: 0, downloaded: 0))
        XCTAssertEqual(bThird, .done(uploaded: 0, downloaded: 0))
        XCTAssertEqual(phoneA.stats.summary(for: .allTime, today: today).minutes, 30)
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 30)

        // Verify each device uploaded ONLY its own local partition (never folded peer listening).
        let idA = try XCTUnwrap(phoneA.coordinator.settings.identity.deviceId)
        let idB = try XCTUnwrap(phoneB.coordinator.settings.identity.deviceId)
        let rawA = await drive.storedData(named: DriveBackupWire.monthFileName(deviceId: idA, month: "2026-08"))
        let rawB = await drive.storedData(named: DriveBackupWire.monthFileName(deviceId: idB, month: "2026-08"))
        let uploadedA = try DriveBackupWire.decodeBucket(try XCTUnwrap(rawA))
        let uploadedB = try DriveBackupWire.decodeBucket(try XCTUnwrap(rawB))
        XCTAssertEqual(uploadedA.tracks.map(\.id), ["s1"])
        XCTAssertEqual(uploadedB.tracks.map(\.id), ["s2"])
    }

    @MainActor
    func testRestoringOnAnotherPhoneAvoidsDoubleCounting() async throws {
        let drive = SharedFakeDriveAPI()
        let phoneA = try makeDevice(name: "Phone A", drive: drive)
        let today = replayUTCDate(2026, 8, 15, 12)
        let song1 = makeSong(id: "s1", title: "Track 1", artist: "Band")
        let song2 = makeSong(id: "s2", title: "Track 2", artist: "Band")

        phoneA.stats.record(song1, playedMs: 1_200_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 10, 10)) // 20m
        try await phoneA.coordinator.completeSignIn(accessToken: "tok")

        // Case 1: Reinstalled Phone B (never synced yet, keepLocal == true) carries an older local copy
        // of Phone A's song1 (15m overlap) PLUS 5m of new song2. Restoring as Phone A must take the
        // counter-by-counter max rather than summing -> 20m (song1) + 5m (song2) = 25m (NOT 40m!).
        let phoneB = try makeDevice(name: "Phone B", drive: drive)
        // 15m overlap + 5m new
        phoneB.stats.record(
            song1, playedMs: 900_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 10, 10)
        )
        phoneB.stats.record(
            song2, playedMs: 300_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 12, 10)
        )
        try await phoneB.coordinator.completeSignIn(accessToken: "tok")

        guard case .loaded(let devicesForB) = phoneB.coordinator.devices,
            let remoteA = devicesForB.first(where: { $0.deviceId == phoneA.coordinator.settings.identity.deviceId })
        else {
            return XCTFail("Expected Phone A in Drive device listing")
        }

        let restoreB = await phoneB.coordinator.restore(as: remoteA, confirmed: true)
        guard case .restored = restoreB else {
            return XCTFail("Expected restored result, got \(String(describing: restoreB))")
        }
        XCTAssertEqual(phoneB.coordinator.settings.identity.deviceId, remoteA.deviceId)
        XCTAssertTrue(phoneB.peers.peers().isEmpty, "Adopted device must not remain in PeerListeningStore")
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 25)

        // Case 2: Already-synced Phone C (keepLocal == false) has its own 10m partition in Drive,
        // then restores as Phone A (now owned by Phone B with 25m). Phone C's own old partition stays
        // in Drive as a peer -> Phone C sees 25m (local) + 10m (old Phone C peer) = 35m, zero double counting!
        let phoneC = try makeDevice(name: "Phone C", drive: drive)
        let song3 = makeSong(id: "s3", title: "Track 3", artist: "Band")
        phoneC.stats.record(song3, playedMs: 600_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 13, 10)) // 10m
        try await phoneC.coordinator.completeSignIn(accessToken: "tok")
        _ = await phoneC.coordinator.chooseNewDevice(syncImmediately: true)
        XCTAssertEqual(phoneC.stats.summary(for: .allTime, today: today).minutes, 35)

        await phoneC.coordinator.refreshDevices()
        guard case .loaded(let devicesForC) = phoneC.coordinator.devices,
            let updatedA = devicesForC.first(where: { $0.deviceId == remoteA.deviceId })
        else {
            return XCTFail("Expected adopted device A in Drive")
        }
        _ = await phoneC.coordinator.restore(as: updatedA, confirmed: true)
        XCTAssertEqual(phoneC.stats.summary(for: .allTime, today: today).minutes, 35)
        XCTAssertEqual(try phoneC.stats.exportAll().flatMap(\.tracks).map(\.milliseconds).reduce(0, +), 1_500_000)
        XCTAssertNil(phoneC.peers.peers().first(where: { $0.deviceId == remoteA.deviceId }))
    }

    @MainActor
    func testReconnectingSupersededOwnerForksWithOnlyUnsyncedDelta() async throws {
        // Subcase A: Phone A has new offline listening after Phone B took over Phone A's deviceId.
        do {
            let drive = SharedFakeDriveAPI()
            let today = replayUTCDate(2026, 8, 15, 12)
            let phoneA = try makeDevice(name: "Phone A", drive: drive)
            let phoneB = try makeDevice(name: "Phone B", drive: drive)
            let song1 = makeSong(id: "s1", title: "Song 1", artist: "Artist")
            let song2 = makeSong(id: "s2", title: "Song 2", artist: "Artist")
            let song3 = makeSong(id: "s3", title: "Song 3", artist: "Artist")

            // Phone A plays 20m and syncs.
            phoneA.stats.record(song1, playedMs: 1_200_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 10, 10))
            try await phoneA.coordinator.completeSignIn(accessToken: "tok")
            let originalDeviceId = try XCTUnwrap(phoneA.coordinator.settings.identity.deviceId)

            // Phone B restores as Phone A, then plays 10m of song2 and syncs.
            try await phoneB.coordinator.completeSignIn(accessToken: "tok")
            guard case .loaded(let list) = phoneB.coordinator.devices,
                let remoteA = list.first(where: { $0.deviceId == originalDeviceId })
            else {
                return XCTFail("Expected Phone A in Drive")
            }
            _ = await phoneB.coordinator.restore(as: remoteA, confirmed: true)
            phoneB.stats.record(song2, playedMs: 600_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 11, 10))
            _ = await phoneB.coordinator.syncNow()

            // Offline, Phone A played 5m more of song1 + 7m of song3 (12m unsynced delta).
            phoneA.stats.record(song1, playedMs: 300_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 12, 10))
            phoneA.stats.record(song3, playedMs: 420_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 12, 11))

            // Phone A reconnects and syncs -> detects supersession, forks to "Phone A (2)" with ONLY 12m local!
            let syncA = await phoneA.coordinator.syncNow()
            guard case .done = syncA else { return XCTFail("Expected sync success, got \(syncA)") }

            XCTAssertNotEqual(phoneA.coordinator.settings.identity.deviceId, originalDeviceId)
            XCTAssertEqual(phoneA.coordinator.settings.identity.deviceName, "Phone A (2)")
            XCTAssertEqual(phoneA.coordinator.settings.forkedTo, "Phone A (2)")
            // Local export on forked Phone A holds ONLY the 12m unsynced delta.
            let localDeltaMs = try phoneA.stats.exportAll().flatMap(\.tracks).map(\.milliseconds).reduce(0, +)
            XCTAssertEqual(localDeltaMs, 720_000)
            // Combined Replay on Phone A = 12m (local) + 30m (Phone B peer) = 42m!
            XCTAssertEqual(phoneA.stats.summary(for: .allTime, today: today).minutes, 42)

            // Phone B syncs -> pulls Phone A (2)'s 12m delta -> Phone B also sees exact 42m!
            _ = await phoneB.coordinator.syncNow()
            XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 42)
        }

        // Subcase B: Phone A has NO new offline listening when superseded -> forks cleanly with empty local.
        do {
            let drive = SharedFakeDriveAPI()
            let today = replayUTCDate(2026, 8, 15, 12)
            let phoneA = try makeDevice(name: "Phone A", drive: drive)
            let phoneB = try makeDevice(name: "Phone B", drive: drive)
            let song1 = makeSong(id: "s1", title: "Song 1", artist: "Artist")

            phoneA.stats.record(song1, playedMs: 1_200_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 10, 10))
            try await phoneA.coordinator.completeSignIn(accessToken: "tok")
            let originalDeviceId = try XCTUnwrap(phoneA.coordinator.settings.identity.deviceId)

            try await phoneB.coordinator.completeSignIn(accessToken: "tok")
            guard case .loaded(let list) = phoneB.coordinator.devices,
                let remoteA = list.first(where: { $0.deviceId == originalDeviceId })
            else {
                return XCTFail("Expected Phone A in Drive")
            }
            _ = await phoneB.coordinator.restore(as: remoteA, confirmed: true)

            _ = await phoneA.coordinator.syncNow()
            XCTAssertEqual(phoneA.coordinator.settings.forkedTo, "Phone A (2)")
            XCTAssertTrue(try phoneA.stats.exportAll().isEmpty)
            XCTAssertEqual(phoneA.stats.summary(for: .allTime, today: today).minutes, 20)
            _ = await phoneB.coordinator.syncNow()
            XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 20)
        }
    }

    @MainActor
    func testRemovePeerDoesNotResurrectAndDisconnectClearsPeersKeepingDriveIntact() async throws {
        let drive = SharedFakeDriveAPI()
        let today = replayUTCDate(2026, 8, 15, 12)
        let phoneA = try makeDevice(name: "Phone A", drive: drive)
        let phoneB = try makeDevice(name: "Phone B", drive: drive)

        phoneA.stats.record(
            makeSong(id: "s1", title: "A"), playedMs: 1_200_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 10, 10)
        )
        phoneB.stats.record(
            makeSong(id: "s2", title: "B"), playedMs: 600_000, countsAsPlay: true, at: replayUTCDate(2026, 8, 11, 10)
        )

        try await phoneA.coordinator.completeSignIn(accessToken: "tok")
        try await phoneB.coordinator.completeSignIn(accessToken: "tok")
        _ = await phoneB.coordinator.chooseNewDevice(syncImmediately: true)
        _ = await phoneA.coordinator.syncNow()
        XCTAssertEqual(phoneA.stats.summary(for: .allTime, today: today).minutes, 30)

        // Delete peer Phone B from Phone A.
        let idB = try XCTUnwrap(phoneB.coordinator.settings.identity.deviceId)
        guard case .loaded(let devices) = phoneA.coordinator.devices,
            let remoteB = devices.first(where: { $0.deviceId == idB })
        else {
            return XCTFail("Expected Phone B in Phone A's device list")
        }
        await phoneA.coordinator.remove(device: remoteB)

        // Total drops immediately by Phone B's 10m contribution.
        XCTAssertEqual(phoneA.stats.summary(for: .allTime, today: today).minutes, 20)
        XCTAssertTrue(phoneA.peers.peers().isEmpty)

        // Subsequent sync does NOT resurrect Phone B.
        _ = await phoneA.coordinator.syncNow()
        XCTAssertEqual(phoneA.stats.summary(for: .allTime, today: today).minutes, 20)
        XCTAssertTrue(phoneA.peers.peers().isEmpty)

        // Disconnect clears peers on a device while keeping Drive files untouched.
        let filesBeforeDisconnect = await drive.allStoredFiles().count
        XCTAssertFalse(phoneB.peers.peers().isEmpty)
        await phoneB.coordinator.disconnect()
        XCTAssertTrue(phoneB.peers.peers().isEmpty)
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 10)
        let filesAfterDisconnect = await drive.allStoredFiles().count
        XCTAssertEqual(filesAfterDisconnect, filesBeforeDisconnect)
    }

    @MainActor
    func testInterruptedSyncMidUploadDoesNotExposePartialStateAndResumesCleanly() async throws {
        let drive = SharedFakeDriveAPI()
        let today = replayUTCDate(2026, 8, 15, 12)
        let phoneA = try makeDevice(name: "Phone A", drive: drive)
        let phoneB = try makeDevice(name: "Phone B", drive: drive)

        phoneA.stats.record(
            makeSong(id: "jul", title: "July Song"), playedMs: 600_000, countsAsPlay: true,
            at: replayUTCDate(2026, 7, 10, 10)
        )
        phoneA.stats.record(
            makeSong(id: "aug", title: "Aug Song"), playedMs: 900_000, countsAsPlay: true,
            at: replayUTCDate(2026, 8, 10, 10)
        )

        // Sign in without auto-syncing, set up device manually, then fail on put #2 (2026-08).
        try await phoneA.coordinator.completeSignIn(accessToken: "tok", autoSyncFirstDevice: false)
        await drive.setFailOnPutAttempt(2)
        let failedOutcome = await phoneA.coordinator.syncNow()
        if case .failed(_, let retryable) = failedOutcome {
            XCTAssertTrue(retryable)
        } else {
            XCTFail("Expected retryable network failure on month 2, got \(failedOutcome)")
        }

        // Phone B syncs while Phone A is mid-failure: manifest wasn't written, so Phone B reads NOTHING partial.
        try await phoneB.coordinator.completeSignIn(accessToken: "tok")
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).totalMs, 0)
        XCTAssertTrue(phoneB.peers.peers().isEmpty)

        // Phone A retries: 2026-07 was already saved to listening-synced, so ONLY 2026-08 + manifest upload!
        await drive.resetPutTracking()
        let retryOutcome = await phoneA.coordinator.syncNow()
        XCTAssertEqual(retryOutcome, .done(uploaded: 1, downloaded: 0))
        let retriedPuts = await drive.putNames
        let idA = try XCTUnwrap(phoneA.coordinator.settings.identity.deviceId)
        XCTAssertEqual(
            retriedPuts,
            [
                DriveBackupWire.monthFileName(deviceId: idA, month: "2026-08"),
                DriveBackupWire.manifestFileName(deviceId: idA)
            ]
        )

        // Now Phone B syncs and converges cleanly to the full 25 minutes.
        let bSync = await phoneB.coordinator.syncNow()
        XCTAssertEqual(bSync, .done(uploaded: 0, downloaded: 2))
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 25)
    }

    @MainActor
    func testDeviceRenamePropagatesToPeersWithoutDuplicatingListening() async throws {
        let drive = SharedFakeDriveAPI()
        let today = replayUTCDate(2026, 8, 15, 12)
        let phoneA = try makeDevice(name: "Old Name", drive: drive)
        let phoneB = try makeDevice(name: "Phone B", drive: drive)

        phoneA.stats.record(
            makeSong(id: "s1", title: "Track"),
            playedMs: 600_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 8, 10, 10)
        )
        try await phoneA.coordinator.completeSignIn(accessToken: "tok")
        try await phoneB.coordinator.completeSignIn(accessToken: "tok")
        _ = await phoneB.coordinator.chooseNewDevice(syncImmediately: true)
        XCTAssertEqual(phoneB.peers.peers().first?.name, "Old Name")
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 10)

        // Rename Phone A and sync.
        phoneA.coordinator.rename("Studio iPhone")
        let renamePush = await phoneA.coordinator.syncNow()
        XCTAssertEqual(renamePush, .done(uploaded: 0, downloaded: 0))

        // Phone B syncs -> peer name updates with 0 re-downloaded months and exact same total.
        let bPull = await phoneB.coordinator.syncNow()
        XCTAssertEqual(bPull, .done(uploaded: 0, downloaded: 0))
        XCTAssertEqual(phoneB.peers.peers().first?.name, "Studio iPhone")
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 10)
    }

    @MainActor
    func testSecretsNeverAppearInUploadedManifestsOrMonthPayloads() async throws {
        let drive = SharedFakeDriveAPI()
        let phoneA = try makeDevice(name: "Phone A", drive: drive)
        phoneA.appSettings.googleDriveToken = "secret-drive-oauth-token"
        phoneA.appSettings.lastfmSessionKey = "secret-lastfm-session"
        phoneA.appSettings.discordToken = "secret-discord-token"
        phoneA.appSettings.spotifySpdcToken = "secret-spdc-cookie"
        phoneA.appSettings.crossfadeSeconds = 6
        phoneA.stats.record(
            makeSong(id: "s1", title: "Track"),
            playedMs: 600_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 8, 10, 10)
        )

        try await phoneA.coordinator.completeSignIn(accessToken: "tok")

        let uploaded = await drive.allStoredFiles()
        XCTAssertEqual(uploaded.count, 2)
        for (_, compressed) in uploaded {
            let text = String(decoding: try DriveGzip.decompress(compressed), as: UTF8.self)
            XCTAssertFalse(text.contains("secret-drive-oauth-token"))
            XCTAssertFalse(text.contains("google_drive_token"))
            XCTAssertFalse(text.contains("secret-lastfm-session"))
            XCTAssertFalse(text.contains("secret-discord-token"))
            XCTAssertFalse(text.contains("secret-spdc-cookie"))
        }
    }

    @MainActor
    func testPeerMonthDropCorruptPeerMonthPullOnlyCatchUpAndOwnDeviceRemoval() async throws {
        let drive = SharedFakeDriveAPI()
        let today = replayUTCDate(2026, 8, 15, 12)
        let phoneA = try makeDevice(name: "Phone A", drive: drive)
        let phoneB = try makeDevice(name: "Phone B", drive: drive)

        phoneA.stats.record(
            makeSong(id: "jul", title: "July"), playedMs: 600_000, countsAsPlay: true,
            at: replayUTCDate(2026, 7, 10, 10)
        )
        phoneA.stats.record(
            makeSong(id: "aug", title: "August"), playedMs: 900_000, countsAsPlay: true,
            at: replayUTCDate(2026, 8, 10, 10)
        )
        try await phoneA.coordinator.completeSignIn(accessToken: "tok")

        // Phone B joins, records local listening (not yet pushed via catch-up), and runs pull-only catch-up.
        try await phoneB.coordinator.completeSignIn(accessToken: "tok")
        _ = await phoneB.coordinator.chooseNewDevice(syncImmediately: false)
        phoneB.stats.record(
            makeSong(id: "local-b", title: "Local B"), playedMs: 300_000, countsAsPlay: true,
            at: replayUTCDate(2026, 8, 12, 10)
        )
        let catchUp = await phoneB.coordinator.runSync(push: false)
        XCTAssertEqual(catchUp, .done(uploaded: 0, downloaded: 2))
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 30) // 5m local + 25m peer A
        let idB = try XCTUnwrap(phoneB.coordinator.settings.identity.deviceId)
        let manifestB = await drive.storedData(named: DriveBackupWire.manifestFileName(deviceId: idB))
        XCTAssertNil(manifestB, "Pull-only catch-up must not upload local partition")

        // Local noteMetadata and importAll must never touch or clear peers.
        phoneB.stats.noteMetadata(makeSong(id: "local-b", title: "Local B", artist: "Artist", album: "Backfilled"))
        try phoneB.stats.importAll(phoneB.stats.exportAll())
        XCTAssertEqual(phoneB.peers.peers().count, 1)

        // Phone A prunes 2026-07 locally and syncs -> Phone B drops 2026-07 from its peer store.
        let augOnly = try phoneA.stats.exportAll().filter { $0.month == "2026-08" }
        try phoneA.stats.importAll(augOnly)
        _ = await phoneA.coordinator.syncNow()
        let afterDrop = await phoneB.coordinator.runSync(push: false)
        XCTAssertEqual(afterDrop, .done(uploaded: 0, downloaded: 0))
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 20) // 5m local + 15m peer A
        XCTAssertEqual(phoneB.peers.months(), [ReplayMonth(year: 2026, month: 8)])

        // Seed a peer with a corrupt month payload: Phone B ignores it without crashing or breaking Replay.
        let corruptManifest = DeviceManifest(
            deviceId: "corrupt-peer",
            name: "Corrupt Peer",
            ownerInstall: "inst-corrupt",
            updatedAt: 1_750_000_000_000,
            versionName: "1.6",
            months: ["2026-08": "bad-hash"]
        )
        _ = try await drive.put(
            accessToken: "tok",
            name: DriveBackupWire.manifestFileName(deviceId: "corrupt-peer"),
            data: try DriveBackupWire.encodeManifest(corruptManifest),
            properties: [
                DriveBackupWire.propertyKind: DriveBackupWire.kindDevice,
                DriveBackupWire.propertyDeviceId: "corrupt-peer"
            ],
            existingId: nil
        )
        _ = try await drive.put(
            accessToken: "tok",
            name: DriveBackupWire.monthFileName(deviceId: "corrupt-peer", month: "2026-08"),
            data: try DriveGzip.compress(Data("not-valid-bucket-json".utf8)),
            properties: [
                DriveBackupWire.propertyKind: DriveBackupWire.kindReplay,
                DriveBackupWire.propertyDeviceId: "corrupt-peer",
                DriveBackupWire.propertyMonth: "2026-08"
            ],
            existingId: nil
        )
        let afterCorrupt = await phoneB.coordinator.runSync(push: false)
        XCTAssertEqual(afterCorrupt, .done(uploaded: 0, downloaded: 0))
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 20)

        // Removing Phone A's OWN device clears listening-synced, disables auto-sync, keeps local Replay,
        // and a subsequent manual sync re-uploads all local months cleanly.
        let idA = try XCTUnwrap(phoneA.coordinator.settings.identity.deviceId)
        guard case .loaded(let aDevices) = phoneA.coordinator.devices,
            let ownA = aDevices.first(where: { $0.deviceId == idA })
        else {
            return XCTFail("Expected own device in Phone A's listing")
        }
        await phoneA.coordinator.remove(device: ownA)
        XCTAssertEqual(phoneA.coordinator.settings.frequency, .off)
        XCTAssertEqual(try phoneA.stats.exportAll().map(\.month), ["2026-08"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: phoneA.syncedDir.path(percentEncoded: false)))

        let reupload = await phoneA.coordinator.syncNow()
        XCTAssertEqual(reupload, .done(uploaded: 1, downloaded: 0))
    }

    @MainActor
    func testSupersededForkMidUploadFailureAndUnauthorizedRetryPreserveUnsyncedListening() async throws {
        let drive = SharedFakeDriveAPI()
        let today = replayUTCDate(2026, 8, 20, 12)

        // Case A: Supersession fork succeeds uploading 2 delta months, then manifest upload fails
        // with a network error. The forked identity must already be persisted so retrying never
        // re-triggers supersession or wipes the already-uploaded unsynced delta.
        let phoneA = try makeDevice(name: "Phone A", drive: drive)
        phoneA.stats.record(
            makeSong(id: "jul-sync", title: "July Synced"),
            playedMs: 600_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 7, 10, 10)
        )
        phoneA.stats.record(
            makeSong(id: "aug-sync", title: "Aug Synced"),
            playedMs: 900_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 8, 10, 10)
        )
        try await phoneA.coordinator.completeSignIn(accessToken: "tok")
        let originalIdA = try XCTUnwrap(phoneA.coordinator.settings.identity.deviceId)

        let phoneB = try makeDevice(name: "Phone B", drive: drive)
        try await phoneB.coordinator.completeSignIn(accessToken: "tok")
        guard case .loaded(let devicesForB) = phoneB.coordinator.devices,
            let remoteA = devicesForB.first(where: { $0.deviceId == originalIdA })
        else {
            return XCTFail("Expected Phone A in Drive listing")
        }
        _ = await phoneB.coordinator.restore(as: remoteA, confirmed: true)

        // Phone A plays offline across both months after being superseded: +5m Jul, +6m Aug.
        phoneA.stats.record(
            makeSong(id: "jul-off", title: "July Offline"),
            playedMs: 300_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 7, 15, 10)
        )
        phoneA.stats.record(
            makeSong(id: "aug-off", title: "Aug Offline"),
            playedMs: 360_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 8, 15, 10)
        )

        await drive.resetPutTracking()
        // Put 1 = 2026-07 delta, Put 2 = 2026-08 delta, Put 3 = forked manifest -> fail on Put 3.
        await drive.setFailOnPutAttempt(3, error: DriveAPIError.networkError("Manifest upload interrupted"))
        let failedForkSync = await phoneA.coordinator.syncNow()
        guard case .failed(_, let retryable) = failedForkSync else {
            return XCTFail("Expected failed outcome on manifest interruption, got \(failedForkSync)")
        }
        XCTAssertTrue(retryable)

        let forkedIdA = try XCTUnwrap(phoneA.coordinator.settings.identity.deviceId)
        XCTAssertNotEqual(forkedIdA, originalIdA, "Forked deviceId must be persisted before upload")
        XCTAssertEqual(phoneA.coordinator.settings.identity.deviceName, "Phone A (2)")
        XCTAssertEqual(phoneA.coordinator.settings.forkedTo, "Phone A (2)")
        XCTAssertEqual(phoneA.driveDefaults.string(forKey: "device_id"), forkedIdA)
        XCTAssertEqual(phoneA.driveDefaults.string(forKey: "forked_to"), "Phone A (2)")
        XCTAssertEqual(try phoneA.stats.exportAll().map(\.month), ["2026-07", "2026-08"])

        // Retrying finishes manifest upload without re-forking or losing unsynced listening.
        let retryForkSync = await phoneA.coordinator.syncNow()
        XCTAssertEqual(retryForkSync, .done(uploaded: 0, downloaded: 2))
        XCTAssertEqual(phoneA.coordinator.settings.identity.deviceId, forkedIdA)
        XCTAssertEqual(phoneA.coordinator.settings.identity.deviceName, "Phone A (2)")
        XCTAssertEqual(phoneA.stats.summary(for: .allTime, today: today).minutes, 36)

        _ = await phoneB.coordinator.syncNow()
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 36)

        // Case B: 401 unauthorized on manifest upload right after supersession fork triggers
        // DriveBackupCoordinator.withToken's automatic retry inside the same syncNow() call.
        let drive401 = SharedFakeDriveAPI()
        let phoneC = try makeDevice(name: "Phone C", drive: drive401)
        phoneC.stats.record(
            makeSong(id: "c-sync", title: "C Synced"),
            playedMs: 600_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 8, 10, 10)
        )
        try await phoneC.coordinator.completeSignIn(accessToken: "tok")
        let originalIdC = try XCTUnwrap(phoneC.coordinator.settings.identity.deviceId)

        let phoneD = try makeDevice(name: "Phone D", drive: drive401)
        try await phoneD.coordinator.completeSignIn(accessToken: "tok")
        guard case .loaded(let devicesForD) = phoneD.coordinator.devices,
            let remoteC = devicesForD.first(where: { $0.deviceId == originalIdC })
        else {
            return XCTFail("Expected Phone C in Drive listing")
        }
        _ = await phoneD.coordinator.restore(as: remoteC, confirmed: true)

        phoneC.stats.record(
            makeSong(id: "c-off", title: "C Offline"),
            playedMs: 420_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 8, 16, 10)
        )

        await drive401.resetPutTracking()
        // Put 1 = forked month, Put 2 = forked manifest -> 401 triggers automatic withToken retry.
        await drive401.setFailOnPutAttempt(2, error: DriveAPIError.unauthorized)
        let recovered = await phoneC.coordinator.syncNow()
        XCTAssertEqual(recovered, .done(uploaded: 0, downloaded: 1))
        XCTAssertNotEqual(phoneC.coordinator.settings.identity.deviceId, originalIdC)
        XCTAssertEqual(phoneC.coordinator.settings.identity.deviceName, "Phone C (2)")
        XCTAssertEqual(try phoneC.stats.exportAll().flatMap(\.tracks).map(\.milliseconds), [420_000])
        XCTAssertEqual(phoneC.stats.summary(for: .allTime, today: today).minutes, 17)

        _ = await phoneD.coordinator.syncNow()
        XCTAssertEqual(phoneD.stats.summary(for: .allTime, today: today).minutes, 17)
    }

    @MainActor
    func testPartialPullFailureStillInvalidatesReplayStatsCache() async throws {
        let drive = SharedFakeDriveAPI()
        let today = replayUTCDate(2026, 8, 20, 12)

        let phoneA = try makeDevice(name: "Phone A", drive: drive)
        phoneA.stats.record(
            makeSong(id: "jul", title: "July"),
            playedMs: 600_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 7, 10, 10)
        )
        phoneA.stats.record(
            makeSong(id: "aug", title: "August"),
            playedMs: 900_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 8, 10, 10)
        )
        try await phoneA.coordinator.completeSignIn(accessToken: "tok")

        let phoneB = try makeDevice(name: "Phone B", drive: drive)
        try await phoneB.coordinator.completeSignIn(accessToken: "tok")
        _ = await phoneB.coordinator.chooseNewDevice(syncImmediately: false)
        phoneB.stats.record(
            makeSong(id: "local-b", title: "Local B"),
            playedMs: 300_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 8, 12, 10)
        )

        // Warm Phone B's ReplayListeningStats in-memory cache with local-only 5m.
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 5)

        // Fail on the second peer month (2026-08) after 2026-07 is already stored in PeerListeningStore.
        await drive.setFailOnDownloadMonth("2026-08")
        let partialPull = await phoneB.coordinator.runSync(push: false)
        guard case .failed(_, let retryable) = partialPull else {
            return XCTFail("Expected partial pull failure, got \(partialPull)")
        }
        XCTAssertTrue(retryable)

        // Cache must have been invalidated via defer so the already-pulled July peer month is visible.
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 15)
    }

    @MainActor
    func testOrphanAndCorruptIndexPeerDirectoriesAreIgnoredByBucketsAndPrunedOnPull() async throws {
        let drive = SharedFakeDriveAPI()
        let today = replayUTCDate(2026, 8, 20, 12)

        let phoneA = try makeDevice(name: "Phone A", drive: drive)
        phoneA.stats.record(
            makeSong(id: "a1", title: "Valid Peer Track"),
            playedMs: 600_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 8, 10, 10)
        )
        try await phoneA.coordinator.completeSignIn(accessToken: "tok")
        let idA = try XCTUnwrap(phoneA.coordinator.settings.identity.deviceId)

        let phoneB = try makeDevice(name: "Phone B", drive: drive)
        phoneB.stats.record(
            makeSong(id: "b1", title: "Local Track"),
            playedMs: 300_000,
            countsAsPlay: true,
            at: replayUTCDate(2026, 8, 12, 10)
        )
        try await phoneB.coordinator.completeSignIn(accessToken: "tok")
        _ = await phoneB.coordinator.chooseNewDevice(syncImmediately: true)
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 15)

        // Plant (1) orphan peer directory with valid bucket JSON and NO index.json,
        // (2) peer directory with valid bucket JSON and corrupt index.json,
        // (3) unindexed month JSON inside valid peer A's directory.
        let orphanBucket = ReplayStoredBucket(
            month: "2026-08",
            tracks: [ReplayTrackEntry(id: "ghost", title: "Ghost", artist: "Ghost", ms: 900_000, plays: 5)],
            days: [11: 900_000]
        )
        let orphanBytes = try ReplayBucketMath.canonicalBytes(orphanBucket)

        let orphanNoIndexDir = phoneB.peers.directory.appending(path: "orphan-no-index", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: orphanNoIndexDir, withIntermediateDirectories: true)
        try orphanBytes.write(to: orphanNoIndexDir.appending(path: "2026-08.json"))

        let corruptIndexDir = phoneB.peers.directory.appending(
            path: "orphan-corrupt-index", directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: corruptIndexDir, withIntermediateDirectories: true)
        try orphanBytes.write(to: corruptIndexDir.appending(path: "2026-08.json"))
        try Data("{not valid json".utf8).write(to: corruptIndexDir.appending(path: "index.json"))

        let unindexedMonthBucket = ReplayStoredBucket(
            month: "2026-06",
            tracks: [ReplayTrackEntry(id: "stale", title: "Stale", artist: "Stale", ms: 1_200_000, plays: 6)],
            days: [2: 1_200_000]
        )
        try ReplayBucketMath.canonicalBytes(unindexedMonthBucket).write(
            to: phoneB.peers.directory
                .appending(path: idA, directoryHint: .isDirectory)
                .appending(path: "2026-06.json")
        )

        phoneB.stats.peersChanged()
        XCTAssertEqual(phoneB.peers.buckets(for: "2026-08").count, 1)
        XCTAssertTrue(phoneB.peers.buckets(for: "2026-06").isEmpty)
        XCTAssertEqual(phoneB.stats.summary(for: .allTime, today: today).minutes, 15)

        // Pull prunes both orphan/corrupt peer directories from disk while keeping valid peer A.
        let pullOutcome = await phoneB.coordinator.runSync(push: false)
        XCTAssertEqual(pullOutcome, .done(uploaded: 0, downloaded: 0))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanNoIndexDir.path(percentEncoded: false)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: corruptIndexDir.path(percentEncoded: false)))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: phoneB.peers.directory.appending(path: idA, directoryHint: .isDirectory).path(
                    percentEncoded: false)
            )
        )
    }

    @MainActor
    func testDuplicateDriveFilesResolveDeterministicallyAndRemoveDeletesAllCopies() async throws {
        // 1. Direct DriveListing determinism across opposite API list orders, fractional ISO timestamps,
        // and equal-timestamp ID tie-breakers.
        let manifestProps = [
            DriveBackupWire.propertyKind: DriveBackupWire.kindDevice,
            DriveBackupWire.propertyDeviceId: "dup-dev"
        ]
        let monthProps = [
            DriveBackupWire.propertyKind: DriveBackupWire.kindReplay,
            DriveBackupWire.propertyDeviceId: "dup-dev",
            DriveBackupWire.propertyMonth: "2026-08"
        ]
        let olderManifest = DriveFile(
            id: "m-old",
            name: DriveBackupWire.manifestFileName(deviceId: "dup-dev"),
            md5: "md5-m-old",
            modifiedAt: "2026-08-01T00:00:00Z",
            sizeBytes: 100,
            properties: manifestProps
        )
        let newerManifest = DriveFile(
            id: "m-new",
            name: DriveBackupWire.manifestFileName(deviceId: "dup-dev"),
            md5: "md5-m-new",
            modifiedAt: "2026-08-01T00:00:00.500Z",
            sizeBytes: 120,
            properties: manifestProps
        )
        let tiedMonthA = DriveFile(
            id: "r-a",
            name: DriveBackupWire.monthFileName(deviceId: "dup-dev", month: "2026-08"),
            md5: "md5-r-a",
            modifiedAt: "2026-08-01T00:01:00Z",
            sizeBytes: 200,
            properties: monthProps
        )
        let tiedMonthB = DriveFile(
            id: "r-b",
            name: DriveBackupWire.monthFileName(deviceId: "dup-dev", month: "2026-08"),
            md5: "md5-r-b",
            modifiedAt: "2026-08-01T00:01:00Z",
            sizeBytes: 210,
            properties: monthProps
        )

        let forward = DriveListing(files: [olderManifest, newerManifest, tiedMonthA, tiedMonthB])
        let reversed = DriveListing(files: [tiedMonthB, tiedMonthA, newerManifest, olderManifest])
        XCTAssertEqual(forward.manifests["dup-dev"]?.id, "m-new")
        XCTAssertEqual(reversed.manifests["dup-dev"]?.id, "m-new")
        XCTAssertEqual(forward.months["dup-dev"]?["2026-08"]?.id, "r-b")
        XCTAssertEqual(reversed.months["dup-dev"]?["2026-08"]?.id, "r-b")
        XCTAssertEqual(Set(forward.filesForRemoval(deviceId: "dup-dev").map(\.id)), ["m-old", "m-new", "r-a", "r-b"])

        // 2. End-to-end sync picks the newest duplicate regardless of API order, and remove deletes ALL copies
        // so the device does not resurrect on the next sync.
        let drive = SharedFakeDriveAPI()
        let today = replayUTCDate(2026, 8, 20, 12)

        let oldBucket = ReplayStoredBucket(
            month: "2026-08",
            tracks: [ReplayTrackEntry(id: "old", title: "Old", artist: "Artist", ms: 300_000, plays: 2)],
            days: [5: 300_000]
        )
        let newBucket = ReplayStoredBucket(
            month: "2026-08",
            tracks: [ReplayTrackEntry(id: "new", title: "New", artist: "Artist", ms: 900_000, plays: 6)],
            days: [6: 900_000]
        )
        let oldEncoded = try DriveBackupWire.encodeBucket(oldBucket)
        let newEncoded = try DriveBackupWire.encodeBucket(newBucket)

        let oldManifestModel = DeviceManifest(
            deviceId: "dup-dev",
            name: "Old Name",
            ownerInstall: "inst-dup",
            updatedAt: 1_750_000_000_000,
            versionName: "1.6",
            months: ["2026-08": oldEncoded.hash],
            settings: [:]
        )
        let newManifestModel = DeviceManifest(
            deviceId: "dup-dev",
            name: "New Name",
            ownerInstall: "inst-dup",
            updatedAt: 1_750_000_100_000,
            versionName: "1.6",
            months: ["2026-08": newEncoded.hash],
            settings: [:]
        )

        await drive.seedRawFile(
            DriveFile(
                id: "dup-m-old",
                name: DriveBackupWire.manifestFileName(deviceId: "dup-dev"),
                md5: "md5-old-m",
                modifiedAt: "2026-08-01T00:00:00Z",
                sizeBytes: 100,
                properties: manifestProps
            ),
            data: try DriveBackupWire.encodeManifest(oldManifestModel)
        )
        await drive.seedRawFile(
            DriveFile(
                id: "dup-m-new",
                name: DriveBackupWire.manifestFileName(deviceId: "dup-dev"),
                md5: "md5-new-m",
                modifiedAt: "2026-08-01T00:00:05Z",
                sizeBytes: 100,
                properties: manifestProps
            ),
            data: try DriveBackupWire.encodeManifest(newManifestModel)
        )
        await drive.seedRawFile(
            DriveFile(
                id: "dup-r-old",
                name: DriveBackupWire.monthFileName(deviceId: "dup-dev", month: "2026-08"),
                md5: "md5-old-r",
                modifiedAt: "2026-08-01T00:00:00Z",
                sizeBytes: Int64(oldEncoded.compressed.count),
                properties: monthProps
            ),
            data: oldEncoded.compressed
        )
        await drive.seedRawFile(
            DriveFile(
                id: "dup-r-new",
                name: DriveBackupWire.monthFileName(deviceId: "dup-dev", month: "2026-08"),
                md5: "md5-new-r",
                modifiedAt: "2026-08-01T00:00:05Z",
                sizeBytes: Int64(newEncoded.compressed.count),
                properties: monthProps
            ),
            data: newEncoded.compressed
        )

        // Reverse API listing order so the older files appear last in raw API order.
        await drive.setReverseListOrder(true)

        let phone = try makeDevice(name: "My iPhone", drive: drive, now: today)
        try await phone.coordinator.completeSignIn(accessToken: "tok")
        _ = await phone.coordinator.chooseNewDevice(syncImmediately: true)

        guard case .loaded(let listed) = phone.coordinator.devices,
            let dupRemote = listed.first(where: { $0.deviceId == "dup-dev" })
        else {
            return XCTFail("Expected dup-dev in loaded devices")
        }
        XCTAssertEqual(dupRemote.name, "New Name")
        XCTAssertEqual(phone.stats.summary(for: .allTime, today: today).minutes, 15)

        // Removing dup-dev must delete ALL 4 duplicate Drive files so it does not resurrect.
        await phone.coordinator.remove(device: dupRemote)
        let remainingDupFiles = await drive.allStoredFiles().filter {
            $0.file.properties[DriveBackupWire.propertyDeviceId] == "dup-dev"
        }
        XCTAssertTrue(remainingDupFiles.isEmpty, "Expected all duplicate Drive files to be deleted")

        _ = await phone.coordinator.syncNow()
        if case .loaded(let afterRemove) = phone.coordinator.devices {
            XCTAssertFalse(afterRemove.contains(where: { $0.deviceId == "dup-dev" }))
        } else {
            XCTFail("Expected .loaded devices after sync, got \(phone.coordinator.devices)")
        }
        XCTAssertEqual(phone.stats.summary(for: .allTime, today: today).minutes, 0)
    }
}
