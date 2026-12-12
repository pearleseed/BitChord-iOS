import BitChordCore
import XCTest

@testable import InnerTube

extension SearchParsingTests {

    func testPlaylistContinuationRowsAreRealTracksEvenWithoutSetVideoIds() throws {
        let response = json(
            #"""
            {
              "continuationContents": {
                "musicPlaylistShelfContinuation": {
                  "contents": [
                    {
                      "musicResponsiveListItemRenderer": {
                        "playlistItemData": { "videoId": "song-2" },
                        "flexColumns": [
                          {
                            "musicResponsiveListItemFlexColumnRenderer": {
                              "text": { "runs": [{ "text": "Second page song" }] }
                            }
                          },
                          {
                            "musicResponsiveListItemFlexColumnRenderer": {
                              "text": { "runs": [{ "text": "Artist" }, { "text": " • " }, { "text": "3:21" }] }
                            }
                          }
                        ]
                      }
                    }
                  ],
                  "continuations": [
                    { "nextContinuationData": { "continuation": "PLAYLIST_MORE" } }
                  ]
                }
              }
            }
            """#)

        let page = try XCTUnwrap(InnerTubeParser.parsePlaylistShelf(response))
        XCTAssertEqual(page.songs.map(\.videoId), ["song-2"])
        XCTAssertEqual(page.suggested.map(\.videoId), [])
        XCTAssertEqual(page.continuation, "PLAYLIST_MORE")
    }

    func testAlbumBackingPlaylistComesFromTheHeaderInsteadOfRecommendationShelves() {
        let response = json(
            #"""
            {
              "contents": {
                "musicResponsiveHeaderRenderer": {
                  "title": { "runs": [{ "text": "Full album" }] },
                  "buttons": [{
                    "musicPlayButtonRenderer": {
                      "playNavigationEndpoint": {
                        "watchPlaylistEndpoint": { "playlistId": "OLAK5uy_album" }
                      }
                    }
                  }]
                },
                "musicCarouselShelfRenderer": {
                  "contents": [{
                    "musicPlayButtonRenderer": {
                      "playNavigationEndpoint": {
                        "watchPlaylistEndpoint": { "playlistId": "OLAK5uy_recommendation" }
                      }
                    }
                  }]
                }
              }
            }
            """#)
        XCTAssertEqual(InnerTubeParser.parseAlbumPlaylistId(response), "OLAK5uy_album")
    }

    func testAlbumBackingPlaylistFallsBackToItsCanonicalURL() {
        let response = json(
            #"""
            {
              "microformat": {
                "microformatDataRenderer": {
                  "urlCanonical": "https://music.youtube.com/playlist?list=OLAK5uy_complete&feature=share"
                }
              }
            }
            """#)
        XCTAssertEqual(InnerTubeParser.parseAlbumPlaylistId(response), "OLAK5uy_complete")
    }

    func testLibraryItemPageKeepsSavedCardsAndNextContinuation() {
        let response = json(
            #"""
            {
              "contents": [
                {
                  "musicTwoRowItemRenderer": {
                    "title": { "runs": [{ "text": "Road songs" }] },
                    "subtitle": { "runs": [{ "text": "Playlist" }] },
                    "navigationEndpoint": { "browseEndpoint": { "browseId": "VLPLROAD" } },
                    "thumbnailRenderer": {
                      "musicThumbnailRenderer": {
                        "thumbnail": { "thumbnails": [{ "url": "https://example.test/road.jpg" }] }
                      }
                    }
                  }
                }
              ],
              "continuations": [
                { "nextContinuationData": { "continuation": "LIBRARY_MORE" } }
              ]
            }
            """#)

        let page = InnerTubeParser.parseLibraryItemPage(response)
        XCTAssertEqual(page.continuation, "LIBRARY_MORE")
        XCTAssertEqual(page.items.count, 1)
        XCTAssertEqual(page.items.first?.browseId, "VLPLROAD")
        XCTAssertEqual(page.items.first?.title, "Road songs")
    }

    func testUserPlaylistsFilterStillExcludesNonEditableAutoPlaylistsAfterPaging() {
        let playlists = InnerTubeParser.parseUserPlaylists([
            ShelfItem(title: "Road songs", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil, browseId: "VLPLROAD"),
            ShelfItem(
                title: "Liked Music", subtitle: "Auto playlist", thumbnailUrl: nil, videoId: nil, browseId: "VLLM"),
            ShelfItem(title: "Album", subtitle: "Album", thumbnailUrl: nil, videoId: nil, browseId: "MPREb_album"),
            ShelfItem(title: "Mix", subtitle: "Mix", thumbnailUrl: nil, videoId: nil, browseId: "VLRDTMAK5uy_mix"),
            ShelfItem(
                title: "Album playlist", subtitle: "Album", thumbnailUrl: nil, videoId: nil, browseId: "VLOLAK5uy_x"),
            ShelfItem(title: "New playlist", subtitle: "", thumbnailUrl: nil, videoId: nil, browseId: nil)
        ])
        XCTAssertEqual(playlists.map(\.playlistId), ["PLROAD"])
        XCTAssertEqual(playlists.first?.browseId, "VLPLROAD")
    }

    // MARK: - Recorded responses

    func testSongsFilterFixture() throws {
        let page = InnerTubeParser.parseSearchPage(try Fixtures.json("search_songs.json"))
        let songs = page.rows.compactMap(\.trackSong)
        XCTAssertEqual(songs.count, page.rows.count, "the Songs tab is all tracks")
        XCTAssertEqual(songs.count, 20)
        XCTAssertTrue(songs.allSatisfy { !$0.isVideo })
        let first = try XCTUnwrap(songs.first)
        XCTAssertEqual(first.videoId, "khnokW3Mw24")
        XCTAssertEqual(first.title, "Instant Crush (feat. Julian Casablancas)")
        XCTAssertEqual(first.artist, "Daft Punk, Julian Casablancas")
        XCTAssertEqual(first.artistId, "UCRr1xG_2WIDs18a6cIiCxeA")
        XCTAssertEqual(first.albumId, "MPREb_K8qWMWVqXGi")
        XCTAssertEqual(first.albumName, "Random Access Memories")
        XCTAssertEqual(first.durationText, "5:38")
        XCTAssertNotNil(first.thumbnailUrl)
        XCTAssertNotNil(page.continuation)
    }

    func testSongsContinuationFixture() throws {
        let page = InnerTubeParser.parseSearchPage(try Fixtures.json("search_songs_continuation.json"))
        XCTAssertEqual(page.rows.count, 20)
        XCTAssertEqual(page.rows.first?.trackSong?.videoId, "52fNscjkST4")
        XCTAssertEqual(page.rows.first?.trackSong?.albumName, "Discovery")
        XCTAssertNotNil(page.continuation)
    }

    func testVideosFilterFixtureKeepsOnlyVideos() throws {
        let music = InnerTubeParser.parseSearchPage(try Fixtures.json("search_videos.json"))
        XCTAssertTrue(music.rows.isEmpty, "video rows never reach a music-only page")
        let page = InnerTubeParser.parseSearchPage(try Fixtures.json("search_videos.json"), includeVideos: true)
        let videos = page.rows.compactMap(\.trackSong)
        XCTAssertEqual(videos.count, 20)
        XCTAssertTrue(videos.allSatisfy(\.isVideo))
        XCTAssertEqual(videos.first?.videoId, "a5uQMwRMHcs")
        XCTAssertEqual(videos.first?.artist, "Daft Punk")
        XCTAssertEqual(videos.first?.durationText, "5:40")
    }

    func testAlbumsFilterFixture() throws {
        let page = InnerTubeParser.parseSearchPage(try Fixtures.json("search_albums.json"))
        let albums = page.rows.compactMap(\.browseItem)
        XCTAssertEqual(albums.count, 20)
        XCTAssertTrue(albums.allSatisfy { $0.type == .album })
        XCTAssertEqual(albums.first?.browseId, "MPREb_K8qWMWVqXGi")
        XCTAssertEqual(albums.first?.title, "Random Access Memories")
        XCTAssertEqual(albums.first?.subtitle, "Album • Daft Punk • 2013")
        XCTAssertNotNil(page.continuation)
    }

    func testArtistsFilterFixture() throws {
        let page = InnerTubeParser.parseSearchPage(try Fixtures.json("search_artists.json"))
        let artists = page.rows.compactMap(\.browseItem)
        XCTAssertEqual(artists.count, 10)
        XCTAssertTrue(artists.allSatisfy { $0.type == .artist })
        XCTAssertEqual(artists.first?.browseId, "UCRr1xG_2WIDs18a6cIiCxeA")
        XCTAssertEqual(artists.first?.title, "Daft Punk")
        XCTAssertNil(page.continuation)
    }

    func testPlaylistsFilterFixture() throws {
        let page = InnerTubeParser.parseSearchPage(try Fixtures.json("search_playlists.json"))
        let playlists = page.rows.compactMap(\.browseItem)
        XCTAssertFalse(playlists.isEmpty)
        XCTAssertTrue(playlists.allSatisfy { $0.type == .playlist && $0.browseId.hasPrefix("VL") })
        XCTAssertEqual(playlists.first?.browseId, "VLPLar0gUcrS11gS7cG8LoP_GiJqlPS4LcQB")
        XCTAssertNotNil(page.continuation)
    }

    func testAllTabFixtureLeadsWithThePromotedArtistAndCreditsItsSongs() throws {
        let page = InnerTubeParser.parseSearchPage(try Fixtures.json("search_all.json"))
        let top = try XCTUnwrap(page.rows.first?.browseItem)
        XCTAssertEqual(top.browseId, "UCRr1xG_2WIDs18a6cIiCxeA")
        XCTAssertEqual(top.type, .artist)
        // The card's own rows ("Song • 5:35") take the card's credit.
        let daFunk = try XCTUnwrap(page.rows.compactMap(\.trackSong).first { $0.videoId == "32J7bZHva9M" })
        XCTAssertEqual(daFunk.artist, "Daft Punk")
        XCTAssertEqual(daFunk.artistId, "UCRr1xG_2WIDs18a6cIiCxeA")
        // Music-only, and every row once.
        XCTAssertTrue(page.rows.compactMap(\.trackSong).allSatisfy { !$0.isVideo })
        XCTAssertEqual(Set(page.rows.map(\.id)).count, page.rows.count)
        XCTAssertTrue(page.rows.contains { $0.browseItem?.type == .album })
        XCTAssertTrue(page.rows.contains { $0.browseItem?.type == .playlist })
    }

    func testSuggestionsFixture() throws {
        XCTAssertEqual(
            InnerTubeParser.parseSearchSuggestions(try Fixtures.json("search_suggestions.json")),
            [
                "daft punk", "daft punk instant crush", "daft punk veridis quo", "daft punk giorgio moroder",
                "daft punk get lucky", "daft punk tron"
            ]
        )
    }
}

extension SearchParsingTests {

    func testSuggestionsFallBackToDisplayRunsAndDeduplicate() {
        let response = json(
            #"""
            {"contents":[
              {"searchSuggestionRenderer":{"suggestion":{"runs":[{"text":"daft","bold":true},{"text":" punk"}]}}},
              {"searchSuggestionRenderer":{"navigationEndpoint":{"searchEndpoint":{"query":"daft punk"}}}},
              {"searchSuggestionRenderer":{"suggestion":{"runs":[{"text":" "}]}}}
            ]}
            """#)
        XCTAssertEqual(InnerTubeParser.parseSearchSuggestions(response), ["daft punk"])
    }
}
