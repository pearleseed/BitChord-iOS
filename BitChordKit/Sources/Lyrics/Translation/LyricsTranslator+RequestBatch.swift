import BitChordCore
import CryptoKit
import Foundation
import os

extension LyricsTranslator {

    // MARK: Requests

    func requestBatch(
        _ batch: Batch, target: String, sourceLanguage: String = "auto"
    ) async throws
        -> BatchAnswer?
    {
        let body = try await http.postForm(
            Self.endpoint,
            form: [
                ("client", "dict-chrome-ex"), ("sl", sourceLanguage), ("tl", target), ("dt", "t"), ("q", batch.payload)
            ],
            headers: ["User-Agent": Self.agent, "Accept": "application/json"],
            deadline: Self.deadline
        )
        return Self.parseTranslation(body, batch: batch)
    }

    static func parseTranslation(_ body: String, batch: Batch) -> BatchAnswer? {
        guard let root = LyricsJSON.parse(body)?.array, let segments = root.first?.array else { return nil }
        var translated = ""
        for segment in segments {
            guard let parts = segment.array else { return nil }
            translated += parts.first?.content ?? ""
        }
        let source = root.kGet(2)?.content ?? ""
        let parts = marker.split(translated).map(\.kTrimmed)
        if parts.count != batch.slots.count || parts.contains(where: \.kIsBlank) { return nil }
        return BatchAnswer(translations: parts, sourceLanguage: source, sourceWeight: batch.payload.kLength)
    }

    func requestRomanizationBatch(_ batch: Batch, target: String) async throws -> BatchAnswer? {
        let body = try await http.postForm(
            Self.endpoint,
            form: [("client", "dict-chrome-ex"), ("sl", "auto"), ("tl", target), ("dt", "rm"), ("q", batch.payload)],
            headers: ["User-Agent": Self.agent, "Accept": "application/json"],
            deadline: Self.deadline
        )
        return Self.parseRomanization(body, batch: batch)
    }

    static func parseRomanization(_ body: String, batch: Batch) -> BatchAnswer? {
        guard let root = LyricsJSON.parse(body)?.array, let segments = root.first?.array else { return nil }
        var romanized = ""
        for segment in segments {
            guard let parts = segment.array else { return nil }
            romanized += parts.kGet(3)?.content ?? ""
        }
        let source = root.kGet(2)?.content ?? ""
        let parts = marker.split(romanized).map(\.kTrimmed)
        if source.kIsBlank || parts.count != batch.slots.count || parts.contains(where: \.kIsBlank) { return nil }
        return BatchAnswer(translations: parts, sourceLanguage: source, sourceWeight: batch.payload.kLength)
    }

    func retryRomanizedTranslation(
        _ batches: [Batch], sourceLanguage: String, target: String
    ) async
        -> [String]?
    {
        let source = Self.canonicalLanguage(sourceLanguage)
        if source.kIsBlank || source == "en" { return nil }
        let answers = await answers(for: batches) { batch in
            guard let native = try await self.requestNativeScript(batch.payload, sourceLanguage: source) else {
                return nil
            }
            return try await self.requestBatch(
                Batch(slots: batch.slots, payload: native), target: target, sourceLanguage: source)
        }
        return answers?.flatMap(\.translations)
    }

    private func requestNativeScript(_ text: String, sourceLanguage: String) async throws -> String? {
        let body = try await http.postForm(
            Self.inputToolsEndpoint,
            form: [
                ("text", text), ("itc", sourceLanguage + "-t-i0-und"), ("num", "1"), ("cp", "0"), ("cs", "1"),
                ("ie", "utf-8"), ("oe", "utf-8")
            ],
            headers: ["User-Agent": Self.agent, "Accept": "application/json"],
            deadline: Self.deadline
        )
        return Self.parseInputTools(body)
    }

    static func parseInputTools(_ body: String) -> String? {
        guard let root = LyricsJSON.parse(body)?.array, root.first?.content == "SUCCESS",
            let native = root.kGet(1)?.array?.first?.array?.kGet(1)?.array?.first?.content,
            !native.kIsBlank
        else { return nil }
        return native
    }

    static func predominantlyLatin(_ slots: [TextSlot]) -> Bool {
        var latin = 0
        var other = 0
        for slot in slots {
            latin += latinLetter.count(in: slot.text)
            other += otherLetter.count(in: slot.text)
        }
        return latin > 0 && latin >= other * 4
    }

    static func hasNonLatinLetters(_ slots: [TextSlot]) -> Bool {
        slots.contains { otherLetter.containsMatch(in: $0.text) }
    }

    static func unchangedWeight(_ slots: [TextSlot], _ transformed: [String]) -> Int {
        zip(slots, transformed).reduce(0) { total, pair in
            comparable(pair.0.text) == comparable(pair.1) ? total + pair.0.text.kLength : total
        }
    }

    private static func comparable(_ text: String) -> String {
        LyricsRegex(#"[ \t\n\x0B\f\r]+"#).replacing(in: text.kTrimmed.lowercased(), with: " ")
    }

    /// The base language of a tag, lowercased, with Java's legacy aliases folded
    /// (`iw`→`he`, `in`→`id`, `ji`→`yi`). Empty for something that is not a language tag.
    static func canonicalLanguage(_ tag: String) -> String {
        let base = String(
            tag.replacingOccurrences(of: "_", with: "-").split(separator: "-", omittingEmptySubsequences: false).first
                ?? "")
        let lower = base.lowercased()
        let isLanguage = (2...3).contains(lower.count) || (5...8).contains(lower.count)
        guard isLanguage, lower.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) else { return "" }
        switch lower {
        case "iw": return "he"
        case "in": return "id"
        case "ji": return "yi"
        default: return lower
        }
    }

