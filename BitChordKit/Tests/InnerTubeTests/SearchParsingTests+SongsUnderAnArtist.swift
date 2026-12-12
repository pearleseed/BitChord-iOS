import BitChordCore
import XCTest

@testable import InnerTube

extension SearchParsingTests {

    /// Searching an artist promotes them to a card and hangs three of their songs off it. Those rows
    /// state only "Song • 3:16" — the credit is on the card, said once.
    func testSongsUnderAnArtistCardInheritTheCardsCredit() {
        let response = json(
            #"""
            {
              "contents": [
                {
                  "musicCardShelfRenderer": {
                    "title": { "runs": [{ "text": "MC STAN" }] },
                    "subtitle": { "runs": [{ "text": "Artist • 12.3M monthly audience" }] },
                    "onTap": {
                      "browseEndpoint": {
                        "browseId": "UCXPnAUkxJtng8M_5yWuSTjw",
                        "browseEndpointContextSupportedConfigs": {
                          "browseEndpointContextMusicConfig": { "pageType": "MUSIC_PAGE_TYPE_ARTIST" }
                        }
                      }
                    },
                    "contents": [
                      {
                        "musicResponsiveListItemRenderer": {
                          "playlistItemData": { "videoId": "basti" },
                          "flexColumns": [
                            { "musicResponsiveListItemFlexColumnRenderer": {
                              "text": { "runs": [{ "text": "Basti Ka Hasti" }] }
                            } },
                            { "musicResponsiveListItemFlexColumnRenderer": {
                              "text": { "runs": [{ "text": "Song" }, { "text": " • " }, { "text": "3:16" }] }
                            } }
                          ]
                        }
                      }
                    ]
                  }
                }
              ]
            }
            """#)

        let page = InnerTubeParser.parseSearchPage(response)
        XCTAssertEqual(page.rows.compactMap(\.browseItem).first?.type, .artist)
        let songs = page.rows.compactMap(\.trackSong)
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs.first?.videoId, "basti")
        XCTAssertEqual(songs.first?.artist, "MC STAN")
        XCTAssertEqual(songs.first?.artistId, "UCXPnAUkxJtng8M_5yWuSTjw")
        // The card names who, never off which release.
        XCTAssertNil(songs.first?.albumId)
    }

    /// The other card shape lists *related* uploads rather than its own, so the promoted track's
    /// credit must not be lent to rows that carry their own.
    func testRowsUnderASongCardKeepTheirOwnCredit() {
        let response = json(
            #"""
            {
              "contents": [
                {
                  "musicCardShelfRenderer": {
                    "title": { "runs": [{ "text": "Shape of You" }] },
                    "subtitle": { "runs": [
                      { "text": "Song" }, { "text": " • " },
                      { "text": "Ed Sheeran", "navigationEndpoint": { "browseEndpoint": {
                        "browseId": "UC_ED",
                        "browseEndpointContextSupportedConfigs": {
                          "browseEndpointContextMusicConfig": { "pageType": "MUSIC_PAGE_TYPE_ARTIST" }
                        }
                      } } },
                      { "text": " • " }, { "text": "4:24" }
                    ] },
                    "onTap": { "watchEndpoint": { "videoId": "shape" } },
                    "contents": [
                      {
                        "musicResponsiveListItemRenderer": {
                          "playlistItemData": { "videoId": "cover" },
                          "flexColumns": [
                            { "musicResponsiveListItemFlexColumnRenderer": {
                              "text": { "runs": [{ "text": "Shape of you (Classical Dance)" }] }
                            } },
                            { "musicResponsiveListItemFlexColumnRenderer": {
                              "text": { "runs": [
                                { "text": "Pratibimb Productions" }, { "text": " • " }, { "text": "3:37" }
                              ] }
                            } }
                          ]
                        }
                      }
                    ]
                  }
                }
              ]
            }
            """#)

        let page = InnerTubeParser.parseSearchPage(response)
        let songs = page.rows.compactMap(\.trackSong) + page.rows.compactMap(\.topSong)
        XCTAssertEqual(songs.first { $0.videoId == "shape" }?.artist, "Ed Sheeran")
        XCTAssertEqual(songs.first { $0.videoId == "cover" }?.artist, "Pratibimb Productions")
        XCTAssertNil(songs.first { $0.videoId == "cover" }?.artistId)
        // The promoted track comes first.
        XCTAssertEqual(page.rows.first?.topSong?.videoId, "shape")
    }

    func testSearchPageKeepsRowsAndNextContinuation() {
        let response = json(
            #"""
            {
              "contents": {
                "sectionListRenderer": {
                  "contents": [
                    {
                      "musicShelfRenderer": {
                        "contents": [
                          {
                            "musicResponsiveListItemRenderer": {
                              "navigationEndpoint": {
                                "browseEndpoint": {
                                  "browseId": "VLPL123",
                                  "browseEndpointContextSupportedConfigs": {
                                    "browseEndpointContextMusicConfig": {
                                      "pageType": "MUSIC_PAGE_TYPE_PLAYLIST"
                                    }
                                  }
                                }
                              },
                              "flexColumns": [
                                {
                                  "musicResponsiveListItemFlexColumnRenderer": {
                                    "text": { "runs": [{ "text": "One hundred songs" }] }
                                  }
                                },
                                {
                                  "musicResponsiveListItemFlexColumnRenderer": {
                                    "text": { "runs": [{ "text": "Playlist" }] }
                                  }
                                }
                              ],
                              "thumbnail": {
                                "musicThumbnailRenderer": {
                                  "thumbnail": { "thumbnails": [{ "url": "https://example.test/art.jpg" }] }
                                }
                              }
                            }
                          }
                        ]
                      }
                    },
                    {
                      "continuationItemRenderer": {
                        "continuationEndpoint": {
                          "continuationCommand": { "token": "SEARCH_MORE" }
                        }
                      }
                    }
                  ]
                }
              }
            }
            """#)

        let page = InnerTubeParser.parseSearchPage(response)
        XCTAssertEqual(page.continuation, "SEARCH_MORE")
        XCTAssertEqual(page.rows.count, 1)
        let item = page.rows.first?.browseItem
        XCTAssertEqual(item?.browseId, "VLPL123")
        XCTAssertEqual(item?.title, "One hundred songs")
        XCTAssertEqual(item?.type, .playlist)
        XCTAssertEqual(item?.thumbnailUrl, "https://example.test/art.jpg")
    }

    func testSearchPageDeduplicatesRepeatedRowsBeforePagination() {
        let row = #"""
            {
              "musicResponsiveListItemRenderer": {
                "navigationEndpoint": {
                  "browseEndpoint": {
                    "browseId": "VLPL123",
                    "browseEndpointContextSupportedConfigs": {
                      "browseEndpointContextMusicConfig": {
                        "pageType": "MUSIC_PAGE_TYPE_PLAYLIST"
                      }
                    }
                  }
                },
                "flexColumns": [
                  {
                    "musicResponsiveListItemFlexColumnRenderer": {
                      "text": { "runs": [{ "text": "Repeated playlist" }] }
                    }
                  }
                ]
              }
            }
            """#
        let response = json(
            #"""
            {
              "contents": [ \#(row), \#(row) ],
              "continuations": [
                { "nextContinuationData": { "continuation": "NEXT_PAGE" } }
              ]
            }
            """#)

        let page = InnerTubeParser.parseSearchPage(response)
        XCTAssertEqual(page.continuation, "NEXT_PAGE")
        XCTAssertEqual(page.rows.count, 1)
        XCTAssertNotNil(page.rows.first?.browseItem)
    }
}
