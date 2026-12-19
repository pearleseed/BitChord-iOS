import AVFoundation
import BitChordCore
import XCTest

@testable import Playback

/// Error recovery on the engine: a failed item is retried at its position through the injected
/// re-resolve closure, a permanently unplayable one is skipped, a vanished download is streamed.
@MainActor
final class PlaybackRecoveryEngineTests: EngineTestCase {
    struct AgeGated: PermanentPlaybackError {
        var verdict: String { "age-restricted" }
    }

    /// A file that claims to be audio and isn't.
    func garbage(_ name: String) throws -> URL {
        let url = directory.appendingPathComponent("\(name).m4a")
        try Data(repeating: 0x5A, count: 4_096).write(to: url)
        return url
    }

    func testAFailedItemIsRetriedThroughTheRecoveryClosure() async throws {
        let good = try ToneFile.tone(4, in: directory, name: "recover-good")
        let bad = try garbage("recover-bad")
        let item = PlayableItem(id: "recover", title: "R", artist: "A", source: .asset { AVURLAsset(url: bad) })
        let testHarness = harness(queue: [item])
        var reasons: [RecoveryReason] = []
        testHarness.engine.sourceRecovery = { failed, reason in
            XCTAssertEqual(failed.id, "recover")
            reasons.append(reason)
            return .file(good)
        }
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("recovered and playing") { testHarness.engine.isPlaying }
        XCTAssertEqual(reasons, [.retry(attempt: 1)])
        XCTAssertEqual(testHarness.delegate.failures.count, 1)
        XCTAssertEqual(testHarness.delegate.failures.first?.willRetry, true)
        XCTAssertEqual(testHarness.delegate.failures.first?.error.itemID, "recover")
        XCTAssertEqual(testHarness.delegate.changes.map(\.reason), [.requested], "a retry is not a new item")
        XCTAssertEqual(testHarness.engine.currentItem?.id, "recover")
        XCTAssertNil(testHarness.engine.lastError, "the error comes off once the retry plays")
    }

    /// A failure that was the connection's is told apart from one that was the file's, so the app
    /// keeps the copies on disk in full.
    func testARetryAfterANetworkFaultSaysSo() async throws {
        let good = try ToneFile.tone(4, in: directory, name: "recover-network")
        let item = PlayableItem(
            id: "network", title: "N", artist: "A", source: .asset { throw URLError(.networkConnectionLost) })
        let testHarness = harness(queue: [item])
        var reasons: [RecoveryReason] = []
        testHarness.engine.sourceRecovery = { _, reason in
            reasons.append(reason)
            return .file(good)
        }
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("recovered and playing") { testHarness.engine.isPlaying }
        XCTAssertEqual(reasons, [.retry(attempt: 1, networkFault: true)])
    }

    func testTheRetryResumesWhereTheStreamDied() async throws {
        let good = try ToneFile.tone(8, in: directory, name: "recover-position")
        let bad = try garbage("recover-position-bad")
        let item = PlayableItem(id: "recover-pos", title: "R", artist: "A", source: .asset { AVURLAsset(url: bad) })
        let testHarness = harness(queue: [item])
        testHarness.engine.sourceRecovery = { _, _ in .file(good) }
        testHarness.engine.load(item, startingAt: 3, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }
        XCTAssertGreaterThanOrEqual(
            testHarness.engine.position, 2.9, "a retry sounds like a hiccup, not the song starting over")
    }

    func testAnItemThatKeepsFailingIsSkippedAfterTwoRetries() async throws {
        let bad = try garbage("recover-dead")
        let dead = PlayableItem(id: "dead", title: "D", artist: "A", source: .asset { AVURLAsset(url: bad) })
        let next = try tone(3, name: "recover-next")
        let testHarness = harness(queue: [dead, next])
        var attempts: [RecoveryReason] = []
        testHarness.engine.sourceRecovery = { _, reason in
            attempts.append(reason)
            return nil // no alternative: the item's own factory is opened again
        }
        testHarness.engine.load(dead, playWhenReady: true)
        await waitUntil("moved past it", timeout: 6) { testHarness.engine.currentItem?.id == next.id }
        XCTAssertEqual(attempts, [.retry(attempt: 1), .retry(attempt: 2)])
        XCTAssertEqual(testHarness.delegate.failures.map(\.willRetry), [true, true, false])
        guard case .skippedUnplayable = testHarness.delegate.changes.last?.reason else {
            return XCTFail("expected a skip, got \(String(describing: testHarness.delegate.changes.last?.reason))")
        }
        await waitUntil("next playing") { testHarness.engine.isPlaying }
        XCTAssertTrue(testHarness.engine.playWhenReady, "an error doesn't clear the intent to play")
    }

    func testAPermanentVerdictSkipsAtOnce() async throws {
        let blocked = PlayableItem(id: "blocked", title: "B", artist: "A", source: .asset { throw AgeGated() })
        let next = try tone(3, name: "recover-after-verdict")
        let testHarness = harness(queue: [blocked, next])
        var asked = 0
        testHarness.engine.sourceRecovery = { _, _ in
            asked += 1
            return nil
        }
        testHarness.engine.load(blocked, playWhenReady: true)
        await waitUntil("skipped", timeout: 4) { testHarness.engine.currentItem?.id == next.id }
        XCTAssertEqual(asked, 0, "no retry for a track that can never play")
        XCTAssertEqual(testHarness.delegate.failures.count, 1)
        XCTAssertEqual(testHarness.delegate.failures.first?.willRetry, false)
        XCTAssertEqual(testHarness.delegate.failures.first?.error.isPermanent, true)
        XCTAssertEqual(testHarness.delegate.changes.last?.reason, .skippedUnplayable(reason: "age-restricted"))
    }

