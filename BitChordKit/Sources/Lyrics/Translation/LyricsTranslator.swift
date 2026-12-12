import BitChordCore
import CryptoKit
import Foundation
import os

/// Lightweight, on-demand lyric translation and romanization (Android: `LyricsTranslation.kt`).
///
/// Translation models are deliberately not installed on the device: a model for every
/// language would cost tens of megabytes each, and translated lyric text is normally a few
/// kilobytes. Requests go to Google's lightweight web translation endpoint (`sl=auto`, no
/// key); the compact result is kept in a bounded cache — 12 entries in memory and at most
/// 2 MiB on disk under Caches, where the system may reclaim it.
///
/// **Timing survives translation.** Every translated line keeps its `timeMs`,
/// `sungUntilMs`, duet side, background placement, instrumental gaps and list position.
/// Source-language word boundaries cannot describe a translated sentence, so a word-synced
/// line gets one word spanning the original vocal and a `timingSource` pointing at the
/// original: `revealedChars` then projects the original's non-uniform character progress
/// onto the new text, so the sweep follows the source's holds, pauses and pace changes.
public final class LyricsTranslator: Sendable {

    /// A shared translator caching under the app's Caches directory.
    public static let shared = LyricsTranslator()

    static let endpoint = URL(string: "https://translate.googleapis.com/translate_a/single")!
    static let inputToolsEndpoint = URL(string: "https://inputtools.google.com/request")!
    /// Version 3 invalidates answers cached before the Latin-script retry existed; otherwise
    /// a song that once came back untranslated would never take the repaired path.
    static let cacheVersion = 3
    static let maxCacheBytes = 2 * 1024 * 1024
    static let maxBatchChars = 3_500
    static let maxParallelRequests = 2
    /// Requests have a 12-second call deadline.
    static let deadline: TimeInterval = 12
    static let agent = "BitChord/1.5.2"

    /// Input Tools changes ASCII digits to the destination script, so match the private-use
    /// wrapper rather than assuming the counter remains ASCII.
    static let marker = LyricsRegex("\u{E000}[^\u{E001}]*\u{E001}")

    let http: LyricsHTTP
    let memory = LyricsTranslationMemory(capacity: 12)
    let disk: LyricsTranslationDiskCache?

    /// - Parameters:
    ///   - session: used for every request.
    ///   - cacheDirectory: where translations are persisted; `Caches/lyrics_translation_v3`
    ///     by default. Pass nil to keep the cache in memory only.
    public init(
        session: URLSession = BitChordHTTP.session, cacheDirectory: URL? = LyricsTranslator.defaultCacheDirectory
    ) {
        http = LyricsHTTP(session: session)
        disk = cacheDirectory.map(LyricsTranslationDiskCache.init(directory:))
    }

    // MARK: Script and language

