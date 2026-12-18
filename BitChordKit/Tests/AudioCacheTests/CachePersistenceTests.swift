import BitChordCore
import BitChordTestSupport
import XCTest

@testable import AudioCache

/// Fetched ranges go to a sparse file plus a range index, survive reopening, and serve reads with
/// the network gone.
final class CachePersistenceTests: XCTestCase {

}

extension CachePersistenceTests {
    func testFetchedRangesSurviveReopening() async throws {
        let directory = try makeTemporaryDirectory()
        let server = RangeServer()
        let body = patternData(count: 3_000_000)
        let url = googlevideoURL(client: "IOS", length: body.count)
        server.host(body, at: url)
        let key = AudioCacheKey.youtube(videoId: "persist")
        do {
            let cache = try makeCache(directory: directory)
            let source = HTTPAudioSource(stream: stream(url, length: body.count), session: server.session)
            _ = try await readThroughCache(cache, key: key, source: source, range: 0..<500_000)
            _ = try await readThroughCache(cache, key: key, source: source, range: 2_000_000..<2_600_000)
            await cache.flush()
        }

        let reopened = try makeCache(directory: directory)
        let ranges = await reopened.cachedRanges(of: key)
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        XCTAssertGreaterThanOrEqual(ranges.first?.upperBound ?? 0, 500_000)
        XCTAssertTrue(ranges.contains { $0.lowerBound == 2_000_000 && $0.upperBound >= 2_600_000 })
        let length = await reopened.contentLength(of: key)
        XCTAssertEqual(length, 3_000_000)

        server.offline = true
        let head = try await readThroughCache(reopened, key: key, source: nil, range: 0..<500_000)
        let middle = try await readThroughCache(reopened, key: key, source: nil, range: 2_000_000..<2_600_000)
        XCTAssertEqual(head, body.subdata(in: 0..<500_000))
        XCTAssertEqual(
            middle, body.subdata(in: 2_000_000..<2_600_000), "bytes sit at their real offsets in the sparse file")
    }

    func testFullyCachedTrackReplaysWithTheNetworkGone() async throws {
        let directory = try makeTemporaryDirectory()
        let server = RangeServer()
        let body = patternData(count: 1_700_000)
        let url = googlevideoURL(client: "ANDROID_VR", length: body.count)
        server.host(body, at: url)
        let key = AudioCacheKey.youtube(videoId: "airplane")
        let source = HTTPAudioSource(stream: stream(url, length: body.count), session: server.session)
        let cache = try makeCache(directory: directory)

        let first = try await readThroughCache(cache, key: key, source: source, range: 0..<Int64(body.count))
        XCTAssertEqual(first, body)
        server.offline = true
        let requestsBefore = server.requests.count

        let replay = try await readThroughCache(cache, key: key, source: source, range: 0..<Int64(body.count))
        await cache.flush()
        let reopened = try makeCache(directory: directory)
        let afterRestart = try await readThroughCache(reopened, key: key, source: source, range: 0..<Int64(body.count))

        XCTAssertEqual(replay, body)
        XCTAssertEqual(afterRestart, body)
        XCTAssertEqual(server.requests.count, requestsBefore, "nothing was asked of the network")
    }

