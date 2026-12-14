import BitChordCore
import BitChordTestSupport
import XCTest

@testable import InnerTube

/// The repository over a stubbed network: which requests each screen's call makes, how pages are
/// joined and paged, and how a rejected session is retried.
@MainActor
final class YTMusicRepositoryTests: XCTestCase {
    var stub: InnerTubeStub!
    var likeState: LikeState!
    var repository: YTMusicRepository!
    private var client: InnerTubeClient!

    override func setUp() async throws {
        stub = InnerTubeStub()
        likeState = LikeState()
        client = stub.makeClient()
        repository = YTMusicRepository(client: client, likeState: likeState)
    }

}

extension YTMusicRepositoryTests {

    func signIn() async throws {
        stub.stub.register(
            host: "music.youtube.com", path: "/",
            response: .text(try Fixtures.text("signed_in/music_shell_signed_in_personal.html")))
        await client.setCookie("SID=1; SAPISID=secret")
    }

    func browseIds() -> [String?] {
        stub.requests(to: "browse").map {
            InnerTubeStub.bodyField("browseId", of: $0) ?? InnerTubeStub.bodyField("continuation", of: $0)
        }
    }

    /// Answers `browse` for `browseId` with the given params (nil = none sent).
    func onBrowse(_ browseId: String, params: String?, body: String) {
        stub.stub.register(
            matching: { request in
                request.url?.path() == "/youtubei/v1/browse"
                    && InnerTubeStub.bodyField("browseId", of: request) == browseId
                    && InnerTubeStub.bodyField("params", of: request) == params
            }, { _ in .json(body) })
    }

    // MARK: - Home

    func testHomeIsTheCoreFeedWithItsContinuation() async throws {
        try stub.onBrowse("FEmusic_home", fixture: "home.json")
        let feed = try await repository.home()
        XCTAssertEqual(feed.shelves.count, 2)
        XCTAssertNotNil(feed.continuation)
        try stub.onContinuation(try XCTUnwrap(feed.continuation), fixture: "home_continuation.json")
        let more = try await repository.moreHome(token: try XCTUnwrap(feed.continuation))
        XCTAssertTrue(more.shelves.isEmpty)
        XCTAssertNil(more.continuation)
    }

