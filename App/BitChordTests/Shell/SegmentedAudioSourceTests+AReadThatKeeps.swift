import AVFoundation
import AudioCache
import BitChordCore
import XCTest

@testable import BitChord

extension SegmentedAudioSourceTests {

    /// A read that keeps stalling fails as timed out, which the loader retries from where it got to.
    /// The next pass of read-ahead also asks only for what is still missing.
    @MainActor
    func testAReadThatKeepsStallingFailsAfterItsCutsAndKeepsWhatArrived() async throws {
        let reads = RequestLog()
        let windows = StallWindows()
        let attempts = SegmentedAudioSource.maxCuts + 1
        let source = try await layOut(
            reading: audio(bodies, log: reads, hanging: "seg1.m4s", after: 100, reads: attempts), windows: windows)
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let key = AudioCacheKey.substitute(videoId: "segmented15", atmosAllowed: true)

        let first = Task { await cache.cacheCompletely(key, source: source) }
        for attempt in 1...attempts {
            await waitUntil("read \(attempt) of the second segment") {
                reads.requests(for: "seg1.m4s").count == attempt
            }
            windows.end()
        }
        let firstWhole = await first.value
        XCTAssertFalse(firstWhole)
        let kept = await cache.cachedRanges(of: key)
        XCTAssertEqual(kept, [0..<Int64(secondSegment + 100 * attempts)], "everything that arrived")

        let secondWhole = await cache.cacheCompletely(key, source: source)

        XCTAssertTrue(secondWhole)
        let reader = await cache.reader(for: key, requireComplete: true)
        let onDisk = await reader?.read(at: 0, count: expectedFile.count)
        XCTAssertEqual(onDisk, expectedFile)
        let asked = reads.requests(for: "seg1.m4s").compactMap { $0 }
        XCTAssertEqual(asked.count, attempts + 1)
        for (earlier, later) in zip(asked, asked.dropFirst()) {
            XCTAssertEqual(later.lowerBound, earlier.lowerBound + 100, "each from where the last stopped")
        }
    }

    /// A connection lost mid-segment: what came before it stays on disk, and isn't asked for again.
    func testAFailedReadKeepsWhatArrivedAndTheNextReadAsksOnlyForTheRest() async throws {
        let reads = RequestLog()
        let source = try await layOut(
            reading: audio(
                bodies, log: reads, hanging: "seg1.m4s", after: 1_000, failure: URLError(.networkConnectionLost)))
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let key = AudioCacheKey.substitute(videoId: "segmented16", atmosAllowed: true)

        let firstWhole = await cache.cacheCompletely(key, source: source)

        XCTAssertFalse(firstWhole)
        let kept = await cache.cachedRanges(of: key)
        XCTAssertEqual(kept, [0..<Int64(secondSegment + 1_000)])

        let secondWhole = await cache.cacheCompletely(key, source: source)

        XCTAssertTrue(secondWhole)
        let asked = reads.requests(for: "seg1.m4s").compactMap { $0 }
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(asked.last?.lowerBound, asked.first.map { $0.lowerBound + 1_000 })
        XCTAssertEqual(reads.requests(for: "seg0.m4s").count, 1, "the segment already there isn't read again")
    }

    /// The player and read-ahead on one range share one read, through a stall too: one request for
    /// the opening and one for the rest, however many are listening.
    @MainActor
    func testTwoReadersOfOneRangeShareOneReadAcrossAStall() async throws {
        let reads = RequestLog()
        let windows = StallWindows()
        let source = try await layOut(
            reading: audio(bodies, log: reads, hanging: "seg1.m4s", after: 1_000), windows: windows)
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let key = AudioCacheKey.substitute(videoId: "segmented17", atmosAllowed: true)

        let one = Task { await cache.cacheCompletely(key, source: source) }
        await waitUntil("the second segment is being read") { !reads.requests(for: "seg1.m4s").isEmpty }
        let two = Task { await cache.cacheCompletely(key, source: source) }
        // Wait for the second reader to reach the hung read cleanly.
        await settleAsyncTasks(ticks: 16)
        XCTAssertEqual(reads.requests(for: "seg1.m4s").count, 1, "the second reader joins")
        windows.end()
        let (oneWhole, twoWhole) = await (one.value, two.value)

        XCTAssertTrue(oneWhole)
        XCTAssertTrue(twoWhole)
        let asked = reads.requests(for: "seg1.m4s").compactMap { $0 }
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(asked.last?.lowerBound, asked.first.map { $0.lowerBound + 1_000 })
        XCTAssertEqual(reads.requests(for: "seg0.m4s").count, 1)
    }

