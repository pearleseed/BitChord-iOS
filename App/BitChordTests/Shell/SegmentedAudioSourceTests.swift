import AVFoundation
import AudioCache
import BitChordCore
import XCTest

@testable import BitChord

/// A playlist stream (an add-on's lossless or Atmos) played through the audio cache as one
/// fragmented MP4: laid out from a kilobyte of each segment, each segment's audio fetched once,
/// and the entry whole afterwards.
@MainActor
final class SegmentedAudioSourceTests: XCTestCase {

    func testCancellingStreamWaitStopsPollingWithoutCancellingSharedResolution() async throws {
        let resolver = Task<ResolvedStream, Error> {
            try await Task.sleep(for: .seconds(30))
            throw CancellationError()
        }
        defer { resolver.cancel() }
        let started = OneShotContinuation<Void>()
        let stopped = OneShotContinuation<Void>()
        let waiter = Task {
            await PlaybackSourceFactory.waitedFor(
                resolver,
                until: {
                    started.resume(returning: ())
                    do { try await Task.sleep(for: .seconds(30)) } catch { stopped.resume(returning: ()) }
                    return false
                })
        }
        defer { waiter.cancel() }
        let polling = await withDeadline(.seconds(2)) {
            await withCheckedContinuation(started.wait)
            return true
        }
        XCTAssertNotNil(polling)
        waiter.cancel()
        let result = await waiter.value
        XCTAssertNil(result)
        let cancelled = await withDeadline(.seconds(2)) {
            await withCheckedContinuation(stopped.wait)
            return true
        }
        XCTAssertNotNil(cancelled)
        XCTAssertFalse(resolver.isCancelled)
    }

    static let initSegment =
        box("ftyp", Array("isom".utf8) + [0, 0, 0, 1]) + box("moov", Array(repeating: 1, count: 64))

    private let playlistURL = URL(string: "bitchord-hls://playlist/abc.m3u8")!
    let sizes = [3_000, 5_000, 1_200]

}

