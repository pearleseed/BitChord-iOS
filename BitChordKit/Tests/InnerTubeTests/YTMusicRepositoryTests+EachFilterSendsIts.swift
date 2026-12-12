import BitChordCore
import BitChordTestSupport
import XCTest

@testable import InnerTube

extension YTMusicRepositoryTests {

    // MARK: - Search

    func testEachFilterSendsItsParamsAndVideosOnlyAppearUnderVideos() async throws {
        stub.stub.register(
            matching: { request in
                request.url?.path() == "/youtubei/v1/search"
                    && InnerTubeStub.bodyField("params", of: request) == SearchFilter.videos.params
            }, { _ in .json(try Fixtures.text("search_videos.json")) })
        stub.stub.register(
            matching: { request in
                request.url?.path() == "/youtubei/v1/search"
                    && InnerTubeStub.bodyField("params", of: request) == SearchFilter.songs.params
            }, { _ in .json(try Fixtures.text("search_songs.json")) })

        let songs = try await repository.searchPage(query: "daft punk", filter: .songs)
        XCTAssertEqual(songs.rows.count, 20)
        XCTAssertTrue(songs.rows.compactMap(\.trackSong).allSatisfy { !$0.isVideo }, "no video under Songs")
        let videos = try await repository.searchPage(query: "daft punk", filter: .videos)
        XCTAssertTrue(videos.rows.compactMap(\.trackSong).allSatisfy(\.isVideo))
        XCTAssertFalse(videos.rows.isEmpty)
        XCTAssertEqual(
            stub.requests(to: "search").map { InnerTubeStub.bodyField("query", of: $0) }, ["daft punk", "daft punk"])
    }

    func testTheAllTabSendsNoParams() async throws {
        try stub.on("search", fixture: "search_all.json")
        let page = try await repository.searchPage(query: "daft punk", filter: .all)
        XCTAssertEqual(page.rows.first?.browseItem?.title, "Daft Punk")
        XCTAssertNil(InnerTubeStub.bodyField("params", of: try XCTUnwrap(stub.requests(to: "search").first)))
        let rows = try await repository.search(query: "daft punk", filter: .all)
        XCTAssertEqual(rows, page.rows)
    }

    func testSearchContinuationPages() async throws {
        try stub.on("search", fixture: "search_songs_continuation.json")
        let page = try await repository.searchContinuation(token: "NEXT", filter: .songs)
        XCTAssertEqual(page.rows.count, 20)
        XCTAssertNotNil(page.continuation)
        XCTAssertEqual(
            InnerTubeStub.bodyField("continuation", of: try XCTUnwrap(stub.requests(to: "search").first)), "NEXT")
    }

    func testSuggestions() async throws {
        try stub.on("music/get_search_suggestions", fixture: "search_suggestions.json")
        let suggestions = try await repository.searchSuggestions(input: "daft p")
        XCTAssertEqual(suggestions.first, "daft punk")
        XCTAssertEqual(suggestions.count, 6)
    }

    func testTypeaheadIsAMusicOnlyAnonymousSearch() async throws {
        try await signIn()
        try stub.on("search", fixture: "search_all.json")
        let page = try await repository.searchTypeahead(input: "daft punk")
        XCTAssertFalse(page.rows.isEmpty)
        // search_all.json carries music-video uploads; the dropdown shows none of them.
        XCTAssertTrue(page.rows.compactMap(\.trackSong).allSatisfy { !$0.isVideo })
        let request = try XCTUnwrap(stub.requests(to: "search").first)
        XCTAssertEqual(InnerTubeStub.bodyField("query", of: request), "daft punk")
        XCTAssertNil(InnerTubeStub.bodyField("params", of: request), "a plain search, with no filter")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
    }

    // MARK: - Pages

    func testAnAlbumReadsItsTracksFromTheBackingPlaylistAndItsHeaderFromItself() async throws {
        try stub.onBrowse("MPREb_7ltM34kr0mH", fixture: "album.json")
        try stub.onBrowse("VLOLAK5uy_mz6eafmqdRHSaR4IwG0ll6J6rgv0_ZpGw", fixture: "album_playlist.json")
        let page = try await repository.browseSongs(browseId: "MPREb_7ltM34kr0mH")
        XCTAssertEqual(browseIds(), ["MPREb_7ltM34kr0mH", "VLOLAK5uy_mz6eafmqdRHSaR4IwG0ll6J6rgv0_ZpGw"])
        XCTAssertEqual(page.songs.count, 14)
        XCTAssertEqual(page.songs.first?.videoId, "fa5IWHDbftI")
        XCTAssertEqual(page.songs.first?.albumName, "Discovery")
        XCTAssertEqual(page.header?.title, "Discovery")
        XCTAssertEqual(page.library?.playlistId, "OLAK5uy_mz6eafmqdRHSaR4IwG0ll6J6rgv0_ZpGw")
        XCTAssertNotNil(page.description)
        XCTAssertNil(page.owned, "an album has no owner in this sense")
    }