    func testGuestHomeRecoversOnceAfterShellReportsANewVersion() async throws {
        let home = try Fixtures.text("home.json")
        stub.stub.register(
            host: "music.youtube.com", path: "/",
            response: .text(#"{"LOGGED_IN":false,"INNERTUBE_CLIENT_VERSION":"1.20261209.01.00"}"#))
        stub.stub.register(host: "music.youtube.com", path: "/youtubei/v1/browse") { request in
            request.value(forHTTPHeaderField: "X-YouTube-Client-Version") == "1.20261209.01.00"
                ? .json(home) : .json("{}", status: 400)
        }

        let feed = try await repository.home()
        XCTAssertFalse(feed.shelves.isEmpty)
        let requests = stub.requests(to: "browse")
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(stub.stub.requests(toPath: "/").count, 1)
        for request in requests + stub.stub.requests(toPath: "/") {
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        XCTAssertEqual(
            InnerTubeStub.body(of: try XCTUnwrap(requests.last)).o("context").o("client").s("clientVersion"),
            "1.20261209.01.00")
    }

    func testSignedInHomeStopsAfterOneVersionRetryAndKeepsTheSelectedProfile() async throws {
        stub.stub.register(
            host: "music.youtube.com", path: "/",
            response: .text(
                #"{"LOGGED_IN":true,"DATASYNC_ID":"OTHER","SESSION_INDEX":0,"#
                    + #""VISITOR_DATA":"other-visitor","INNERTUBE_CLIENT_VERSION":"1.20261209.01.00"}"#
            ))
        stub.on("browse", "{}", status: 400)
        await client.adoptWebSession(
            CapturedSession(
                cookie: "SAPISID=brand", pageId: "113355", dataSyncId: "113355", authUser: "1",
                visitorData: "brand-visitor", clientVersion: "1.20261109.01.00", loggedIn: true))
        do {
            _ = try await repository.home()
            XCTFail("expected HTTP 400 from the retry")
        } catch let error as InnerTubeError {
            XCTAssertEqual(error, .httpStatus(400, endpoint: "browse"))
        }

        let requests = stub.requests(to: "browse")
        XCTAssertEqual(
            requests.map { $0.value(forHTTPHeaderField: "X-YouTube-Client-Version") },
            ["1.20261109.01.00", "1.20261209.01.00"])
        XCTAssertEqual(stub.stub.requests(toPath: "/").count, 1)
        for request in requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "SAPISID=brand")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-AuthUser"), "1")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-PageId"), "113355")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-Visitor-Id"), "brand-visitor")
            XCTAssertEqual(InnerTubeStub.body(of: request).o("context").o("user").s("onBehalfOfUser"), "113355")
        }
    }

    func testHomeDoesNotRetry400WhenTheShellReportsTheSameVersion() async {
        stub.stub.register(
            host: "music.youtube.com", path: "/", response: .text(#"{"INNERTUBE_CLIENT_VERSION":"1.20250101.01.00"}"#))
        stub.on("browse", "{}", status: 400)
        do {
            _ = try await repository.home()
            XCTFail("expected HTTP 400")
        } catch {
            XCTAssertEqual(error as? InnerTubeError, .httpStatus(400, endpoint: "browse"))
        }
        XCTAssertEqual(stub.requests(to: "browse").count, 1)
        XCTAssertEqual(stub.stub.requests(toPath: "/").count, 1)
    }

    func testRecentlyPlayedIsNothingSignedOutAndAsksNothing() async throws {
        let shelf = try await repository.homeRecentlyPlayed()
        XCTAssertNil(shelf)
        XCTAssertTrue(stub.stub.requests.isEmpty)
    }

    func testRecentlyPlayedIsTheHistoryFeedNewestFirst() async throws {
        try await signIn()
        try stub.onBrowse("FEmusic_history", fixture: "signed_in/history.json")
        let recent = try await repository.homeRecentlyPlayed()
        let shelf = try XCTUnwrap(recent)
        XCTAssertEqual(shelf.title, "Recents")
        XCTAssertEqual(shelf.items.count, 6)
        XCTAssertEqual(shelf.items.first?.videoId, "H9gERrxL78U")
        XCTAssertEqual(shelf.items.first?.subtitle, "Daft Punk")
        XCTAssertNil(shelf.items.first?.browseId)
        let history = try await repository.history()
        XCTAssertEqual(history.map(\.videoId), shelf.items.compactMap(\.videoId))
        let recents = try await repository.recents()
        XCTAssertEqual(recents.count, 6)
    }

    func testRecentlyPlayedStopsAtTwentyAndAFailedHistoryIsNoShelf() async throws {
        try await signIn()
        let rows = (0..<30).map { index in
            #"""
            {"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":\#
            "vid\#(String(format: "%08d", index))"},"flexColumns":\#
            [{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Song\#
             \#(index)"}]}}}]}}
            """#
        }.joined(separator: ",")
        onBrowse("FEmusic_history", params: nil, body: #"{"contents":[\#(rows)]}"#)
        let recent = try await repository.homeRecentlyPlayed()
        let shelf = try XCTUnwrap(recent)
        XCTAssertEqual(shelf.items.count, 20)

        stub.stub.register(host: "music.youtube.com", path: "/youtubei/v1/browse", response: .status(500))
        let none = try await repository.homeRecentlyPlayed()
        XCTAssertNil(none)
    }

    func testRecentlyPlayedPreservesIsVideoForVideos() async throws {
        try await signIn()
        let body = #"""
            {
              "contents": [
                {
                  "musicResponsiveListItemRenderer": {
                    "playlistItemData": {"videoId": "song0000001"},
                    "thumbnail": {
                      "musicThumbnailRenderer": {
                        "thumbnail": {"thumbnails": [{"url": "https://example.com/sq.jpg", "width": 226, "height": 226}]}
                      }
                    },
                    "flexColumns": [
                      {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Audio Track"}]}}},
                      {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Artist One"}]}}}
                    ]
                  }
                },
                {
                  "musicResponsiveListItemRenderer": {
                    "playlistItemData": {"videoId": "vid00000001"},
                    "thumbnail": {
                      "musicThumbnailRenderer": {
                        "thumbnail": {"thumbnails": [{"url": "https://example.com/wide.jpg", "width": 320, "height": 180}]}
                      }
                    },
                    "flexColumns": [
                      {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Official Video"}]}}},
                      {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": [{"text": "Artist Two"}]}}}
                    ]
                  }
                }
              ]
            }
            """#
        onBrowse("FEmusic_history", params: nil, body: body)
        let recent = try await repository.homeRecentlyPlayed()
        let shelf = try XCTUnwrap(recent)
        XCTAssertEqual(shelf.items.map(\.videoId), ["song0000001", "vid00000001"])
        XCTAssertEqual(shelf.items.map(\.isVideo), [false, true])
    }

    func testSupplementsAreTheirOwnBrowseIds() async throws {
        XCTAssertEqual(YTMusicRepository.homeSupplementBrowseIds, ["FEmusic_new_releases", "FEmusic_explore"])
        try stub.onBrowse("FEmusic_new_releases", fixture: "new_releases.json")
        let shelves = try await repository.homeSupplement(browseId: "FEmusic_new_releases")
        XCTAssertEqual(shelves.map(\.title), ["Albums & singles"])
    }

    func testQuickPicksPreferTheQuickPicksShelfAndSkipExcludedTracks() async throws {
        onBrowse(
            "FEmusic_home", params: nil,
            body: Self.home(shelves: [
                ("Listen again", ["aaaaaaaaaaa", "bbbbbbbbbbb"]),
                ("Quick picks", ["ccccccccccc", "ddddddddddd"])
            ]))
        let picks = try await repository.quickPicks(excluding: ["ccccccccccc"])
        XCTAssertEqual(picks.map(\.videoId), ["ddddddddddd"])
        XCTAssertEqual(picks.first?.artist, "Chelsea Wolfe", "the card's 'Song • Chelsea Wolfe' line becomes a credit")
    }

    func testQuickPicksFallBackThroughHomeAndNewReleases() async throws {
        onBrowse(
            "FEmusic_home", params: nil,
            body: Self.home(shelves: [
                ("Listen again", ["aaaaaaaaaaa"]),
                ("From your library", ["bbbbbbbbbbb", "aaaaaaaaaaa"])
            ]))
        // No quick-picks shelf: every shelf but the first and anything history-flavoured.
        let picks = try await repository.quickPicks(excluding: [])
        XCTAssertEqual(picks.map(\.videoId), ["bbbbbbbbbbb", "aaaaaaaaaaa"])

        // All of it excluded: New releases, then whatever Home had.
        onBrowse("FEmusic_new_releases", params: nil, body: Self.home(shelves: [("New", ["eeeeeeeeeee"])]))
        let fromReleases = try await repository.quickPicks(excluding: ["aaaaaaaaaaa", "bbbbbbbbbbb"])
        XCTAssertEqual(fromReleases.map(\.videoId), ["eeeeeeeeeee"])
        let lastResort = try await repository.quickPicks(excluding: ["aaaaaaaaaaa", "bbbbbbbbbbb", "eeeeeeeeeee"])
        XCTAssertEqual(lastResort.map(\.videoId), ["aaaaaaaaaaa", "bbbbbbbbbbb"])
    }

    // MARK: - Explore

    func testMoodCategoryShelvesAreCachedPerBrowseIdAndParams() async throws {
        try stub.onBrowse("FEmusic_moods_and_genres", fixture: "moods_and_genres.json")
        let sections = try await repository.moodAndGenres()
        let chill = try XCTUnwrap(sections.first?.items.first)
        onBrowse(chill.browseId, params: chill.params, body: try Fixtures.text("mood_chill.json"))
        let shelves = try await repository.moodGenreShelves(browseId: chill.browseId, params: chill.params)
        XCTAssertEqual(shelves.count, 13)
        let artwork = try await repository.moodGenreArtwork(browseId: chill.browseId, params: chill.params)
        XCTAssertEqual(artwork, shelves.first?.items.first?.thumbnailUrl)
        XCTAssertEqual(stub.requests(to: "browse").count, 2, "the category was fetched once")
        XCTAssertEqual(
            InnerTubeStub.bodyField("params", of: stub.requests(to: "browse")[1]), "ggMPOg1uX1JOQWZFeDByc2Jm")

        // Another category under the same browse id is its own entry, not the cached one.
        onBrowse(chill.browseId, params: "OTHER_CATEGORY", body: Self.home(shelves: [("Elsewhere", ["eeeeeeeeeee"])]))
        let other = try await repository.moodGenreShelves(browseId: chill.browseId, params: "OTHER_CATEGORY")
        XCTAssertEqual(other.map(\.title), ["Elsewhere"])
        XCTAssertEqual(stub.requests(to: "browse").count, 3)
    }
}
