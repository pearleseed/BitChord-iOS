/// Compare provider fixtures without treating a different endpoint as a new result.
enum LyricsCoverage {
    static func addsCoverage(existing: [String], candidate: [String]) -> Bool {
        let known = Set(existing.map(normalize))
        return candidate.map(normalize).contains { !$0.isEmpty && !known.contains($0) }
    }

    static func addsCoverage(existing: [LyricLine], candidate: [LyricLine]) -> Bool {
        let known = Dictionary(grouping: existing, by: { normalize($0.text) })
        return candidate.contains { line in
            let key = normalize(line.text)
            guard !key.isEmpty else { return false }
            guard let matches = known[key] else { return true }
            return !matches.contains { old in
                old.timeMs == line.timeMs && old.endMs == line.endMs
                    && (line.words.isEmpty || covers(old.words, candidate: line.words))
            }
        }
    }

    private static func covers(_ existing: [LyricWord], candidate: [LyricWord]) -> Bool {
        guard existing.count == candidate.count else { return false }
        return zip(existing, candidate).allSatisfy { old, new in
            old.startMs == new.startMs && old.endMs == new.endMs && normalize(old.text) == normalize(new.text)
                && (new.syllables?.isEmpty != false || old.syllables == new.syllables)
        }
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
