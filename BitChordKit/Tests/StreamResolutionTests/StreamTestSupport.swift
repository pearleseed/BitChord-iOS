import BitChordCore
import Foundation
import XCTest
import os

@testable import StreamResolution

// Test helpers private to this target. BitChordTestSupport is still a placeholder while Core is
// being written, so the URLProtocol stub lives here, named after the subsystem.

enum StreamFixture {
    static func url(_ name: String) -> URL {
        guard let url = Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil) else {
            fatalError("missing fixture \(name)")
        }
        return url
    }

    static func data(_ name: String) -> Data {
        guard let data = try? Data(contentsOf: url(name)) else { fatalError("unreadable fixture \(name)") }
        return data
    }

    static func string(_ name: String) -> String { String(repairingUTF8: data(name)) }

    static func playerResponse(_ name: String) throws -> PlayerResponse { try PlayerResponse.decode(data(name)) }

    /// The real player_ias script for 7460dd14, stored raw-deflated (it is ~3 MB).
    static let playerSource: String = {
        let compressed = data("player_ias_7460dd14.js.deflate") as NSData
        guard let inflated = try? compressed.decompressed(using: .zlib) else { fatalError("cannot inflate player") }
        return String(repairingUTF8: inflated as Data)
    }()

    static let playerHash = "7460dd14"
}

/// One canned answer.
struct StreamStubResponse: @unchecked Sendable {
    var status: Int = 200
    var headers: [String: String] = [:]
    var body = Data()
    /// Send the headers, then never the body: a stalled stream.
    var stallAfterHeaders = false
    var delay: TimeInterval = 0
    var error: Error?

    static func json(_ data: Data, status: Int = 200) -> StreamStubResponse {
        StreamStubResponse(status: status, headers: ["Content-Type": "application/json"], body: data)
    }

    static func text(_ text: String, status: Int = 200) -> StreamStubResponse {
        StreamStubResponse(status: status, headers: ["Content-Type": "text/html"], body: Data(text.utf8))
    }

    static func audio(bytes: Int, status: Int = 206, type: String = "audio/mp4") -> StreamStubResponse {
        var payload = Data(count: bytes)
        if bytes >= 8 { payload.replaceSubrange(4..<8, with: Data("ftyp".utf8)) }
        return StreamStubResponse(status: status, headers: ["Content-Type": type], body: payload)
    }
}

/// A recorded request, with its body read out of the stream URLSession hands a protocol.
struct StreamStubRequest {
    var request: URLRequest
    var body: Data?

    var url: URL { request.url! }
    var jsonBody: [String: Any]? { body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }
}

/// Routes requests to a handler and records them. One per test; isolated by a token header.
final class StreamStubServer: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [StreamStubRequest] = []
    private var handler: @Sendable (StreamStubRequest) -> StreamStubResponse
    let token = UUID().uuidString

    init(
        handler: @escaping @Sendable (StreamStubRequest) -> StreamStubResponse = { _ in StreamStubResponse(status: 404)
        }
    ) {
        self.handler = handler
    }

    func setHandler(_ handler: @escaping @Sendable (StreamStubRequest) -> StreamStubResponse) {
        lock.withLock { self.handler = handler }
    }

    var requests: [StreamStubRequest] { lock.withLock { recorded } }

    func requests(host: String) -> [StreamStubRequest] { requests.filter { $0.url.host == host } }

    func respond(to request: StreamStubRequest) -> StreamStubResponse {
        let handler = lock.withLock { () -> @Sendable (StreamStubRequest) -> StreamStubResponse in
            recorded.append(request)
            return self.handler
        }
        return handler(request)
    }

    lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StreamStubProtocol.self]
        configuration.httpAdditionalHeaders = [StreamStubProtocol.tokenHeader: token]
        StreamStubProtocol.register(self)
        return URLSession(configuration: configuration)
    }()
}

final class StreamStubProtocol: URLProtocol, @unchecked Sendable {
    static let tokenHeader = "X-Stream-Stub-Token"
    private static let servers = OSAllocatedUnfairLock(initialState: [String: StreamStubServer]())
    private let stoppedFlag = OSAllocatedUnfairLock(initialState: false)
    private var stopped: Bool { stoppedFlag.withLock { $0 } }

    static func register(_ server: StreamStubServer) {
        servers.withLock { $0[server.token] = server }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let token = request.value(forHTTPHeaderField: Self.tokenHeader) ?? ""
        guard let server = Self.servers.withLock({ $0[token] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let recorded = StreamStubRequest(request: request, body: Self.body(of: request))
        let response = server.respond(to: recorded)
        let deliver: @Sendable () -> Void = { [weak self] in
            guard let self, !self.stopped else { return }
            if let error = response.error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            var headers = response.headers
            headers["Content-Length"] = headers["Content-Length"] ?? String(response.body.count)
            guard
                let url = self.request.url,
                let http = HTTPURLResponse(
                    url: url, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: headers)
            else { return }
            self.client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            if response.stallAfterHeaders { return }
            // Delivered in slices so streaming readers see a stream, not one blob.
            var offset = 0
            while offset < response.body.count && !self.stopped {
                let end = min(offset + 4096, response.body.count)
                self.client?.urlProtocol(self, didLoad: response.body.subdata(in: offset..<end))
                offset = end
            }
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if response.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + response.delay, execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() { stoppedFlag.withLock { $0 = true } }

    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}

/// A fixed signed-in session, or none.
struct FixedAuthProvider: StreamAuthProvider {
    var session: StreamAuthSession?
    func streamAuthSession() async -> StreamAuthSession? { session }
}

/// A clock tests can move.
final class StreamTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_790_000_000)) { current = start }

    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
    var function: @Sendable () -> Date { { [self] in self.now } }
}

extension XCTestCase {
    /// Skips unless BITCHORD_LIVE_TESTS=1, as the README requires for tests that touch real services.
    func requireLiveTests() throws {
        guard ProcessInfo.processInfo.environment["BITCHORD_LIVE_TESTS"] == "1" else {
            throw XCTSkip("live test; set BITCHORD_LIVE_TESTS=1 to run against the real service")
        }
    }
}
