import Foundation

// Ports Android's ui/replay/year/BestPart.kt: pure highlight positioning from YouTube's
// "Most replayed" heatmap curve, timed lyric cues, or a bounded fallback.

/// YouTube's "Most replayed" curve for a video: how much each ``segmentMs`` stretch of it gets
/// replayed, clamped to `0...1`, start to end.
public struct HighlightHeatmap: Codable, Equatable, Sendable {
    public let segmentMs: Int64
    public let intensity: [Double]

    public var durationMs: Int64 {
        segmentMs * Int64(intensity.count)
    }

    public init(segmentMs: Int64, intensity: [Double]) {
        self.segmentMs = segmentMs
        self.intensity = intensity
    }
}

/// Lightweight timed lyric cue so ``Replay`` stays independent of the ``Lyrics`` module.
public struct HighlightLyricCue: Equatable, Sendable {
    public let timeMs: Int64
    public let text: String
    public let isGap: Bool

    public init(timeMs: Int64, text: String, isGap: Bool = false) {
        self.timeMs = timeMs
        self.text = text
        self.isGap = isGap
    }
}

/// Where a song's highlight starts, and what source determined it.
public struct HighlightStart: Equatable, Sendable {
    public enum Source: String, Codable, Equatable, Sendable {
        /// The bump in YouTube's "Most replayed" curve.
        case heatmap
        /// The first time the chorus comes round in the synced lyrics.
        case lyrics
        /// Neither had anything to say: a fixed point a way into the song.
        case fallback
    }

    public let startMs: Int64
    public let source: Source

    /// True when the position came from real replay or lyric timing rather than a guess.
    public var isReliable: Bool {
        source != .fallback
    }

    public init(startMs: Int64, source: Source) {
        self.startMs = startMs
        self.source = source
    }
}

/// Finds where a song's most replayed or chorus stretch begins from its heatmap curve and synced
/// lyrics, never by decoding audio. Pure and deterministic so thresholds are pinned by tests.
public enum HighlightLocator {
    /// Nothing in a song's opening seconds counts: everyone "replays" the start.
    public static let skipHeadMs: Int64 = 5_000
    /// A highlight needs some song left after it to be a clip at all.
    public static let skipTailMs: Int64 = 30_000
    /// Interludes and skits have no highlight to skip to.
    public static let minSongMs: Int64 = 60_000

    /// Fewer markers than this means YouTube has too few views on the video to chart.
    private static let minMarkers = 10
    /// How far, as a share, the peak has to stand above the trend around it.
    private static let minRise = 0.08
    /// And at least this much in absolute terms, since curves are `0...1`.
    private static let minLift = 0.03
    /// Smoothing either side of a moment: one hot second shouldn't beat a hot chorus.
    private static let smoothHalfMs = 4_500.0
    /// The trend around a moment is the median of the curve this far either side.
    private static let trendHalfMs = 45_000.0
    /// A trend this low is floored here, so a near-silent stretch can't make any bump look huge.
    private static let trendFloor = 0.05
    /// The last resort starts this far in, as a share of the song.
    private static let fallbackShare = 0.30
    /// …but never earlier than this, which is past almost every intro.
    private static let fallbackMinMs: Int64 = 20_000
    /// The last resort for a song whose length nobody knows.
    private static let fallbackUnknownMs: Int64 = 45_000
    /// Nominal four-minute song span used when locating a peak over unitless samples.
    private static let nominalSampleSpanMs: Int64 = 240_000

    // MARK: - Heat curve

    /// Extracts YouTube's `MARKER_TYPE_HEATMAP` curve from a youtube.com `next` JSON payload, or
    /// `nil` when the video has none or fewer than 10 markers.
    public static func parseHeatmap(data: Data) -> HighlightHeatmap? {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return parseHeatmap(jsonObject: root)
    }