    func testAPlaylistPageSaysWhetherTheAccountOwnsIt() async throws {
        try stub.onBrowse("VLPL8-o_KZwk58yx2eTIGcK1EvHZkMI__Th4", fixture: "playlist.json")
        let page = try await repository.browseSongs(browseId: "VLPL8-o_KZwk58yx2eTIGcK1EvHZkMI__Th4")
        XCTAssertEqual(page.songs.count, 20)
        XCTAssertEqual(page.owned, false)
        let owned = try await repository.playlistOwned(browseId: "VLPL8-o_KZwk58yx2eTIGcK1EvHZkMI__Th4")
        XCTAssertEqual(owned, false)
    }

    func testMoreSongsFollowsTheShelfContinuation() async throws {
        try stub.onBrowse("VLPLciALUPf8sIJlvH350O8PWh4UbSbOffSJ", fixture: "playlist_long.json")
        let first = try await repository.browseSongs(browseId: "VLPLciALUPf8sIJlvH350O8PWh4UbSbOffSJ")
        let token = try XCTUnwrap(first.continuation)
        try stub.onContinuation(token, fixture: "playlist_long_continuation.json")
        let second = try await repository.moreSongs(token: token)
        XCTAssertEqual(second.songs.count, 25)
        XCTAssertNil(second.library, "a continuation can't say, and mustn't overwrite what the first page did")
        XCTAssertNil(second.owned)
    }

    func testAllSongsFollowsContinuationsAndKeepsWhatItHasWhenAPageFails() async throws {
        try stub.onBrowse("VLPLciALUPf8sIJlvH350O8PWh4UbSbOffSJ", fixture: "playlist_long.json")
        let firstToken = try XCTUnwrap(InnerTubeParser.continuationToken(try Fixtures.json("playlist_long.json")))
        try stub.onContinuation(firstToken, fixture: "playlist_long_continuation.json")
        // The third page isn't served: the two already read are kept.
        let songs = try await repository.allSongs(browseId: "VLPLciALUPf8sIJlvH350O8PWh4UbSbOffSJ")
        XCTAssertEqual(songs.count, 50)
        XCTAssertEqual(Set(songs.map(\.videoId)).count, 50)
    }

    func testAllSongsStopsAfterTenPages() async throws {
        onBrowse("VLPLendless", params: nil, body: Self.playlistPage(ids: ["page0track0"], continuation: "C1"))
        stub.stub.register(
            matching: { request in
                request.url?.path() == "/youtubei/v1/browse"
                    && InnerTubeStub.bodyField("continuation", of: request) != nil
            },
            { request in
                let token = InnerTubeStub.bodyField("continuation", of: request) ?? ""
                let count = Int(token.dropFirst()) ?? 0
                return .json(
                    Self.continuationPage(
                        ids: [String(format: "page%dtrack", count).padding(toLength: 11, withPad: "x", startingAt: 0)],
                        continuation: "C\(count + 1)"))
            })
        let songs = try await repository.allSongs(browseId: "VLPLendless")
        XCTAssertEqual(songs.count, 10)
        XCTAssertEqual(stub.requests(to: "browse").count, 10)
    }

    func testAllSongsOfAnAlbumFollowsItsBackingPlaylist() async throws {
        try stub.onBrowse("MPREb_7ltM34kr0mH", fixture: "album.json")
        try stub.onBrowse("VLOLAK5uy_mz6eafmqdRHSaR4IwG0ll6J6rgv0_ZpGw", fixture: "album_playlist.json")
        let songs = try await repository.allSongs(browseId: "MPREb_7ltM34kr0mH")
        XCTAssertEqual(songs.first?.videoId, "fa5IWHDbftI")
        stub.on("browse", "{}")
        do {
            _ = try await repository.allSongs(browseId: "VLPLnothing")
            XCTFail("an empty listing is an error for a caller acting on all of it")
        } catch let error as InnerTubeError {
            XCTAssertEqual(error, .missingData("No tracks here"))
        }
    }

    func testArtistPageFillsTopSongsAndEveryShelfWithAMoreLink() async throws {
        onBrowse("UCRr1xG_2WIDs18a6cIiCxeA", params: nil, body: try Fixtures.text("artist.json"))
        try stub.onBrowse("VLOLAK5uy_lNVBcjNtiCwq-n95uoxJ-Gd4vsfMkyZNs", fixture: "playlist.json")
        onBrowse(
            "MPADUCRr1xG_2WIDs18a6cIiCxeA", params: "ggMIegYIAhoCAQI%3D",
            body: try Fixtures.text("signed_in/library_albums.json"))
        // "Playlists by Daft Punk" links back to the artist with params; that page fails here and the
        // shelf keeps its first eight.
        let page = try await repository.artistPage(browseId: "UCRr1xG_2WIDs18a6cIiCxeA")
        XCTAssertEqual(page.songs.count, 20, "the Top songs playlist replaces the five-row preview")
        XCTAssertEqual(page.songs.first?.videoId, "H9gERrxL78U")
        XCTAssertEqual(
            page.sections.map(\.title),
            ["Albums", "Singles & EPs", "Featured on", "Playlists by Daft Punk", "Fans might also like"])
        XCTAssertEqual(
            page.sections[1].items.map(\.browseId), ["MPREb_K8qWMWVqXGi", "MPREb_CtOaObihCXA", "MPREb_7ltM34kr0mH"])
        XCTAssertEqual(page.sections[3].items.count, 8)
        XCTAssertEqual(page.name, "Daft Punk")
        let items = try await repository.shelfItems(
            browseId: "MPADUCRr1xG_2WIDs18a6cIiCxeA", params: "ggMIegYIAhoCAQI%3D")
        XCTAssertEqual(items.count, 3)
    }

