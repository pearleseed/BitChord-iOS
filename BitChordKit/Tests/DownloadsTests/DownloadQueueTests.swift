import BitChordCore
import BitChordTestSupport
import Foundation
import Observation
import XCTest

@testable import Downloads

// The queue end to end: resolver → ranged googlevideo transfers through URLSession download tasks
// (URLProtocolStub standing in for the network) → part file → tags → library. No Android unit
// test covers DownloadService or Downloads.run; these pin the behaviour those files describe.

final class LookupCount: @unchecked Sendable {
    let lock = NSLock()
    var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}

@MainActor
func fraction(_ manager: DownloadManager, _ id: String) -> Double? {
    if case .running(let fraction) = manager.active[id] { return fraction }
    return nil
}

/// Progress, cancel, retry: what a download does between the tap and the file.
@MainActor
final class DownloadTransferTests: XCTestCase {

}

extension DownloadTransferTests {
    /// Bounded ranges, each carrying the client's own headers, progress in step with the bytes, and
    /// the file byte-for-byte what the server holds.
    func testARangedDownloadReportsProgressAndSavesEveryByte() async throws {
        let body = pattern(5_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=2000-2999" { gate.wait() }
            return try rangeResponder(body)(request)
        }

        harness.manager.enqueue(song("p", title: "Progress"))
        XCTAssertEqual(harness.manager.active["p"], .queued)
        await waitUntil("two ranges in") { (fraction(harness.manager, "p") ?? 0) >= 0.4 }
        XCTAssertEqual(try XCTUnwrap(fraction(harness.manager, "p")), 0.4, accuracy: 0.001)
        XCTAssertEqual(harness.manager.session.item("p")?.progress, .running(fraction: 0.4))
        XCTAssertEqual(harness.manager.session.state.fraction, 0.4, accuracy: 0.001)
        XCTAssertEqual(harness.partFiles.count, 1, "the bytes so far sit in a hidden part file")
        XCTAssertNil(harness.library.savedFileURL(for: "p"), "nothing is published before the last byte")
        gate.open()
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(
            ranges(harness.stub),
            ["bytes=0-999", "bytes=1000-1999", "bytes=2000-2999", "bytes=3000-3999", "bytes=4000-4999"])
        for request in harness.stub.requests where request.url?.host() == youTubeHost {
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "User-Agent"), "com.google.android.apps.youtube.vr.oculus/1.65.10")
        }
        let file = try XCTUnwrap(harness.library.savedFileURL(for: "p"))
        XCTAssertEqual(file.lastPathComponent, "Artist - Progress.m4a")
        XCTAssertEqual(try Data(contentsOf: file), body)
        XCTAssertNil(harness.manager.active["p"], "a saved track leaves the active map; the library answers for it")
        XCTAssertEqual(harness.manager.session.item("p")?.progress, .done)
        XCTAssertFalse(harness.manager.session.state.busy)
        XCTAssertEqual(harness.library.songs().first?.downloadFormat, "AAC · 130 kbps")
        XCTAssertTrue(harness.partFiles.isEmpty)
    }

    /// A running download called off stops, leaves no part file and no row behind.
    func testCancellingARunningDownloadDeletesItsPartFileAndItsRow() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=1000-1999" { gate.wait() }
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("c"))
        await waitUntil("the second range to be asked for") { ranges(harness.stub).count == 2 }
        XCTAssertEqual(harness.partFiles.count, 1)

        harness.manager.cancel("c")
        gate.open()
        await harness.manager.waitUntilIdle()
        // The cancelled task cleans up after the queue has already let it go.
        await waitUntil("the part file to go") { harness.partFiles.isEmpty }

        XCTAssertNil(harness.manager.active["c"])
        XCTAssertNil(harness.manager.session.item("c"), "a cancelled download isn't a row to check on")
        XCTAssertNil(harness.library.savedFileURL(for: "c"))
        XCTAssertTrue(harness.partFiles.isEmpty)
        let names = try FileManager.default.contentsOfDirectory(
            atPath: harness.library.store.tracksDirectory.path(percentEncoded: false))
        XCTAssertTrue(names.isEmpty, "\(names)")
        XCTAssertFalse(ranges(harness.stub).contains("bytes=2000-2999"))
    }

    /// Cancelling a track still waiting its turn means it is never resolved at all.
    func testCancellingAQueuedTrackNeverFetchesIt() async throws {
        let body = pattern(2_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000, workers: 1)
        harness.serveYouTube(body)
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            gate.wait()
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("first"))
        harness.manager.enqueue(song("second"))
        await waitUntil("the first track's transfer") { !ranges(harness.stub).isEmpty }
        XCTAssertEqual(harness.manager.active["second"], .queued)
        harness.manager.cancel("second")
        gate.open()
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(harness.resolver.songs.map(\.videoId), ["first"])
        XCTAssertNotNil(harness.library.savedFileURL(for: "first"))
        XCTAssertNil(harness.library.savedFileURL(for: "second"))
        XCTAssertEqual(harness.manager.session.state.items.map(\.videoId), ["first"])
    }

    /// A dropped connection is retried; the file comes out whole, with no range written twice.
    func testATransientFailureIsRetriedAndTheFileIsWhole() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        let dropped = LockedFlag()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=1000-1999", dropped.set() {
                return .failure(.networkConnectionLost)
            }
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("t"))
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(ranges(harness.stub), ["bytes=0-999", "bytes=1000-1999", "bytes=1000-1999", "bytes=2000-2999"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(harness.library.savedFileURL(for: "t"))), body)
        XCTAssertEqual(harness.resolver.requests.count, 1, "a network blip is not a reason to resolve again")
    }

    /// A URL that served its opening and then refuses has had its identity stood down: resolve once
    /// more and carry on from the same byte.
    func testARefusedRangeReResolvesOnceAndCarriesOn() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        let refused = LockedFlag()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=1000-1999", refused.set() { return .status(403) }
            return try rangeResponder(body)(request)
        }
        // The resolver is told before it is asked again, so it doesn't hand the same identity back.
        let told = LockedList<String>()
        let asked = harness.resolver
        harness.manager.refusalHandler = { url, status in
            told.append("\(status) \(url.host() ?? "") after \(asked.requests.count) resolve(s)")
        }
        harness.manager.enqueue(song("r"))
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(told.values, ["403 \(youTubeHost) after 1 resolve(s)"])
        XCTAssertEqual(harness.resolver.requests.count, 2)
        XCTAssertEqual(ranges(harness.stub), ["bytes=0-999", "bytes=1000-1999", "bytes=1000-1999", "bytes=2000-2999"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(harness.library.savedFileURL(for: "r"))), body)
    }

    /// The second refusal is a failure, said in words, with nothing half-written left behind.
    func testASecondRefusalFailsTheRowWithAReadableReason() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") != "bytes=0-999" { return .status(403) }
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("f"))
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(harness.manager.active["f"], .failed(reason: "Download refused after 1000B (HTTP 403)"))
        XCTAssertEqual(harness.manager.session.state.failed, 1)
        XCTAssertTrue(harness.manager.session.state.visible, "a failure is something to be told about")
        XCTAssertNil(harness.library.savedFileURL(for: "f"))
        XCTAssertTrue(harness.partFiles.isEmpty)
    }

    /// A failure a user can read says which fault it was, not one message for every network error.
    func testANetworkFaultIsNamedByItsCode() {
        XCTAssertTrue(DownloadManager.friendly(URLError(.notConnectedToInternet)).contains("(-1009)"))
        XCTAssertTrue(DownloadManager.friendly(URLError(.timedOut)).contains("(-1001)"))
    }

    /// A transfer the app couldn't keep is a storage fault, said as one — not as a network error
    /// that would send a user chasing a connection problem that isn't there.
    func testAStagingFailureIsNamedForStorageNotTheNetwork() async throws {
        let root = try makeTemporaryDirectory()
        // The transport's staging directory is occupied by a file, so no finished transfer can be
        // kept. (Named to avoid colliding with the store's own Staging folder on a case-blind
        // file system.)
        let blocked = root.appending(path: "occupied")
        try Data([0x00]).write(to: blocked)
        let stub = URLProtocolStub()
        let body = pattern(1_500)
        stub.register(host: youTubeHost, rangeResponder(body))

        let defaults = EphemeralDefaults()
        let settings = AppSettings(defaults: defaults.defaults, credentials: InMemoryCredentialStore())
        let manager = DownloadManager(
            settings: settings,
            resolver: FakeResolver { song, _ in
                ResolvedStream(
                    url: googleVideoURL(song.videoId, length: body.count), origin: .youtube,
                    mimeType: "audio/mp4; codecs=\"mp4a.40.2\"", format: StreamFormat(codec: "aac", kbps: 130))
            },
            network: FakeNetworkMonitor(.wifi),
            transport: URLSessionDownloadTransport(configuration: stub.makeConfiguration(), stagingDirectory: blocked),
            library: DownloadLibrary(store: DownloadStore(root: root)),
            http: stub.makeSession()
        )
        manager.enqueue(song("s"))
        await manager.waitUntilIdle()

        XCTAssertEqual(manager.active["s"], .failed(reason: "Couldn't save the download to this device's storage"))
        XCTAssertFalse(ranges(stub).isEmpty, "the transfer itself was fine; the fault was in keeping it")
    }

    /// A failure, and the steps that led to it, are filed against the track in the shareable
    /// in-app log ("Copy log"), so a user can send why their device failed.
    func testAFailureAndItsPathLandInTheShareableTrackLog() async throws {
        try await TrackLog.$current.withValue(TrackLog(writesDiagnosticLog: false)) {
            let body = pattern(3_000)
            let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
            harness.serveYouTube(body)
            harness.stub.register(host: youTubeHost) { request in
                if request.value(forHTTPHeaderField: "Range") != "bytes=0-999" { return .status(403) }
                return try rangeResponder(body)(request)
            }
            harness.manager.enqueue(song("f"))
            await harness.manager.waitUntilIdle()

            XCTAssertEqual(harness.manager.active["f"], .failed(reason: "Download refused after 1000B (HTTP 403)"))
            let lines = TrackLog.shared.heldLines.filter { $0.track == "f" }.map(\.text)
            XCTAssertTrue(
                lines.contains { $0.contains("downloading f") && $0.contains(".m4a") },
                "the chosen route is in the log: \(lines)")
            XCTAssertTrue(lines.contains { $0.contains("HTTP 403") }, "the refused range is in the log: \(lines)")
            XCTAssertTrue(
                lines.contains { $0.contains("download failed for f") && $0.contains("HTTP 403") },
                "the failure itself is in the log: \(lines)")
        }
    }

    /// Resolving again can land on another format; splicing it onto the first would be a file of
    /// the right length that doesn't play.
    func testAStreamWhoseLengthMovesOnReResolveFails() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        let calls = LockedCounter()
        harness.resolver.answer { song, _ in
            let length = calls.next() == 1 ? body.count : body.count + 500
            return ResolvedStream(
                url: googleVideoURL(song.videoId, length: length), origin: .youtube, mimeType: "audio/mp4",
                format: StreamFormat(codec: "aac", kbps: 130))
        }
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=1000-1999" { return .status(403) }
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("m"))
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(harness.manager.active["m"], .failed(reason: "The stream changed mid-download — try again"))
    }
}

