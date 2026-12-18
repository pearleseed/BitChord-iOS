import BitChordTestSupport
import Foundation
import XCTest

@testable import Lyrics

final class SpicyLyricsProviderTests: XCTestCase {
    private let endpoint = "https://backend.example.test/lyrics/spicy"
    private let spotifyID = "0a123456789ABCDEFGHIJK"
    private let title = "Fixture Song (Live)"
    private let artist = "Fixture Singer"

    private var track: LyricsTrack {
        LyricsTrack(videoId: "fixture-id", title: title, artist: artist, durationMs: 202_500)
    }

    private func answer(
        source: String? = "spicy_lyrics",
        sync: String = "syllable",
        tier: String = "exact",
        matchTitle: String? = nil,
        duration: Int = 202_000,
        uploader: Bool = true
    ) throws -> Data {
        var body: [String: Any] = [
            "spotifyTrackID": spotifyID,
            "match": ["tier": tier, "title": matchTitle ?? title, "artists": [artist], "durationMs": duration],
            "sync": sync
        ]
        body["source"] = source
        if source == "spicy_lyrics" {
            if uploader {
                body["uploader"] = ["name": "Fixture Uploader", "url": "https://spicylyrics.org/uid/123"]
            }
            body["maker"] = ["name": "Fixture Maker", "url": "https://spicylyrics.org/uid/456"]
        }
        var vocal: [String: Any] = ["text": "Sunrise now"]
        if sync != "static" {
            vocal["startMs"] = 1_000
            vocal["endMs"] = 2_000
        }
        var row: [String: Any] = ["lead": vocal, "oppositeAligned": true]
        if sync == "syllable" {
            vocal["syllables"] = [
                ["text": "Sun", "startMs": 1_000, "endMs": 1_150, "joinsNext": true],
                ["text": "rise", "startMs": 1_150, "endMs": 1_500],
                ["text": "now", "startMs": 1_600, "endMs": 2_000]
            ]
            row["lead"] = vocal
            row["background"] = [
                "text": "Oh", "startMs": 1_700, "endMs": 2_100,
                "syllables": [["text": "Oh", "startMs": 1_700, "endMs": 2_100]]
            ]
        }
        body["lines"] = [row]
        return try JSONSerialization.data(withJSONObject: body)
    }

