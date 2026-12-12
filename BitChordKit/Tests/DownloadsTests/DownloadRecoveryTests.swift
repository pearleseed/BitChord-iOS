import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Downloads

@MainActor
final class DownloadRecoveryTests: XCTestCase {
    func testDeniedAddonReceivesNoPlaylistProbesOrRetries() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), workers: 1)
        harness.resolver.allowsDownload = { _ in false }
        harness.resolver.answer { _, _ in
            ResolvedStream(url: URL(string: "https://addon.test/song.flac")!, origin: .addon, sourceConfigId: "a")
        }
        harness.manager.download(
            [song("a"), song("b")], as: DownloadTarget(id: "VL5", title: "Playlist", playlist: true))
        await harness.manager.waitUntilIdle()
        harness.manager.retry("a")
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(harness.resolver.requests.count, 3)
        XCTAssertTrue(harness.stub.requests.isEmpty)
    }

    func testRetryChecksTheReplacementStreamAfterARefusal() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        let refused = LockedFlag()
        let revoked = LockedFlag()
        harness.resolver.allowsDownload = { $0.sourceConfigId != "replacement" || !revoked.isSet }
        harness.resolver.answer { _, _ in
            let id = refused.isSet ? "replacement" : "original"
            return ResolvedStream(
                url: googleVideoURL(id, length: body.count), origin: .addon, mimeType: "audio/mp4",
                sourceConfigId: id)
        }
        harness.stub.register(host: youTubeHost) { request in
            if refused.set() { return .status(403) }
            if revoked.set() { return .failure(.networkConnectionLost) }
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("r"))
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(harness.resolver.requests.count, 2)
        XCTAssertEqual(ranges(harness.stub), ["bytes=0-999", "bytes=0-999"])
        XCTAssertNil(harness.library.savedFileURL(for: "r"))
    }

    func testAnUnknownTransportFailureRetriesTheSameRangeWithoutResolvingAgain() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        let dropped = LockedFlag()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=1000-1999", dropped.set() {
                return .failure(.unknown)
            }
            return try rangeResponder(body)(request)
        }

        harness.manager.enqueue(song("unknown"))
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(ranges(harness.stub), ["bytes=0-999", "bytes=1000-1999", "bytes=1000-1999", "bytes=2000-2999"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(harness.library.savedFileURL(for: "unknown"))), body)
        XCTAssertEqual(harness.resolver.requests.count, 1)
    }

    func testShortValidRangeResumesFromItsActualEnd() async throws {
        let body = pattern(2_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=0-999" {
                return .data(body.prefix(600), status: 206, headers: ["content-range": "bytes 0-599/2000"])
            }
            return try rangeResponder(body)(request)
        }

        harness.manager.enqueue(song("short"))
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(ranges(harness.stub), ["bytes=0-999", "bytes=600-1599", "bytes=1600-1999"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(harness.library.savedFileURL(for: "short"))), body)
    }

    func testMalformedOrTruncatedRangesCannotBecomeSavedTracks() async throws {
        let body = pattern(2_000)
        for header in ["bytes 0-999/2000", "bytes 0-899/1999", "bytes 0-899/bad", ""] {
            let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
            harness.serveYouTube(body)
            harness.stub.register(host: youTubeHost) { _ in
                .data(body.prefix(900), status: 206, headers: ["Content-Range": header])
            }
            harness.manager.enqueue(song("bad"))
            await harness.manager.waitUntilIdle()

            XCTAssertEqual(ranges(harness.stub), ["bytes=0-999"], header)
            XCTAssertNil(harness.library.savedFileURL(for: "bad"), header)
        }
    }

    func testAnIncorrectRangeCannotBeAppendedToTheDownload() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=1000-1999" {
                return .data(body.prefix(1_000), status: 206, headers: ["Content-Range": "bytes 0-999/3000"])
            }
            return try rangeResponder(body)(request)
        }

        harness.manager.enqueue(song("wrong-range"))
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(ranges(harness.stub), ["bytes=0-999", "bytes=1000-1999"])
        XCTAssertNil(harness.library.savedFileURL(for: "wrong-range"))
        XCTAssertEqual(
            harness.manager.session.item("wrong-range")?.progress,
            .failed(reason: "The server returned an unexpected byte range — try again"))
    }

    func testAPlaylistKeepsSuccessfulTracksWhenAnotherExhaustsItsTransportRetries() async throws {
        let body = pattern(1_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), workers: 1)
        harness.serveYouTube(body)
        let canRecover = LockedFlag()
        let failures = LockedCounter()
        harness.stub.register(host: youTubeHost) { request in
            if request.url?.query()?.contains("id=broken&") == true, !canRecover.isSet {
                _ = failures.next()
                return .failure(.unknown)
            }
            return try rangeResponder(body)(request)
        }

        harness.manager.download(
            [song("good"), song("broken")], as: DownloadTarget(id: "VL5", title: "Playlist", playlist: true))
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(failures.value, 3)
        XCTAssertEqual(harness.manager.session.item("good")?.progress, .done)
        XCTAssertEqual(
            harness.manager.session.item("broken")?.progress,
            .failed(reason: "The system couldn’t complete the download — try again (-1)"))
        XCTAssertNil(harness.library.savedFileURL(for: "broken"))
        XCTAssertTrue(harness.partFiles.isEmpty)

        _ = canRecover.set()
        harness.manager.retry("broken")
        await harness.manager.waitUntilIdle()

        for id in ["good", "broken"] {
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(harness.library.savedFileURL(for: id))), body)
            XCTAssertEqual(harness.manager.session.item(id)?.progress, .done)
        }
        XCTAssertEqual(harness.library.songs().map(\.videoId).sorted(), ["broken", "good"])
    }

    func testAnUnexpectedTransportCancellationLeavesARetryableFailure() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_000))
        harness.stub.register(host: youTubeHost) { _ in .failure(.cancelled) }

        harness.manager.enqueue(song("interrupted"))
        await harness.manager.waitUntilIdle()

        let reason = "The system cancelled the download — try again (-999)"
        XCTAssertEqual(harness.manager.active["interrupted"], .failed(reason: reason))
        XCTAssertEqual(harness.manager.session.item("interrupted")?.progress, .failed(reason: reason))
        XCTAssertEqual(ranges(harness.stub).count, 1)
        XCTAssertTrue(harness.partFiles.isEmpty)
    }

    func testLateCallbacksCannotCompleteTheReplacementForTheSameKey() async throws {
        let stub = URLProtocolStub()
        let start = LockedCounter()
        let firstResponse = Gate()
        let secondResponse = Gate()
        let body = Data([1, 2, 3])
        stub.register(host: "cdn.example") { _ in
            let gate = start.next() == 1 ? firstResponse : secondResponse
            gate.wait()
            return .data(body)
        }
        let root = try makeTemporaryDirectory()
        let staging = root.appending(path: "Staging")
        let transport = URLSessionDownloadTransport(configuration: stub.makeConfiguration(), stagingDirectory: staging)
        defer {
            firstResponse.open()
            secondResponse.open()
            transport.invalidate()
        }
        let request = URLRequest(url: URL(string: "https://cdn.example/song")!)
        let key = "same-job@0"

        let first = Task { try await transport.download(request, key: key, progress: nil) }
        await waitUntil("first transfer to start") { start.value == 1 }
        first.cancel()
        firstResponse.open()
        if case .failure(let error) = await first.result {
            XCTAssertTrue(error is CancellationError)
        } else {
            XCTFail("expected the first transfer to be cancelled")
        }

        let progress = LockedList<Int64>()
        let replacement = Task {
            try await transport.download(request, key: key) { received, _ in progress.append(received) }
        }
        await waitUntil("replacement transfer to start") { start.value == 2 }

        // Model callbacks from an older task independently of URLSession's delegate scheduling.
        let oldSession = URLSession(configuration: .ephemeral)
        defer { oldSession.invalidateAndCancel() }
        let oldTask = oldSession.downloadTask(with: request)
        oldTask.taskDescription = key
        let oldFile = root.appending(path: "old-download")
        try Data([0xFF]).write(to: oldFile)
        transport.urlSession(
            oldSession, downloadTask: oldTask, didWriteData: 999, totalBytesWritten: 999, totalBytesExpectedToWrite: 999
        )
        transport.urlSession(oldSession, downloadTask: oldTask, didFinishDownloadingTo: oldFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldFile.path()))
        transport.urlSession(oldSession, task: oldTask, didCompleteWithError: URLError(.cancelled))
        secondResponse.open()

        let result = try await replacement.value
        XCTAssertEqual(try Data(contentsOf: result.fileURL), body)
        XCTAssertFalse(progress.values.contains(999))
    }
}