    /// Extracts YouTube's `MARKER_TYPE_HEATMAP` curve from a decoded JSON object.
    public static func parseHeatmap(jsonObject: Any) -> HighlightHeatmap? {
        let entities = findAll(in: jsonObject, key: "macroMarkersListEntity").compactMap { $0 as? [String: Any] }
        guard
            let entity = entities.first(where: {
                ($0["markersList"] as? [String: Any])?["markerType"] as? String == "MARKER_TYPE_HEATMAP"
            }),
            let markersList = entity["markersList"] as? [String: Any],
            let rawMarkers = markersList["markers"] as? [Any]
        else {
            return nil
        }

        let markers: [(start: Int64, length: Int64, heat: Double)] = rawMarkers.compactMap { element in
            guard let marker = element as? [String: Any],
                let start = int64Value(marker["startMillis"]),
                let length = int64Value(marker["durationMillis"]),
                let heat = doubleValue(marker["intensityScoreNormalized"])
            else {
                return nil
            }
            return (start, length, min(max(heat, 0), 1))
        }
        .sorted { $0.start < $1.start }

        guard markers.count >= minMarkers else { return nil }
        // Segments are equal (1/100th of the video each); median guards against a clipped final one.
        let segment = markers.map(\.length).sorted()[markers.count / 2]
        guard segment > 0 else { return nil }
        return HighlightHeatmap(segmentMs: segment, intensity: markers.map(\.heat))
    }

    /// Returns the starting segment index where a replay curve climbs into a confident highlight
    /// peak, or `nil` when there are too few samples or the curve is flat/unconfident.
    public static func peakIndex(samples: [Double]) -> Int? {
        guard samples.count >= minMarkers else { return nil }
        let segmentMs = max(nominalSampleSpanMs / Int64(samples.count), 1)
        let durationMs = segmentMs * Int64(samples.count)
        return peakSegmentIndex(intensity: samples, segmentMs: segmentMs, durationMs: durationMs)
    }

    /// Where the most replayed stretch begins, in ms, for a song `durationMs` long (or the curve's
    /// own length if `durationMs <= 0`). Returns `nil` when nothing stands out or the song is too
    /// short.
    public static func peakMs(heat: HighlightHeatmap, durationMs: Int64 = 0) -> Int64? {
        let duration = durationMs > 0 ? durationMs : heat.durationMs
        guard
            let index = peakSegmentIndex(
                intensity: heat.intensity, segmentMs: heat.segmentMs, durationMs: duration)
        else {
            return nil
        }
        return Int64(index) * heat.segmentMs
    }

    private static func peakSegmentIndex(intensity: [Double], segmentMs: Int64, durationMs: Int64) -> Int? {
        let count = intensity.count
        guard durationMs >= minSongMs, count >= minMarkers, segmentMs > 0 else { return nil }

        let half = max(Int((smoothHalfMs / Double(segmentMs)).rounded()), 1)
        var smooth = [Double](repeating: 0, count: count)
        for index in 0..<count {
            let low = max(index - half, 0)
            let high = min(index + half, count - 1)
            var sum = 0.0
            for cursor in low...high {
                sum += intensity[cursor]
            }
            smooth[index] = sum / Double(high - low + 1)
        }

        let wide = max(Int((trendHalfMs / Double(segmentMs)).rounded()), 3)
        var trend = [Double](repeating: 0, count: count)
        for index in 0..<count {
            // The opening segment is left out: its heat is everyone pressing play.
            let low = max(index - wide, 1)
            let high = min(index + wide, count - 1)
            let window = smooth[low...high].sorted()
            trend[index] = window[window.count / 2]
        }

        func rise(_ index: Int) -> Double {
            smooth[index] / max(trend[index], trendFloor) - 1.0
        }

        let head = max(skipHeadMs, 2 * segmentMs)
        let tailLimit = durationMs - skipTailMs
        let candidates = (0..<count).filter { index in
            let offset = Int64(index) * segmentMs
            return offset >= head && offset <= tailLimit
        }
        guard let firstCandidate = candidates.first else { return nil }

        // Keep the earliest index on a tie, matching Kotlin's `maxBy`.
        var peak = firstCandidate
        var bestRise = rise(peak)
        for index in candidates.dropFirst() {
            let candidateRise = rise(index)
            if candidateRise > bestRise {
                bestRise = candidateRise
                peak = index
            }
        }
        guard bestRise >= minRise, smooth[peak] - trend[peak] >= minLift else { return nil }

        // Back from the peak to where the heat starts climbing towards it: half the peak's rise.
        let floor = bestRise * 0.5
        var start = peak
        while start - 1 >= firstCandidate && rise(start - 1) >= floor {
            start -= 1
        }
        // The smoothed curve climbs gradually; the raw segments say where it actually jumps.
        var jump = start
        for index in start...peak where intensity[index] / max(trend[index], trendFloor) - 1.0 >= floor {
            jump = index
            break
        }
        return jump
    }

