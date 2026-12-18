import Foundation

/// Canonical `src:<configId>::<trackId>` track key shared across `Sources`, `PlaybackPolicy`,
/// `Downloads`, and `App`.
public enum SourceTrackKey: Sendable {
    public static let prefix = "src:"
    public static let separator = "::"

    public static func make(configId: String, trackId: String) -> String {
        "\(prefix)\(configId)\(separator)\(trackId)"
    }

    /// Parses `(configId, trackId)` from a source key, returning `nil` for ordinary YouTube IDs.
    public static func parse(_ key: String) -> (configId: String, trackId: String)? {
        guard key.hasPrefix(prefix) else { return nil }
        let body = key.dropFirst(prefix.count)
        guard let cut = body.range(of: separator), cut.lowerBound > body.startIndex else { return nil }
        return (String(body[..<cut.lowerBound]), String(body[cut.upperBound...]))
    }
}
