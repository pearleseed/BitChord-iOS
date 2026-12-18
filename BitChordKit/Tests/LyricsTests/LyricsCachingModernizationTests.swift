import BitChordCore
import BitChordTestSupport
import CryptoKit
import Foundation
import Testing

@testable import Lyrics

@Suite("Lyrics Caching Modernization")
struct LyricsCachingModernizationTests {
    @Test
    func diskStorePersistsExportableResultWithAttribution() async throws {
        let dir = try TemporaryDirectory(prefix: "LyricsDiskV2")
        defer { dir.remove() }

        let store = LyricsDiskStore(directory: dir.url)
        let lines = [
            LyricLine(timeMs: 1_000, text: "First line"),
            LyricLine(timeMs: 4_000, text: "Second line")
        ]
        let attribution = LyricsAttribution(provider: "LRCLIB")
        let result = LyricsResult(source: .lrcLib, lines: lines, attribution: attribution)

        await store.save(result, for: "track-123")
        let loaded = await store.load("track-123")
        #expect(loaded == result)
        #expect(loaded?.attribution?.provider == "LRCLIB")
    }

    @Test
    func diskStoreNeverCachesSpicyLyrics() async throws {
        let dir = try TemporaryDirectory(prefix: "LyricsDiskSpicy")
        defer { dir.remove() }

        let store = LyricsDiskStore(directory: dir.url)
        let result = LyricsResult(
            source: .spicyLyrics,
            lines: [LyricLine(timeMs: 500, text: "Restricted lyric")],
            attribution: LyricsAttribution(provider: "SpicyLyrics")
        )
        #expect(!LyricsSource.spicyLyrics.allowsExport)

        await store.save(result, for: "spicy-1")
        #expect(await store.load("spicy-1") == nil)

        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.url.path)) ?? []
        #expect(files.isEmpty)
    }

    @Test
    func diskStoreDecodesLegacyVersion1Payloads() async throws {
        let dir = try TemporaryDirectory(prefix: "LyricsDiskV1")
        defer { dir.remove() }

        let lines = [LyricLine(timeMs: 2_500, text: "Legacy v1 line")]
        let linesJSON = try String(decoding: JSONEncoder().encode(lines), as: UTF8.self)
        let legacyPayload = """
            {
              "version": 1,
              "source": "LRCLIB",
              "lines": \(linesJSON)
            }
            """
        let digest = SHA256.hash(data: Data("legacy-id".utf8)).map { String(format: "%02x", $0) }.joined()
        try Data(legacyPayload.utf8).write(to: dir.url.appending(path: digest + ".json"))

        let store = LyricsDiskStore(directory: dir.url)
        let loaded = await store.load("legacy-id")
        #expect(loaded?.source == .lrcLib)
        #expect(loaded?.lines.map(\.text) == ["Legacy v1 line"])
        #expect(loaded?.attribution == nil)
    }
}
