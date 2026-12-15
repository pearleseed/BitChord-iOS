import Foundation
import Replay
import XCTest

/// Ports Android's `ReplayBestPartTest.kt`: pins where a song's highlight starts — the bump in
/// YouTube's "Most replayed" curve, else the chorus in timed lyrics, else a fallback — and verifies
/// that flat or unconfident curves produce no shortcut.
final class HighlightLocatorTests: XCTestCase {
    /// A four-minute song in YouTube's hundred equal segments.
    private let segment: Int64 = 2_400

    /// How a real curve looks: hot at the very start, sagging as people drift off, with the chorus
    /// standing up out of the sag at `bumpRange`.
    private func decaying(bumpRange: ClosedRange<Int>? = nil) -> HighlightHeatmap {
        HighlightHeatmap(
            segmentMs: segment,
            intensity: (0..<100).map { index in
                let base: Double = index == 0 ? 1.0 : 0.6 - 0.003 * Double(index)
                let bump: Double = bumpRange.map { $0.contains(index) ? 0.25 : 0.0 } ?? 0.0
                return base + bump
            }
        )
    }

    private func nextAnswerData(markers: [Double], type: String = "MARKER_TYPE_HEATMAP") throws -> Data {
        let markerObjects: [[String: Any]] = markers.enumerated().map { index, heat in
            [
                "startMillis": String(Int64(index) * segment),
                "durationMillis": String(segment),
                "intensityScoreNormalized": heat
            ]
        }
        let payload: [String: Any] = [
            "frameworkUpdates": [
                "entityBatchUpdate": [
                    "mutations": [
                        // A chapters entity first: same shape and must be skipped.
                        [
                            "payload": [
                                "macroMarkersListEntity": [
                                    "markersList": [
                                        "markerType": "MARKER_TYPE_CHAPTERS",
                                        "markers": []
                                    ]
                                ]
                            ]
                        ],
                        [
                            "payload": [
                                "macroMarkersListEntity": [
                                    "markersList": [
                                        "markerType": type,
                                        "markers": markerObjects
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    private let lyrics: [HighlightLyricCue] = [
        HighlightLyricCue(timeMs: 10_000, text: "Woke up early in the morning"),
        HighlightLyricCue(timeMs: 14_000, text: "Coffee on the window sill"),
        HighlightLyricCue(timeMs: 18_000, text: "Every road is getting longer"),
        HighlightLyricCue(timeMs: 22_000, text: ""),
        HighlightLyricCue(timeMs: 30_000, text: "Hold on to me"),
        HighlightLyricCue(timeMs: 34_000, text: "Never let go"),
        HighlightLyricCue(timeMs: 50_000, text: "Streetlights humming out of tune"),
        HighlightLyricCue(timeMs: 54_000, text: "Somebody singing on the bus"),
        HighlightLyricCue(timeMs: 70_000, text: "Hold on to me"),
        HighlightLyricCue(timeMs: 74_000, text: "Never let go"),
        HighlightLyricCue(timeMs: 110_000, text: "Hold on, to me!"),
        HighlightLyricCue(timeMs: 114_000, text: "Never let go")
    ]

    func testFlatCurve() {
        XCTAssertEqual(HighlightLocator.peakIndex(samples: [0.5, 0.5, 0.5]), nil)
    }

    func testPeakIndexHidesLongFlatCurveAndFindsChorusBump() {
        XCTAssertNil(HighlightLocator.peakIndex(samples: Array(repeating: 0.4, count: 100)))
        let index = HighlightLocator.peakIndex(samples: decaying(bumpRange: 40...50).intensity)
        XCTAssertNotNil(index)
        XCTAssertTrue((38...41).contains(index ?? -1), "started at \(String(describing: index))")
    }

    func testTheHeatMarkersAreReadOutOfTheNextAnswer() throws {
        let heat = HighlightLocator.parseHeatmap(
            data: try nextAnswerData(markers: decaying(bumpRange: 40...50).intensity))
        XCTAssertNotNil(heat)
        XCTAssertEqual(heat?.segmentMs, segment)
        XCTAssertEqual(heat?.intensity.count, 100)
        XCTAssertEqual(heat?.intensity.first ?? -1, 1.0, accuracy: 0.0001)
    }

    func testAnAnswerWithoutHeatMarkersHasNoCurve() throws {
        XCTAssertNil(
            HighlightLocator.parseHeatmap(
                data: try nextAnswerData(markers: decaying().intensity, type: "MARKER_TYPE_CHAPTERS")))
        let empty = try JSONSerialization.data(withJSONObject: ["contents": "nothing"])
        XCTAssertNil(HighlightLocator.parseHeatmap(data: empty))
    }

    func testAVideoWithTooFewMarkersHasNoCurve() throws {
        XCTAssertNil(
            HighlightLocator.parseHeatmap(
                data: try nextAnswerData(markers: Array(repeating: 0.5, count: 6))))
    }

    func testTheChorusBumpWinsOverTheHotOpening() {
        let start = HighlightLocator.peakMs(heat: decaying(bumpRange: 40...50), durationMs: 240_000)
        XCTAssertNotNil(start)
        // Where the bump starts climbing, not its middle and not the opening.
        XCTAssertTrue((38 * segment...41 * segment).contains(start ?? -1), "started at \(String(describing: start))")
    }

    func testAFlatCurveHasNoBestPart() {
        XCTAssertNil(
            HighlightLocator.peakMs(
                heat: HighlightHeatmap(segmentMs: segment, intensity: Array(repeating: 0.4, count: 100)),
                durationMs: 240_000))
    }

    func testAShortSongHasNoBestPart() {
        XCTAssertNil(HighlightLocator.peakMs(heat: decaying(bumpRange: 40...50), durationMs: 50_000))
    }

    func testABumpInTheLastHalfMinuteDoesNotCount() {
        // 97..99 is the final seven seconds of a four-minute song.
        XCTAssertNil(HighlightLocator.peakMs(heat: decaying(bumpRange: 97...99), durationMs: 240_000))
    }

    func testTheChorusIsWhereTheMostRepeatedLinesFirstCome() {
        XCTAssertEqual(HighlightLocator.chorusMs(cues: lyrics, durationMs: 180_000), 30_000)
    }

    func testWordsThatNeverRepeatHaveNoChorus() {
        let verses = lyrics.filter { !$0.text.contains("Hold") && !$0.text.contains("Never") }
        XCTAssertNil(HighlightLocator.chorusMs(cues: verses, durationMs: 180_000))
    }

    func testTheStartIsPulledBackToALineBeginning() {
        // The earlier line is preferred over a slightly nearer later one.
        XCTAssertEqual(HighlightLocator.snap(targetMs: 96_000, lineStarts: [95_200, 96_500]), 94_950)
        // No line nearby: a second early.
        XCTAssertEqual(HighlightLocator.snap(targetMs: 96_000, lineStarts: [10_000, 200_000]), 95_000)
    }

    func testTheCurveIsTrustedBeforeTheWordsAndTheWordsBeforeTheFallback() {
        let heat = decaying(bumpRange: 40...50)
        XCTAssertEqual(HighlightLocator.pick(heat: heat, cues: lyrics, durationMs: 240_000).source, .heatmap)
        XCTAssertEqual(HighlightLocator.pick(heat: nil, cues: lyrics, durationMs: 240_000).source, .lyrics)
        XCTAssertEqual(
            HighlightLocator.pick(
                heat: HighlightHeatmap(segmentMs: segment, intensity: Array(repeating: 0.4, count: 100)),
                cues: lyrics,
                durationMs: 240_000
            ).source,
            .lyrics
        )
        let nothing = HighlightLocator.pick(heat: nil, cues: [], durationMs: 200_000)
        XCTAssertEqual(nothing.source, .fallback)
        XCTAssertEqual(nothing.startMs, 60_000)
    }

    func testTheFallbackIsPastTheIntroAndBeforeTheEnd() {
        XCTAssertEqual(HighlightLocator.fallbackMs(durationMs: 0), 45_000)
        XCTAssertEqual(HighlightLocator.fallbackMs(durationMs: 40_000), 0)
        // A minute-long song: 30% would be inside the intro, so it's held at 20 s.
        XCTAssertEqual(HighlightLocator.fallbackMs(durationMs: 61_000), 20_000)
        // A long one: 30% in, still well clear of the last half minute.
        XCTAssertEqual(HighlightLocator.fallbackMs(durationMs: 300_000), 90_000)
    }
}