    func testSyllableTimingAttributionAndRequest() async throws {
        let payload = try answer()
        let (session, requests) = StubURLProtocol.session { _ in .ok(payload) }
        let provider = try XCTUnwrap(SpicyLyricsProvider(endpoint: endpoint, session: session))
        let repository = LyricsRepository(overrides: [.spicyLyrics: provider])
        let result = await repository.lyrics(for: track, sources: [.spicyLyrics])
        let line = try XCTUnwrap(result?.lines.first)
        XCTAssertEqual(line.words.map(\.text), ["Sunrise", "now"])
        XCTAssertEqual(
            line.words.first,
            LyricWord(
                startMs: 1_000, endMs: 1_500, text: "Sunrise",
                syllables: [
                    LyricWord.Syllable(startMs: 1_000, endMs: 1_150, text: "Sun"),
                    LyricWord.Syllable(startMs: 1_150, endMs: 1_500, text: "rise")
                ]))
        XCTAssertEqual(line.alignment, .end)
        XCTAssertEqual(line.background?.words.first, LyricWord(startMs: 1_700, endMs: 2_100, text: "Oh"))
        XCTAssertEqual(result?.attribution?.provider, "Spicy Lyrics")
        XCTAssertEqual(result?.attribution?.uploader?.name, "Fixture Uploader")
        XCTAssertEqual(result?.attribution?.maker?.url.absoluteString, "https://spicylyrics.org/uid/456")
        XCTAssertFalse(try XCTUnwrap(result).source.allowsExport)

        let sent = try XCTUnwrap(StubURLProtocol.requests(requests).first)
        XCTAssertEqual(sent.url?.absoluteString, endpoint)
        XCTAssertEqual(sent.httpMethod, "POST")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertNil(sent.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sent.httpBody)) as? [String: Any])
        XCTAssertEqual(body["title"] as? String, title)
        XCTAssertEqual(body["artist"] as? String, artist)
        XCTAssertEqual(body["durationMs"] as? Int, 202_500)
        XCTAssertNil(body["videoId"])
    }

    func testLineAndStaticAttributionUseActualResponseSource() async throws {
        try await checkAttribution(source: "apple_music", timing: "line", providerName: "Apple Music", timeMs: 1_000)
        try await checkAttribution(source: nil, timing: "static", providerName: nil, timeMs: 0)
    }

    private func checkAttribution(source: String?, timing: String, providerName: String?, timeMs: Int) async throws {
        let payload = try answer(source: source, sync: timing)
        let (session, _) = StubURLProtocol.session { _ in .ok(payload) }
        let provider = try XCTUnwrap(SpicyLyricsProvider(endpoint: endpoint, session: session))
        let repository = LyricsRepository(overrides: [.spicyLyrics: provider])
        let result = await repository.lyrics(for: track, sources: [.spicyLyrics])
        XCTAssertEqual(result?.lines.first?.timeMs, timeMs)
        XCTAssertEqual(result?.isTimed, timing == "line")
        XCTAssertFalse(try XCTUnwrap(result).isWordSynced)
        XCTAssertNotNil(result?.attribution)
        XCTAssertEqual(result?.attribution?.provider, providerName)
        XCTAssertNil(result?.attribution?.uploader)
    }

    func testMissesAndWrongRecordingsFallBack() async throws {
        let replies = try [
            StubURLProtocol.Reply.status(401), .status(404), .status(429),
            .ok(answer(tier: "artist")), .ok(answer(matchTitle: "Fixture Song (Remix)")),
            .ok(answer(matchTitle: "Fixture Song (Live) (with Guest Choir)")),
            .ok(answer(duration: 198_000)), .ok(answer(uploader: false))
        ]
        for reply in replies {
            let (session, _) = StubURLProtocol.session { _ in reply }
            let provider = try XCTUnwrap(SpicyLyricsProvider(endpoint: endpoint, session: session))
            let fallback = FakeLyricsProvider(lines: lineSynced("fallback"))
            let repository = LyricsRepository(overrides: [.spicyLyrics: provider, .lrcLib: fallback])
            let result = await repository.lyrics(
                for: track, sources: [.spicyLyrics, .lrcLib], order: [.spicyLyrics, .lrcLib])
            XCTAssertEqual(result?.source, .lrcLib)
        }
    }

    func testTrustedSpotifyIDCanBypassSearchButMustMatchResponse() async throws {
        let payload = try answer(tier: "not-an-exact-search-result")
        let (session, requests) = StubURLProtocol.session { _ in .ok(payload) }
        let provider = try XCTUnwrap(SpicyLyricsProvider(endpoint: endpoint, session: session))
        let repository = LyricsRepository(overrides: [.spicyLyrics: provider])
        var identified = track
        identified.spotifyTrackID = spotifyID
        let match = await repository.lyrics(for: identified, sources: [.spicyLyrics])
        XCTAssertEqual(match?.source, .spicyLyrics)
        let sent = try XCTUnwrap(StubURLProtocol.requests(requests).first?.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        XCTAssertEqual(body["spotifyTrackID"] as? String, spotifyID)

        identified.spotifyTrackID = "1a123456789ABCDEFGHIJK"
        let mismatch = await repository.lyrics(for: identified, sources: [.spicyLyrics])
        XCTAssertNil(mismatch)
    }

    func testDefaultsDoNotEnableSpicyAndEndpointRequiresHTTPS() {
        XCTAssertFalse(LyricsPreferences.default.enabledSources.contains(.spicyLyrics))
        XCTAssertFalse(LyricsSource.enabledSources(stored: "LRCLIB", seen: nil).contains(.spicyLyrics))
        XCTAssertFalse(LyricsRepository().availableSources.contains(.spicyLyrics))
        XCTAssertNil(SpicyLyricsProvider(endpoint: ""))
        XCTAssertNil(SpicyLyricsProvider(endpoint: "http://backend.example.test/lyrics"))
        XCTAssertNil(SpicyLyricsProvider(endpoint: "https://user:pass@backend.example.test/lyrics"))
        XCTAssertNil(SpicyLyricsProvider(endpoint: "https://backend.example.test/lyrics?key=secret"))
        XCTAssertNil(SpicyLyricsProvider(endpoint: "https://api.spicylyrics.org/v1/lyrics"))
    }

    func testRestrictedLyricsAreNeverStoredOrFetchedForExport() async throws {
        let directory = try makeTemporaryDirectory()
        let store = LyricsDiskStore(directory: directory)
        let source = FakeLyricsProvider(lines: lineSynced("restricted"))
        let fallback = FakeLyricsProvider(lines: lineSynced("transferable"))
        let repository = LyricsRepository(overrides: [.spicyLyrics: source, .lrcLib: fallback], store: store)
        let preferences = LyricsPreferences(
            enabledSources: [.spicyLyrics, .lrcLib], sourceOrder: [.spicyLyrics, .lrcLib])
        let result = await repository.lyrics(for: track, preferences: preferences)
        XCTAssertEqual(result?.source, .spicyLyrics)
        let savedAfterFetch = await store.load(track.videoId)
        XCTAssertNil(savedAfterFetch)
        await store.save(try XCTUnwrap(result), for: track.videoId)
        let savedAfterExplicitSave = await store.load(track.videoId)
        XCTAssertNil(savedAfterExplicitSave)

        let exported = await repository.lyricsForExport(for: track, preferences: preferences)
        XCTAssertEqual(exported?.source, .lrcLib)
        XCTAssertEqual(source.calls, 1)
    }
}