    /// Links can go stale during a stall. The stream is found again and the read carries on from
    /// the byte reached, on the fresh link.
    @MainActor
    func testAResumeRefusedForItsLinkFindsTheStreamAgainAndCarriesOnFromTheByteReached() async throws {
        let current = Locked(linked("stale", playlist))
        let reads = RequestLog()
        let windows = StallWindows()
        let serve = audio(bodies, log: reads, hanging: "seg1.m4s", after: 1_000)
        let sources = SegmentedSources(
            playlistText: { _, _ in current.value }, fetch: server(bodies, log: RequestLog()),
            readSegment: { url, headers, range, deliver in
                if url.lastPathComponent == "seg1.m4s", url.query == "token=stale",
                    !reads.requests(for: "seg1.m4s").isEmpty
                {
                    throw AudioCacheError.httpStatus(403, url: url)
                }
                try await serve(url, headers, range, deliver)
            }, stallTimer: { try await windows.wait() })
        let finds = Locked(0)
        let fresh = linked("fresh", playlist)
        let resolved = stream
        let made = await sources.source(for: stream) {
            finds.value += 1
            current.value = fresh
            return resolved
        }
        let source = try XCTUnwrap(made)

        let reading = Task { try await source.read(0..<source.contentLength) }
        await waitUntil("the second segment is being read") { !reads.requests(for: "seg1.m4s").isEmpty }
        windows.end()
        let read = try await reading.value

        XCTAssertEqual(read, expectedFile)
        XCTAssertEqual(finds.value, 1)
        let asked = reads.requests(for: "seg1.m4s").compactMap { $0 }
        XCTAssertEqual(asked.count, 2, "the refused ask brings nothing and isn't logged")
        XCTAssertEqual(asked.last?.lowerBound, asked.first.map { $0.lowerBound + 1_000 })
    }

    /// A skip or a seek stops the request. A read ended by cancelling isn't taken for one that
    /// ended early, which would ask for the rest.
    @MainActor
    func testCancellingAReadStopsItsRequestAndAsksForNothingMore() async throws {
        let reads = RequestLog()
        let serve = audio(bodies, log: reads, hanging: "seg1.m4s", after: 1_000)
        let stopped = Locked(false)
        let source = try await layOut(reading: { url, headers, range, deliver in
            try await serve(url, headers, range, deliver)
            if url.lastPathComponent == "seg1.m4s" { stopped.value = true }
        })

        let reading = Task { for try await _ in source.stream(0..<source.contentLength) {} }
        await waitUntil("the second segment is being read") { !reads.requests(for: "seg1.m4s").isEmpty }
        reading.cancel()

        await waitUntil("the request is stopped") { stopped.value }
        await settleAsyncTasks(ticks: 16)
        XCTAssertEqual(reads.requests(for: "seg1.m4s").count, 1)
        XCTAssertTrue(reads.requests(for: "seg2.m4s").isEmpty)
    }

    // MARK: The same over HTTP

    private func http(
        _ answer: @escaping ScriptedCDN.Script, windows: StallWindows = StallWindows()
    ) async throws
        -> SegmentedAudioSource
    {
        let text = playlist
        let sources = SegmentedSources(
            session: ScriptedCDN.session(answer), localPlaylist: { _ in text }, stallTimer: { try await windows.wait() }
        )
        let made = await sources.source(for: stream)
        return try XCTUnwrap(made)
    }

    @MainActor
    func testOverHTTPAHungSegmentArrivesAsItComesAndResumesWithARangeForTheRest() async throws {
        let bodies = self.bodies
        let log = RequestLog()
        let hung = Locked(false)
        let windows = StallWindows()
        let source = try await http(
            { request in
                let answer = ScriptedCDN.ranged(request, bodies, log: log)
                // The first audio read of the second segment sends a kilobyte and hangs.
                guard request.url?.lastPathComponent == "seg1.m4s", answer.body.count > SegmentedAudioSource.headBytes,
                    !hung.value
                else { return answer }
                hung.value = true
                var hanging = answer
                hanging.body = answer.body.prefix(1_000)
                hanging.hangs = true
                return hanging
            }, windows: windows)

        let received = Locked(Data())
        let reading = Task {
            for try await piece in source.stream(0..<source.contentLength) { received.value.append(piece) }
        }
        let reached = secondSegment + 1_000
        await waitUntil("what arrived is handed over while the segment hangs") { received.value.count == reached }
        windows.end()
        try await reading.value

        XCTAssertEqual(received.value, expectedFile)
        let audio = log.requests(for: "seg1.m4s").compactMap { $0 }.filter { $0.count > SegmentedAudioSource.headBytes }
        XCTAssertEqual(audio.count, 2)
        XCTAssertEqual(
            audio.last?.lowerBound, audio.first.map { $0.lowerBound + 1_000 },
            "the Range header asks from the byte reached")
        XCTAssertEqual(audio.last?.upperBound, audio.first?.upperBound)
    }