extension DownloadTransferTests {

    /// Retrying a failed track from the manager is the same errand: one row, reset, then done.
    func testRetryingAFailedTrackReplacesItsRowAndFinishes() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.manager.enqueue(song("again", title: "Again"))
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(harness.manager.active["again"], .failed(reason: "No downloadable audio for this track"))

        harness.serveYouTube(pattern(1_500))
        harness.manager.retry("again")
        XCTAssertEqual(harness.manager.session.item("again")?.progress, .queued)
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(harness.manager.session.state.items.count, 1)
        XCTAssertEqual(harness.manager.session.item("again")?.progress, .done)
        XCTAssertNotNil(harness.library.savedFileURL(for: "again"))
        harness.manager.dismissFailure("again")
        XCTAssertNil(harness.manager.active["again"])
    }

    /// A second tap on a track already queued or running is a no-op, not a second download.
    func testTappingTwiceQueuesOnce() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_000))
        harness.manager.enqueue(song("twice"))
        harness.manager.enqueue(song("twice"))
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(harness.resolver.requests.count, 1)
        XCTAssertEqual(harness.manager.session.state.items.count, 1)
    }

    /// Four tracks at a time, as on Android; the rest wait their turn.
    func testNoMoreThanTheConfiguredNumberOfTracksRunAtOnce() async throws {
        let body = pattern(1_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), workers: 2)
        harness.serveYouTube(body)
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            gate.wait()
            return try rangeResponder(body)(request)
        }
        func runningCount() -> Int {
            harness.manager.active.values.filter { if case .running = $0 { return true } else { return false } }.count
        }
        for id in ["w1", "w2", "w3"] { harness.manager.enqueue(song(id)) }
        await waitUntil("two running") { runningCount() == 2 }
        for _ in 0..<8 { await Task.yield() }
        XCTAssertEqual(runningCount(), 2)
        XCTAssertEqual(harness.manager.active["w3"], .queued)
        XCTAssertEqual(Set(harness.resolver.songs.map(\.videoId)), ["w1", "w2"], "the third isn't even looked up yet")
        gate.open()
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(harness.library.songs().count, 3)
    }
}
