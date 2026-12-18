import AVFoundation
import BitChordCore
import BitChordTestSupport
import XCTest

@testable import AudioCache

/// AVFoundation integration on the Mac host: a real audio file served through the stub, opened
/// with an `AVURLAsset` on the cache's resource loader, then opened again with the network gone.
final class ResourceLoaderPlaybackTests: XCTestCase {

}

extension ResourceLoaderPlaybackTests {
    func tone(_ name: String, seconds: Double) throws -> Data {
        let directory = try makeTemporaryDirectory()
        let url = directory.appending(path: name)
        try writeTone(to: url, seconds: seconds)
        return try Data(contentsOf: url)
    }

    func testM4AOpensThroughTheLoaderAndReopensOffline() async throws {
        let body = try tone("tone.m4a", seconds: 20)
        let server = RangeServer()
        let url = googlevideoURL(client: "ANDROID_VR", length: body.count)
        server.host(body, at: url, mimeType: "audio/mp4")
        let directory = try makeTemporaryDirectory()
        let key = AudioCacheKey.youtube(videoId: "tone")
        let headers = [
            "User-Agent":
                """
            com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user\
             Build/SQ3A.220605.009.A1) gzip
            """
        ]
        let cache = try makeCache(directory: directory)
        let source = HTTPAudioSource(
            stream: stream(url, length: body.count, mimeType: "audio/mp4; codecs=\"mp4a.40.2\"", headers: headers),
            session: server.session,
            chunkBytes: 64 * 1_024
        )

        let asset = cache.makeAsset(for: key, source: source)
        XCTAssertEqual(asset.url.scheme, AudioStreamCache.urlScheme)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 20, accuracy: 0.1)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1)

        XCTAssertFalse(server.requests.isEmpty)
        for request in server.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), headers["User-Agent"])
            let range = try XCTUnwrap(request.value(forHTTPHeaderField: "Range").flatMap(RangeServer.parseRange))
            XCTAssertLessThanOrEqual(range.count, 64 * 1_024, "no range larger than the chunk size")
        }

        // Only what loading the duration read is on disk (AVFoundation cancels its whole-file
        // request once it has the header, which stops that fetch). The app is later relaunched.
        await eventually { !(await cache.store.isFetching(key)) }
        await cache.flush()

        // The network goes. A new asset on the same cache, and one on a fresh cache over the same
        // directory, both open with the source still wired in and failing: the header comes off
        // disk, and a speculative read past it waits out its retries instead of failing the asset.
        server.offline = true
        let again = try await cache.makeAsset(for: key, source: source).load(.duration)
        XCTAssertEqual(again.seconds, 20, accuracy: 0.1)
        let reopened = try makeCache(directory: directory)
        let offlineAsset = reopened.makeAsset(for: key, source: source)
        let offlineDuration = try await offlineAsset.load(.duration)
        XCTAssertEqual(offlineDuration.seconds, 20, accuracy: 0.1)
    }

    func testReadAHoleOfflineIsRetriedThenFails() async throws {
        let cache = try makeCache()
        let source = MemoryAudioSource(patternData(count: 3_000_000))
        let key = AudioCacheKey.youtube(videoId: "hole")
        // The opening is cached; the network goes before anything else is.
        _ = try await readThroughCache(cache, key: key, source: source, range: 0..<1_000)
        await eventually { !(await cache.store.isFetching(key)) }
        source.failing = true
        let readsBefore = source.reads.count

        let loader = AudioCacheResourceLoader(
            key: key, source: source, store: cache.store, retryDelays: [.milliseconds(20), .milliseconds(20)])
        do {
            try await loader.serveBytes(2_000_000..<2_100_000) { _ in }
            XCTFail("a hole can't be read with the network gone")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
        XCTAssertEqual(source.reads.count - readsBefore, 3, "asked once, then once per retry")
        XCTAssertTrue(AudioCacheResourceLoader.isTransientNetworkError(URLError(.networkConnectionLost)))
        XCTAssertFalse(
            AudioCacheResourceLoader.isTransientNetworkError(
                AudioCacheError.httpStatus(403, url: URL(string: "https://x.test")!)))
    }

    func testReadingResumesWhenTheNetworkReturnsWithinTheRetries() async throws {
        let cache = try makeCache()
        let source = MemoryAudioSource(patternData(count: 3_000_000))
        let key = AudioCacheKey.youtube(videoId: "blip")
        _ = try await cache.store.contentInfo(for: key, source: source)
        source.failing = true
        let loader = AudioCacheResourceLoader(
            key: key, source: source, store: cache.store, retryDelays: [.milliseconds(100), .milliseconds(100)])
        Task {
            for _ in 0..<8 { await Task.yield() }
            source.failing = false
        }

        var received = Data()
        try await loader.serveBytes(1_000_000..<1_200_000) { received.append($0) }

        XCTAssertEqual(received, source.data.subdata(in: 1_000_000..<1_200_000))
    }

    private func lines(about trackID: String) -> [String] {
        TrackLog.shared.heldLines.filter { $0.track == trackID }.map(\.text)
    }

    /// A -1005 partway through a read. The read carries on from the byte reached and gets
    /// every byte; nothing ends where the bytes stopped.
    func testAConnectionDroppedMidReadResumesAtTheByteReached() async throws {
        try await TrackLog.$current.withValue(TrackLog(writesDiagnosticLog: false)) {
            let cache = try makeCache()
            let source = DroppingAudioSource(patternData(count: 3_000_000), dropAt: 1_200_000, drops: 1)
            let key = AudioCacheKey.youtube(videoId: "drop279once")
            let loader = AudioCacheResourceLoader(
                key: key, source: source, store: cache.store, retryDelays: [.milliseconds(20), .milliseconds(20)])

            var received = Data()
            try await loader.serveBytes(1_000_000..<1_400_000) { received.append($0) }

            XCTAssertEqual(received, source.data.subdata(in: 1_000_000..<1_400_000), "every byte")
            XCTAssertEqual(
                source.reads.map(\.lowerBound).filter { $0 >= 1_000_000 }, [1_000_000, 1_200_000],
                "the retry asks from the byte reached")
            let length = await cache.contentLength(of: key)
            XCTAssertEqual(length, 3_000_000, "the known length is unchanged")
            let log = lines(about: "drop279once")
            XCTAssertTrue(
                log.contains { $0.contains("[1000000, 1400000) at 1200000") && $0.contains("retry 1 of 2") }, "\(log)")
            XCTAssertTrue(log.contains { $0.contains("[1000000, 1400000) resumed at 1200000 after 1 retry") }, "\(log)")
        }
    }

    /// A connection that keeps dropping fails the read with its error once the retries are
    /// spent. It never returns as if the resource ended where the bytes stopped.
    func testAConnectionThatKeepsDroppingFailsTheReadRatherThanEndingIt() async throws {
        try await TrackLog.$current.withValue(TrackLog(writesDiagnosticLog: false)) {
            let cache = try makeCache()
            let source = DroppingAudioSource(patternData(count: 3_000_000), dropAt: 1_200_000, drops: .max)
            let key = AudioCacheKey.youtube(videoId: "drop279always")
            let loader = AudioCacheResourceLoader(
                key: key, source: source, store: cache.store, retryDelays: [.milliseconds(20), .milliseconds(20)])

            var received = Data()
            do {
                try await loader.serveBytes(1_000_000..<1_400_000) { received.append($0) }
                XCTFail("a read that can't be finished must not return as finished")
            } catch {
                XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost)
            }

            XCTAssertEqual(
                received, source.data.subdata(in: 1_000_000..<1_200_000), "what arrived, and nothing past it")
            XCTAssertEqual(
                source.reads.filter { $0.lowerBound >= 1_000_000 }.count, 3, "asked once, then once per retry")
            let length = await cache.contentLength(of: key)
            XCTAssertEqual(length, 3_000_000, "the known length is unchanged")
            let log = lines(about: "drop279always")
            XCTAssertTrue(
                log.contains { $0.contains("[1000000, 1400000) gave up at 1200000 after 2 retries") }, "\(log)")
        }
    }

    /// AVFoundation often has two requests waiting on the same bytes. Through a drop and its
    /// retries they share the fetches: no byte is asked of the source twice.
    func testTwoRequestsThroughOneDropFetchEachByteOnce() async throws {
        let cache = try makeCache()
        let source = DroppingAudioSource(patternData(count: 3_000_000), dropAt: 1_200_000, drops: 1)
        let key = AudioCacheKey.youtube(videoId: "drop279twice")
        let loader = AudioCacheResourceLoader(
            key: key, source: source, store: cache.store, retryDelays: [.milliseconds(50), .milliseconds(50)])

        async let first = Self.collect(loader, 1_000_000..<1_400_000)
        async let second = Self.collect(loader, 1_000_000..<1_300_000)
        let (firstValue, secondValue) = try await (first, second)

        XCTAssertEqual(firstValue, source.data.subdata(in: 1_000_000..<1_400_000))
        XCTAssertEqual(secondValue, source.data.subdata(in: 1_000_000..<1_300_000))
        XCTAssertEqual(
            source.reads.map(\.lowerBound).filter { $0 >= 1_000_000 }, [1_000_000, 1_200_000],
            "one fetch before the drop, one after")
    }

    private static func collect(_ loader: AudioCacheResourceLoader, _ range: Range<Int64>) async throws -> Data {
        var data = Data()
        try await loader.serveBytes(range) { data.append($0) }
        return data
    }

    /// A retry that ends because nobody wants the bytes any more (a skip) says so: every retry's
    /// lines end in how it ended.
    func testARetryCancelledByASkipIsLogged() async throws {
        let trackLog = TrackLog(writesDiagnosticLog: false)
        try await TrackLog.$current.withValue(trackLog) {
            let cache = try makeCache()
            let source = DroppingAudioSource(patternData(count: 3_000_000), dropAt: 1_200_000, drops: .max)
            let key = AudioCacheKey.youtube(videoId: "drop279skip")
            let loader = AudioCacheResourceLoader(
                key: key, source: source, store: cache.store, retryDelays: [.seconds(30)])

            let read = Task { try await loader.serveBytes(1_000_000..<1_400_000) { _ in } }
            await eventually {
                trackLog.heldLines.contains { $0.track == "drop279skip" && $0.text.contains("retry 1 of 1") }
            }
            read.cancel()
            let result = await read.result

            XCTAssertThrowsError(try result.get())
            let log = lines(about: "drop279skip")
            XCTAssertTrue(
                log.contains { $0.contains("[1000000, 1400000) at 1200000: cancelled while retrying") }, "\(log)")
        }
    }

    func testFullyCachedTrackDecodesCompletelyInAirplaneMode() async throws {
        let body = try tone("song.m4a", seconds: 12)
        let server = RangeServer()
        let url = googlevideoURL(client: "IOS", length: body.count)
        server.host(body, at: url, mimeType: "audio/mp4")
        let key = AudioCacheKey.youtube(videoId: "song")
        let cache = try makeCache()
        let source = HTTPAudioSource(stream: stream(url, length: body.count), session: server.session)

        // Played once, online.
        let online = try await decodeAllFrames(of: cache.makeAsset(for: key, source: source))
        XCTAssertEqual(Double(online), 12 * 44_100, accuracy: 4_096)
        await eventually { await cache.isFullyCached(key) }

        // Airplane mode: no source at all, and the network failing for good measure.
        server.offline = true
        let offline = try await decodeAllFrames(of: cache.makeAsset(for: key, source: nil))
        XCTAssertEqual(offline, online)
    }

    func testFLACContentTypeReachesAVFoundation() async throws {
        let body = try tone("tone.flac", seconds: 3)
        XCTAssertEqual(AudioContentType.sniff(body), AudioContentType.flac)
        let server = RangeServer()
        let url = URL(string: "https://addon.example.com/stream/tone")!
        server.host(body, at: url, mimeType: "audio/flac")
        let cache = try makeCache()
        let key = AudioCacheKey.source("addon", track: "tone")
        let source = HTTPAudioSource(
            stream: stream(url, length: body.count, mimeType: "audio/flac"), session: server.session)

        let asset = cache.makeAsset(for: key, source: source)
        let duration = try await asset.load(.duration)

        XCTAssertEqual(duration.seconds, 3, accuracy: 0.05)
        let info = try await cache.store.contentInfo(for: key, source: nil)
        XCTAssertEqual(info.contentType, AudioContentType.flac)
    }

    /// Precise timing makes the player walk a FLAC's frames before it plays, so a play from the top
    /// doesn't ask for it; an open landing mid-song does, over the same cache entry.
    func testAFLACIsPreciselyTimedOnlyWhenAsked() async throws {
        let body = try tone("tone.flac", seconds: 3)
        let server = RangeServer()
        let url = URL(string: "https://addon.example.com/stream/tone")!
        server.host(body, at: url, mimeType: "audio/flac")
        let cache = try makeCache()
        let source = HTTPAudioSource(
            stream: stream(url, length: body.count, mimeType: "audio/flac"), session: server.session)

        let plain = cache.makeAsset(for: .source("addon", track: "tone"), source: source)
        let plainIsPrecise = try await plain.load(.providesPreciseDurationAndTiming)
        XCTAssertFalse(plainIsPrecise)

        let precise = AudioStreamCache.preciselyTimed(plain)
        let preciseIsPrecise = try await precise.load(.providesPreciseDurationAndTiming)
        XCTAssertTrue(preciseIsPrecise)
        let duration = try await precise.load(.duration)
        XCTAssertEqual(duration.seconds, 3, accuracy: 0.05, "read through the same loader")
    }
}