    // MARK: - Library

    func testLibraryAssemblesItsFeedsAndSeedsLikes() async throws {
        try await signIn()
        try stub.onBrowse("VLLM", fixture: "signed_in/liked_music.json")
        try stub.onBrowse("FEmusic_liked_videos", fixture: "signed_in/library_songs.json")
        try stub.onBrowse("FEmusic_liked_playlists", fixture: "signed_in/library_playlists.json")
        try stub.onContinuation("PLAYLISTS_PAGE_2", fixture: "signed_in/library_playlists_continuation.json")
        try stub.onBrowse("FEmusic_liked_albums", fixture: "signed_in/library_albums.json")
        for empty in [
            "FEmusic_library_corpus_track_artists", "FEmusic_library_corpus_artists",
            "FEmusic_library_non_music_audio_list"
        ] {
            try stub.onBrowse(empty, fixture: "signed_in/library_empty.json")
        }

        let library = try await repository.library()
        XCTAssertEqual(library.likedSongs.map(\.videoId), ["H9gERrxL78U", "lKScJ4GIWyE", "KKd0eVQ5X_4", "d7woYjGWs6k"])
        XCTAssertEqual(library.likedContinuation, "LIKED_PAGE_2")
        // Library songs the liked list already covers aren't repeated.
        XCTAssertTrue(library.librarySongs.allSatisfy { !["KKd0eVQ5X_4", "d7woYjGWs6k"].contains($0.videoId) })
        XCTAssertEqual(library.librarySongs.count, 5)
        // Empty feeds are dropped; the playlists feed was paged.
        XCTAssertEqual(library.shelves.map(\.title), ["Playlists", "Albums"])
        XCTAssertEqual(
            library.shelves[0].items.map(\.browseId),
            ["VLLM", "VLPLroad123", "VLRDTMAK5uy_supermix", "VLPLfriend456", "VLPLgym789"])
        XCTAssertEqual(Set(likeState.overrides.keys), ["H9gERrxL78U", "lKScJ4GIWyE", "KKd0eVQ5X_4", "d7woYjGWs6k"])
        XCTAssertFalse(library.isEmpty)

        // The rest of Liked Music is synced in the background from the continuation.
        try stub.onContinuation("LIKED_PAGE_2", fixture: "signed_in/liked_music_continuation.json")
        await repository.syncLikedMusic(from: library.likedContinuation)
        XCTAssertEqual(
            Set(likeState.overrides.keys),
            [
                "H9gERrxL78U", "lKScJ4GIWyE", "KKd0eVQ5X_4", "d7woYjGWs6k", "ADdaooPZG50", "ep76vmKxtfI", "Jb6gcoR266U"
            ])
    }

    func testUserPlaylistsArePagedAndFiltered() async throws {
        try await signIn()
        try stub.onBrowse("FEmusic_liked_playlists", fixture: "signed_in/library_playlists.json")
        try stub.onContinuation("PLAYLISTS_PAGE_2", fixture: "signed_in/library_playlists_continuation.json")
        let playlists = try await repository.userPlaylists()
        XCTAssertEqual(playlists.map(\.playlistId), ["PLroad123", "PLfriend456", "PLgym789"])
        let firstPage = try await repository.libraryPlaylists()
        XCTAssertEqual(firstPage.count, 4)
    }

    // MARK: - Watch queue

    func testRadioTrackLinksAndTheSongMenuComeFromNext() async throws {
        try stub.on("next", fixture: "signed_in/next_signed_in.json")
        let radio = try await repository.radio(videoId: "FGBhQbmPwH8")
        XCTAssertEqual(radio.count, 3)
        let links = try await repository.trackLinks(videoId: "FGBhQbmPwH8")
        XCTAssertEqual(links.albumId, "MPREb_7ltM34kr0mH")
        let menu = try await repository.songMenu(videoId: "FGBhQbmPwH8")
        XCTAssertEqual(menu.likeStatus, .like)
        do {
            _ = try await repository.trackLinks(videoId: "notInQueue1")
            XCTFail("expected missing data")
        } catch let error as InnerTubeError {
            XCTAssertEqual(error, .missingData("no watch entry for notInQueue1"))
        }
    }
}
