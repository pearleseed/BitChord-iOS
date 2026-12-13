import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Integrations

/// Ports ScrobbleOutboxTest.kt against real JSON persistence and stubbed provider HTTP.
@MainActor
final class ScrobbleOutboxTests: XCTestCase {
    private let store = JSONFileStore(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
    private let stub = URLProtocolStub()
    private var state = ScrobbleSession(
        listener: "a", online: true,
        lastFM: LastFMConfiguration(apiKey: "app", secret: "secret", sessionKey: "private-session"),
        listenBrainzToken: "private-token")
    private let start: Int64 = 1_700_000_000_123

    override func setUp() async throws {
        let directory = store.directory
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    }

    private func respond(_ responder: @escaping URLProtocolStub.Responder) {
        stub.register(matching: { _ in true }, responder)
    }

    private func box(at time: Double = 0) -> ScrobbleOutbox {
        ScrobbleOutbox(store: store, session: stub.makeSession(), now: { time }, jitter: { _ in 0 })
    }

    private func enqueueBoth(_ box: ScrobbleOutbox) async throws {
        let event = ScrobbleTracker.ScrobbleEvent(
            artist: "A", title: "Song", album: nil, durationSeconds: 180, timestamp: start / 1000)
        try await box.enqueue(event, for: state)
        try await box.enqueue(
            Song(videoId: "id", title: "Song", artist: "A"), startMs: start, endMs: start + 180_000,
            primaryArtistOnly: false, for: state)
    }

    func testRestartAfterAcknowledgement() async throws {
        state.online = false
        let first = box()
        try await enqueueBoth(first)
        _ = try await first.drain { self.state }
        XCTAssertTrue(stub.requests.isEmpty)
        let file = try XCTUnwrap(store.fileNames().first)
        let text = try String(contentsOf: store.url(for: file), encoding: .utf8)
        XCTAssertFalse(text.contains("private-"))
        state.online = true
        respond { _ in .failure(.notConnectedToInternet) }
        let restarted = box()
        try await enqueueBoth(restarted)
        let delay = try await restarted.drain { self.state }
        XCTAssertEqual(delay, 30)
        XCTAssertEqual(stub.requests.count, 2)
        respond { _ in .json("{}") }
        _ = try await box(at: 29).drain { self.state }
        XCTAssertEqual(stub.requests.count, 2)
        _ = try await box(at: 30).drain { self.state }
        _ = try await box(at: 100).drain { self.state }
        XCTAssertEqual(stub.requests.count, 4)
        let requests = stub.requests.suffix(2)
        let last = try XCTUnwrap(requests.first { $0.url?.host == "ws.audioscrobbler.com" }?.httpBody)
        XCTAssertTrue(
            String(decoding: last, as: UTF8.self).removingPercentEncoding?.contains("timestamp[0]=1700000000") == true)
        let brainz = try XCTUnwrap(requests.first { $0.url?.host == "api.listenbrainz.org" }?.httpBody)
        let json = String(decoding: brainz, as: UTF8.self)
        XCTAssertTrue(json.contains(#""listened_at":1700000000"#))
        XCTAssertTrue(json.contains(#""start_ms":1700000000123"#))
        XCTAssertTrue(json.contains(#""end_ms":1700000180123"#))
    }

    func testOnlyMatchingListenerAndEnabledProviderCanDrain() async throws {
        let queue = box()
        try await enqueueBoth(queue)
        respond { _ in .json("{}") }
        state.listener = nil
        _ = try await queue.drain { self.state }
        state.listener = "b"
        _ = try await queue.drain { self.state }
        XCTAssertTrue(stub.requests.isEmpty)
        state.listener = "a"
        state.lastFMEnabled = false
        _ = try await queue.drain { self.state }
        XCTAssertEqual(stub.requests.map { $0.url?.host }, ["api.listenbrainz.org"])
        state.lastFMEnabled = true
        _ = try await queue.drain { self.state }
        XCTAssertEqual(stub.requests.last?.url?.host, "ws.audioscrobbler.com")
    }

    private struct LockedCredentials: CredentialStoring {
        func data(forKey key: String) throws -> Data? { throw KeychainError.unexpectedStatus(-25308) }
        func setData(_ data: Data?, forKey key: String) {}
    }

    func testRestoringWithUnavailableCredentialsDoesNotForgetQueuedListens() async throws {
        try await enqueueBoth(box())
        let original = state
        state.listener = nil
        state.lastFM.sessionKey = nil
        state.listenBrainzToken = ""
        _ = try await box().drain { self.state }
        let settings = AppSettings(
            defaults: UserDefaults(suiteName: UUID().uuidString)!, credentials: LockedCredentials())
        state = ScrobbleSession(listener: "a", online: true, settings: settings)
        _ = try await box().drain { self.state }
        XCTAssertTrue(stub.requests.isEmpty)
        state = original
        respond { _ in .json("{}") }
        _ = try await box().drain { self.state }
        XCTAssertEqual(stub.requests.count, 2)
    }

    func testSignOutAndCredentialReplacementForgetOldListens() async throws {
        let queue = box()
        try await enqueueBoth(queue)
        let original = state
        state.lastFM.sessionKey = nil
        state.listenBrainzToken = "different"
        _ = try await queue.drain { self.state }
        state = original
        _ = try await box().drain { self.state }
        XCTAssertTrue(stub.requests.isEmpty)
    }

    func testLastFMTerminalErrorDoesNotBlockListenBrainzRateLimitRetry() async throws {
        let queue = box()
        try await enqueueBoth(queue)
        respond { request in
            request.url?.host == "api.listenbrainz.org" ? .status(429) : .json(#"{"error":9,"message":"invalid"}"#)
        }
        let delay = try await queue.drain { self.state }
        XCTAssertEqual(delay, 900)
        respond { _ in .status(403) }
        let next = try await box(at: 900).drain { self.state }
        XCTAssertNil(next)
        XCTAssertEqual(stub.requests.count, 3)
        XCTAssertEqual(stub.requests.last?.url?.host, "api.listenbrainz.org")
    }

    func testEightAttemptsAcrossRestarts() async throws {
        try await enqueueBoth(box())
        respond { request in
            request.url?.host == "api.listenbrainz.org" ? .status(503) : .json(#"{"error":11,"message":"busy"}"#)
        }
        var now = 0.0
        for delay in [30.0, 60, 120, 240, 480, 960, 1920] {
            let next = try await box(at: now).drain { self.state }
            XCTAssertEqual(next, delay)
            now += delay
        }
        let next = try await box(at: now).drain { self.state }
        XCTAssertNil(next)
        _ = try await box(at: now + 10000).drain { self.state }
        XCTAssertEqual(stub.requests.count, 16)
    }

    func testCapacityKeepsNewestPlaysAndRecoversReadableUniqueRows() async throws {
        let queue = box()
        try await enqueueBoth(queue)
        let file = try XCTUnwrap(store.fileNames().first)
        let saved = try Data(contentsOf: store.url(for: file))
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [[String: Any]])
        var row = try XCTUnwrap(rows.first)
        var key = try XCTUnwrap(row["key"] as? [String: Any])
        var records = [[String: Any]]()
        for index in 0..<500 {
            key["timestamp"] = 1_700_000_000 + index
            row["key"] = key
            records.append(row)
        }
        records += [row, ["bad": true]]
        try JSONSerialization.data(withJSONObject: records).write(to: store.url(for: file))
        let restarted = box()
        let next = ScrobbleTracker.ScrobbleEvent(
            artist: "A", title: "Song", album: nil, durationSeconds: 180, timestamp: 1_700_000_500)
        try await restarted.enqueue(next, for: state)
        let data = try Data(contentsOf: store.url(for: file))
        let pending = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let timestamps = pending.compactMap { ($0["key"] as? [String: Any])?["timestamp"] as? Int }
        XCTAssertEqual(timestamps, Array(1_700_000_001...1_700_000_500))
    }

    func testRecoverySkipsUnsafeRetryCountsAndDurations() async throws {
        try await enqueueBoth(box())
        let file = store.url(for: "pending.json")
        let data = try Data(contentsOf: file)
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        rows[0]["attempts"] = Int.max
        rows[1]["durationSeconds"] = Int.max
        try JSONSerialization.data(withJSONObject: rows).write(to: file)
        let next = ScrobbleTracker.ScrobbleEvent(
            artist: "A", title: "New", album: nil, durationSeconds: 90, timestamp: start / 1000)
        try await box().enqueue(next, for: state)
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]]
        XCTAssertEqual(saved?.count, 1)
    }

    func testUnreadableFileDoesNotPreventAnotherListen() async throws {
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: store.url(for: "pending.json"))
        try await enqueueBoth(box())
        respond { _ in .json("{}") }
        _ = try await box().drain { self.state }
        XCTAssertEqual(stub.requests.count, 2)
    }

    func testSwitchDuringDrainPausesRemainingEvents() async throws {
        let queue = box()
        try await enqueueBoth(queue)
        respond { _ in .json("{}") }
        _ = try await queue.drain {
            if !self.stub.requests.isEmpty { self.state.listener = "b" }
            return self.state
        }
        XCTAssertEqual(stub.requests.count, 1)
        state.listener = "a"
        _ = try await box().drain { self.state }
        XCTAssertEqual(stub.requests.map { $0.url?.host }, ["ws.audioscrobbler.com", "api.listenbrainz.org"])
    }

    func testBackoffAndJitterCaps() {
        XCTAssertEqual(ScrobbleOutbox.backoff(attempt: 1, jitter: { $0 }), 36)
        XCTAssertEqual(ScrobbleOutbox.backoff(attempt: 5, jitter: { $0 }), 540)
        XCTAssertEqual(ScrobbleOutbox.backoff(attempt: 20, jitter: { _ in 0 }), 21600)
    }
}
