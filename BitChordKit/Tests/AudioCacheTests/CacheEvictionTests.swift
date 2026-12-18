import BitChordCore
import BitChordTestSupport
import XCTest

@testable import AudioCache

/// DynamicLruCacheEvictor: LRU under a movable ceiling, with track openings held back up to a
/// budget, plus free-space awareness in the store.
final class CacheEvictionTests: XCTestCase {
    private let mebibyte: Int64 = 1_024 * 1_024

    private func span(_ key: String, _ start: Int64, _ length: Int64, at time: Int64) -> AudioCacheSpan {
        AudioCacheSpan(key: AudioCacheKey(rawValue: key), start: start, length: length, touched: time)
    }

    // MARK: Evictor

    func testLeastRecentlyUsedSpanGoesFirst() {
        var evictor = AudioCacheEvictor(maxBytes: 30 * mebibyte, headBytes: 0, headBudgetBytes: 0)
        XCTAssertTrue(evictor.spanAdded(span("a", 10 * mebibyte, 10 * mebibyte, at: 1)).isEmpty)
        XCTAssertTrue(evictor.spanAdded(span("b", 10 * mebibyte, 10 * mebibyte, at: 2)).isEmpty)
        XCTAssertTrue(evictor.spanAdded(span("c", 10 * mebibyte, 10 * mebibyte, at: 3)).isEmpty)

        let evicted = evictor.spanAdded(span("d", 10 * mebibyte, 10 * mebibyte, at: 4))

        XCTAssertEqual(evicted.map(\.key.rawValue), ["a"])
        XCTAssertEqual(evictor.currentSize, 30 * mebibyte)
    }

    func testTouchedSpanMovesToTheYoungEnd() {
        var evictor = AudioCacheEvictor(maxBytes: 30 * mebibyte, headBytes: 0, headBudgetBytes: 0)
        let first = span("a", 5 * mebibyte, 10 * mebibyte, at: 1)
        _ = evictor.spanAdded(first)
        _ = evictor.spanAdded(span("b", 5 * mebibyte, 10 * mebibyte, at: 2))
        _ = evictor.spanAdded(span("c", 5 * mebibyte, 10 * mebibyte, at: 3))
        XCTAssertTrue(evictor.spanTouched(first, first.touched(at: 4)).isEmpty)

        let evicted = evictor.spanAdded(span("d", 5 * mebibyte, 10 * mebibyte, at: 5))

        XCTAssertEqual(evicted.map(\.key.rawValue), ["b"])
    }

    func testTiesAreBrokenByKeyThenPosition() {
        var evictor = AudioCacheEvictor(maxBytes: 2 * mebibyte, headBytes: 0, headBudgetBytes: 0)
        _ = evictor.spanAdded(span("b", 0, mebibyte, at: 1))
        _ = evictor.spanAdded(span("a", mebibyte, mebibyte, at: 1))
        let evicted = evictor.spanAdded(span("a", 0, mebibyte, at: 1))
        XCTAssertEqual(evicted.map { "\($0.key)@\($0.start)" }, ["a@0"])
    }

    func testOpeningsAreHeldBackWhileTailsGo() {
        var evictor = AudioCacheEvictor(
            maxBytes: 18 * mebibyte, headBytes: 4 * mebibyte, headBudgetBytes: 96 * mebibyte)
        let head = span("track", 0, 5 * mebibyte, at: 1)
        _ = evictor.spanAdded(head)
        _ = evictor.spanAdded(span("track", 5 * mebibyte, 5 * mebibyte, at: 2))
        _ = evictor.spanAdded(span("other", 5 * mebibyte, 5 * mebibyte, at: 3))
        XCTAssertTrue(evictor.isProtected(head))

        let evicted = evictor.spanAdded(span("other", 10 * mebibyte, 5 * mebibyte, at: 4))

        XCTAssertEqual(
            evicted.map { "\($0.key)@\($0.start)" }, ["track@\(5 * mebibyte)"],
            "the older tail goes, not the oldest span (the head)")
        XCTAssertEqual(evictor.protectedSize, 5 * mebibyte)
    }

    func testAHeadIsAnythingStartingWithinTheHeadRegion() {
        let evictor = AudioCacheEvictor(maxBytes: mebibyte, headBytes: 4 * mebibyte, headBudgetBytes: 96 * mebibyte)
        XCTAssertTrue(evictor.isHead(span("a", 0, 1, at: 0)))
        XCTAssertTrue(evictor.isHead(span("a", 4 * mebibyte - 1, 1, at: 0)))
        XCTAssertFalse(evictor.isHead(span("a", 4 * mebibyte, 1, at: 0)))
    }