    // MARK: - Synced lyrics

    /// The first time the chorus comes round in time-synced `cues`: the earliest line of the most
    /// repeated lyric, walked back over the lines of its block that come before it. Returns `nil`
    /// when nothing repeats.
    public static func chorusMs(cues: [HighlightLyricCue], durationMs: Int64) -> Int64? {
        if durationMs > 0 && durationMs < minSongMs { return nil }
        let timed = cues.filter {
            $0.timeMs >= 0 && !$0.isGap && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard timed.count >= 4 else { return nil }

        let keys = timed.map { normalize($0.text) }
        var counts: [String: Int] = [:]
        for key in keys where key.count >= 4 {
            counts[key, default: 0] += 1
        }
        guard let most = counts.values.max(), most >= 2 else { return nil }

        let limit = durationMs > 0 ? durationMs - skipTailMs : Int64.max
        guard
            let first = keys.indices.first(where: { index in
                counts[keys[index]] == most
                    && timed[index].timeMs >= skipHeadMs
                    && timed[index].timeMs <= limit
            })
        else {
            return nil
        }

        // Walk back over lines that repeat about as often: they belong to the same chorus block.
        var start = first
        while start - 1 >= 0 {
            let count = counts[keys[start - 1]] ?? 0
            if count < 2 || count < most - 1 { break }
            if timed[start - 1].timeMs < skipHeadMs || first - start >= 4 { break }
            start -= 1
        }
        return timed[start].timeMs
    }

    /// Pulls `targetMs` back to a natural start: a lyric line beginning near it (preferring just
    /// before over just after), else a second before it, so playback does not open mid-word.
    public static func snap(targetMs: Int64, lineStarts: [Int64]) -> Int64 {
        let window = (targetMs - 4_000)...(targetMs + 1_500)
        var bestLine: Int64?
        var bestScore = Int64.max
        for start in lineStarts where window.contains(start) {
            let score = abs(start - targetMs) + (start > targetMs ? 1_500 : 0)
            if score < bestScore {
                bestScore = score
                bestLine = start
            }
        }
        if let bestLine {
            return max(bestLine - 250, 0)
        }
        return max(targetMs - 1_000, 0)
    }

    /// Somewhere past the intro for a song nothing else could place (used by Replay clips, never by
    /// the Now Playing artwork shortcut).
    public static func fallbackMs(durationMs: Int64) -> Int64 {
        if durationMs <= 0 { return fallbackUnknownMs }
        if durationMs < minSongMs { return 0 }
        return min(max(fallbackMinMs, Int64(Double(durationMs) * fallbackShare)), durationMs - skipTailMs)
    }

    /// The best part of a song `durationMs` long, from its `heat` curve if confident, else the
    /// chorus in its synced `cues`, else ``fallbackMs(durationMs:)``.
    public static func pick(
        heat: HighlightHeatmap?, cues: [HighlightLyricCue], durationMs: Int64
    ) -> HighlightStart {
        let lineStarts = cues.filter { $0.timeMs >= 0 && !$0.isGap }.map(\.timeMs)
        if let heat, let peak = peakMs(heat: heat, durationMs: durationMs) {
            return HighlightStart(startMs: snap(targetMs: peak, lineStarts: lineStarts), source: .heatmap)
        }
        if let chorus = chorusMs(cues: cues, durationMs: durationMs) {
            return HighlightStart(startMs: snap(targetMs: chorus, lineStarts: lineStarts), source: .lyrics)
        }
        return HighlightStart(startMs: fallbackMs(durationMs: durationMs), source: .fallback)
    }

    private static func normalize(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    // MARK: - JSON helpers

    private static func findAll(in element: Any, key: String) -> [Any] {
        var found: [Any] = []
        func walk(_ node: Any) {
            if let dictionary = node as? [String: Any] {
                for (entryKey, value) in dictionary {
                    if entryKey == key {
                        found.append(value)
                    } else {
                        walk(value)
                    }
                }
            } else if let array = node as? [Any] {
                for item in array {
                    walk(item)
                }
            }
        }
        walk(element)
        return found
    }

    private static func int64Value(_ raw: Any?) -> Int64? {
        if let text = raw as? String {
            return Int64(text)
        }
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.int64Value
        }
        return nil
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let text = raw as? String {
            return Double(text)
        }
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.doubleValue
        }
        return nil
    }
}
