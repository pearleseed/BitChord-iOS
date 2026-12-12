import XCTest

@testable import Automix

extension AutomixAudioDecoderTests {

    func testAudioRecoveredFromAPartialFileStaysOnItsTimeline() async throws {
        // Clicks every half second over a tone bed (so the AAC payload, not the header's padding,
        // is what the cut lands in), cut at 60%: the reader fails partway and the rest is re-read
        // in short ranges, which must line up with what came before.
        let rate = 44_100.0
        var samples = [Float](repeating: 0, count: Int(30 * rate))
        SyntheticAudio.addTone(into: &samples, frequency: 220, start: 0, seconds: 30, sampleRate: rate, gain: 0.15)
        for click in stride(from: 0.25, to: 30, by: 0.5) {
            SyntheticAudio.addTone(
                into: &samples, frequency: 3_000, start: click, seconds: 0.004, sampleRate: rate, gain: 0.8)
        }
        let whole = directory.appendingPathComponent("clicks.m4a")
        try SyntheticAudio.write(mono: samples, sampleRate: rate, to: whole)
        let data = try Data(contentsOf: whole)
        let head = directory.appendingPathComponent("clicks-head.m4a")
        try data.prefix(Int(Double(data.count) * 0.6)).write(to: head)

        let pcm = try await unwrapAsync(await AutomixAudioDecoder.decodeMono(head))
        XCTAssertGreaterThan(pcm.durationSeconds, 12, "the recovery pass reaches close to the cut")
        var checked = 0
        for click in stride(from: 0.25, to: pcm.durationSeconds - 0.5, by: 0.5) {
            // The loudest sample within 50 ms of where the click was written.
            let centre = Int((click - pcm.startSeconds) * pcm.sampleRate)
            let window = max(0, centre - 2205)..<min(pcm.samples.count, centre + 2205)
            guard let peak = window.max(by: { abs(pcm.samples[$0]) < abs(pcm.samples[$1]) }) else { continue }
            let found = pcm.startSeconds + Double(peak) / pcm.sampleRate
            XCTAssertEqual(found, click + 0.002, accuracy: 0.004, "click at \(click)s")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 20)
    }

    func testRemoteAssetsAreFetchedThenDecoded() async throws {
        let url = try stereoTones(extension: "m4a")
        let body = try Data(contentsOf: url)
        let session = StubURLProtocol.session { request in
            XCTAssertEqual(request.url?.host, "cdn.example.com")
            return (200, ["Content-Type": "audio/mp4"], body)
        }
        let fetcher = AutomixRemoteAudioFetcher(session: session, directory: directory)
        let remote = try XCTUnwrap(URL(string: "https://cdn.example.com/audio/stream"))
        let pcm = try await unwrapAsync(await AutomixAudioDecoder.decodeStereo(remote, fetcher: fetcher))
        XCTAssertEqual(pcm.durationSeconds, 4, accuracy: 0.1)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter {
            $0.hasPrefix("automix-")
        }
        XCTAssertTrue(leftovers.isEmpty, "the temporary copy is removed after decoding")
    }

    func testRemoteFetchAsksForOnlyTheOpeningWhenBounded() async throws {
        let recorder = RangeRecorder()
        let session = StubURLProtocol.session { request in
            recorder.range = request.value(forHTTPHeaderField: "Range")
            return (206, ["Content-Type": "audio/mpeg"], Data(repeating: 1, count: 16))
        }
        let fetcher = AutomixRemoteAudioFetcher(session: session, directory: directory, maxBytes: 1024)
        let local = try await fetcher.localCopy(of: try XCTUnwrap(URL(string: "https://cdn.example.com/a")))
        XCTAssertEqual(recorder.range, "bytes=0-1023")
        XCTAssertEqual(local.pathExtension, "mp3", "the MIME type supplies the extension AVFoundation needs")
    }