    func testHeadBudgetBoundsTheExemption() {
        var evictor = AudioCacheEvictor(
            maxBytes: 100 * mebibyte, headBytes: 4 * mebibyte, headBudgetBytes: 10 * mebibyte)
        let first = span("a", 0, 4 * mebibyte, at: 1)
        let second = span("b", 0, 4 * mebibyte, at: 2)
        let third = span("c", 0, 4 * mebibyte, at: 3)
        _ = evictor.spanAdded(first)
        _ = evictor.spanAdded(second)
        _ = evictor.spanAdded(third)

        XCTAssertTrue(evictor.isProtected(first))
        XCTAssertTrue(evictor.isProtected(second))
        XCTAssertFalse(evictor.isProtected(third), "past the budget a head is ordinary LRU")
        XCTAssertEqual(evictor.protectedSize, 8 * mebibyte)
    }

    func testOnlyHeadsLeftReleasesTheOldestSoTheCeilingHolds() {
        var evictor = AudioCacheEvictor(maxBytes: 8 * mebibyte, headBytes: 4 * mebibyte, headBudgetBytes: 96 * mebibyte)
        _ = evictor.spanAdded(span("a", 0, 3 * mebibyte, at: 1))
        _ = evictor.spanAdded(span("b", 0, 3 * mebibyte, at: 2))

        let evicted = evictor.spanAdded(span("c", 0, 3 * mebibyte, at: 3))

        XCTAssertEqual(evicted.map(\.key.rawValue), ["a"])
        XCTAssertLessThanOrEqual(evictor.currentSize, 8 * mebibyte)
        XCTAssertEqual(evictor.protectedSize, 6 * mebibyte)
    }

    func testRaisingAndLoweringTheCeilingInPlace() {
        var evictor = AudioCacheEvictor(maxBytes: 100 * mebibyte, headBytes: 0, headBudgetBytes: 0)
        for index in 0..<10 {
            _ = evictor.spanAdded(span("k\(index)", mebibyte, 5 * mebibyte, at: Int64(index)))
        }
        XCTAssertEqual(evictor.currentSize, 50 * mebibyte)

        evictor.maxBytes = 20 * mebibyte
        let evicted = evictor.applyNow()

        XCTAssertEqual(evicted.map(\.key.rawValue), ["k0", "k1", "k2", "k3", "k4", "k5"])
        XCTAssertEqual(evictor.currentSize, 20 * mebibyte)
    }

    func testStartingAFileMakesRoomFirst() {
        var evictor = AudioCacheEvictor(maxBytes: 10 * mebibyte, headBytes: 0, headBudgetBytes: 0)
        _ = evictor.spanAdded(span("a", mebibyte, 4 * mebibyte, at: 1))
        _ = evictor.spanAdded(span("b", mebibyte, 4 * mebibyte, at: 2))

        let evicted = evictor.startFile(length: 5 * mebibyte)

        XCTAssertEqual(evicted.map(\.key.rawValue), ["a"])
    }

    // MARK: Store

    func testCacheStaysUnderItsLimitWhileFilling() async throws {
        let clock = TestClock()
        let cache = try makeCache(limit: 6 * mebibyte, headBytes: 0, headBudget: 0, clock: clock)
        var keys: [AudioCacheKey] = []
        for index in 0..<4 {
            let key = AudioCacheKey.youtube(videoId: "track\(index)")
            keys.append(key)
            let source = MemoryAudioSource(patternData(count: 2_500_000, seed: UInt8(index)))
            await assertCachesCompletely(cache, key, source: source)
            clock.advance()
            let usage = await cache.usage()
            XCTAssertLessThanOrEqual(usage.cachedBytes, 6 * mebibyte)
        }
        let first = await cache.isFullyCached(keys[0])
        let last = await cache.isFullyCached(keys[3])
        XCTAssertFalse(first, "the least recently used track made room")
        XCTAssertTrue(last)
    }

