/// Source intervals for audio and matching output intervals for the non-gap card rows.
public struct LyricClipTimeline: Sendable {
    public let ranges: [Range<Int>]
    public let highlights: [Range<Int>]
    public let durationMs: Int

    public init?(
        lines: [LyricLine], picks: [Int], source: LyricsSource?, offsetMs: Int = 0, durationMs: Int = 0
    ) {
        guard source?.allowsExport != false, !picks.isEmpty,
            lines.contains(where: { $0.timeMs > 0 || $0.endMs > 0 })
        else { return nil }
        let shift = LyricsOffset.clamp(offsetMs)
        var segments = [Range<Int>]()
        var cues = [Range<Int>]()
        var length = 0
        for index in Set(picks).sorted() {
            guard lines.indices.contains(index) else { return nil }
            let line = lines[index]
            guard line.timeMs >= 0, line.timeMs <= Int(Int32.max), line.endMs <= Int(Int32.max) else { return nil }
            let start = max(0, line.timeMs + shift)
            // A bare LRC stamp lasts until the next cue. Give the final open line four seconds.
            let next = lines.dropFirst(index + 1).first { $0.timeMs > line.timeMs }?.timeMs
            // Enhanced LRC can omit the closing stamp, leaving the last word open.
            let openWord = line.words.last.map { $0.endMs <= $0.startMs } ?? false
            let end: Int
            if openWord || line.endMs <= line.timeMs {
                end = max(line.endMs, line.sungUntilMs ?? next ?? (max(line.timeMs, line.endMs) + 4000))
            } else {
                end = line.endMs
            }
            guard end <= Int(Int32.max) else { return nil }
            let stop = min(end + shift, durationMs > 0 ? durationMs : Int.max)
            guard stop > start else { return nil }
            if let last = segments.last, start <= last.upperBound {
                guard start >= last.lowerBound else { return nil }
                length -= last.upperBound - start
                segments[segments.count - 1] = last.lowerBound..<max(last.upperBound, stop)
            } else {
                segments.append(start..<stop)
            }
            cues.append(length..<(length + stop - start))
            length += segments[segments.count - 1].upperBound - start
        }
        self.durationMs = length
        ranges = segments
        highlights = cues
    }

    public static func trackTimeMs(outputMs: Int, ranges: [Range<Int>]) -> Int? {
        guard outputMs >= 0 else { return nil }
        var remaining = outputMs
        for range in ranges where range.lowerBound >= 0 {
            if remaining < range.count { return range.lowerBound + remaining }
            remaining -= range.count
        }
        return nil
    }
}
