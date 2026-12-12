import BitChordCore
import XCTest

@testable import Lyrics

/// The community databases and the YouTube sources, against real (or, for SimpMusic,
/// schema-faithful) answers.
final class CommunityProviderTests: XCTestCase {

    func testReadsALineSyncedUnisonEntry() throws {
        let root = try XCTUnwrap(LyricsJSON.parse(Fixture.text("unison-golden-hour.json"))?.object)
        XCTAssertEqual(root["success"], .bool(true))
        let lines = try XCTUnwrap(UnisonProvider.lines(of: XCTUnwrap(UnisonProvider.Entry(root["data"])))).sung
        XCTAssertEqual(
            lines.prefix(2).map(\.text),
            [
                "Throw quiet flag pocket bridge",
                "Pepper' train press silver, shadow shadow Shake, tablet' cover print sunny"
            ])
        XCTAssertEqual(lines[0].timeMs, 15_460)
        XCTAssertFalse(lines.contains(where: \.isWordSynced))
    }

    func testReadsAWordSyncedUnisonEntryAsTTML() throws {
        let lines = try XCTUnwrap(
            UnisonProvider.lines(
                of: .init(
                    lyrics:
                        #"""
                        <tt><body><div><p begin="1.0" end="2.0"><span begin="1.0" end="1.4">hold</span> <span\#
                         begin="1.4" end="2.0">on</span></p></div></body></tt>
                        """#,
                    format: "ttml",
                    syncType: "wordsync"
                )))
        let line = try XCTUnwrap(lines.sung.first)
        XCTAssertEqual(line.text, "hold on")
        XCTAssertTrue(line.isWordSynced)
        XCTAssertEqual(line.words[0].endMs, 1_400)
    }

    func testReadsAnUnsyncedUnisonEntryAsPlainLines() throws {
        let lines = try XCTUnwrap(
            UnisonProvider.lines(
                of: .init(lyrics: "  first line \n\n second line \n", format: "lrc", syncType: "plain")))
        XCTAssertEqual(lines.map(\.text), ["first line", "second line"])
        XCTAssertTrue(lines.allSatisfy { $0.timeMs == 0 })
    }

    func testAnEntryWithNoLyricsInItIsNotAMatch() {
        XCTAssertNil(UnisonProvider.lines(of: .init(format: "lrc", syncType: "linesync")))
        XCTAssertNil(UnisonProvider.lines(of: .init(lyrics: "  ", format: "lrc", syncType: "linesync")))
    }

    func testUnisonsNotFoundIsAMiss() async throws {
        let body = try Fixture.text("unison-404.json")
        let (session, _) = StubURLProtocol.session { _ in .status(404, body) }
        let lines = await UnisonProvider(session: session).lyrics(
            title: "Get Lucky", artist: "Daft Punk", durationMs: 248_000)
        XCTAssertNil(lines)
    }

    func testSimpMusicPrefersRichSyncFromTheCutClosestInLength() throws {
        let body = try Fixture.text("simpmusic-get-lucky-constructed.json")
        let lines = try XCTUnwrap(SimpMusicProvider.parse(body, durationMs: 248_000)).sung
        XCTAssertTrue(lines.allSatisfy(\.isWordSynced))
        XCTAssertEqual(lines.first?.text, "Tile press soft fast press hang")
        // The escaped apostrophe is decoded.
        XCTAssertTrue(lines.contains { $0.text == "Tool't chilly fresh pickle" })
        // The 369s album entry is outside the tolerance for a 248s video.
        XCTAssertFalse(lines.contains { $0.text == "album cut line" })
    }

    func testSimpMusicReadsEitherSuccessEnvelopeAndNothingElse() throws {
        let entry = #"{"durationSeconds": 248, "syncedLyrics": "[00:15.03]Tile press soft fast press hang"}"#
        // The published schema's envelope, and the `type` spelling other clients read.
        XCTAssertEqual(
            SimpMusicProvider.parse(#"{"success": true, "data": [\#(entry)]}"#, durationMs: 248_000)?.sung.first?.text,
            "Tile press soft fast press hang")
        XCTAssertEqual(
            SimpMusicProvider.parse(#"{"type": "success", "data": [\#(entry)]}"#, durationMs: 248_000)?.sung.first?
                .text, "Tile press soft fast press hang")
        // A failed lookup carries an error rather than data, and anything else is not an answer.
        XCTAssertNil(
            SimpMusicProvider.parse(
                #"{"success": false, "error": {"code": 404, "reason": "Not found"}}"#, durationMs: 248_000))
        XCTAssertNil(SimpMusicProvider.parse(#"{"type": "error", "data": [\#(entry)]}"#, durationMs: 248_000))
        XCTAssertNil(SimpMusicProvider.parse(#"{"data": [\#(entry)]}"#, durationMs: 248_000))
    }

    func testSimpMusicsCloudflareBlockIsAMiss() throws {
        XCTAssertNil(SimpMusicProvider.parse(try Fixture.text("simpmusic-403.html"), durationMs: 248_000))
    }

    func testFindsTheLyricsTabAndReadsItsText() throws {
        let next = LyricsJSON.parse(try Fixture.text("youtube-next-4D7u5KF7SP8.json"))
        let endpoint = try XCTUnwrap(YouTubeMusicLyricsProvider.lyricsBrowseEndpoint(inNext: next))
        XCTAssertEqual(endpoint.browseId, "MPLYt_K8qWMWVqXGi-8")
        let lines = try XCTUnwrap(
            YouTubeMusicLyricsProvider.lines(
                inBrowse: LyricsJSON.parse(try Fixture.text("youtube-browse-lyrics-4D7u5KF7SP8.json"))))
        XCTAssertEqual(lines.first?.text, "Tile press soft fast press hang")
        XCTAssertTrue(lines.allSatisfy { $0.timeMs == 0 && !$0.text.contains("\r") })
    }

    func testReadsTranscriptCuesAsTimedLines() throws {
        let response = LyricsJSON.parse(
            """
            {"actions":[{"updateEngagementPanelAction":{"content":{"transcriptRenderer":{"body":\
            {"transcriptBodyRenderer":{"cueGroups":[
              {"transcriptCueGroupRenderer":{"cues":[{"transcriptCueRenderer":{"cue":{"simpleText":"♪ Tile press\
             soft fast press hang ♪"},"startOffsetMs":"15030","durationMs":"4000"}}]}},
              {"transcriptCueGroupRenderer":{"cues":[{"transcriptCueRenderer":{"cue":{"runs":[{"text":"Leaf\
             gate"},{"text":" drawer scrub"}]},"startOffsetMs":"19550"}}]}},
              {"transcriptCueGroupRenderer":{"cues":[{"transcriptCueRenderer":{"cue":{"simpleText":"♪"},\
            "startOffsetMs":"1000"}}]}}
            ]}}}}}}]}
            """)
        let lines = try XCTUnwrap(YouTubeTranscriptLyricsProvider.lines(inTranscript: response))
        XCTAssertEqual(lines.map(\.text), ["Tile press soft fast press hang", "Leaf gate drawer scrub"])
        XCTAssertEqual(lines.map(\.timeMs), [15_030, 19_550])
    }

    func testTheYouTubeSourcesAskTheInnerTubeClientForTheExactVideo() async throws {
        let next = try Fixture.data("youtube-next-4D7u5KF7SP8.json")
        let browse = try Fixture.data("youtube-browse-lyrics-4D7u5KF7SP8.json")
        let (session, id) = StubURLProtocol.session { request in
            request.url?.path.hasSuffix("/next") == true ? .ok(next) : .ok(browse)
        }
        let client = LyricsWebRemixClient(session: session)
        let lines = await YouTubeMusicLyricsProvider(client: client).lyrics(videoId: "4D7u5KF7SP8")
        XCTAssertGreaterThan(lines?.count ?? 0, 20)
        let requests = StubURLProtocol.requests(id)
        XCTAssertEqual(requests.map { $0.url?.path }, ["/youtubei/v1/next", "/youtubei/v1/browse"])
        let nextBody = try XCTUnwrap(
            requests[0].httpBody.flatMap { LyricsJSON.parse(String(repairingUTF8: $0)) })
        XCTAssertEqual(nextBody["videoId"]?.content, "4D7u5KF7SP8")
        XCTAssertEqual(nextBody["playlistId"]?.content, "RDAMVM4D7u5KF7SP8")
        XCTAssertEqual(nextBody["context"]?["client"]?["clientName"]?.content, "WEB_REMIX")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "X-YouTube-Client-Name"), "67")
        let browseBody = try XCTUnwrap(
            requests[1].httpBody.flatMap { LyricsJSON.parse(String(repairingUTF8: $0)) })
        XCTAssertEqual(browseBody["browseId"]?.content, "MPLYt_K8qWMWVqXGi-8")
        // A malformed id is never sent.
        let none = await YouTubeMusicLyricsProvider(client: client).lyrics(videoId: "not-an-id")
        XCTAssertNil(none)
    }

    func testTranscriptParamsAreTheOneFieldProtobufAndroidSends() {
        XCTAssertEqual(LyricsWebRemixClient.transcriptParams("4D7u5KF7SP8"), "Cgs0RDd1NUtGN1NQOA==")
    }
}