    func testAPermanentFailureWithNothingAfterItParksWithTheErrorShowing() async throws {
        let blocked = PlayableItem(id: "blocked-last", title: "B", artist: "A", source: .asset { throw AgeGated() })
        let testHarness = harness(queue: [blocked])
        testHarness.engine.load(blocked, playWhenReady: true)
        await waitUntil("failed") { testHarness.engine.lastError != nil && !testHarness.engine.isBuffering }
        XCTAssertEqual(testHarness.engine.lastError?.isPermanent, true)
        XCTAssertTrue(testHarness.engine.lastError?.message.contains("age-restricted") ?? false)
        XCTAssertEqual(testHarness.engine.currentItem?.id, "blocked-last")
    }

    func testAVanishedDownloadIsStreamedInstead() async throws {
        let stream = try ToneFile.tone(3, in: directory, name: "recover-stream")
        let missing = directory.appendingPathComponent("gone.m4a")
        let item = PlayableItem(id: "downloaded", title: "D", artist: "A", source: .file(missing))
        let testHarness = harness(queue: [item])
        var reasons: [RecoveryReason] = []
        testHarness.engine.sourceRecovery = { _, reason in
            reasons.append(reason)
            guard case .missingLocalFile = reason else { return nil }
            return .stream { ResolvedStream(url: stream, origin: .youtube, mimeType: "audio/x-caf") }
        }
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("streaming") { testHarness.engine.isPlaying }
        XCTAssertEqual(reasons, [.missingLocalFile(missing)])
        XCTAssertEqual(testHarness.engine.currentItem?.id, "downloaded")
    }
}

/// Stats for nerds as measured off the playing item.
@MainActor
final class PlaybackStatsEngineTests: EngineTestCase {
    func testAnAACFileReportsItsCodecRateAndBitrate() async throws {
        let url = try ToneFile.write(
            [.tone(frequency: 440, seconds: 3)], to: directory, name: "stats-aac", container: .aac(bitrate: 128_000))
        let item = PlayableItem(
            id: "stats-aac", title: "S", artist: "A", source: .file(url),
            declaredFormat: StreamFormat(codec: "aac", kbps: 128))
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("stats sampled") {
            testHarness.engine.stats?.itemID == item.id && testHarness.engine.stats?.codec != nil
        }
        let stats = try XCTUnwrap(testHarness.engine.stats)
        let entry = try XCTUnwrap(testHarness.engine.active.current)
        XCTAssertEqual(entry.localFormatStats?.codec, "aac")
        let refreshed = await PlaybackStatsSampler.sample(entry)
        XCTAssertEqual(refreshed, stats)
        XCTAssertEqual(stats.codec, "aac")
        XCTAssertEqual(stats.sampleRateHz, 44_100)
        XCTAssertEqual(stats.channels, 2)
        // The container's average rate: what the encoder actually spent, which on a pure sine is
        // far below the 128 kbps it was asked for.
        let rate = try XCTUnwrap(stats.estimatedBitrateKbps)
        XCTAssertGreaterThan(rate, 8)
        XCTAssertLessThanOrEqual(rate, 160)
        XCTAssertEqual(stats.declared?.kbps, 128)
        XCTAssertNotNil(stats.bitrateKbps)
    }

    func testAPCMFileShowsTheLosslessDataRate() async throws {
        let item = try tone(3, name: "stats-pcm")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: false)
        await waitUntil("stats sampled") { testHarness.engine.stats?.codec != nil }
        let stats = try XCTUnwrap(testHarness.engine.stats)
        XCTAssertEqual(stats.codec, "lpcm")
        XCTAssertEqual(stats.bitDepth, 32)
        XCTAssertEqual(stats.bitrateKbps, 44_100 * 2 * 32 / 1_000)
        XCTAssertEqual(stats.measuredFormat.sampleRateHz, 44_100)
    }

    func testStatsAreDroppedWhenTheItemChanges() async throws {
        let first = try tone(3, name: "stats-first")
        let second = try tone(3, frequency: 550, name: "stats-second")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.load(first, playWhenReady: false)
        await waitUntil("stats") { testHarness.engine.stats?.itemID == first.id }
        testHarness.engine.load(second, playWhenReady: false)
        XCTAssertNil(testHarness.engine.stats, "never the previous track's numbers under the new title")
        await waitUntil("new stats") { testHarness.engine.stats?.itemID == second.id }
    }

    func testCodecNamesFollowTheContainer() {
        XCTAssertEqual(PlaybackStatsSampler.codecName(kAudioFormatMPEG4AAC_HE), "aac")
        XCTAssertEqual(PlaybackStatsSampler.codecName(kAudioFormatFLAC), "flac")
        XCTAssertEqual(PlaybackStatsSampler.codecName(kAudioFormatAppleLossless), "alac")
        XCTAssertEqual(PlaybackStatsSampler.codecName(kAudioFormatEnhancedAC3), "ec-3")
        XCTAssertEqual(PlaybackStatsSampler.codecName(kAudioFormatOpus), "opus")
    }
}
