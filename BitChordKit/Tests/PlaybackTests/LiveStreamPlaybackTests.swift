import AVFoundation
import BitChordCore
import XCTest

@testable import Playback

/// The engine playing a real remote stream over HTTPS through a ``PlayableItem/Source/stream(_:)``
/// source: resolved on demand, opened with the stream's headers and MIME hint, seekable by range
/// requests. Skipped unless `BITCHORD_LIVE_TESTS=1`.
@MainActor
final class LiveStreamPlaybackTests: EngineTestCase {
    /// A long-lived public MP3 (served with byte ranges since 2011).
    nonisolated static let streamURL = URL(string: "https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3")!

    override func setUp() async throws {
        try await super.setUp()
        guard ProcessInfo.processInfo.environment["BITCHORD_LIVE_TESTS"] == "1" else {
            throw XCTSkip("live network test; set BITCHORD_LIVE_TESTS=1 to run")
        }
    }

    func testARemoteStreamPlaysSeeksAndReportsItsFormat() async throws {
        var resolutions = 0
        let item = PlayableItem(
            id: "live-stream", title: "SoundHelix Song 1", artist: "SoundHelix",
            source: .stream {
                await MainActor.run { resolutions += 1 }
                return ResolvedStream(
                    url: Self.streamURL,
                    origin: .addon,
                    mimeType: "audio/mpeg",
                    format: StreamFormat(codec: "mp3", kbps: 192),
                    headers: ["User-Agent": BitChordHTTP.UserAgent.app]
                )
            })
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("streaming", timeout: 30) { testHarness.engine.isPlaying && testHarness.engine.position > 1 }
        XCTAssertEqual(resolutions, 1, "resolved once, when it was needed")
        XCTAssertEqual(testHarness.engine.duration, 372, accuracy: 3)
        XCTAssertEqual(testHarness.engine.signalPath, .processed)
        XCTAssertGreaterThan(
            testHarness.processors[testHarness.engine.activeDeckID]?.frames ?? 0, 10_000,
            "the tap processes a remote stream too")

        await waitUntil("stats", timeout: 15) { testHarness.engine.stats?.codec != nil }
        XCTAssertEqual(testHarness.engine.stats?.codec, "mp3")
        XCTAssertEqual(testHarness.engine.stats?.sampleRateHz, 44_100)
        XCTAssertEqual(testHarness.engine.stats?.declared?.kbps, 192)

        // A seek far ahead is served by a range request, not by downloading up to it.
        testHarness.engine.seek(to: 200)
        await waitUntil("playing past the seek", timeout: 30) {
            testHarness.engine.isPlaying && testHarness.engine.position > 201
        }
        XCTAssertNil(testHarness.engine.lastError)
    }
}
