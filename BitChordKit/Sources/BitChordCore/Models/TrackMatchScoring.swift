import Foundation

/// Shared text normalization and credit/album comparison primitives used by both `Sources`'s
/// `TrackMatcher` and `InnerTube`'s `SpotifyImport`.
public enum TrackMatchScoring: Sendable {
    private static let enLocale = Locale(identifier: "en_US_POSIX")
    private static let artistSplitRegex = try? NSRegularExpression(
        pattern: #"\s*(?:[,&/;·|]|\band\b|\bx\b|\bvs\.?\b|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)\s*"#,
        options: [.caseInsensitive]
    )

    public static func normalizedFolded(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: enLocale).lowercased()
    }

    public static func alphanumericWords(in text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    public static func splitArtists(_ value: String) -> [String] {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return
            trimmed
            .components(separatedBy: CharacterSet(charactersIn: ",&/;·|"))
            .flatMap(splitArtistPiece)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func splitArtistPiece(_ text: String) -> [String] {
        guard let regex = artistSplitRegex else { return [text] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [text] }
        var pieces: [String] = []
        var cursor = 0
        for match in matches {
            pieces.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            cursor = match.range.location + match.range.length
        }
        pieces.append(ns.substring(from: cursor))
        return pieces
    }

    public static func artistTokens(from names: [String], minimumWordLength: Int = 1) -> Set<[String]> {
        Set(
            names.map {
                alphanumericWords(in: normalizedFolded($0)).filter { $0.count >= minimumWordLength }
            }
            .filter { !$0.isEmpty }
        )
    }

    public static func sameArtistName(_ lhs: [String], _ rhs: [String]) -> Bool {
        containsSubsequence(lhs, rhs) || containsSubsequence(rhs, lhs)
    }

    public static func containsSubsequence(_ outer: [String], _ inner: [String]) -> Bool {
        guard !inner.isEmpty, inner.count <= outer.count else { return false }
        return (0...(outer.count - inner.count)).contains { Array(outer[$0..<($0 + inner.count)]) == inner }
    }
}