extension SegmentedAudioSourceTests {
    /// An MP4 box: 32-bit size, type, payload.
    private static func box(_ type: String, _ payload: [UInt8]) -> Data {
        let size = UInt32(8 + payload.count)
        return Data([UInt8(size >> 24), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)])
            + Data(type.utf8) + Data(payload)
    }
    /// What belongs in the file: the `moof`/`mdat` pair.
    static func fragment(_ itemCount: UInt8, bytes: Int) -> Data {
        box("moof", Array(repeating: itemCount, count: 32)) + box("mdat", Array(repeating: itemCount, count: bytes))
    }
    /// A segment as served: `styp` and `sidx` in front of the fragment.
    static func segment(_ count: UInt8, bytes: Int) -> Data {
        box("styp", Array("msdh".utf8)) + box("sidx", [0, 0, 0, 0, 0, 0]) + fragment(count, bytes: bytes)
    }
    var playlist: String {
        var text =
            "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:4\n#EXT-X-MAP:URI=\"https://cdn.example/init.mp4\"\n"
        for index in sizes.indices { text += "#EXTINF:4,\nhttps://cdn.example/seg\(index).m4s\n" }
        return text + "#EXT-X-ENDLIST\n"
    }
    var expectedFile: Data {
        sizes.enumerated().reduce(Self.initSegment) { $0 + Self.fragment(UInt8($1.offset + 1), bytes: $1.element) }
    }

    var stream: ResolvedStream {
        ResolvedStream(
            url: playlistURL, origin: .addon, mimeType: "application/x-mpegURL", format: StreamFormat(codec: "flac"))
    }

    /// The fake CDN: ranged answers carry the whole size, as a 206's Content-Range does.
    func server(_ bodies: [String: Data], log: RequestLog) -> SegmentedAudioSource.Fetch {
        { url, _, range in
            guard let body = bodies[url.lastPathComponent] else { throw URLError(.fileDoesNotExist) }
            log.record(url.lastPathComponent, range)
            guard let range else { return (body, Int64(body.count)) }
            let slice = range.clamped(to: 0..<Int64(body.count))
            return (body.subdata(in: Int(slice.lowerBound)..<Int(slice.upperBound)), Int64(body.count))
        }
    }

    var bodies: [String: Data] {
        var bodies = ["init.mp4": Self.initSegment]
        for (index, size) in sizes.enumerated() {
            bodies["seg\(index).m4s"] = Self.segment(UInt8(index + 1), bytes: size)
        }
        return bodies
    }

    func layOut(
        log: RequestLog = RequestLog(), bodies: [String: Data]? = nil
    ) async throws
        -> SegmentedAudioSource
    {
        let text = playlist
        return try await SegmentedAudioSource.make(
            stream, playlistText: { _, _ in text }, fetch: server(bodies ?? self.bodies, log: log))
    }

    func testThePlaylistIsLaidOutAsOneFile() async throws {
        let source = try await layOut()
        XCTAssertEqual(
            source.contentLength, Int64(expectedFile.count), "the init segment and every moof/mdat, nothing else")
        let info = try await source.contentInfo()
        XCTAssertEqual(info.contentLength, Int64(expectedFile.count))
        // A range across segment boundaries reads what the flattened file holds there.
        let range: Range<Int64> = 50..<Int64(expectedFile.count - 40)
        let read = try await source.read(range)
        XCTAssertEqual(read, expectedFile.subdata(in: 50..<(expectedFile.count - 40)))
    }

    func testPlayedThroughTheCacheEachSegmentIsFetchedOnceAndKeptWhole() async throws {
        let directory = makeTemporaryDirectory(self)
        let cache = try makeTestCache(in: directory)
        let key = AudioCacheKey.substitute(videoId: "segmented01", atmosAllowed: true)
        let log = RequestLog()
        let source = try await layOut(log: log)

        let whole = await cache.cacheCompletely(key, source: source)

        XCTAssertTrue(whole)
        let complete = await cache.reader(for: key, requireComplete: true)
        let reader = try XCTUnwrap(complete, "whole, readable with no connection")
        let onDisk = await reader.read(at: 0, count: expectedFile.count)
        XCTAssertEqual(onDisk, expectedFile)
        for index in sizes.indices {
            let audio = log.requests(for: "seg\(index).m4s").filter {
                ($0?.count ?? .max) > SegmentedAudioSource.headBytes
            }
            XCTAssertEqual(audio.count, 1, "segment \(index)'s audio is fetched once")
        }

        // Played again: all from disk.
        let before = log.count
        _ = await cache.cacheCompletely(key, source: source)
        XCTAssertEqual(log.count, before)
    }

    /// A played copy's missing parts are fetched once it has played a while, but only while the row
    /// still plays that copy: one a quality upgrade swapped `#hifi` in for meanwhile is never read
    /// again, so its parts aren't paid for.
    @MainActor
    func testOnlyTheCopyStillPlayingIsCompletedLater() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let factory = PlaybackSourceFactory(
            resolver: FakeStreamResolver(), youTube: nil, cache: cache, facts: StreamFactsBook(),
            request: { .playback(.lossless) }, atmosAllowed: { true })
        factory.completionDelay = .milliseconds(100)
        factory.isUnmetered = { true }
        factory.isPlaying = { _ in true }
        let kept = AudioCacheKey.substitute(videoId: "segmented08", atmosAllowed: true)
        let swapped = AudioCacheKey.substitute(videoId: "segmented09", atmosAllowed: true)
        let log = RequestLog()
        let keptSource = try await layOut()
        let swappedSource = try await layOut(log: log)
        let laidOut = log.count
        factory.playingKeys.set(kept.rawValue, for: kept.trackID, item: kept.trackID)
        factory.playingKeys.set(swapped.rawValue, for: swapped.trackID, item: swapped.trackID)

        factory.completeLater(swapped, source: swappedSource, videoId: swapped.trackID)
        factory.completeLater(kept, source: keptSource, videoId: kept.trackID)
        // Within the delay an upgrade puts the second row on its `#hifi` copy.
        factory.playingKeys.set(
            AudioCacheKey(trackID: swapped.trackID, rendition: "hifi").rawValue, for: swapped.trackID,
            item: "\(swapped.trackID)#hifi")

        let keptWhole = await waitForFullCache(cache, kept, timeout: 10)
        XCTAssertTrue(keptWhole, "the copy still playing is whole")
        await settleAsyncTasks(ticks: 16)
        let swappedBytes = await cache.cachedPrefixBytes(of: swapped)
        XCTAssertEqual(swappedBytes, 0, "the copy swapped out is left as it was")
        XCTAssertEqual(log.count, laidOut, "and nothing more of it is fetched")
    }

    /// The copy playing is still known to be playing however many rows have opened before it:
    /// the map of playing keys was wiped on its 65th video id, which is usually the next
    /// track's preload, so the playing copy's parts were never fetched for the offline backup.
    @MainActor
    func testThePlayingCopyIsCompletedAfterSixtyFourRowsHaveOpened() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let factory = PlaybackSourceFactory(
            resolver: FakeStreamResolver(), youTube: nil, cache: cache, facts: StreamFactsBook(),
            request: { .playback(.lossless) }, atmosAllowed: { true })
        factory.completionDelay = .milliseconds(100)
        factory.isUnmetered = { true }
        factory.isPlaying = { _ in true }
        let playing = AudioCacheKey.substitute(videoId: "segmented10", atmosAllowed: true)
        let source = try await layOut()
        for index in 0..<(PlayingCacheKeys.limit - 1) {
            factory.playingKeys.set("earlier\(index)", for: "earlier\(index)", item: "earlier\(index)")
        }
        factory.playingKeys.set(playing.rawValue, for: playing.trackID, item: playing.trackID)
        factory.playingKeys.becameCurrent(playing.trackID, videoId: playing.trackID)
        // The next track's preload, the sixty-fifth.
        factory.playingKeys.set("next", for: "next", item: "next")

        factory.completeLater(playing, source: source, videoId: playing.trackID)

        let whole = await waitForFullCache(cache, playing, timeout: 10)
        XCTAssertTrue(whole, "the copy playing is whole")
    }

    /// An entry already holding part of another file (the add-on's FLAC, now its Atmos mix) is
    /// never spliced: the layout states its length, so the entry is dropped before anything is read
    /// from it, and the copy is cached clean from its first byte.
    func testAnotherFilesPartialEntryIsNotSpliced() async throws {
        let directory = makeTemporaryDirectory(self)
        let cache = try makeTestCache(in: directory)
        let key = AudioCacheKey.substitute(videoId: "segmented02", atmosAllowed: true)
        let other = InMemoryAudioSource(data: Data(repeating: 9, count: 50_000), mimeType: "audio/mp4")
        await cache.warmRange(key, source: other, range: 0..<1_000)
        let before = await cache.contentLength(of: key)
        XCTAssertEqual(before, 50_000)

        let source = try await layOut()
        // Read-ahead doesn't replace it: a player may hold that file's header. A player opening
        // the key afresh does, which `CachePersistenceTests` covers.
        let replacedAhead = await cache.cacheCompletely(key, source: source)
        XCTAssertFalse(replacedAhead)
        let kept = await cache.contentLength(of: key)
        XCTAssertEqual(kept, 50_000, "the file a player may hold stays whole in its length")
        let reader = await cache.reader(for: key, requireComplete: false)
        let opening = await reader?.read(at: 0, count: 1_000)
        XCTAssertEqual(opening, Data(repeating: 9, count: 1_000), "its bytes aren't spliced with the other file's")
    }

    func testAStreamThatIsNotFragmentedMP4PlaysTheOldWay() async throws {
        var timeStamp = bodies
        timeStamp["seg1.m4s"] = Data([0x47] + Array(repeating: 0, count: 187))
        do {
            _ = try await layOut(bodies: timeStamp)
            XCTFail("an MPEG-TS segment can't be laid out")
        } catch let error as SegmentedSourceError {
            XCTAssertTrue(error.description.hasPrefix("no moof"), "refused for another reason: \(error)")
        } catch {
            XCTFail("refused with \(error), not as a stream that isn't fragmented MP4")
        }

        let text = playlist
        let sources = SegmentedSources(playlistText: { _, _ in text }, fetch: server(timeStamp, log: RequestLog()))
        let none = await sources.source(for: stream)
        XCTAssertNil(none, "the caller plays it as a playlist, uncached")
    }

    /// The copy's length is known before its bytes are: the playlist's, failing that the track's.
    func testTheKnownLengthIsThePlaylistsFailingThatTheTracks() async throws {
        let stated = try await layOut()
        XCTAssertEqual(stated.knownDuration, 12, "three segments of 4 s")

        let silent = playlist.replacingOccurrences(of: "#EXTINF:4,\n", with: "")
        var track = stream
        track.durationSeconds = 187
        let unstated = try await SegmentedAudioSource.make(
            track, playlistText: { _, _ in silent }, fetch: server(bodies, log: RequestLog()))
        XCTAssertEqual(unstated.knownDuration, 187)
    }
}
