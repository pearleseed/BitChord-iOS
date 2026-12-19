import BitChordCore
import StreamResolution
import XCTest

@testable import AudioCache

extension ReadAheadTests {
    private struct RefusingSource: AudioRangeDataSource {
        let calls: Calls
        func contentInfo() async throws -> AudioContentInfo {
            calls.record("resolve")
            throw StreamResolutionError.permanentlyUnplayable(reason: "blocked")
        }
        func read(_ range: Range<Int64>) async throws -> Data {
            XCTFail("A refused source should never receive a byte request")
            return Data()
        }
    }

    func testPermanentRefusalStopsPreloadAndSurvivesPauseAndSkipButAllowsPlayback() async throws {
        let clock = TestClock()
        let cache = try makeCache(clock: clock)
        let calls = Calls()
        let key = AudioCacheKey.youtube(videoId: "blocked")
        let item = AudioCachePrefetchItem(key: key, source: RefusingSource(calls: calls)) {
            calls.record("warm")
            throw StreamResolutionError.permanentlyUnplayable(reason: "blocked")
        }
        await cache.prefetch([item])
        await cache.readAhead.job?.value
        XCTAssertEqual(calls.all, ["resolve"])
        await cache.prefetch([])
        await cache.prefetch([item])
        await cache.readAhead.job?.value
        await cache.prefetch([
            AudioCachePrefetchItem(key: .youtube(videoId: "other"), source: nil), item,
            AudioCachePrefetchItem(key: .youtube(videoId: "last"), source: nil) { calls.record("last") }
        ])
        await eventually { calls.all.contains("last") }
        XCTAssertEqual(calls.all, ["resolve", "last"])
        clock.advance(301)
        await cache.prefetch([item])
        await cache.readAhead.job?.value
        XCTAssertEqual(calls.all, ["resolve", "last", "resolve"])
        let bytes = patternData(count: 100)
        let played = try await readThroughCache(cache, key: key, source: MemoryAudioSource(bytes), range: 0..<100)
        XCTAssertEqual(played, bytes)
    }

    func testFallbackRefusalOnlySuppressesTheMatchingSource() async throws {
        let cache = try makeCache()
        let calls = Calls()
        let key = AudioCacheKey.youtube(videoId: "song")
        let copy = AudioCacheKey.substitute(videoId: "song", atmosAllowed: true)
        await cache.warmPrefetchURL(key, scope: 0) {
            calls.record("fallback")
            throw StreamResolutionError.permanentlyUnplayable(reason: "blocked")
        }
        await cache.prefetch([
            AudioCachePrefetchItem(key: copy, source: MemoryAudioSource(patternData(count: 100))),
            AudioCachePrefetchItem(key: key, source: nil) { calls.record("warm") }
        ])
        await cache.readAhead.job?.value
        let complete = await cache.isFullyCached(copy)
        XCTAssertTrue(complete)
        XCTAssertEqual(calls.all, ["fallback"])
    }

    func testWarmRefusalExpiresEvenForSamePlanAndClearsOnScopeChange() async throws {
        let clock = TestClock()
        let cache = try makeCache(clock: clock)
        let calls = Calls()
        let key = AudioCacheKey.youtube(videoId: "blocked")
        let item = AudioCachePrefetchItem(key: key, source: nil) {
            calls.record("warm")
            throw StreamResolutionError.permanentlyUnplayable(reason: "blocked")
        }
        await cache.prefetch([item], scope: 1)
        await cache.readAhead.job?.value
        await cache.cancelPrefetch()
        await cache.prefetch([item], scope: 1)
        await cache.readAhead.job?.value
        XCTAssertEqual(calls.all, ["warm"])
        clock.advance(301)
        await cache.prefetch([item], scope: 1)
        await cache.readAhead.job?.value
        await cache.prefetch([item], scope: 2)
        await cache.readAhead.job?.value
        XCTAssertEqual(calls.all, ["warm", "warm", "warm"])
    }

    private struct FailingSource: AudioRangeDataSource {
        let calls: Calls
        let error: @Sendable (Int) -> Error?
        let data: Data

        func contentInfo() async throws -> AudioContentInfo {
            let attempt = calls.all.count
            calls.record("info")
            if let failure = error(attempt) { throw failure }
            return AudioContentInfo(contentLength: Int64(data.count), mimeType: "audio/mp4")
        }

        func read(_ range: Range<Int64>) async throws -> Data {
            data.subdata(in: Int(range.lowerBound)..<Int(range.upperBound))
        }
    }

    func testTransientAndExpiredURLErrorsStillRetryAndRecover() async throws {
        let bytes = patternData(count: 100)
        let cases: [(String, Error)] = [
            ("transient", StreamResolutionError.noPlayableStream(detail: "busy")),
            ("timeout", URLError(.timedOut)),
            ("expired", AudioCacheError.httpStatus(403, url: URL(string: "https://example.com/a.m4a")!))
        ]
        for (name, failure) in cases {
            let cache = try AudioStreamCache(
                configuration: .init(
                    directory: makeTemporaryDirectory(),
                    limitBytes: 256 * 1_024 * 1_024,
                    minimumFreeBytes: 0,
                    prefetchDelay: .zero,
                    retryDelay: .milliseconds(10)))
            let calls = Calls()
            let key = AudioCacheKey.youtube(videoId: name)
            let source = FailingSource(
                calls: calls,
                error: { attempt in attempt == 0 ? failure : nil },
                data: bytes)
            await cache.prefetch([AudioCachePrefetchItem(key: key, source: source)])
            await cache.readAhead.job?.value
            let cached = await cache.isFullyCached(key)
            XCTAssertTrue(cached, "\(name) should retry and recover")
            XCTAssertGreaterThanOrEqual(calls.all.count, 2, "\(name) was retried")
        }
    }

    func testNoCopyAndNotProgressiveStopImmediatelyWithoutRefusingKey() async throws {
        for (name, terminalError) in [
            ("nocopy", AudioCacheError.noCopy),
            ("hls", AudioCacheError.notProgressive)
        ] {
            let cache = try AudioStreamCache(
                configuration: .init(
                    directory: makeTemporaryDirectory(),
                    limitBytes: 256 * 1_024 * 1_024,
                    minimumFreeBytes: 0,
                    prefetchDelay: .zero,
                    retryDelay: .milliseconds(10)))
            let calls = Calls()
            let key = AudioCacheKey.substitute(videoId: name, atmosAllowed: true)
            let source = FailingSource(calls: calls, error: { _ in terminalError }, data: Data())
            let item = AudioCachePrefetchItem(key: key, source: source)
            await cache.prefetch([item])
            await cache.readAhead.job?.value
            XCTAssertEqual(calls.all, ["info"], "\(name) stops on the first attempt without retry")

            // Terminal stop must not poison future prefetch plans for the same key.
            await cache.cancelPrefetch()
            await cache.prefetch([item])
            await cache.readAhead.job?.value
            XCTAssertEqual(calls.all, ["info", "info"], "\(name) is not recorded in refusedAt")
        }
    }
}