    /// A server sending the whole segment for any range: only the bytes asked for go on.
    func testOverHTTPAServerIgnoringRangesStillGivesTheBytesAskedFor() async throws {
        let bodies = self.bodies
        let source = try await http({ request in
            ScriptedCDN.Answer(status: 200, headers: [:], body: bodies[request.url?.lastPathComponent ?? ""] ?? Data())
        })

        let read = try await source.read(0..<source.contentLength)

        XCTAssertEqual(read, expectedFile)
    }

    /// A refusal still reads as one, so the link refresh sees it, and a portal's page isn't audio.
    func testOverHTTPARefusalAndAPortalsPageAreNotTakenForAudio() async throws {
        let bodies = self.bodies
        let served = Locked(ScriptedCDN.Answer?.none)
        let source = try await http({ request in
            let answer = ScriptedCDN.ranged(request, bodies, log: RequestLog())
            return answer.body.count > SegmentedAudioSource.headBytes ? (served.value ?? answer) : answer
        })

        served.value = ScriptedCDN.Answer(status: 403, headers: [:], body: Data())
        do {
            _ = try await source.read(0..<source.contentLength)
            XCTFail("a refused segment fails the read")
        } catch AudioCacheError.httpStatus(let code, _) {
            XCTAssertEqual(code, 403)
        }

        served.value = ScriptedCDN.Answer(
            status: 200, headers: ["Content-Type": "text/html"], body: Data("<html>sign in</html>".utf8))
        do {
            _ = try await source.read(0..<source.contentLength)
            XCTFail("a page is not a segment")
        } catch AudioCacheError.badResponse {
        }
    }

    func testOnlyPlaylistsAreLaidOut() {
        XCTAssertTrue(SegmentedAudioSource.handles(stream))
        let file = ResolvedStream(
            url: URL(string: "https://cdn.example/track.flac")!, origin: .addon, mimeType: "audio/flac",
            format: StreamFormat(codec: "flac"))
        XCTAssertFalse(SegmentedAudioSource.handles(file))
    }
}

final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(name: String, range: Range<Int64>?)] = []
    func record(_ name: String, _ range: Range<Int64>?) { lock.withLock { entries.append((name, range)) } }
    func requests(for name: String) -> [Range<Int64>?] {
        lock.withLock { entries.filter { $0.name == name }.map(\.range) }
    }
    var count: Int { lock.withLock { entries.count } }
}

/// Stall windows a test ends by hand, so a read is judged when the test says, not on a clock.
final class StallWindows: @unchecked Sendable {
    private let lock = NSLock()
    var ends = 0
    private var startedCount = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    /// How many windows have begun.
    var started: Int { lock.withLock { startedCount } }

    /// Ends the window running now, or the next to begin.
    func end() {
        let waiter: CheckedContinuation<Void, any Error>? = lock.withLock {
            if !waiters.isEmpty { return waiters.removeFirst().continuation }
            ends += 1
            return nil
        }
        waiter?.resume()
    }

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result: Result<Void, any Error>? = lock.withLock {
                    startedCount += 1
                    if ends > 0 {
                        ends -= 1
                        return .success(())
                    }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    waiters.append((id, continuation))
                    return nil
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            let pending = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index).continuation
            }
            pending?.resume(throwing: CancellationError())
        }
    }
}

/// A CDN behind a session, answering as the test's script says, up to hanging mid-body.
private final class ScriptedCDN: URLProtocol {
    struct Answer: Sendable {
        var status: Int
        var headers: [String: String]
        var body: Data
        var hangs = false
    }
    typealias Script = @Sendable (URLRequest) -> Answer

    private static let lock = NSLock()
    nonisolated(unsafe) private static var script: Script?

    /// One script at a time: XCTest runs a class's tests one after another.
    static func session(_ answer: @escaping Script) -> URLSession {
        lock.withLock { script = answer }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScriptedCDN.self]
        return URLSession(configuration: configuration)
    }

    /// `bodies` answered by name, as a CDN answers: a 206 for a range, stating the whole size.
    static func ranged(_ request: URLRequest, _ bodies: [String: Data], log: RequestLog) -> Answer {
        let name = request.url?.lastPathComponent ?? ""
        let body = bodies[name] ?? Data()
        guard let header = request.value(forHTTPHeaderField: "Range") else {
            log.record(name, nil)
            return Answer(status: 200, headers: [:], body: body)
        }
        let bounds = header.dropFirst("bytes=".count).split(separator: "-").compactMap { Int64($0) }
        let range = bounds[0]..<min(bounds[1] + 1, Int64(body.count))
        log.record(name, range)
        return Answer(
            status: 206, headers: ["Content-Range": "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(body.count)"],
            body: body.subdata(in: Int(range.lowerBound)..<Int(range.upperBound)))
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let answer = Self.lock.withLock({ Self.script })?(request),
            let response = HTTPURLResponse(
                url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !answer.body.isEmpty { client?.urlProtocol(self, didLoad: answer.body) }
        if !answer.hangs { client?.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {}
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