    static func sameLanguage(_ first: String, _ second: String) -> Bool {
        canonicalLanguage(first) == canonicalLanguage(second)
    }

    // MARK: Rebuilding

    /// The original lines with the translated text dropped in — timing untouched. An
    /// unmapped slot keeps its original text.
    static func rebuild(_ original: [LyricLine], slots: [TextSlot], translated: [String]) -> [LyricLine] {
        var byLine = [Int: [(TextSlot, String)]]()
        for (slot, text) in zip(slots, translated) { byLine[slot.lineIndex, default: []].append((slot, text)) }
        return original.enumerated().map { index, line in
            let entries = byLine[index] ?? []
            let lead = entries.first { !$0.0.background }
            let backing = entries.first { $0.0.background }
            let leadText = lead.map { $0.0.sectionHeader ? "[" + $0.1 + "]" : $0.1 } ?? line.text
            var rebuilt = line
            rebuilt.text = leadText
            rebuilt.words = retimeWords(line, leadText)
            rebuilt.timingSource = line.isWordSynced ? line : nil
            if let source = line.background {
                var background = source
                let text = backing?.1 ?? source.text
                background.text = text
                background.words = retimeWords(source, text)
                background.timingSource = source.isWordSynced ? source : nil
                rebuilt.background = background
            }
            return rebuilt
        }
    }

    /// Keep the source vocal bounds without inventing translated word timings.
    private static func retimeWords(_ source: LyricLine, _ translated: String) -> [LyricWord] {
        guard let first = source.words.first, let last = source.words.last, !translated.isEmpty else { return [] }
        return [LyricWord(startMs: first.startMs, endMs: last.endMs, text: translated)]
    }

    // MARK: Cache

    struct CachedTranslation: Codable, Hashable, Sendable {
        var version: Int
        var sourceLanguage: String
        var targetLanguage: String
        var texts: [String]
    }

    /// SHA-256 of track, destination and source text.
    static func cacheKey(trackId: String, target: String, slots: [TextSlot]) -> String {
        var source = trackId + "\u{0}" + target
        for slot in slots { source += "\u{0}" + slot.text }
        return SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func cached(_ key: String) async -> CachedTranslation? {
        if let hit = memory[key] { return hit }
        guard let fromDisk = await disk?.read(key) else { return nil }
        memory[key] = fromDisk
        return fromDisk
    }

    func store(_ entry: CachedTranslation, key: String) async {
        memory[key] = entry
        await disk?.write(entry, key: key)
    }
}

/// The 12 most recent translations, least-recently-used out first.
final class LyricsTranslationMemory: Sendable {
    private struct State {
        var order: [String] = []
        var values: [String: LyricsTranslator.CachedTranslation] = [:]
    }

    let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(capacity: Int) { self.capacity = capacity }

    subscript(key: String) -> LyricsTranslator.CachedTranslation? {
        get {
            state.withLock { state in
                guard let value = state.values[key] else { return nil }
                state.order.removeAll { $0 == key }
                state.order.append(key)
                return value
            }
        }
        set {
            let capacity = capacity
            state.withLock { state in
                state.order.removeAll { $0 == key }
                state.values[key] = newValue
                guard newValue != nil else { return }
                state.order.append(key)
                while state.order.count > capacity { state.values[state.order.removeFirst()] = nil }
            }
        }
    }
}

/// Compressed JSON files under a caches directory, trimmed least-recently-used first to
/// `maxCacheBytes`.
///
/// iOS difference: Android gzips; Foundation offers raw DEFLATE (`NSData.compressed(using:
/// .zlib)`), so the files are `.json.deflate`. They are private to this app and never
/// exchanged, and an unreadable file is simply a miss.
actor LyricsTranslationDiskCache {
    let directory: URL

    init(directory: URL) { self.directory = directory }

    private func file(_ key: String) -> URL { directory.appendingPathComponent(key + ".json.deflate") }

    func read(_ key: String) -> LyricsTranslator.CachedTranslation? {
        let url = file(key)
        guard let compressed = try? Data(contentsOf: url),
            let json = try? (compressed as NSData).decompressed(using: .zlib) as Data,
            let value = try? JSONDecoder().decode(LyricsTranslator.CachedTranslation.self, from: json),
            value.version == LyricsTranslator.cacheVersion
        else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return value
    }

    func write(_ value: LyricsTranslator.CachedTranslation, key: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let json = try JSONEncoder().encode(value)
            let compressed = try (json as NSData).compressed(using: .zlib) as Data
            try compressed.write(to: file(key), options: .atomic)
            trim()
        } catch {
            lyricsLog.debug("Could not cache a lyrics translation: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return }
        let entries = files.filter { $0.pathExtension == "deflate" }.map { url -> (URL, Date, Int) in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (url, values?.contentModificationDate ?? .distantPast, values?.fileSize ?? 0)
        }.sorted { $0.1 > $1.1 }
        var kept = 0
        for (url, _, size) in entries {
            kept += size
            if kept > LyricsTranslator.maxCacheBytes { try? FileManager.default.removeItem(at: url) }
        }
    }
}
