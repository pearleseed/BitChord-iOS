import BitChordTestSupport
import XCTest

@testable import Lyrics

final class LyricsCoverageTests: XCTestCase {
    func testIdenticalRedirect() {
        XCTAssertFalse(LyricsCoverage.addsCoverage(existing: ["id1"], candidate: ["id1"]))
        XCTAssertFalse(LyricsCoverage.addsCoverage(existing: ["Get Lucky"], candidate: [" get  LUCKY ", " "]))
        XCTAssertTrue(LyricsCoverage.addsCoverage(existing: ["id1"], candidate: ["id2"]))
    }

    func testDirectDocumentMatchesBiniAndOfflineTiming() async throws {
        let search = try Fixture.data("binilyrics-search-get-lucky.json")
        let document = try Fixture.data("binilyrics-USQX91300809.ttml")
        let candidate = try XCTUnwrap(BiniLyricsProvider.firstHit(Fixture.text("lrcred-search-get-lucky.json")))
        XCTAssertEqual(candidate.isrc, "USQX91300809")
        let recording = try XCTUnwrap(candidate.isrc)
        let directURL = "https://lrc.red/s/\(recording).ttml"
        XCTAssertEqual(candidate.lyricsURL, directURL)
        let direct = TTMLLyrics.parse(try Fixture.text("binilyrics-\(recording).ttml"))
        let (session, id) = StubURLProtocol.session { request in
            if request.url?.host == "lyrics-api.binimum.org" { return .ok(search) }
            return request.url?.absoluteString == directURL ? .ok(document) : .status(404)
        }
        let directory = try makeTemporaryDirectory()
        let track = LyricsTrack(videoId: "4D7u5KF7SP8", title: "Get Lucky", artist: "Daft Punk", durationMs: 248_000)
        func lookup(_ first: any LyricsProvider, _ second: [LyricLine]?, ignoreCache: Bool = false) async
            -> LyricsResult?
        {
            var providers = [LyricsSource: any LyricsProvider]()
            for source in LyricsSource.allCases { providers[source] = FakeLyricsProvider(lines: nil) }
            providers[.biniLyrics] = first
            providers[.betterLyrics] = FakeLyricsProvider(lines: second)
            let repo = LyricsRepository(
                session: session, overrides: providers, identifier: NoID(),
                store: LyricsDiskStore(directory: directory))
            var prefs = LyricsPreferences()
            prefs.enabledSources = [.biniLyrics, .betterLyrics]
            prefs.sourceOrder = [.biniLyrics, .betterLyrics]
            return await repo.lyrics(for: track, preferences: prefs, ignoreCache: ignoreCache)
        }
        let online = await lookup(BiniLyricsProvider(session: session), direct)
        XCTAssertEqual(online?.source, .biniLyrics)
        XCTAssertEqual(StubURLProtocol.requests(id).last?.url?.absoluteString, directURL)
        let lines = try XCTUnwrap(online?.lines)
        XCTAssertTrue(lines.contains { !$0.words.isEmpty })
        XCTAssertFalse(LyricsCoverage.addsCoverage(existing: lines, candidate: direct))
        let offline = await lookup(FakeLyricsProvider(lines: nil), nil)
        XCTAssertEqual(offline, online)
        XCTAssertEqual(offline?.lines.flatMap(\.words), lines.flatMap(\.words))
        var enhanced = wordSynced("new")
        enhanced[0].words[0].syllables = [.init(startMs: 1000, endMs: 1200, text: "new")]
        XCTAssertTrue(LyricsCoverage.addsCoverage(existing: wordSynced("new"), candidate: enhanced))
        XCTAssertFalse(LyricsCoverage.addsCoverage(existing: enhanced, candidate: wordSynced("new")))
        let fallback = await lookup(FakeLyricsProvider(lines: nil), enhanced, ignoreCache: true)
        XCTAssertEqual(fallback?.lines, enhanced)
        XCTAssertEqual(LyricsOffset.adjustedPosition(positionMs: 1300, offsetMs: 300), enhanced[0].timeMs)
    }

    private struct NoID: LyricsRecordingIdentifier {
        func identify(_ request: LyricsProviderRequest) async throws -> String? { nil }
    }
}
