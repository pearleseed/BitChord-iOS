import BitChordCore
import BitChordTestSupport
import XCTest

@testable import InnerTube

extension YTMusicRepositoryTests {

    // MARK: - Lyrics

    func testLyricsFollowNextToTheLyricsTabAndBrowseIt() async throws {
        try stub.on("next", fixture: "next.json")
        try stub.onBrowse("MPLYt_dYXkoPsE0o6", fixture: "lyrics.json")
        let found = await repository.lyrics(videoId: "5NV6Rdv1a3I")
        let lyrics = try XCTUnwrap(found)
        XCTAssertEqual(lyrics.lines.count, 2)
        XCTAssertEqual(lyrics.source, "Source: Musixmatch")
        XCTAssertEqual(
            InnerTubeStub.bodyField("videoId", of: try XCTUnwrap(stub.requests(to: "next").first)), "5NV6Rdv1a3I")
    }

    func testLyricsAnswerNoneRatherThanThrowing() async throws {
        let notAVideo = await repository.lyrics(videoId: "local:file")
        XCTAssertNil(notAVideo)
        XCTAssertTrue(stub.stub.requests.isEmpty)
        try stub.on("next", fixture: "next.json")
        try stub.onBrowse("MPLYt_dYXkoPsE0o6", fixture: "lyrics_unavailable.json")
        let unavailable = await repository.lyrics(videoId: "5NV6Rdv1a3I")
        XCTAssertNil(unavailable)
        stub.on("next", "{}", status: 500)
        let failed = await repository.lyrics(videoId: "5NV6Rdv1a3I")
        XCTAssertNil(failed)
    }

    func testTranscriptLyrics() async throws {
        try stub.on("get_transcript", fixture: "signed_in/transcript.json")
        let cues = await repository.transcriptLyrics(videoId: "khnokW3Mw24")
        XCTAssertEqual(cues?.map(\.text), ["first line", "second line"])
    }

    // MARK: - Session rejection

    func testARejectedSessionIsRefreshedOnceAndRetried() async throws {
        try await signIn()
        let calls = LockedCounter()
        stub.stub.register(host: "music.youtube.com", path: "/youtubei/v1/account/account_menu") { _ in
            calls.increment() == 1 ? .status(401) : .json(try Fixtures.text("signed_in/account_menu.json"))
        }
        let account = try await repository.account()
        XCTAssertEqual(account.name, "Analytical Engine Radio")
        XCTAssertEqual(calls.value, 2)
        XCTAssertEqual(stub.stub.requests(toPath: "/").count, 2, "the session scope was reread before the retry")
    }

    func testARejectionIsRetriedOnlyOnce() async throws {
        try await signIn()
        stub.on("account/account_menu", "{}", status: 403)
        do {
            _ = try await repository.account()
            XCTFail("expected a failure")
        } catch let error as InnerTubeError {
            XCTAssertEqual(error, .httpStatus(403, endpoint: "account/account_menu"))
        }
        XCTAssertEqual(stub.requests(to: "account/account_menu").count, 2)
    }

    func testARejectionSignedOutIsNotRetried() async {
        stub.on("browse", "{}", status: 401)
        do {
            _ = try await repository.home()
            XCTFail("expected a failure")
        } catch {}
        XCTAssertEqual(stub.requests(to: "browse").count, 1)
    }

    // MARK: - Accounts

    func testChannelsComeFromAccountsListFirst() async throws {
        try await signIn()
        try stub.on("account/accounts_list", fixture: "signed_in/accounts_list.json")
        let channels = try await repository.accountChannels()
        XCTAssertEqual(channels.count, 2)
        XCTAssertTrue(stub.stub.requests(toPath: "/getAccountSwitcherEndpoint").isEmpty)
    }

    func testAnEmptyOrFailedAccountsListFallsBackToTheSwitcher() async throws {
        try await signIn()
        stub.stub.register(
            host: "www.youtube.com", path: "/getAccountSwitcherEndpoint",
            response: .text(try Fixtures.text("signed_in/account_switcher.txt")))
        try stub.on("account/accounts_list", fixture: "signed_in/accounts_list_empty.json")
        let fromEmpty = try await repository.accountChannels()
        XCTAssertEqual(fromEmpty.count, 2)
        stub.on("account/accounts_list", "{}", status: 500)
        let fromFailure = try await repository.accountChannels()
        XCTAssertEqual(fromFailure.map(\.name), ["Ada Lovelace", "Analytical Engine Radio"])
        XCTAssertEqual(stub.stub.requests(toPath: "/getAccountSwitcherEndpoint").count, 2)
    }

