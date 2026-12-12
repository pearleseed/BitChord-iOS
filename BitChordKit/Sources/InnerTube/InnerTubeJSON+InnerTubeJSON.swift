import BitChordCore
import Foundation

// MARK: - Null-safe navigation (Android's o / a / s helpers)

// Innertube responses are deeply nested and every level can be missing, so reads are chains of
// lookups that simply yield nil (or "") when any step is absent — never a crash, never a throw.
// They are defined on both the value and its Optional so a chain reads like the Kotlin it ports:
// `renderer.o("title").o("runs")` rather than a ladder of `?.`.

extension InnerTubeJSON {
    /// The object under `key`.
    func o(_ key: String) -> InnerTubeJSON? {
        guard let value = self[key], case .object = value else { return nil }
        return value
    }

    /// The array under `key`.
    func a(_ key: String) -> [InnerTubeJSON]? {
        self[key]?.arrayValue
    }

    /// The primitive under `key`, as text (see ``primitiveContent``).
    func s(_ key: String) -> String? {
        self[key]?.primitiveContent
    }

    /// A `runs` text joined back together; "" when there are none.
    func runs() -> String {
        (a("runs") ?? []).map { $0.s("text") ?? "" }.joined()
    }

    /// The first run's text alone — for a field that is a count or a label, never a sentence.
    func firstRunText() -> String? {
        a("runs")?.first?.s("text")
    }

    /// The first string under `key` anywhere in the subtree, by name rather than by path — for a
    /// value whose position is not promised (see ``InnerTubeParser/parseAccountChannels(_:)``).
    func findString(_ key: String) -> String? {
        switch self {
        case .object(let object):
            if let direct = object[key]?.primitiveContent { return direct }
            for value in object.values {
                if let found = value.findString(key) { return found }
            }
            return nil
        case .array(let array):
            for value in array {
                if let found = value.findString(key) { return found }
            }
            return nil
        default:
            return nil
        }
    }
}

extension Optional where Wrapped == InnerTubeJSON {
    func o(_ key: String) -> InnerTubeJSON? { self?.o(key) }
    func a(_ key: String) -> [InnerTubeJSON]? { self?.a(key) }
    func s(_ key: String) -> String? { self?.s(key) }
    func runs() -> String { self?.runs() ?? "" }
    func firstRunText() -> String? { self?.firstRunText() }
    func findString(_ key: String) -> String? { self?.findString(key) }
}

extension Array where Element == InnerTubeJSON {
    /// Last thumbnail is the largest, taken exactly as offered.
    ///
    /// Android used to rewrite the size hint up to 544 px here; it no longer does, because a search
    /// row's cover at 120 px is 7.8 kB and the same cover at 544 px is 84 kB, to fill a square the
    /// size of a fingertip. The size is decided where the image is drawn (``Song/artworkAt(_:)``).
    func bestThumbnail() -> String? {
        last?.s("url")
    }

    /// Catalogue art is square; a music-video upload's thumbnail is widescreen. Missing dimensions
    /// count as square so a row is never dropped just because the field wasn't present.
    func isNotSquare() -> Bool {
        guard let last = last,
            let width = last.s("width").flatMap(Double.init),
            let height = last.s("height").flatMap(Double.init),
            width > 0, height > 0
        else { return false }
        let ratio = width / height
        return !(0.85...1.15).contains(ratio)
    }
}

extension Optional where Wrapped == [InnerTubeJSON] {
    func bestThumbnail() -> String? { self?.bestThumbnail() }
    func isNotSquare() -> Bool { self?.isNotSquare() ?? false }
}
