import BitChordCore
import Foundation

extension TrackMatcher {

    // MARK: Artist

    /// Points for the credit agreeing, nil when it disagrees. A partial credit must survive — a
    /// duet's "Atif Aslam" and "Atif Aslam, Tulsi Kumar" are one recording — and a side with no
    /// credit at all scores zero: there is nothing to disagree with.
    static func artistScore(_ wanted: String, _ got: String) -> Int? {
        let want = artistNames(wanted)
        let have = artistNames(got)
        if want.isEmpty || have.isEmpty { return 0 }
        guard sharesArtist(wanted, got) else { return nil }
        return want == have ? artistExact : artistShared
    }

    /// The credited artists, each as its own list of words, so containment is checked on whole
    /// names ("Queen" is not one of "Queensrÿche"'s artists). Single letters go: "A. R. Rahman" is
    /// "AR Rahman".
    static func artistNames(_ value: String) -> Set<[String]> {
        Set(
            artistSeparators.split(value.lowercased())
                .map { name in
                    wordSplit.split(name).map { nonAlnum.replacing(in: $0, with: "") }.filter { $0.count > 1 }
                }
                .filter { !$0.isEmpty }
        )
    }

    static func sameArtist(_ first: [String], _ second: [String]) -> Bool {
        runOf(first, second) || runOf(second, first)
    }

    /// Whether `outer` contains `inner` as a run of whole words.
    private static func runOf(_ outer: [String], _ inner: [String]) -> Bool {
        guard !inner.isEmpty, inner.count <= outer.count else { return false }
        return (0...(outer.count - inner.count)).contains { Array(outer[$0..<($0 + inner.count)]) == inner }
    }

    // MARK: Duration, album, explicit

    /// Points for the runtimes agreeing, nil when too far apart to be the same recording. The
    /// strongest signal there is: it catches the ten-minute loop, the album-side upload, the snippet.
    static func durationScore(_ wanted: Int?, _ got: Int?, allowVideoDrift: Bool) -> Int? {
        guard let wanted, let got else { return 0 }
        let drift = abs(wanted - got)
        if drift > durationLimitSec, allowVideoDrift, drift <= videoDurationLimitSec { return 0 }
        if drift > durationLimitSec { return nil }
        return drift <= durationTightSec ? durationTight : durationLoose
    }

    /// Exact release agreement outweighs a tight-versus-loose runtime, so the known album beats a
    /// different release one second closer. Disagreement is not a veto: compilations hold masters.
    static func albumScore(_ wanted: String?, _ got: String?) -> Int {
        guard let want = albumKey(wanted), let have = albumKey(got) else { return 0 }
        return want == have ? albumExact : 0
    }

    /// Clean and uncensored editions can be otherwise identical. When both catalogues state the flag
    /// they must agree; an unknown side made no contradictory claim.
    static func explicitScore(_ wanted: Bool?, _ got: Bool?) -> Int? {
        guard let wanted, let got else { return 0 }
        return wanted == got ? explicitExact : nil
    }

    /// Punctuation, spacing and a trailing edition label are formatting, not release identity.
    static func albumKey(_ value: String?) -> String? {
        var text = (value ?? "").lowercased().trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        for _ in 0..<bracketPasses { text = bracketed.replacing(in: text, with: " ") }
        let key = wordSplit.split(text)
            .map { nonAlnum.replacing(in: $0, with: "") }
            .filter { !$0.isEmpty && !albumNoiseWords.contains($0) }
            .joined()
        return key.isEmpty ? nil : key
    }

    /// "3:45" or "1:02:03" as whole seconds; nil for anything else (and for zero).
    public static func secondsOf(_ text: String?) -> Int? {
        guard
            let parts = text?.trimmingCharacters(in: .whitespaces).split(
                separator: ":", omittingEmptySubsequences: false),
            (2...3).contains(parts.count)
        else { return nil }
        var total = 0
        for part in parts {
            guard let number = Int(part.trimmingCharacters(in: .whitespaces)) else { return nil }
            total = total * 60 + number
        }
        return total > 0 ? total : nil
    }

    /// "M:SS" for a runtime in seconds, as sources fill in `durationText`.
    static func durationText(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// A nudge when both listings mention the same film or album in their asides.
    static func contextScore(_ wanted: TitleParts, _ got: TitleParts) -> Int {
        wanted.context.isDisjoint(with: got.context) ? 0 : contextShared
    }

    /// Kotlin's `sortedByDescending`, which is stable: equal scores keep their input order.
    static func stableSortedDescending(_ scored: [(Song, Int)]) -> [(Song, Int)] {
        scored.enumerated()
            .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .map(\.element)
    }
}
