import Foundation

/// Sections that listeners can reorder from Home Controls.
public enum HomeSectionKind: String, CaseIterable, Identifiable, Hashable, Sendable {
    case quickPicks
    case mixes
    case recents
    case discover
    case library
    case playlists
    case albums
    case artists

    public var id: String { rawValue }

    public static let defaultOrder: [HomeSectionKind] = Self.allCases

    /// Deduplicates valid entries and appends any missing sections in `defaultOrder`.
    public static func normalizedOrder(_ raw: [HomeSectionKind]) -> [HomeSectionKind] {
        var seen = Set<HomeSectionKind>()
        let unique = raw.filter { seen.insert($0).inserted }
        return unique + defaultOrder.filter { !seen.contains($0) }
    }

    public static func parseOrder(_ raw: String?) -> [HomeSectionKind] {
        guard let raw, !raw.isEmpty else { return defaultOrder }
        let parsed = raw.split(separator: ",").compactMap {
            HomeSectionKind(rawValue: $0.trimmingCharacters(in: .whitespaces))
        }
        return normalizedOrder(parsed)
    }

    public static func encodeOrder(_ order: [HomeSectionKind]) -> String {
        normalizedOrder(order).map(\.rawValue).joined(separator: ",")
    }
}

/// Content categories listeners can show or hide on Home.
public enum HomeContentType: String, CaseIterable, Identifiable, Hashable, Sendable {
    case songs
    case albums
    case playlists
    case artists
    case discover
    case highlights

    public var id: String { rawValue }

    public static func parseHidden(_ raw: String?) -> Set<HomeContentType> {
        guard let raw, !raw.isEmpty else { return [] }
        return Set(
            raw.split(separator: ",").compactMap {
                HomeContentType(rawValue: $0.trimmingCharacters(in: .whitespaces))
            })
    }

    public static func encodeHidden(_ hidden: Set<HomeContentType>) -> String {
        Self.allCases.filter { hidden.contains($0) }.map(\.rawValue).joined(separator: ",")
    }
}
