import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Replay

final class ReplayWeeklyHighlightsTests: XCTestCase {
    private func makeStats() throws -> ReplayListeningStats {
        let dir = try makeTemporaryDirectory()
        return ReplayListeningStats(
            store: JSONFileStore(directory: dir),
            now: { replayUTCDate(2027, 1, 3, 18) },
            calendar: replayUTCCalendar()
        )
    }

    func testEmptyStoreReturnsSevenZeroedDays() throws {
        let stats = try makeStats()
        let result = stats.weeklyHighlights(days: 7, today: replayUTCDate(2027, 1, 3))
        XCTAssertTrue(result.isEmpty)
        XCTAssertEqual(result.days.count, 7)
        XCTAssertEqual(result.days.first?.dayKey, "2026-12-28")
        XCTAssertEqual(result.days.last?.dayKey, "2027-01-03")
        XCTAssertEqual(result.totalMs, 0)
        XCTAssertEqual(result.activeDays, 0)
        XCTAssertNil(result.peakDay)
    }

    func testAggregatesAcrossMonthAndYearBoundary() throws {
        let stats = try makeStats()
        // Outside 7-day window (2026-12-27).
        stats.record(replaySong("old"), playedMs: 600_000, countsAsPlay: true, at: replayUTCDate(2026, 12, 27, 12))
        // Inside window across year rollover.
        stats.record(replaySong("dec"), playedMs: 180_000, countsAsPlay: true, at: replayUTCDate(2026, 12, 29, 9))
        stats.record(replaySong("jan1"), playedMs: 420_000, countsAsPlay: true, at: replayUTCDate(2027, 1, 1, 15))
        stats.record(replaySong("jan1b"), playedMs: 180_000, countsAsPlay: true, at: replayUTCDate(2027, 1, 1, 20))
        stats.record(replaySong("jan3"), playedMs: 120_000, countsAsPlay: true, at: replayUTCDate(2027, 1, 3, 11))

        let result = stats.weeklyHighlights(days: 7, today: replayUTCDate(2027, 1, 3))
        XCTAssertFalse(result.isEmpty)
        XCTAssertEqual(result.totalMs, 900_000)
        XCTAssertEqual(result.totalMinutes, 15)
        XCTAssertEqual(result.activeDays, 3)
        XCTAssertEqual(result.peakDay?.dayKey, "2027-01-01")
        XCTAssertEqual(result.peakDay?.milliseconds, 600_000)
        XCTAssertEqual(result.days.map(\.milliseconds), [0, 180_000, 0, 0, 600_000, 0, 120_000])
    }
}