    func testUncachedBytesOfflineFailWithTheNetworkError() async throws {
        let server = RangeServer()
        // Long enough that reading the opening (and the megabyte a fetch reads on) leaves a hole.
        let body = patternData(count: 4_000_000)
        let url = googlevideoURL(client: "IOS", length: body.count)
        server.host(body, at: url)
        let key = AudioCacheKey.youtube(videoId: "partial")
        let source = HTTPAudioSource(stream: stream(url, length: body.count), session: server.session)
        let cache = try makeCache()
        _ = try await readThroughCache(cache, key: key, source: source, range: 0..<100_000)
        await eventually { !(await cache.store.isFetching(key)) }
        let opening = await cache.cachedRanges(of: key)
        XCTAssertEqual(opening, [0..<AudioCacheStore.lingerBytes])
        server.offline = true

        let cached = try await readThroughCache(cache, key: key, source: source, range: 0..<100_000)
        XCTAssertEqual(cached, body.subdata(in: 0..<100_000))
        do {
            _ = try await readThroughCache(cache, key: key, source: source, range: 3_900_000..<4_000_000)
            XCTFail("a hole can't be read offline")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
    }

    func testUnknownTrackWithoutASourceIsNotCached() async throws {
        let cache = try makeCache()
        do {
            _ = try await readThroughCache(cache, key: AudioCacheKey(rawValue: "never"), source: nil, range: 0..<10)
            XCTFail("expected notCached")
        } catch {
            XCTAssertEqual(error as? AudioCacheError, .notCached(AudioCacheKey(rawValue: "never")))
        }
    }

    func testReopeningDropsSpansPastTheEndOfATruncatedFile() async throws {
        let directory = try makeTemporaryDirectory()
        let source = MemoryAudioSource(patternData(count: 2_000_000))
        let key = AudioCacheKey.youtube(videoId: "truncated")
        do {
            let cache = try makeCache(directory: directory)
            _ = try await readThroughCache(cache, key: key, source: source, range: 0..<2_000_000)
            await cache.flush()
        }
        let dataFile = try XCTUnwrap(
            FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first {
                $0.pathExtension == "audio"
            })
        let handle = try FileHandle(forWritingTo: dataFile)
        try handle.truncate(atOffset: 1_200_000)
        try handle.close()

        let reopened = try makeCache(directory: directory)
        let ranges = await reopened.cachedRanges(of: key)

        XCTAssertFalse(ranges.isEmpty)
        XCTAssertLessThanOrEqual(ranges.last?.upperBound ?? .max, 1_200_000)
        let data = try await readThroughCache(reopened, key: key, source: source, range: 0..<2_000_000)
        XCTAssertEqual(data, source.data, "what was dropped is fetched again")
    }

    func testReopeningForgetsEntriesWhoseBytesWerePurged() async throws {
        let directory = try makeTemporaryDirectory()
        let source = MemoryAudioSource(patternData(count: 400_000))
        let key = AudioCacheKey.youtube(videoId: "purged")
        do {
            let cache = try makeCache(directory: directory)
            _ = try await readThroughCache(cache, key: key, source: source, range: 0..<400_000)
            await cache.flush()
        }
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        where file.pathExtension == "audio" {
            try FileManager.default.removeItem(at: file)
        }

        let reopened = try makeCache(directory: directory)
        let ranges = await reopened.cachedRanges(of: key)
        let usage = await reopened.usage()

        XCTAssertTrue(ranges.isEmpty)
        XCTAssertEqual(usage.entryCount, 0)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)), [],
            "the stale index goes too")
    }

    func testSourceServingADifferentFileDiscardsTheEntry() async throws {
        let server = RangeServer()
        let url = googlevideoURL(client: "IOS", length: 3_000_000)
        server.host(patternData(count: 3_000_000), at: url)
        let cache = try makeCache()
        let key = AudioCacheKey.youtube(videoId: "reencoded")
        let source = HTTPAudioSource(stream: stream(url, length: 3_000_000), session: server.session)
        _ = try await readThroughCache(cache, key: key, source: source, range: 0..<100_000)
        await eventually { !(await cache.store.isFetching(key)) }
        let before = await cache.cachedRanges(of: key)
        XCTAssertFalse(before.isEmpty)

        // The same URL now serves a different file (a re-encode): its bytes must not be spliced
        // onto the prefix already on disk.
        server.host(patternData(count: 2_900_000, seed: 3), at: url)
        do {
            _ = try await readThroughCache(cache, key: key, source: source, range: 2_500_000..<2_600_000)
            XCTFail("a different file must not be written into the entry")
        } catch {
            XCTAssertEqual(error as? AudioCacheError, .contentChanged(key: key, expected: 3_000_000, actual: 2_900_000))
        }
        let after = await cache.cachedRanges(of: key)
        XCTAssertTrue(after.isEmpty, "the old prefix is gone, so the next open starts clean")
    }

    /// The same videoId can name a different file: cellular quality set to Low gets a
    /// 64 kbps rendition under the key a Wi-Fi play part-cached at 128 kbps. A new source only
    /// compared its responses with each other, never with the entry, so its bytes filled the old
    /// file's holes and the seam stayed on disk.
    ///
    /// The new source states its length before it is asked anything, so the entry is dropped
    /// when it is opened. Answered from the index instead, the player was handed the old file's
    /// length and opening, and the new copy failed at the first hole: mid-track, a working copy lost.
    func testANewSourceServingADifferentFileDiscardsTheEntry() async throws {
        let server = RangeServer()
        let wifi = googlevideoURL(client: "IOS", length: 3_000_000)
        let cellular = googlevideoURL(client: "IOS", length: 2_900_000, itag: 139)
        let wifiBody = patternData(count: 3_000_000)
        let cellularBody = patternData(count: 2_900_000, seed: 3)
        server.host(wifiBody, at: wifi)
        server.host(cellularBody, at: cellular)
        let cache = try makeCache()
        let key = AudioCacheKey.youtube(videoId: "lowered")
        let first = HTTPAudioSource(stream: stream(wifi, length: 3_000_000), session: server.session)
        _ = try await readThroughCache(cache, key: key, source: first, range: 0..<100_000)
        await eventually { !(await cache.store.isFetching(key)) }

        let later = HTTPAudioSource(stream: stream(cellular, length: 2_900_000), session: server.session)
        let info = try await cache.store.contentInfo(for: key, source: later, opening: true)
        let opening = try await readThroughCache(cache, key: key, source: later, range: 0..<100_000)
        let tail = try await readThroughCache(cache, key: key, source: later, range: 2_500_000..<2_600_000)

        XCTAssertEqual(info.contentLength, 2_900_000, "the player is told the new file's length")
        XCTAssertEqual(opening, cellularBody.subdata(in: 0..<100_000), "not the old file's opening off disk")
        XCTAssertEqual(tail, cellularBody.subdata(in: 2_500_000..<2_600_000), "and the rest reads on without failing")
    }

    /// Read-ahead finding another add-on's file for a row doesn't replace the partial copy: a player
    /// may already hold that copy's header, and replaced under it, played in silence. The
    /// bytes stay as they were; only a player opening the key afresh may replace them.
    func testReadAheadWithAnotherFileLeavesThePartialCopyAlone() async throws {
        let server = RangeServer()
        let first = googlevideoURL(client: "IOS", length: 3_000_000)
        let other = googlevideoURL(client: "IOS", length: 2_900_000, itag: 139)
        let firstBody = patternData(count: 3_000_000)
        server.host(firstBody, at: first)
        server.host(patternData(count: 2_900_000, seed: 3), at: other)
        let cache = try makeCache()
        let key = AudioCacheKey.youtube(videoId: "heldCopy")
        let opened = HTTPAudioSource(stream: stream(first, length: 3_000_000), session: server.session)
        _ = try await readThroughCache(cache, key: key, source: opened, range: 0..<100_000)
        await eventually { !(await cache.store.isFetching(key)) }

        let found = HTTPAudioSource(stream: stream(other, length: 2_900_000), session: server.session)
        let info = try await cache.store.contentInfo(for: key, source: found)
        XCTAssertEqual(info.contentLength, 3_000_000, "the copy on disk stays what the key holds")
        // Its fetch finds the other file's length: it stops there, and the entry stays.
        await cache.warmRange(key, source: found, range: 2_500_000..<2_600_000)
        let kept = await cache.contentLength(of: key)
        XCTAssertEqual(kept, 3_000_000, "the fetch only stopped")
        let opening = try await readThroughCache(cache, key: key, source: opened, range: 0..<100_000)
        XCTAssertEqual(opening, firstBody.subdata(in: 0..<100_000), "a player holding that copy reads the same file")
    }

    /// An entry whole on disk is not thrown away for a source that states another length: it plays
    /// as the file it is, with nothing of it fetched, so nothing can be spliced into it.
    func testAWholeEntryOutlivesASourceOfAnotherLength() async throws {
        let server = RangeServer()
        let wifi = googlevideoURL(client: "IOS", length: 1_500_000)
        let cellular = googlevideoURL(client: "IOS", length: 1_400_000, itag: 139)
        let wifiBody = patternData(count: 1_500_000)
        server.host(wifiBody, at: wifi)
        server.host(patternData(count: 1_400_000, seed: 3), at: cellular)
        let cache = try makeCache()
        let key = AudioCacheKey.youtube(videoId: "kept")
        let first = HTTPAudioSource(stream: stream(wifi, length: 1_500_000), session: server.session)
        _ = try await readThroughCache(cache, key: key, source: first, range: 0..<1_500_000)
        await eventually { await cache.isFullyCached(key) }
        let requestsBefore = server.requests.count

        let later = HTTPAudioSource(stream: stream(cellular, length: 1_400_000), session: server.session)
        let whole = try await readThroughCache(cache, key: key, source: later, range: 0..<1_500_000)

        XCTAssertEqual(whole, wifiBody)
        XCTAssertEqual(server.requests.count, requestsBefore, "not one byte fetched again")
    }
}