    static let latinLetter = LyricsRegex(#"[\p{L}&&\p{Script=Latin}]"#)
    static let otherLetter = LyricsRegex(#"[\p{L}&&[^\p{Script=Latin}]]"#)

}

extension LyricsTranslator {
    public enum TranslationResult: Hashable, Sendable {
        case translated(lines: [LyricLine], sourceLanguage: String, fromCache: Bool)
        /// The detected source language is the target language: nothing to translate.
        case sameLanguage(String)
        /// Network failure, a malformed or partial answer, or nothing to translate.
        case unavailable
    }

    public enum RomanizationResult: Hashable, Sendable {
        case romanized(lines: [LyricLine], sourceLanguage: String, fromCache: Bool)
        /// Every letter is already Latin.
        case alreadyRomanized
        case unavailable
    }

    public static var defaultCacheDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("lyrics_translation_v3", isDirectory: true)
    }

    // MARK: Translation

    /// `lines` translated into `targetLanguage` (a Google code such as `en`, `zh-TW`).
    ///
    /// The tag is sent as given rather than reduced to a base language: zh-CN and zh-TW are
    /// the same language in two scripts, and canonicalising either to "zh" hands back
    /// Simplified whichever was asked for. The narrowing happens only in `sameLanguage`.
    public func translate(trackId: String, lines: [LyricLine], targetLanguage: String) async -> TranslationResult {
        let target = targetLanguage.kTrimmed
        if target.kIsBlank || lines.isEmpty { return .unavailable }
        let slots = Self.flatten(lines)
        if slots.isEmpty { return .unavailable }

        let key = Self.cacheKey(trackId: trackId, target: target, slots: slots)
        if let cached = await cached(key), cached.version == Self.cacheVersion, cached.texts.count == slots.count {
            if Self.sameLanguage(cached.sourceLanguage, target) { return .sameLanguage(cached.sourceLanguage) }
            return .translated(
                lines: Self.rebuild(lines, slots: slots, translated: cached.texts),
                sourceLanguage: cached.sourceLanguage, fromCache: true)
        }

        let batches = Self.batches(slots)
        guard let answers = await answers(for: batches, { try await self.requestBatch($0, target: target) }) else {
            return .unavailable
        }
        let source = Self.dominantLanguage(answers)
        if source.kIsBlank { return .unavailable }

        var translated = answers.flatMap(\.translations)
        if translated.count != slots.count { return .unavailable }

        // Google's auto-detection understands many Latin-script Hindi/Urdu/Punjabi lyrics,
        // but its NMT occasionally returns whole phrases unchanged ("tera hone laga hoon").
        // If a sizeable part of a Latin-script source survived untouched, use Input Tools to
        // restore the detected language's native script and translate that. Keep the first
        // answer unless the retry actually transforms more of the song, so names and
        // genuinely bilingual lyrics do not get worse merely because they contain Latin text.
        if !Self.sameLanguage(source, target),
            Self.predominantlyLatin(slots),
            Self.unchangedWeight(slots, translated) * 3 >= slots.reduce(0, { $0 + $1.text.kLength }),
            let retried = await retryRomanizedTranslation(batches, sourceLanguage: source, target: target),
            retried.count == slots.count,
            Self.unchangedWeight(slots, retried) < Self.unchangedWeight(slots, translated)
        {
            translated = retried
        }

        let entry = CachedTranslation(
            version: Self.cacheVersion, sourceLanguage: source, targetLanguage: target, texts: translated)
        await store(entry, key: key)
        if Self.sameLanguage(source, target) { return .sameLanguage(source) }
        return .translated(
            lines: Self.rebuild(lines, slots: slots, translated: translated), sourceLanguage: source, fromCache: false)
    }

    // MARK: Romanization

    /// `lines` in Latin script ("Shizuka na minato ni…"), with the same timing guarantees as
    /// `translate`. `targetLanguage` is still sent as `tl` because the endpoint requires it,
    /// but is not part of the cache key: changing "translate to" cannot change how the source
    /// language is pronounced.
    public func romanize(trackId: String, lines: [LyricLine], targetLanguage: String) async -> RomanizationResult {
        if lines.isEmpty { return .unavailable }
        let slots = Self.flatten(lines)
        if slots.isEmpty { return .unavailable }
        if !Self.hasNonLatinLetters(slots) { return .alreadyRomanized }

        let key = Self.cacheKey(trackId: trackId, target: "romanize", slots: slots)
        if let cached = await cached(key), cached.version == Self.cacheVersion, cached.texts.count == slots.count {
            return .romanized(
                lines: Self.rebuild(lines, slots: slots, translated: cached.texts),
                sourceLanguage: cached.sourceLanguage, fromCache: true)
        }

        let target = targetLanguage.kTrimmed.kIfBlank("en")
        guard
            let answers = await answers(
                for: Self.batches(slots), { try await self.requestRomanizationBatch($0, target: target) })
        else {
            return .unavailable
        }
        let source = Self.dominantLanguage(answers)
        let romanized = answers.flatMap(\.translations)
        if source.kIsBlank || romanized.count != slots.count { return .unavailable }
        if Self.unchangedWeight(slots, romanized) == slots.reduce(0, { $0 + $1.text.kLength }) {
            // Non-Latin input reached this point, so an unchanged response is an unsupported
            // or failed romanization rather than an already-Latin lyric.
            return .unavailable
        }

        await store(
            CachedTranslation(
                version: Self.cacheVersion, sourceLanguage: source, targetLanguage: "Latn", texts: romanized), key: key)
        return .romanized(
            lines: Self.rebuild(lines, slots: slots, translated: romanized), sourceLanguage: source, fromCache: false)
    }

    // MARK: Slots and batches

    struct TextSlot: Hashable {
        let lineIndex: Int
        let background: Bool
        let text: String
        let sectionHeader: Bool
    }

    struct Batch: Hashable {
        let slots: [TextSlot]
        let payload: String
    }

    struct BatchAnswer: Hashable {
        let translations: [String]
        let sourceLanguage: String
        let sourceWeight: Int
    }

    /// Every non-blank lead and background text, in order. Blank instrumental lines are
    /// preserved and never sent; section labels ("[Chorus]") go without their brackets.
    static func flatten(_ lines: [LyricLine]) -> [TextSlot] {
        var slots = [TextSlot]()
        for (index, line) in lines.enumerated() {
            if !line.text.kIsBlank {
                let header = GeniusProvider.isSectionHeader(line.text)
                let text = header ? line.text.kRemovingPrefix("[").kRemovingSuffix("]").kTrimmed : line.text
                slots.append(TextSlot(lineIndex: index, background: false, text: text, sectionHeader: header))
            }
            if let background = line.background, !background.text.kIsBlank {
                slots.append(TextSlot(lineIndex: index, background: true, text: background.text, sectionHeader: false))
            }
        }
        return slots
    }

    /// Slots batched up to `maxBatchChars`, separated by private-use markers that preserve
    /// the exact mapping between the response and the lyric lines.
    static func batches(_ slots: [TextSlot]) -> [Batch] {
        var result = [Batch]()
        var current = [TextSlot]()
        var length = 0
        func flush() {
            if current.isEmpty { return }
            result.append(Batch(slots: current, payload: payload(current)))
            current = []
            length = 0
        }
        for slot in slots {
            let added = slot.text.kLength + (current.isEmpty ? 0 : 8)
            if !current.isEmpty && length + added > maxBatchChars { flush() }
            current.append(slot)
            length += added
        }
        flush()
        return result
    }

    static func payload(_ slots: [TextSlot]) -> String {
        var out = ""
        for (index, slot) in slots.enumerated() {
            if index > 0 { out += "\n" + marker(index) + "\n" }
            out += slot.text
        }
        return out
    }

    static func marker(_ index: Int) -> String {
        let digits = String(index)
        return "\u{E000}" + String(repeating: "0", count: max(0, 4 - digits.count)) + digits + "\u{E001}"
    }

    /// Batches answered at most `maxParallelRequests` at a time — two short requests keep a
    /// long lyric fast without competing with playback for every connection. Nil if any
    /// batch failed: a partial answer is discarded, and the original stays on screen.
    func answers(
        for batches: [Batch], _ request: @escaping @Sendable (Batch) async throws -> BatchAnswer?
    ) async -> [BatchAnswer]? {
        var all = [BatchAnswer]()
        var start = 0
        while start < batches.count {
            let group = Array(batches[start..<min(start + Self.maxParallelRequests, batches.count)])
            let answered = await withTaskGroup(of: (Int, BatchAnswer?).self) { tasks in
                for (index, batch) in group.enumerated() {
                    tasks.addTask { (index, try? await request(batch)) }
                }
                var collected = [BatchAnswer?](repeating: nil, count: group.count)
                for await (index, answer) in tasks { collected[index] = answer }
                return collected
            }
            if Task.isCancelled { return nil }
            for answer in answered {
                guard let answer else { return nil }
                all.append(answer)
            }
            start += Self.maxParallelRequests
        }
        return all
    }

    /// The source language by weight of text, grouping on the canonical language.
    private static func dominantLanguage(_ answers: [BatchAnswer]) -> String {
        var order = [String]()
        var weights = [String: Int]()
        for answer in answers {
            let language = canonicalLanguage(answer.sourceLanguage)
            if weights[language] == nil { order.append(language) }
            weights[language, default: 0] += answer.sourceWeight
        }
        return order.kMaxBy { weights[$0] ?? 0 } ?? ""
    }
}
