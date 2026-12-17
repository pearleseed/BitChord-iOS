import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Integrations

/// Regression tests for stale gateway callbacks, suspended artwork resolution,
/// and close/clear races on `DiscordGatewaySocket` and `DiscordPresenceClient`.
final class DiscordPresenceStaleCallbackTests: XCTestCase {
    private let base = URL(string: "wss://gateway.test/?v=9&encoding=json")!

    func testStaleSendActivityWaitingForReadyNeverOverwritesLaterClearAndTrackB() async throws {
        let gateway = StaleCallbackGateway()
        let socket = makeSocket(gateway)

        let presenceA = makePresence(title: "Track A")
        let presenceB = makePresence(title: "Track B")

        let pushA = Task { await socket.sendActivity(presenceA) }
        await gateway.hello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)

        // While READY has not arrived yet: pause/clear, then skip to Track B.
        await socket.clearActivity()
        let pushB = Task { await socket.sendActivity(presenceB) }
        // Let pushB register as the latest generation on the actor before READY arrives.
        try await waitUntil("Track B is recorded as pending presence") {
            await socket.lastPresenceDetails == "Track B"
        }

        await gateway.ready(on: 0)
        await pushA.value
        await pushB.value
        try await Task.sleep(nanoseconds: 100_000_000)

        let sentPresences = await gateway.sentPresences(on: 0)
        XCTAssertEqual(sentPresences.map { $0.activities?.first??.details }, ["Track B"])

