import XCTest

@testable import Lyrics

final class LyricClipTimelineTests: XCTestCase {
    let lines = [1000, 2000, 3000, 5000].map { LyricLine(timeMs: $0, text: "line") }

    func testSkipMiddleVerse() {
        let ranges = [1000..<2000, 5000..<6000]
        XCTAssertEqual(LyricClipTimeline.trackTimeMs(outputMs: 1200, ranges: ranges), 5200)
        XCTAssertEqual(LyricClipTimeline.trackTimeMs(outputMs: 1000, ranges: ranges), 5000)
        XCTAssertNil(LyricClipTimeline.trackTimeMs(outputMs: 2000, ranges: ranges))
        XCTAssertNil(LyricClipTimeline.trackTimeMs(outputMs: -1, ranges: ranges))
    }

    func testOpenFinalWordPlaysUntilNextStamp() throws {
        let parsed = LRCFormat.parse("[00:01.00]<00:01.00>hello <00:02.00>world\n[00:03.00]next")
        let clip = try XCTUnwrap(LyricClipTimeline(lines: parsed, picks: [0], source: .lrcLib))
        XCTAssertEqual(clip.ranges, [1000..<3000])
    }

    func testMergeAndRebase() throws {
        let clip = try XCTUnwrap(
            LyricClipTimeline(
                lines: lines, picks: [0, 1, 3], source: .biniLyrics,
                offsetMs: 200, durationMs: 6200))
        XCTAssertEqual(clip.ranges, [1200..<3200, 5200..<6200])
        XCTAssertEqual(clip.highlights, [0..<1000, 1000..<2000, 2000..<3000])
        XCTAssertEqual(clip.durationMs, 3000)
    }

    func testRestrictedAndUntimedNeverProduceAClip() {
        XCTAssertNil(LyricClipTimeline(lines: lines, picks: [1], source: .spicyLyrics))
        XCTAssertNil(LyricClipTimeline(lines: [.init(timeMs: 0, text: "plain")], picks: [0], source: .genius))
    }
}
