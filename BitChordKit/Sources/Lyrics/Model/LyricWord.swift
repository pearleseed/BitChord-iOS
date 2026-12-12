import Foundation

/// One word of a line, with the stretch of the song it is sung over.
///
/// A provider may supply finer syllable timing within the word.
public struct LyricWord: Hashable, Sendable, Codable {
    public struct Syllable: Hashable, Sendable, Codable {
        public var startMs: Int
        public var endMs: Int
        public var text: String

        public init(startMs: Int, endMs: Int, text: String) {
            self.startMs = startMs
            self.endMs = endMs
            self.text = text
        }
    }

    public var startMs: Int
    public var endMs: Int
    public var text: String
    public var syllables: [Syllable]?

    public init(startMs: Int, endMs: Int, text: String, syllables: [Syllable]? = nil) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.syllables = syllables
    }
}

/// A grapheme cluster and its singing interval. The range is in the line's UTF-16 coordinates.
public struct TimedLyricCharacter: Sendable {
    public let range: Range<Int>
    public let startMs: Double
    public let endMs: Double

    public func lift(at positionMs: Int, wordEndMs: Int) -> Float {
        let rise = kClamp(Float(Double(positionMs) - startMs) / lyricRiseMs, 0, 1)
        let fall = kClamp(1 - Float(positionMs - wordEndMs) / lyricRiseMs, 0, 1)
        return lyricSmooth(min(rise, fall))
    }
}

extension LyricWord {
    func characters(startingAt offset: Int) -> [TimedLyricCharacter] {
        var boundaries = [0]
        for character in text {
            boundaries.append(boundaries[boundaries.count - 1] + character.utf16.count)
        }
        let count = boundaries.count - 1
        guard count > 0 else { return [] }

        let timings =
            syllables.flatMap { $0.isEmpty ? nil : $0 } ?? [Syllable(startMs: startMs, endMs: endMs, text: text)]
        var start = 0
        var syllableEnd = 0
        var result: [TimedLyricCharacter] = []
        result.reserveCapacity(count)
        for (index, syllable) in timings.enumerated() {
            syllableEnd += syllable.text.utf16.count
            var end = start
            // If a source span ends in the middle of a cluster, its base character owns the cluster.
            while end < count && (index == timings.count - 1 || boundaries[end] < syllableEnd) { end += 1 }
            guard end > start else { continue }
            let duration = Double(max(syllable.endMs - syllable.startMs, 0)) / Double(end - start)
            for character in start..<end {
                let time = Double(syllable.startMs) + duration * Double(character - start)
                result.append(
                    TimedLyricCharacter(
                        range: (offset + boundaries[character])..<(offset + boundaries[character + 1]),
                        startMs: time,
                        endMs: time + duration
                    ))
            }
            start = end
        }
        return result
    }
}
