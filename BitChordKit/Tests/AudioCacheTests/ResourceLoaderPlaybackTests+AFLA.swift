import AVFoundation
import BitChordCore
import BitChordTestSupport
import XCTest

@testable import AudioCache

extension ResourceLoaderPlaybackTests {

    /// Precise timing looks at the end of the file before it opens; a copy whose end never arrived
    /// still opens with the network gone, and plays what it has.
    func testAFLACMissingItsEndOpensOffline() async throws {
        let body = try tone("long.flac", seconds: 120)
        let headBytes = 64 * 1_024
        XCTAssertGreaterThan(body.count, headBytes + 128 * 1_024, "the end has to be out of the head's reach")
        let server = RangeServer()
        let url = URL(string: "https://addon.example.com/stream/long")!
        server.host(body, at: url, mimeType: "audio/flac")
        let cache = try makeCache()
        let key = AudioCacheKey.source("addon", track: "long")
        let source = HTTPAudioSource(
            stream: stream(url, length: body.count, mimeType: "audio/flac"), session: server.session,
            chunkBytes: Int64(headBytes))
        _ = try await readThroughCache(cache, key: key, source: source, range: 0..<Int64(headBytes))
        await eventually { !(await cache.store.isFetching(key)) }
        server.offline = true

        let tracks = try await AudioStreamCache.preciselyTimed(cache.makeAsset(for: key, source: source)).loadTracks(
            withMediaType: .audio)

        XCTAssertEqual(tracks.count, 1)
    }

    func testUntypedStreamIsSniffed() async throws {
        let body = try tone("mystery.m4a", seconds: 2)
        let server = RangeServer()
        let url = URL(string: "https://dav.example.com/music/mystery")!
        server.host(body, at: url, mimeType: "application/octet-stream")
        let cache = try makeCache()
        let key = AudioCacheKey.source("webdav", track: "mystery")
        let source = HTTPAudioSource(stream: stream(url, length: nil, mimeType: nil), session: server.session)

        let duration = try await cache.makeAsset(for: key, source: source).load(.duration)

        XCTAssertEqual(duration.seconds, 2, accuracy: 0.1)
        let info = try await cache.store.contentInfo(for: key, source: nil)
        XCTAssertEqual(info.contentType, AudioContentType.mpeg4Audio)
    }

    func testCustomDataSourcePlugsIn() async throws {
        let body = try tone("smb.m4a", seconds: 4)
        let cache = try makeCache()
        let key = AudioCacheKey.source("smb", track: "share/smb.m4a")
        let source = MemoryAudioSource(body, mimeType: "audio/mp4", rangeBytes: 32 * 1_024)

        let duration = try await cache.makeAsset(for: key, source: source).load(.duration)

        XCTAssertEqual(duration.seconds, 4, accuracy: 0.1)
        XCTAssertFalse(source.reads.isEmpty)
        XCTAssertTrue(
            source.reads.allSatisfy { $0.count <= 32 * 1_024 }, "never asked for more than the source's range size")
        XCTAssertEqual(source.infoCalls, 1)
    }

    func testLocalFileIsServedWithoutCaching() async throws {
        let directory = try makeTemporaryDirectory()
        let file = directory.appending(path: "download.m4a")
        try writeTone(to: file, seconds: 3)
        let cache = try makeCache()
        let key = AudioCacheKey.youtube(videoId: "downloaded")

        let duration = try await cache.makeAsset(for: key, source: FileAudioSource(url: file)).load(.duration)

        XCTAssertEqual(duration.seconds, 3, accuracy: 0.1)
        let usage = await cache.usage()
        XCTAssertEqual(usage.cachedBytes, 0, "a file on this device is not copied into the cache")
    }

    func testResolvedFileAndHLSStreamsBypassTheCache() throws {
        let cache = try makeCache()
        let file = ResolvedStream(url: URL(fileURLWithPath: "/tmp/x.m4a"), origin: .local)
        let hls = ResolvedStream(
            url: URL(string: "https://example.com/master.m3u8")!, origin: .youtube, headers: ["User-Agent": "UA"])
        let progressive = stream(googlevideoURL(length: 100), length: 100)

        XCTAssertEqual(cache.makeAsset(for: .youtube(videoId: "f"), stream: file).url, file.url)
        XCTAssertEqual(cache.makeAsset(for: .youtube(videoId: "h"), stream: hls).url, hls.url)
        XCTAssertEqual(
            cache.makeAsset(for: .youtube(videoId: "p"), stream: progressive).url.scheme, AudioStreamCache.urlScheme)
    }

    func testAssetURLRoundTripsTheKey() {
        for key in [
            AudioCacheKey.youtube(videoId: "abc_-123"), .substitute(videoId: "x", atmosAllowed: false),
            .source("addon 1", track: "a/b?c#d")
        ] {
            let url = AudioStreamCache.url(for: key)
            XCTAssertEqual(url.scheme, "bitchord-cache")
            XCTAssertEqual(AudioStreamCache.key(from: url), key)
        }
        XCTAssertNil(AudioStreamCache.key(from: URL(string: "https://example.com/x")!))
    }

    func testOfflineAssetForUncachedTrackFailsToLoad() async throws {
        let cache = try makeCache()
        let asset = cache.makeAsset(for: .youtube(videoId: "nothing"), source: nil)
        do {
            _ = try await asset.load(.duration)
            XCTFail("nothing to play")
        } catch {
            // AVFoundation wraps the loader's error; failing is what matters.
        }
    }
}

/// A connection that drops: bytes arrive in pieces, and a read across `dropAt` (while drops are
/// left) delivers what comes before it, then fails with -1005.
final class DroppingAudioSource: AudioRangeDataSource, @unchecked Sendable {
    let data: Data
    let dropAt: Int64
    private let lock = NSLock()
    private var dropsLeft: Int
    private var _reads: [Range<Int64>] = []

    init(_ data: Data, dropAt: Int64, drops: Int) {
        self.data = data
        self.dropAt = dropAt
        self.dropsLeft = drops
    }

    var reads: [Range<Int64>] { lock.withLock { _reads } }

    func contentInfo() async throws -> AudioContentInfo {
        AudioContentInfo(contentLength: Int64(data.count), mimeType: "audio/mp4")
    }

    func read(_ range: Range<Int64>) async throws -> Data {
        var out = Data()
        for try await piece in stream(range) { out.append(piece) }
        return out
    }

    func stream(_ range: Range<Int64>) -> AsyncThrowingStream<Data, Error> {
        let drops: Bool = lock.withLock {
            _reads.append(range)
            guard range.contains(dropAt), dropsLeft > 0 else { return false }
            dropsLeft -= 1
            return true
        }
        let end = drops ? dropAt : min(range.upperBound, Int64(data.count))
        let data = self.data
        return AsyncThrowingStream { continuation in
            var position = range.lowerBound
            while position < end {
                let next = min(end, position + 64 * 1_024)
                continuation.yield(data.subdata(in: Int(position)..<Int(next)))
                position = next
            }
            if drops {
                continuation.finish(throwing: URLError(.networkConnectionLost))
            } else {
                continuation.finish()
            }
        }
    }
}