    func testNoAccountDetailsIsAnError() async throws {
        try await signIn()
        stub.on("account/account_menu", #"{"actions":[]}"#)
        do {
            _ = try await repository.account()
            XCTFail("expected missing data")
        } catch let error as InnerTubeError {
            XCTAssertEqual(error, .missingData("No account details"))
        }
    }

    // MARK: - Writes pass through

    func testWritesGoThroughTheClient() async throws {
        try await signIn()
        try stub.on("like/like", fixture: "signed_in/like_ok.json")
        stub.on("feedback", "{}")
        try stub.on("playlist/create", fixture: "signed_in/create_playlist.json")
        try await repository.rate(videoId: "v", status: .like)
        try await repository.setLibraryStatus(token: "T")
        try await repository.setSaved(playlistId: "OLAK5uy_x", saved: true)
        let id = try await repository.createPlaylist(title: "x", privacy: .private, videoIds: ["v"])
        XCTAssertEqual(id, "PLnew0001")
        XCTAssertEqual(stub.requests(to: "like/like").count, 2)
    }

    // MARK: - Versions

    func testResolvingAVideosAudioSearchesSongsAndRemembersTheAnswer() async throws {
        try stub.on("search", fixture: "search_songs.json")
        let video = Song(videoId: "a5uQMwRMHcs", title: "Instant Crush", artist: "Daft Punk", isVideo: true)
        let matcher = TitleMatcher()
        let audio = await repository.resolveAudio(for: video, using: matcher)
        XCTAssertEqual(audio.videoId, "khnokW3Mw24")
        XCTAssertEqual(
            InnerTubeStub.bodyField("params", of: try XCTUnwrap(stub.requests(to: "search").first)),
            SearchFilter.songs.params)
        let cached = await repository.cachedAudioVersion(videoId: "a5uQMwRMHcs")
        XCTAssertEqual(cached?.videoId, "khnokW3Mw24")
        _ = await repository.resolveAudio(for: video, using: matcher)
        XCTAssertEqual(stub.requests(to: "search").count, 1)
        // A track that isn't a video is its own audio.
        let track = Song(videoId: "khnokW3Mw24", title: "x", artist: "y")
        let same = await repository.resolveAudio(for: track, using: matcher)
        XCTAssertEqual(same, track)
    }

    func testNoVideoVersionIsRememberedToo() async throws {
        try stub.on("search", fixture: "search_videos.json")
        let track = Song(videoId: "khnokW3Mw24", title: "No such video", artist: "Nobody")
        let none = await repository.resolveVideo(for: track, using: TitleMatcher())
        XCTAssertNil(none)
        _ = await repository.resolveVideo(for: track, using: TitleMatcher())
        XCTAssertEqual(stub.requests(to: "search").count, 1)
    }

    // MARK: - Samples

    nonisolated static func home(shelves: [(String, [String])]) -> String {
        let sections = shelves.map { title, ids in
            let items = ids.map { id in
                #"""
                {"musicTwoRowItemRenderer":{"title":{"runs":[{"text":"Track \#(id)"}]},"subtitle":\#
                {"runs":[{"text":"Song • Chelsea Wolfe"}]},"navigationEndpoint":{"watchEndpoint":\#
                {"videoId":"\#(id)"}}}}
                """#
            }.joined(separator: ",")
            return
                #"""
                {"musicCarouselShelfRenderer":{"header":{"musicCarouselShelfBasicHeaderRenderer":\#
                {"title":{"runs":[{"text":"\#(title)"}]}}},"contents":[\#(items)]}}
                """#
        }.joined(separator: ",")
        return
            #"""
            {"contents":{"singleColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":\#
            {"sectionListRenderer":{"contents":[\#(sections)]}}}}]}}}
            """#
    }

    nonisolated static func rows(_ ids: [String]) -> String {
        ids.map { id in
            #"""
            {"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"\#(id)",\#
            "playlistSetVideoId":"SET\#(id)"},"flexColumns":\#
            [{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Song\#
             \#(id)"}]}}}]}}
            """#
        }.joined(separator: ",")
    }

    nonisolated static func playlistPage(ids: [String], continuation: String) -> String {
        #"""
        {"contents":{"twoColumnBrowseResultsRenderer":{"secondaryContents":\#
        {"sectionListRenderer":{"contents":[{"musicPlaylistShelfRenderer":{"contents":\#
        [\#(rows(ids)),{"continuationItemRenderer":{"continuationEndpoint":\#
        {"continuationCommand":{"token":"\#(continuation)"}}}}]}}]}}}}}
        """#
    }

    nonisolated static func continuationPage(ids: [String], continuation: String) -> String {
        #"""
        {"onResponseReceivedActions":[{"appendContinuationItemsAction":{"continuationItems":\#
        [\#(rows(ids)),{"continuationItemRenderer":{"continuationEndpoint":\#
        {"continuationCommand":{"token":"\#(continuation)"}}}}]}}]}
        """#
    }
}

/// A stand-in for the Sources module's TrackMatcher: exact-ish title match.
private struct TitleMatcher: SongVersionMatching {
    func searchQueries(for song: Song) -> [String] { ["\(song.title) \(song.artist)"] }
    func bestMatch(among candidates: [Song], for song: Song) -> Song? {
        candidates.first {
            $0.title.localizedCaseInsensitiveContains(song.title)
                && $0.artist.localizedCaseInsensitiveContains(song.artist)
        }
    }
}
