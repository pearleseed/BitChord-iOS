import BitChordCore
import BitChordTestSupport
import XCTest

@testable import InnerTube

final class SongFactsTests: XCTestCase {

    func testMissingMetrics() {
        XCTAssertEqual(SongFacts.metricLabel(count: nil, unavailable: "—"), "—")
    }

    func testZeroAndFormattedPositiveMetrics() {
        XCTAssertEqual(SongFacts.metricLabel(count: 0, unavailable: "—"), "0")
        XCTAssertEqual(SongFacts.metricLabel(count: 1_234, unavailable: "—"), "1,234")
        XCTAssertEqual(SongFacts.metricLabel(count: 5_000_000, unavailable: "N/A"), "5,000,000")
    }

    func testParsesPartialSongInfoDistinguishingZeroFromMissing() {
        let next = json(
            #"""
            {
              "contents": {
                "singleColumnMusicWatchNextResultsRenderer": {
                  "tabbedRenderer": {
                    "watchNextTabbedResultsRenderer": {
                      "tabs": [
                        {
                          "tabRenderer": {
                            "title": "Up next",
                            "content": {
                              "musicQueueRenderer": {
                                "content": {
                                  "playlistPanelRenderer": {
                                    "contents": [
                                      {
                                        "playlistPanelVideoRenderer": {
                                          "videoId": "zeroTrack01",
                                          "title": {"runs": [{"text": "Quiet Intro"}]},
                                          "longBylineText": {
                                            "runs": [
                                              {"text": "Artist One"},
                                              {"text": " • "},
                                              {
                                                "text": "Debut LP",
                                                "navigationEndpoint": {
                                                  "browseEndpoint": {
                                                    "browseId": "MPREb_debut",
                                                    "browseEndpointContextSupportedConfigs": {
                                                      "browseEndpointContextMusicConfig": {
                                                        "pageType": "MUSIC_PAGE_TYPE_ALBUM"
                                                      }
                                                    }
                                                  }
                                                }
                                              },
                                              {"text": " • "},
                                              {"text": "2022"}
                                            ]
                                          }
                                        }
                                      }
                                    ]
                                  }
                                }
                              }
                            }
                          }
                        }
                      ]
                    }
                  }
                }
              }
            }
            """#)
        let player = json(
            #"""
            {
              "videoDetails": {
                "videoId": "zeroTrack01",
                "title": "Quiet Intro",
                "author": "Artist One",
                "viewCount": "0"
              }
            }
            """#)

        let info = InnerTubeParser.parseSongInfo(videoId: "zeroTrack01", next: next, player: player)
        XCTAssertEqual(info.videoId, "zeroTrack01")
        XCTAssertEqual(info.title, "Quiet Intro")
        XCTAssertEqual(info.artist, "Artist One")
        XCTAssertEqual(info.album, "Debut LP")
        XCTAssertEqual(info.releaseDate, "2022")
        XCTAssertEqual(info.viewCount, 0)
        XCTAssertNil(info.likeCount)
        XCTAssertNil(info.commentCount)
        XCTAssertTrue(info.creditGroups.isEmpty)
        XCTAssertEqual(SongFacts.metricLabel(count: info.viewCount, unavailable: "—"), "0")
        XCTAssertEqual(SongFacts.metricLabel(count: info.likeCount, unavailable: "—"), "—")
        XCTAssertEqual(SongFacts.metricLabel(count: info.commentCount, unavailable: "—"), "—")
    }

    func testParsesEngagementPanelsFactoidsAndDeduplicatesGroupedRoleCredits() {
        let next = json(
            #"""
            {
              "contents": {
                "twoColumnWatchNextResults": {
                  "results": {
                    "results": {
                      "contents": [
                        {
                          "videoPrimaryInfoRenderer": {
                            "title": {"runs": [{"text": "Instant Crush"}]},
                            "viewCount": {
                              "videoViewCountRenderer": {
                                "viewCount": {"simpleText": "12,345 views"},
                                "originalViewCount": "12345"
                              }
                            },
                            "dateText": {"simpleText": "May 17, 2013"},
                            "videoActions": {
                              "menuRenderer": {
                                "topLevelButtons": [
                                  {
                                    "segmentedLikeDislikeButtonViewModel": {
                                      "likeButtonViewModel": {
                                        "likeButtonViewModel": {
                                          "toggleButtonViewModel": {
                                            "toggleButtonViewModel": {
                                              "defaultButtonViewModel": {
                                                "buttonViewModel": {
                                                  "title": "456",
                                                  "accessibilityText": "like this video along with 456 other people"
                                                }
                                              }
                                            }
                                          }
                                        }
                                      }
                                    }
                                  }
                                ]
                              }
                            }
                          }
                        },
                        {
                          "videoSecondaryInfoRenderer": {
                            "metadataRowContainer": {
                              "metadataRowContainerRenderer": {
                                "rows": [
                                  {
                                    "metadataRowRenderer": {
                                      "title": {"simpleText": "Album"},
                                      "contents": [{"simpleText": "Random Access Memories"}]
                                    }
                                  },
                                  {
                                    "metadataRowRenderer": {
                                      "title": {"simpleText": "Producer"},
                                      "contents": [{"simpleText": "Thomas Bangalter, Guy-Manuel de Homem-Christo"}]
                                    }
                                  }
                                ]
                              }
                            }
                          }
                        },
                        {
                          "itemSectionRenderer": {
                            "contents": [
                              {
                                "commentsEntryPointHeaderRenderer": {
                                  "commentCount": {"simpleText": "78"}
                                }
                              }
                            ]
                          }
                        }
                      ]
                    }
                  }
                }
              },
              "engagementPanels": [
                {
                  "engagementPanelSectionListRenderer": {
                    "content": {
                      "structuredDescriptionContentRenderer": {
                        "items": [
                          {
                            "videoDescriptionHeaderRenderer": {
                              "factoid": [
                                {
                                  "factoidRenderer": {
                                    "label": {"simpleText": "Likes"},
                                    "value": {"simpleText": "456"},
                                    "accessibilityText": "456 likes"
                                  }
                                },
                                {
                                  "factoidRenderer": {
                                    "label": {"simpleText": "Views"},
                                    "value": {"simpleText": "12K"},
                                    "accessibilityText": "12,345 views"
                                  }
                                }
                              ]
                            }
                          },
                          {
                            "horizontalCardListRenderer": {
                              "cards": [
                                {
                                  "carouselLockupRenderer": {
                                    "infoRows": [
                                      {
                                        "infoRowRenderer": {
                                          "title": {"simpleText": "Writers"},
                                          "defaultMetadata": {"simpleText": "Julian Casablancas, Thomas Bangalter"}
                                        }
                                      }
                                    ]
                                  }
                                }
                              ]
                            }
                          }
                        ]
                      }
                    }
                  }
                }
              ]
            }
            """#)
        let related = json(
            #"""
            {
              "contents": {
                "sectionListRenderer": {
                  "contents": [
                    {
                      "musicDescriptionShelfRenderer": {
                        "description": {
                          "runs": [
                            {
                              "text": "Provided to YouTube by Columbia\n\nInstant Crush\n\nReleased on: 2013-05-17\n\nProducer: Thomas Bangalter\nProducer: Nile Rodgers\nWriters: Julian Casablancas\n\nAuto-generated by YouTube."
                            }
                          ]
                        }
                      }
                    }
                  ]
                }
              }
            }
            """#)
        let player = json(
            #"""
            {
              "videoDetails": {
                "videoId": "a5uQMwRMHcs",
                "title": "Instant Crush",
                "author": "Daft Punk",
                "viewCount": "12345"
              },
              "microformat": {
                "playerMicroformatRenderer": {
                  "publishDate": "2013-05-17",
                  "ownerChannelName": "Daft Punk"
                }
              }
            }
            """#)

        let info = InnerTubeParser.parseSongInfo(
            videoId: "a5uQMwRMHcs", next: next, player: player, related: related)
        XCTAssertEqual(info.title, "Instant Crush")
        XCTAssertEqual(info.artist, "Daft Punk")
        XCTAssertEqual(info.album, "Random Access Memories")
        XCTAssertEqual(info.releaseDate, "2013-05-17")
        XCTAssertEqual(info.viewCount, 12_345)
        XCTAssertEqual(info.likeCount, 456)
        XCTAssertEqual(info.commentCount, 78)
        XCTAssertEqual(
            info.creditGroups,
            [
                CreditGroup(
                    role: "Producer", names: ["Thomas Bangalter", "Guy-Manuel de Homem-Christo", "Nile Rodgers"]),
                CreditGroup(role: "Writers", names: ["Julian Casablancas", "Thomas Bangalter"])
            ]
        )
    }

    func testRepositorySongInfoFetchesOnDemandAndThrowsWithoutCachingFailures() async throws {
        let stub = InnerTubeStub()
        let client = stub.makeClient()
        let repository = YTMusicRepository(client: client)

        stub.on(
            "next",
            #"""
            {
              "contents": {
                "singleColumnMusicWatchNextResultsRenderer": {
                  "tabbedRenderer": {
                    "watchNextTabbedResultsRenderer": {
                      "tabs": [
                        {
                          "tabRenderer": {
                            "title": "Related",
                            "endpoint": {
                              "browseEndpoint": {
                                "browseId": "MPTRt_track01"
                              }
                            }
                          }
                        }
                      ]
                    }
                  }
                }
              },
              "engagementPanels": [
                {
                  "engagementPanelSectionListRenderer": {
                    "content": {
                      "structuredDescriptionContentRenderer": {
                        "items": [
                          {
                            "videoDescriptionHeaderRenderer": {
                              "factoid": [
                                {"factoidRenderer": {"label": {"simpleText": "Likes"}, "value": {"simpleText": "0"}}},
                                {"factoidRenderer": {"label": {"simpleText": "Comments"}, "value": {"simpleText": "9"}}}
                              ]
                            }
                          }
                        ]
                      }
                    }
                  }
                }
              ]
            }
            """#)
        stub.on(
            "player",
            #"""
            {
              "videoDetails": {
                "videoId": "track01abcd",
                "title": "Midnight Signal",
                "author": "Night Owl",
                "viewCount": "2500"
              },
              "microformat": {
                "playerMicroformatRenderer": {
                  "publishDate": "2024-11-01"
                }
              }
            }
            """#)
        stub.stub.register(
            matching: { request in
                request.url?.path() == "/youtubei/v1/browse"
                    && InnerTubeStub.bodyField("browseId", of: request) == "MPTRt_track01"
            },
            { _ in
                .json(
                    #"""
                    {
                      "contents": {
                        "sectionListRenderer": {
                          "contents": [
                            {
                              "musicDescriptionShelfRenderer": {
                                "description": {
                                  "runs": [
                                    {
                                      "text": "Album: Night Drive\nComposer: Ada Lovelace\nComposer: Ada Lovelace"
                                    }
                                  ]
                                }
                              }
                            }
                          ]
                        }
                      }
                    }
                    """#)
            })

        let first = try await repository.songInfo(videoId: "track01abcd")
        XCTAssertEqual(first.title, "Midnight Signal")
        XCTAssertEqual(first.artist, "Night Owl")
        XCTAssertEqual(first.album, "Night Drive")
        XCTAssertEqual(first.releaseDate, "2024-11-01")
        XCTAssertEqual(first.viewCount, 2_500)
        XCTAssertEqual(first.likeCount, 0)
        XCTAssertEqual(first.commentCount, 9)
        XCTAssertEqual(first.creditGroups, [CreditGroup(role: "Composer", names: ["Ada Lovelace"])])

        // Failure throws cleanly without caching stale failures.
        stub.on("next", "{}", status: 500)
        stub.on("player", "{}", status: 500)
        do {
            _ = try await repository.songInfo(videoId: "track01abcd")
            XCTFail("expected HTTP 500")
        } catch let error as InnerTubeError {
            XCTAssertEqual(error, .httpStatus(500, endpoint: "next"))
        }

        // Subsequent retry fetches fresh data again.
        stub.on(
            "player",
            #"""
            {
              "videoDetails": {
                "videoId": "track01abcd",
                "title": "Midnight Signal",
                "author": "Night Owl",
                "viewCount": "2501"
              }
            }
            """#)
        let retried = try await repository.songInfo(videoId: "track01abcd")
        XCTAssertEqual(retried.viewCount, 2_501)
    }

    func testParseCountRejectsOverflowWithoutTrapping() {
        XCTAssertNil(SongFacts.parseCount("99999999999999999999"))
        XCTAssertNil(SongFacts.parseCount("10000000000000000000B"))
        XCTAssertNil(SongFacts.parseCount("9223372036854776K"))
        XCTAssertEqual(SongFacts.parseCount("1.5B"), 1_500_000_000)
    }

    func testPlaylistPanelBylineIgnoresNonMetricViewAndLikeTitles() {
        let next = json(
            #"""
            {
              "contents": {
                "singleColumnMusicWatchNextResultsRenderer": {
                  "tabbedRenderer": {
                    "watchNextTabbedResultsRenderer": {
                      "tabs": [
                        {
                          "tabRenderer": {
                            "title": "Up next",
                            "content": {
                              "musicQueueRenderer": {
                                "content": {
                                  "playlistPanelRenderer": {
                                    "contents": [
                                      {
                                        "playlistPanelVideoRenderer": {
                                          "videoId": "oceanView02",
                                          "title": {"runs": [{"text": "Sunset"}]},
                                          "longBylineText": {
                                            "runs": [
                                              {"text": "Coastal Band"},
                                              {"text": " • "},
                                              {"text": "Ocean View 2"},
                                              {"text": " • "},
                                              {"text": "I Like It 3"},
                                              {"text": " • "},
                                              {"text": "2023"}
                                            ]
                                          }
                                        }
                                      }
                                    ]
                                  }
                                }
                              }
                            }
                          }
                        }
                      ]
                    }
                  }
                }
              }
            }
            """#)

        let info = InnerTubeParser.parseSongInfo(videoId: "oceanView02", next: next, player: nil)
        XCTAssertNil(info.viewCount)
        XCTAssertNil(info.likeCount)
        XCTAssertEqual(info.releaseDate, "2023")

        let metricNext = json(
            #"""
            {
              "contents": {
                "singleColumnMusicWatchNextResultsRenderer": {
                  "tabbedRenderer": {
                    "watchNextTabbedResultsRenderer": {
                      "tabs": [
                        {
                          "tabRenderer": {
                            "title": "Up next",
                            "content": {
                              "musicQueueRenderer": {
                                "content": {
                                  "playlistPanelRenderer": {
                                    "contents": [
                                      {
                                        "playlistPanelVideoRenderer": {
                                          "videoId": "oceanView03",
                                          "title": {"runs": [{"text": "Dawn"}]},
                                          "longBylineText": {
                                            "runs": [
                                              {"text": "Coastal Band"},
                                              {"text": " • "},
                                              {"text": "12K views"},
                                              {"text": " • "},
                                              {"text": "456 likes"}
                                            ]
                                          }
                                        }
                                      }
                                    ]
                                  }
                                }
                              }
                            }
                          }
                        }
                      ]
                    }
                  }
                }
              }
            }
            """#)
        let metricInfo = InnerTubeParser.parseSongInfo(videoId: "oceanView03", next: metricNext, player: nil)
        XCTAssertEqual(metricInfo.viewCount, 12_000)
        XCTAssertEqual(metricInfo.likeCount, 456)
    }

    func testRepositorySongInfoThrowsCancellationErrorWhenCancelled() async throws {
        let stub = InnerTubeStub()
        let client = stub.makeClient()
        let repository = YTMusicRepository(client: client)

        stub.on(
            "next",
            #"""
            {
              "contents": {
                "singleColumnMusicWatchNextResultsRenderer": {
                  "tabbedRenderer": {
                    "watchNextTabbedResultsRenderer": {
                      "tabs": [
                        {
                          "tabRenderer": {
                            "title": "Related",
                            "endpoint": {"browseEndpoint": {"browseId": "MPTRt_cancel"}}
                          }
                        }
                      ]
                    }
                  }
                }
              }
            }
            """#)
        stub.on("player", #"{"videoDetails":{"videoId":"cancel00001","title":"Song","author":"Artist"}}"#)

        let enteredRelated = expectation(description: "entered related browse")
        let gate = DispatchSemaphore(value: 0)
        stub.stub.register(
            matching: { request in
                request.url?.path() == "/youtubei/v1/browse"
                    && InnerTubeStub.bodyField("browseId", of: request) == "MPTRt_cancel"
            },
            { _ in
                enteredRelated.fulfill()
                _ = gate.wait(timeout: .now() + 2)
                return .json("{}")
            })

        let task = Task {
            try await repository.songInfo(videoId: "cancel00001")
        }
        await fulfillment(of: [enteredRelated], timeout: 5)
        task.cancel()
        gate.signal()

        do {
            _ = try await task.value
            XCTFail("expected CancellationError")
        } catch is CancellationError {
            // Expected.
        } catch {
            XCTFail("expected CancellationError, got \(error)")
        }
    }
}