    func testRecentlyReadTrackOutlivesAnOlderOne() async throws {
        let clock = TestClock()
        // Room for two of the three.
        let cache = try makeCache(limit: 5 * mebibyte, headBytes: 0, headBudget: 0, clock: clock)
        let first = AudioCacheKey.youtube(videoId: "a")
        let second = AudioCacheKey.youtube(videoId: "b")
        let component = AudioCacheKey.youtube(videoId: "c")
        let sourceA = MemoryAudioSource(patternData(count: 2_000_000, seed: 1))
        await assertCachesCompletely(cache, first, source: sourceA)
        clock.advance()
        await assertCachesCompletely(cache, second, source: MemoryAudioSource(patternData(count: 2_000_000, seed: 2)))
        clock.advance()
        _ = try await readThroughCache(cache, key: first, source: sourceA, range: 0..<2_000_000)
        clock.advance()

        await assertCachesCompletely(
            cache, component, source: MemoryAudioSource(patternData(count: 2_000_000, seed: 3)))

        let aCached = await cache.isFullyCached(first)
        let bCached = await cache.isFullyCached(second)
        XCTAssertTrue(aCached, "played again, so it is young")
        XCTAssertFalse(bCached)
    }

    func testLoweringTheLimitEvictsAtOnce() async throws {
        let clock = TestClock()
        let cache = try makeCache(limit: 64 * mebibyte, headBytes: 0, headBudget: 0, clock: clock)
        for index in 0..<5 {
            await assertCachesCompletely(
                cache, .youtube(videoId: "t\(index)"), source: MemoryAudioSource(patternData(count: 2_000_000)))
            clock.advance()
        }
        let before = await cache.usage()
        XCTAssertEqual(before.cachedBytes, 10_000_000)

        await cache.setLimit(5 * mebibyte)

        let after = await cache.usage()
        XCTAssertLessThanOrEqual(after.cachedBytes, 5 * mebibyte)
        XCTAssertLessThan(after.diskBytes, before.diskBytes, "evicted blocks are handed back")
        let newest = await cache.isFullyCached(.youtube(videoId: "t4"))
        XCTAssertTrue(newest)
    }

    func testLimitIsAppliedToWhatIsAlreadyOnDiskWhenOpening() async throws {
        let directory = try makeTemporaryDirectory()
        let clock = TestClock()
        do {
            let cache = try makeCache(
                directory: directory, limit: 64 * mebibyte, headBytes: 0, headBudget: 0, clock: clock)
            for index in 0..<4 {
                await assertCachesCompletely(
                    cache, .youtube(videoId: "t\(index)"), source: MemoryAudioSource(patternData(count: 2_000_000)))
                clock.advance()
            }
            await cache.flush()
        }
        let targetLimit = 4 * mebibyte
        let smaller = try makeCache(
            directory: directory, limit: targetLimit, headBytes: 0, headBudget: 0, clock: clock)
        await eventually { await smaller.usage().cachedBytes <= targetLimit }
        let oldest = await smaller.isFullyCached(.youtube(videoId: "t0"))
        let newest = await smaller.isFullyCached(.youtube(videoId: "t3"))
        XCTAssertFalse(oldest)
        XCTAssertTrue(newest)
    }

    func testFreeSpaceLowersTheCeiling() async throws {
        let available = LockedValue<Int64>(3 * mebibyte)
        let cache = try makeCache(
            limit: 10 * 1_024 * mebibyte, minimumFree: mebibyte, capacity: { _ in available.value }, headBytes: 0,
            headBudget: 0)

        let usage = await cache.usage()
        XCTAssertEqual(usage.limitBytes, 10 * 1_024 * mebibyte)
        XCTAssertEqual(usage.ceilingBytes, 2 * mebibyte, "a 10 GB limit on a volume with 3 MB free leaves 1 MB free")

        await assertCachesCompletely(
            cache, .youtube(videoId: "a"), source: MemoryAudioSource(patternData(count: 1_500_000)))
        available.value = 3 * mebibyte - 1_500_000
        await cache.setLimit(10 * 1_024 * mebibyte)
        await assertCachesCompletely(
            cache, .youtube(videoId: "b"), source: MemoryAudioSource(patternData(count: 1_500_000)))

        let after = await cache.usage()
        XCTAssertLessThanOrEqual(after.cachedBytes, 2 * mebibyte)
        let first = await cache.isFullyCached(.youtube(videoId: "a"))
        XCTAssertFalse(first, "room for the new track came out of the old one, not the last free megabyte")
    }

    func testUnknownFreeSpaceLeavesTheUserLimit() async throws {
        let cache = try makeCache(limit: 42 * mebibyte, capacity: { _ in nil })
        let usage = await cache.usage()
        XCTAssertEqual(usage.ceilingBytes, 42 * mebibyte)
    }

    func testDefaultCapacityReaderReportsTheVolume() throws {
        let directory = try makeTemporaryDirectory()
        let available = try XCTUnwrap(AudioStreamCache.availableCapacity(at: directory))
        XCTAssertGreaterThan(available, 0)
    }
}

final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