    func testRemoteFetchSendsTheStreamsHeadersAndPatchesItsOpening() async throws {
        let body = Data((0..<4096).map { UInt8($0 % 251) })
        let recorder = HeaderRecorder()
        let session = StubURLProtocol.session { request in
            recorder.headers = request.allHTTPHeaderFields ?? [:]
            return (200, ["Content-Type": "audio/mp4"], body)
        }
        let patches = PatchCounter()
        let fetcher = AutomixRemoteAudioFetcher(
            session: session,
            directory: directory,
            headers: ["Origin": "https://music.youtube.com", "X-Goog-Visitor-Id": "abc"],
            patchHead: { data in
                patches.count += 1
                // What YouTubeMP4InitSegment.patchDurations does in miniature: header bytes zeroed
                // in place, length unchanged.
                data.replaceSubrange(8..<12, with: [0, 0, 0, 0])
            }
        )
        let local = try await fetcher.localCopy(
            of: try XCTUnwrap(URL(string: "https://rr1.googlevideo.com/videoplayback?itag=140")))
        XCTAssertEqual(recorder.headers["Origin"], "https://music.youtube.com")
        XCTAssertEqual(recorder.headers["X-Goog-Visitor-Id"], "abc")
        XCTAssertEqual(local.pathExtension, "mp4", "googlevideo URLs have no extension; the MIME type supplies one")
        XCTAssertEqual(patches.count, 1)
        let written = try Data(contentsOf: local)
        XCTAssertEqual(written.count, body.count)
        XCTAssertEqual(Array(written[8..<12]), [0, 0, 0, 0])
        XCTAssertEqual(written[0..<8], body[0..<8])
        XCTAssertEqual(written[12...], body[12...])
    }

    func testAPatchThatChangesNothingLeavesTheCopyAlone() async throws {
        let body = Data(repeating: 7, count: 512)
        let session = StubURLProtocol.session { _ in (200, ["Content-Type": "audio/mpeg"], body) }
        let fetcher = AutomixRemoteAudioFetcher(session: session, directory: directory, patchHead: { _ in })
        let local = try await fetcher.localCopy(of: try XCTUnwrap(URL(string: "https://cdn.example.com/a.mp3")))
        XCTAssertEqual(try Data(contentsOf: local), body)
    }

    func testRemoteErrorsAreReported() async throws {
        let session = StubURLProtocol.session { _ in (404, [:], Data()) }
        let fetcher = AutomixRemoteAudioFetcher(session: session, directory: directory)
        do {
            _ = try await fetcher.localCopy(of: try XCTUnwrap(URL(string: "https://cdn.example.com/gone.mp3")))
            XCTFail("expected an error")
        } catch let error as AutomixRemoteAudioFetcher.FetchError {
            XCTAssertEqual(error, .httpStatus(404))
        }
        let decoded = await AutomixAudioDecoder.decodeMono(
            try XCTUnwrap(URL(string: "https://cdn.example.com/gone.mp3")), fetcher: fetcher)
        XCTAssertNil(decoded)
    }
}

private final class RangeRecorder: @unchecked Sendable {
    var range: String?
}

final class HeaderRecorder: @unchecked Sendable {
    var headers: [String: String] = [:]
}

final class PatchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// `XCTUnwrap` for an async-produced optional.
func unwrapAsync<T>(
    _ value: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line
) async throws -> T {
    let resolved = try await value()
    return try XCTUnwrap(resolved, file: file, line: line)
}

/// A URLProtocol stub for tests that must not touch the network.
final class StubURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (Int, [String: String], Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func session(_ handler: @escaping Handler) -> URLSession {
        let token = UUID().uuidString
        lock.lock()
        handlers[token] = handler
        lock.unlock()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Stub-Token": token]
        return URLSession(configuration: configuration)
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let token = request.value(forHTTPHeaderField: "X-Stub-Token") ?? ""
        Self.lock.lock()
        let handler = Self.handlers[token]
        Self.lock.unlock()
        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let (status, headers, body) = handler(request)
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
