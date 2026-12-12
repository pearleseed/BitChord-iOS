import BitChordCore
import Foundation

/// The databases `LyricsRepository` can ask, in the order it asks them.
///
/// The enum itself (cases, `label`, `detail`, `wordSynced`, `legacySources`) lives in Core,
/// because `AppSettings` persists the enabled set and the order by these names. This alias
/// keeps `Lyrics.LyricsSource` spelling the same type, so settings pass straight through
/// without a raw-value round trip.
public typealias LyricsSource = BitChordCore.LyricsSource

// MARK: - Stored settings (Android: AppSettings.readLyricsSources / readLyricsSourceOrder)

extension BitChordCore.LyricsSource {
    /// A set or order as it is stored: names joined by commas.
    public static func storageString<S: Sequence>(_ sources: S) -> String where S.Element == LyricsSource {
        sources.map(\.rawValue).joined(separator: ",")
    }

    /// The priority order, read back from what was stored. A named source dropped since it
    /// was saved falls out; one added since is appended in declaration order, so a fresh
    /// install and an upgraded one agree on where a new source lands.
    public static func sourceOrder(stored: String?) -> [LyricsSource] {
        guard let stored else { return allCases }
        var saved = [LyricsSource]()
        for name in stored.split(separator: ",", omittingEmptySubsequences: false) {
            if let source = LyricsSource(rawValue: String(name)) { saved.append(source) }
        }
        return saved + allCases.filter { !saved.contains($0) }
    }

}
