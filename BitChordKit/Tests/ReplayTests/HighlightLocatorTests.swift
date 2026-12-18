import Foundation
import Replay
import Testing

/// Ports Android's `ReplayBestPartTest.kt`: pins where a song's highlight starts — the bump in
/// YouTube's "Most replayed" curve, else the chorus in timed lyrics, else a fallback — and verifies
/// that flat or unconfident curves produce no shortcut.
@Suite("Highlight Locator")
struct HighlightLocatorTests {
    private let segment: Int64 = 2_400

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

    @Test("Flat curve produces nil peak index")
    func flatCurve() {
        #expect(HighlightLocator.peakIndex(samples: [0.5, 0.5, 0.5]) == nil)
        #expect(HighlightLocator.peakIndex(samples: Array(repeating: 0.4, count: 100)) == nil)
    }

    @Test("Peak index finds chorus bump out of decaying opening")
    func peakIndexFindsChorusBump() throws {
        let index = try #require(HighlightLocator.peakIndex(samples: decaying(bumpRange: 40...50).intensity))
        #expect((38...41).contains(index), "started at \(index)")
    }

    @Test("Heat markers are parsed from web next answer")
    func heatMarkersAreReadOutOfTheNextAnswer() throws {
        let heat = try #require(
            HighlightLocator.parseHeatmap(
                data: try nextAnswerData(markers: decaying(bumpRange: 40...50).intensity)))
        #expect(heat.segmentMs == segment)
        #expect(heat.intensity.count == 100)
        #expect(abs((heat.intensity.first ?? -1) - 1.0) < 0.0001)
    }

    @Test("Answers without valid heatmap markers return nil")
    func invalidHeatmapAnswersReturnNil() throws {
        #expect(
            HighlightLocator.parseHeatmap(
                data: try nextAnswerData(markers: decaying().intensity, type: "MARKER_TYPE_CHAPTERS")) == nil)
        let empty = try JSONSerialization.data(withJSONObject: ["contents": "nothing"])
        #expect(HighlightLocator.parseHeatmap(data: empty) == nil)
        #expect(
            HighlightLocator.parseHeatmap(
                data: try nextAnswerData(markers: Array(repeating: 0.5, count: 6))) == nil)
    }

    @Test("Chorus bump wins over hot opening")
    func chorusBumpWinsOverHotOpening() throws {
        let start = try #require(HighlightLocator.peakMs(heat: decaying(bumpRange: 40...50), durationMs: 240_000))
        #expect((38 * segment...41 * segment).contains(start), "started at \(start)")
    }

    @Test(
        "Unusable heatmaps produce nil peakMs",
        arguments: [
            (Array(repeating: 0.4, count: 100), nil as ClosedRange<Int>?, Int64(240_000)),
            ([], 40...50, Int64(50_000)),
            ([], 97...99, Int64(240_000))
        ]
    )
    func unusableHeatmapReturnsNil(customSamples: [Double], bump: ClosedRange<Int>?, durationMs: Int64) {
        let heatmap =
            customSamples.isEmpty
            ? decaying(bumpRange: bump)
            : HighlightHeatmap(segmentMs: segment, intensity: customSamples)
        #expect(HighlightLocator.peakMs(heat: heatmap, durationMs: durationMs) == nil)
    }

    @Test("Chorus detection finds most repeated block and ignores unrepeated verses")
    func chorusAndNonRepeatingVerses() {
        #expect(HighlightLocator.chorusMs(cues: lyrics, durationMs: 180_000) == 30_000)
        let verses = lyrics.filter { !$0.text.contains("Hold") && !$0.text.contains("Never") }
        #expect(HighlightLocator.chorusMs(cues: verses, durationMs: 180_000) == nil)
    }

    @Test(
        "Start snaps back to earlier line or one second before target",
        arguments: [
            (Int64(96_000), [Int64(95_200), 96_500], Int64(94_950)),
            (Int64(96_000), [Int64(10_000), 200_000], Int64(95_000))
        ]
    )
    func snapTargetToLine(targetMs: Int64, lineStarts: [Int64], expected: Int64) {
        #expect(HighlightLocator.snap(targetMs: targetMs, lineStarts: lineStarts) == expected)
    }

    @Test("Curve outranks lyrics, lyrics outrank fallback")
    func priorityOrder() {
        let heat = decaying(bumpRange: 40...50)
        #expect(HighlightLocator.pick(heat: heat, cues: lyrics, durationMs: 240_000).source == .heatmap)
        #expect(HighlightLocator.pick(heat: nil, cues: lyrics, durationMs: 240_000).source == .lyrics)
        #expect(
            HighlightLocator.pick(
                heat: HighlightHeatmap(segmentMs: segment, intensity: Array(repeating: 0.4, count: 100)),
                cues: lyrics,
                durationMs: 240_000
            ).source == .lyrics
        )
        let nothing = HighlightLocator.pick(heat: nil, cues: [], durationMs: 200_000)
        #expect(nothing.source == .fallback)
        #expect(nothing.startMs == 60_000)
    }

    @Test(
        "Fallback offset stays past intro and clear of ending",
        arguments: [
            (Int64(0), Int64(45_000)),
            (Int64(40_000), Int64(0)),
            (Int64(61_000), Int64(20_000)),
            (Int64(300_000), Int64(90_000))
        ]
    )
    func fallbackMs(durationMs: Int64, expected: Int64) {
        #expect(HighlightLocator.fallbackMs(durationMs: durationMs) == expected)
    }
}
