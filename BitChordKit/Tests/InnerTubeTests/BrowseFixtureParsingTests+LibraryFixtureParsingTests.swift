import BitChordCore
import XCTest

@testable import InnerTube

/// The signed-in library feeds, built from the renderers Android's parser expects (they can't be
/// recorded without an account — see Fixtures/README.txt).
final class LibraryFixtureParsingTests: XCTestCase {

    func testLikedMusicFirstPage() throws {
        let page = YTMusicRepository.page(of: try Fixtures.json("signed_in/liked_music.json"))
        XCTAssertEqual(page.songs.map(\.videoId), ["H9gERrxL78U", "lKScJ4GIWyE", "KKd0eVQ5X_4", "d7woYjGWs6k"])
        XCTAssertEqual(page.continuation, "LIKED_PAGE_2")
        XCTAssertEqual(page.header?.title, "Liked Music")
    }

    func testLikedMusicContinuation() throws {
        let page = YTMusicRepository.page(of: try Fixtures.json("signed_in/liked_music_continuation.json"))
        XCTAssertEqual(page.songs.map(\.videoId), ["ADdaooPZG50", "ep76vmKxtfI", "Jb6gcoR266U"])
        XCTAssertNil(page.continuation)
    }

    func testHistoryIsOneRowPerTrackNewestFirst() throws {
        let songs = InnerTubeParser.collectSongsDeep(try Fixtures.json("signed_in/history.json"))
        XCTAssertEqual(songs.count, 6)
        XCTAssertEqual(songs.first?.videoId, "H9gERrxL78U")
        XCTAssertEqual(Set(songs.map(\.videoId)).count, songs.count)
    }

    func testLibrarySongsFeed() throws {
        let songs = InnerTubeParser.collectSongsDeep(try Fixtures.json("signed_in/library_songs.json"))
        XCTAssertEqual(songs.count, 7)
        XCTAssertEqual(songs.first?.videoId, "KKd0eVQ5X_4")
    }

    func testLibraryPlaylistsDropTheNewPlaylistTileAndPage() throws {
        let page = InnerTubeParser.parseLibraryItemPage(try Fixtures.json("signed_in/library_playlists.json"))
        XCTAssertEqual(page.items.map(\.title), ["Liked Music", "Road songs", "Supermix", "Friend's picks"])
        XCTAssertEqual(page.continuation, "PLAYLISTS_PAGE_2")
        let next = InnerTubeParser.parseLibraryItemPage(
            try Fixtures.json("signed_in/library_playlists_continuation.json"))
        XCTAssertEqual(next.items.map(\.browseId), ["VLPLgym789", "VLPLroad123"])
        XCTAssertNil(next.continuation)
    }

    func testThePlaylistPickerListsOnlyEditablePlaylists() throws {
        let playlists = InnerTubeParser.parseUserPlaylists(try Fixtures.json("signed_in/library_playlists.json"))
        // Liked Music (LM) and the generated mix (RD) take no edits; a stranger's saved playlist
        // stays, because ownership isn't stated on this feed.
        XCTAssertEqual(playlists.map(\.playlistId), ["PLroad123", "PLfriend456"])
        XCTAssertEqual(playlists.first?.browseId, "VLPLroad123")
    }

    func testLibraryAlbumsAndAnEmptyFeed() throws {
        let albums = InnerTubeParser.parseLibraryItems(try Fixtures.json("signed_in/library_albums.json"))
        XCTAssertEqual(albums.map(\.browseId), ["MPREb_K8qWMWVqXGi", "MPREb_CtOaObihCXA", "MPREb_7ltM34kr0mH"])
        XCTAssertEqual(albums.first?.subtitle, "Album • Daft Punk • 2013")
        XCTAssertTrue(InnerTubeParser.parseLibraryItems(try Fixtures.json("signed_in/library_empty.json")).isEmpty)
    }

    func testAListViewLibraryIsReadLikeTheGrid() {
        let list = json(
            #"""
            {"contents":[{"musicResponsiveListItemRenderer":{
              "navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLlist",\#
            "browseEndpointContextSupportedConfigs":{"browseEndpointContextMusicConfig":{"pageType":\#
            "MUSIC_PAGE_TYPE_PLAYLIST"}}}},
              "flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"From the\#
             list view"}]}}},
                             {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Playlist • 3\#
             songs"}]}}}]}}]}
            """#)
        XCTAssertEqual(
            InnerTubeParser.parseLibraryItems(list),
            [
                ShelfItem(
                    title: "From the list view", subtitle: "Playlist • 3 songs", thumbnailUrl: nil, videoId: nil,
                    browseId: "VLPLlist")
            ])
    }
}