        await socket.close()
    }

    func testClearActivityWhileWaitingForReadyPreventsStalePushFromSendingOnReady() async throws {
        let gateway = StaleCallbackGateway()
        let socket = makeSocket(gateway)

        let presenceA = makePresence(title: "Track A")
        let pushA = Task { await socket.sendActivity(presenceA) }
        try await gateway.waitForConnection(0)

        await socket.clearActivity()
        await gateway.hello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)
        await gateway.ready(on: 0)
        await pushA.value
        try await Task.sleep(nanoseconds: 100_000_000)

        let sentPresences = await gateway.sentPresences(on: 0)
        XCTAssertFalse(
            sentPresences.contains { $0.activities?.first??.details == "Track A" },
            "cleared presence A must never be sent when READY arrives later"
        )

        await socket.close()
    }

    func testCloseBeforeReadyPreventsQueuedPresenceFromSending() async throws {
        let gateway = StaleCallbackGateway()
        let socket = makeSocket(gateway)

        let pushA = Task { await socket.sendActivity(makePresence(title: "Track A")) }
        await gateway.hello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)

        await socket.close()
        await gateway.ready(on: 0)
        await pushA.value

        let sentPresences = await gateway.sentPresences(on: 0)
        XCTAssertTrue(sentPresences.isEmpty)
    }

    func testSuspendedArtworkFetchFromOlderUpdateSongCannotOverwriteNewerTrackOrClose() async throws {
        let gateway = StaleCallbackGateway()
        let socket = makeSocket(gateway)
        let artworkGate = SuspendedArtworkProtocol.Gate()
        let session = artworkGate.makeSession()
        let client = DiscordPresenceClient(token: "TOKEN", session: session, socket: socket)

        let songA = Song(
            videoId: "song-a", title: "Track A", artist: "Artist A",
            thumbnailUrl: "https://artwork.test/a.jpg", durationText: "3:00"
        )
        let songB = Song(
            videoId: "song-b", title: "Track B", artist: "Artist B",
            thumbnailUrl: "https://artwork.test/b.jpg", durationText: "3:00"
        )

        // Start Track A; its external-assets fetch suspends inside makePresence.
        let taskA = Task {
            await client.updateSong(songA, currentPositionMs: 0, durationMs: 180_000)
        }
        try await artworkGate.waitForRequests(count: 1)

        // While A is suspended on artwork: skip to B, let B finish artwork & connect.
        let taskB = Task {
            await client.updateSong(songB, currentPositionMs: 0, durationMs: 180_000)
        }
        try await artworkGate.waitForRequests(count: 2)
        artworkGate.completeRequest(at: 1, assetPath: "123/art-b")

        await gateway.hello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)
        await gateway.ready(on: 0)
        await taskB.value

        // Now resolve A's suspended artwork fetch without cancelling taskA.
        artworkGate.completeRequest(at: 0, assetPath: "123/art-a")
        await taskA.value
        try await Task.sleep(nanoseconds: 100_000_000)

        let titles = await gateway.sentPresences(on: 0).compactMap { $0.activities?.first??.details }
        XCTAssertEqual(titles, ["Track B"], "stale Track A must not overwrite Track B when its artwork resolves")

        // Now test close() while an artwork fetch is suspended.
        let songC = Song(
            videoId: "song-c", title: "Track C", artist: "Artist C",
            thumbnailUrl: "https://artwork.test/c.jpg", durationText: "3:00"
        )
        let taskC = Task {
            await client.updateSong(songC, currentPositionMs: 0, durationMs: 180_000)
        }
        try await artworkGate.waitForRequests(count: 3)
        await client.close()
        artworkGate.completeRequest(at: 2, assetPath: "123/art-c")
        await taskC.value

        let connected = await client.isConnected()
        XCTAssertFalse(connected, "closed client must not reconnect when a stale artwork fetch resolves")
    }

    func testReconnectWhileNewTrackArtworkInFlightDoesNotReplayPreviousTrack() async throws {
        let gateway = StaleCallbackGateway()
        let socket = makeSocket(gateway)
        let artworkGate = SuspendedArtworkProtocol.Gate()
        let client = DiscordPresenceClient(token: "TOKEN", session: artworkGate.makeSession(), socket: socket)

        let songA = Song(
            videoId: "song-a", title: "Track A", artist: "Artist A",
            thumbnailUrl: "https://artwork.test/a.jpg", durationText: "3:00"
        )
        let songB = Song(
            videoId: "song-b", title: "Track B", artist: "Artist B",
            thumbnailUrl: "https://artwork.test/b.jpg", durationText: "3:00"
        )

        let taskA = Task {
            await client.updateSong(songA, currentPositionMs: 0, durationMs: 180_000)
        }
        try await artworkGate.waitForRequests(count: 1)
        artworkGate.completeRequest(at: 0, assetPath: "123/art-a")

        await gateway.hello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)
        await gateway.ready(on: 0)
        await taskA.value
        try await waitUntil("Track A is sent on initial session") {
            await gateway.sentPresences(on: 0).contains { $0.activities?.first??.details == "Track A" }
        }

        // Drop connectivity, then skip A -> B while B's artwork fetch stays suspended.
        await gateway.dropFromServer(on: 0)
        let taskB = Task {
            await client.updateSong(songB, currentPositionMs: 0, durationMs: 180_000)
        }
        try await artworkGate.waitForRequests(count: 2)

        // Reconnect completes RESUMED/READY while B's artwork is still in flight; Track A must NOT replay.
        await gateway.hello(on: 1)
        try await gateway.waitForOp(.resume, on: 1)
        await gateway.resumed(on: 1)
        try await Task.sleep(nanoseconds: 50_000_000)

        let sentBeforeArtwork = await gateway.sentPresences(on: 1)
        XCTAssertTrue(
            sentBeforeArtwork.isEmpty,
            "reconnecting while Track B artwork is in flight must not replay stale Track A"
        )

        artworkGate.completeRequest(at: 1, assetPath: "123/art-b")
        await taskB.value

        let sentOnReconnect = await gateway.sentPresences(on: 1).compactMap { $0.activities?.first??.details }
        XCTAssertEqual(sentOnReconnect, ["Track B"])

        await client.close()
    }

    func testBeginTeardownAndClientGenerationRejectOlderSendActivityActorHop() async throws {
        let gateway = StaleCallbackGateway()
        let socket = makeSocket(gateway)

        // Simulate a newer clearActivity(clientGeneration: 2) landing on the socket before an older
        // sendActivity(clientGeneration: 1) completes its actor hop.
        await socket.clearActivity(clientGeneration: 2)
        await socket.sendActivity(makePresence(title: "Track A"), clientGeneration: 1)

        let pending = await socket.lastPresenceDetails
        let connections = await gateway.connectionCount()
        XCTAssertNil(pending)
        XCTAssertEqual(connections, 0, "stale clientGeneration must never dial or overwrite a newer clear")

        // Also verify beginTeardown() on DiscordPresenceClient prevents suspended updateSong from sending.
        let artworkGate = SuspendedArtworkProtocol.Gate()
        let client = DiscordPresenceClient(token: "TOKEN", session: artworkGate.makeSession(), socket: socket)
        let songA = Song(
            videoId: "song-a", title: "Track A", artist: "Artist A",
            thumbnailUrl: "https://artwork.test/a.jpg", durationText: "3:00"
        )
        let taskA = Task {
            await client.updateSong(songA, currentPositionMs: 0, durationMs: 180_000)
        }
        try await artworkGate.waitForRequests(count: 1)

        client.beginTeardown()
        artworkGate.completeRequest(at: 0, assetPath: "123/art-a")
        await taskA.value
        await client.clear()
        await client.close()

        let dialedAfterTeardown = await gateway.connectionCount()
        XCTAssertEqual(dialedAfterTeardown, 0, "beginTeardown must prevent suspended updateSong from connecting")
    }

    private func waitUntil(
        _ what: String,
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !(await condition()) {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - Helpers

    private func makeSocket(_ gateway: StaleCallbackGateway) -> DiscordGatewaySocket {
        DiscordGatewaySocket(
            token: "TOKEN",
            gatewayURL: base,
            configuration: DiscordGatewaySocket.Configuration(
                initialBackoffNanoseconds: 20_000_000,
                maxBackoffNanoseconds: 100_000_000,
                sessionWaitNanoseconds: 5_000_000_000,
                staleGraceNanoseconds: 60_000_000_000
            ),
            makeTransport: { url in await gateway.dial(url) },
            backoffSleep: { ns in try? await Task.sleep(nanoseconds: ns) }
        )
    }

    private func makePresence(title: String) -> DiscordPresence {
        DiscordPresence(
            activities: [DiscordActivity(name: "BitChord", state: "Artist", details: title)],
            status: "online"
        )
    }
}

private actor StaleCallbackGateway {
    private var transports: [StaleCallbackTransport] = []

    func connectionCount() -> Int { transports.count }

    func dial(_ url: URL) -> StaleCallbackTransport {
        let transport = StaleCallbackTransport()
        transports.append(transport)
        return transport
    }

    func waitForConnection(_ index: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(5)
        while transports.count <= index {
            if Date() > deadline {
                XCTFail("timed out waiting for connection \(index)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func hello(on index: Int, file: StaticString = #filePath, line: UInt = #line) async {
        try? await waitForConnection(index, file: file, line: line)
        await transports[index].push(#"{"op":10,"d":{"heartbeat_interval":41250}}"#)
    }

    func ready(on index: Int) async {
        guard transports.indices.contains(index) else { return }
        await transports[index].push(
            #"{"op":0,"s":1,"t":"READY","d":{"session_id":"SID","resume_gateway_url":"wss://resume.test"}}"#
        )
    }

    func resumed(on index: Int) async {
        guard transports.indices.contains(index) else { return }
        await transports[index].push(#"{"op":0,"s":2,"t":"RESUMED","d":{}}"#)
    }

    func dropFromServer(on index: Int) async {
        guard transports.indices.contains(index) else { return }
        await transports[index].close()
    }

    func waitForOp(_ op: DiscordOpCode, on index: Int, file: StaticString = #filePath, line: UInt = #line) async throws
    {
        try await waitForConnection(index, file: file, line: line)
        let transport = transports[index]
        let deadline = Date().addingTimeInterval(5)
        while !(await transport.sentOps().contains(op)) {
            if Date() > deadline {
                XCTFail("timed out waiting for op \(op) on \(index)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func sentPresences(on index: Int) async -> [DiscordPresence] {
        guard transports.indices.contains(index) else { return [] }
        return await transports[index].sentPresences()
    }
}

private actor StaleCallbackTransport: DiscordGatewayTransport {
    private var inbox: [Result<String, Error>] = []
    private var waiter: CheckedContinuation<String, Error>?
    private var sent: [String] = []
    private var closed = false

    func push(_ text: String) {
        if let waiter {
            self.waiter = nil
            waiter.resume(with: .success(text))
        } else {
            inbox.append(.success(text))
        }
    }

    func sentOps() -> [DiscordOpCode] {
        sent.compactMap { (try? DiscordGatewayPayload.decode($0))?.operation }
    }

    func sentPresences() -> [DiscordPresence] {
        sent.compactMap { text -> DiscordPresence? in
            guard let payload = try? DiscordGatewayPayload.decode(text),
                payload.operation == .presenceUpdate,
                let data = try? DiscordGatewayPayload.encoder.encode(payload.payloadData)
            else { return nil }
            return try? JSONDecoder().decode(DiscordPresence.self, from: data)
        }
    }

    func send(_ text: String) async throws {
        if closed { throw DiscordTransportClosed() }
        sent.append(text)
    }

    func receive() async throws -> String {
        if !inbox.isEmpty { return try inbox.removeFirst().get() }
        if closed { throw DiscordTransportClosed() }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    func close() async {
        closed = true
        if let waiter {
            self.waiter = nil
            waiter.resume(throwing: DiscordTransportClosed())
        }
    }
}

private final class SuspendedArtworkProtocol: URLProtocol, @unchecked Sendable {
    final class Gate: @unchecked Sendable {
        fileprivate static let header = "X-Suspended-Artwork-Gate"
        private static let lock = NSLock()
        nonisolated(unsafe) private static var registry: [String: WeakGate] = [:]

        private let id = UUID().uuidString
        private let lock = NSLock()
        private var pending: [SuspendedArtworkProtocol] = []

        init() {
            Self.lock.withLock { Self.registry[id] = WeakGate(self) }
        }

        deinit {
            _ = Self.lock.withLock { Self.registry.removeValue(forKey: id) }
        }

        func makeSession() -> URLSession {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [SuspendedArtworkProtocol.self]
            config.httpAdditionalHeaders = [Self.header: id]
            return URLSession(configuration: config)
        }

        fileprivate static func gate(for request: URLRequest) -> Gate? {
            guard let id = request.value(forHTTPHeaderField: header) else { return nil }
            return lock.withLock { registry[id]?.gate }
        }

        fileprivate func enqueue(_ proto: SuspendedArtworkProtocol) {
            lock.withLock { pending.append(proto) }
        }

        func waitForRequests(count: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
            let deadline = Date().addingTimeInterval(5)
            while lock.withLock({ pending.count }) < count {
                if Date() > deadline {
                    XCTFail("timed out waiting for \(count) artwork requests", file: file, line: line)
                    throw CancellationError()
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        func completeRequest(at index: Int, assetPath: String) {
            let proto = lock.withLock { pending[index] }
            proto.complete(assetPath: assetPath)
        }
    }

    private final class WeakGate {
        weak var gate: Gate?
        init(_ gate: Gate) { self.gate = gate }
    }

    private let lock = NSLock()
    private var stopped = false

    override static func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: Gate.header) != nil
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let gate = Gate.gate(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        gate.enqueue(self)
    }

    override func stopLoading() {
        lock.withLock { stopped = true }
    }

    func complete(assetPath: String) {
        let isStopped = lock.withLock { stopped }
        guard !isStopped, let url = request.url else { return }
        let body = Data(#"[{"url":"https://x","external_asset_path":"\#(assetPath)"}]"#.utf8)
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
