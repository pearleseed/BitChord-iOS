import BitChordCore
import InnerTube
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class HomeVisibilityTests: XCTestCase {
    func testAllVideosHidden() {
        XCTAssertEqual(HomeVisibility.displayIDs(ids: ["v", "s"], videoIDs: ["v"], hideVideos: true), ["s"])
        XCTAssertEqual(HomeVisibility.displayIDs(ids: ["v", "s"], videoIDs: ["v"], hideVideos: false), ["v", "s"])
    }

    func testHiddenVideosLeaveSearchIntact() async throws {
        let settings = makeTestSettings()
        settings.homeHideVideos = true

        let catalog = ScriptedCatalog()
        catalog.searchAnswer = { query, filter in
            XCTAssertEqual(query, "daft punk")
            XCTAssertEqual(filter, .videos)
            return InnerTubeParser.SearchPage(
                rows: [
                    .track(
                        Song(
                            videoId: "vid1", title: "Around the World (Official Video)", artist: "Daft Punk",
                            isVideo: true))
                ],
                continuation: nil)
        }
        let search = SearchModel(catalog: catalog, suggestDelay: .milliseconds(5), typeaheadDelay: .milliseconds(10))
        search.onQueryChange("daft punk")
        search.onFilterChange(.videos)
        await waitUntil("video search results") { search.results?.value != nil }

        let rows = try XCTUnwrap(search.results?.value)
        XCTAssertEqual(rows.compactMap(\.song?.videoId), ["vid1"])
        XCTAssertTrue(rows.compactMap(\.song?.isVideo).allSatisfy { $0 })

        let homeShelves = [
            HomeShelf(
                title: "Quick picks",
                items: [
                    ShelfItem(
                        title: "Official MV", subtitle: "Video • Daft Punk", thumbnailUrl: nil, videoId: "vid1",
                        browseId: nil, isVideo: true),
                    ShelfItem(
                        title: "One More Time", subtitle: "Song • Daft Punk", thumbnailUrl: nil, videoId: "song1",
                        browseId: nil, isVideo: false)
                ])
        ]
        let filteredHome = HomeVisibility.filterShelves(
            homeShelves, preferences: HomeVisibilityPreferences(settings: settings))
        XCTAssertEqual(filteredHome.first?.items.compactMap(\.videoId), ["song1"])
    }

    func testFilterShelvesDropsVideoItemsAndEmptyShelves() {
        let shelves = [
            HomeShelf(
                title: "Recommended music videos",
                items: [
                    ShelfItem(
                        title: "Live Clip", subtitle: "Video • Artist", thumbnailUrl: nil, videoId: "v1",
                        browseId: nil, isVideo: true)
                ]),
            HomeShelf(
                title: "Empty already",
                items: []),
            HomeShelf(
                title: "Mixed shelf",
                items: [
                    ShelfItem(
                        title: "Video Clip", subtitle: "Video • Artist", thumbnailUrl: nil, videoId: "v2",
                        browseId: nil, isVideo: true),
                    ShelfItem(
                        title: "Audio Track", subtitle: "Song • Artist", thumbnailUrl: nil, videoId: "s1",
                        browseId: nil, isVideo: false)
                ])
        ]

        let filtered = HomeVisibility.filterShelves(
            shelves,
            preferences: HomeVisibilityPreferences(
                showRecents: true, showTopPicks: true, showMoods: true, hideVideos: true)
        )
        XCTAssertEqual(filtered.map(\.title), ["Mixed shelf"])
        XCTAssertEqual(filtered[0].items.compactMap(\.videoId), ["s1"])
    }

    func testIndependentVisibilityTogglesDoNotInterfereWithEachOther() {
        let shelves = [
            shelf("Recents", ["r1"]),
            shelf("Quick picks", ["p1"]),
            shelf("Feel good", ["m1"]),
            HomeShelf(
                title: "Clips",
                items: [
                    ShelfItem(
                        title: "Video", subtitle: "Music video • Artist", thumbnailUrl: nil, videoId: "v1",
                        browseId: nil, isVideo: true)
                ]),
            shelf("New releases", ["n1"])
        ]

        let recentsOff = HomeVisibility.filterShelves(
            shelves,
            preferences: HomeVisibilityPreferences(
                showRecents: false, showTopPicks: true, showMoods: true, hideVideos: false))
        XCTAssertEqual(recentsOff.map(\.title), ["Quick picks", "Feel good", "Clips", "New releases"])

        let picksOff = HomeVisibility.filterShelves(
            shelves,
            preferences: HomeVisibilityPreferences(
                showRecents: true, showTopPicks: false, showMoods: true, hideVideos: false))
        XCTAssertEqual(picksOff.map(\.title), ["Recents", "Feel good", "Clips", "New releases"])

        let moodsOff = HomeVisibility.filterShelves(
            shelves,
            preferences: HomeVisibilityPreferences(
                showRecents: true, showTopPicks: true, showMoods: false, hideVideos: false))
        XCTAssertEqual(moodsOff.map(\.title), ["Recents", "Quick picks", "Clips", "New releases"])

        let videosOff = HomeVisibility.filterShelves(
            shelves,
            preferences: HomeVisibilityPreferences(
                showRecents: true, showTopPicks: true, showMoods: true, hideVideos: true))
        XCTAssertEqual(videosOff.map(\.title), ["Recents", "Quick picks", "Feel good", "New releases"])
    }

    func testMixesCatalogGroupsNamedPersonalAndMoodMixes() {
        let shelves = [
            shelf("Mixed for you", ["p1"]),
            shelf("Similar to Daft Punk", ["n1"]),
            shelf("Chill", ["m1"]),
            HomeShelf(
                title: "Mixes",
                items: [
                    ShelfItem(
                        title: "My Supermix", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil,
                        browseId: "VLRDTMAK5uy_super"),
                    ShelfItem(
                        title: "Focus Mix", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil,
                        browseId: "VLRDCLAK5uy_focus"),
                    ShelfItem(
                        title: "Daft Punk Radio", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil,
                        browseId: "VLPLradio"),
                    ShelfItem(
                        title: "Video Mix", subtitle: "Video • Artist", thumbnailUrl: nil, videoId: "vm1",
                        browseId: nil, isVideo: true)
                ])
        ]

        let grouped = MixesCatalog.sections(homeShelves: shelves, moodSections: [], hideVideos: true)
        let byGroup = Dictionary(uniqueKeysWithValues: grouped.map { ($0.group, $0) })

        XCTAssertEqual(
            byGroup[.personal]?.shelves.flatMap { $0.items.map(\.title) },
            ["Song p1", "My Supermix"])
        XCTAssertEqual(
            byGroup[.mood]?.shelves.flatMap { $0.items.map(\.title) },
            ["Song m1", "Focus Mix"])
        XCTAssertEqual(
            byGroup[.named]?.shelves.flatMap { $0.items.map(\.title) },
            ["Song n1", "Daft Punk Radio"])
    }

    func testProfileSwitchResetsMixesAndSignedOutBrowsingWorks() async throws {
        let catalog = ScriptedCatalog()
        catalog.homeAnswer = {
            HomeFeed(
                shelves: [shelf("India’s biggest hits", ["s1"]), shelf("Mixed for you", ["p1"])], continuation: nil)
        }
        catalog.moodsAnswer = {
            [
                MoodGenreSection(
                    title: "Moods & moments",
                    items: [MoodGenre(title: "Chill", browseId: "FEmusic_moods_and_genres_category", params: "p1")])
            ]
        }

        let mixes = MixesModel()
        await mixes.load(catalog, listener: nil, signedIn: false)
        let signedOutPage = try XCTUnwrap(mixes.state.value)
        let signedOutSections = signedOutPage.sections(hideVideos: false)
        XCTAssertFalse(signedOutSections.isEmpty)
        XCTAssertTrue(mixes.isLoaded(for: nil))

        catalog.homeAnswer = {
            HomeFeed(shelves: [shelf("My Supermix", ["acct1"])], continuation: nil)
        }
        await mixes.load(catalog, listener: "acct:1", signedIn: true)
        XCTAssertTrue(mixes.isLoaded(for: "acct:1"))
        XCTAssertFalse(mixes.isLoaded(for: nil))
        XCTAssertEqual(mixes.state.value?.homeShelves.map(\.title), ["My Supermix"])

        mixes.reset()
        XCTAssertFalse(mixes.isLoaded(for: "acct:1"))
        XCTAssertFalse(mixes.isLoaded(for: nil))
        XCTAssertTrue(mixes.state.isLoading)
    }

    func testShelfItemDecodesMissingIsVideoAsFalse() throws {
        let json = Data(#"{"title":"One More Time","subtitle":"Song • Daft Punk","videoId":"v1"}"#.utf8)
        let decoded = try JSONDecoder().decode(ShelfItem.self, from: json)
        XCTAssertFalse(decoded.isVideo)
        XCTAssertEqual(decoded.videoId, "v1")
    }

    func testHomeFeedModelVisibleShelvesAndReset() async throws {
        let catalog = ScriptedCatalog()
        catalog.homeAnswer = {
            HomeFeed(
                shelves: [
                    shelf("Quick picks", ["q1"]),
                    shelf("Feel good", ["m1"]),
                    shelf("Recommended music videos", ["v1"])
                ],
                continuation: nil)
        }
        catalog.recentAnswer = { shelf("Recents", ["r1"]) }

        let feed = HomeFeedModel(supplementIds: [])
        await feed.load(catalog, listener: "acct:1", signedIn: true)

        let hiddenRecentsAndVideos = feed.visibleShelves(
            preferences: HomeVisibilityPreferences(
                showRecents: false, showTopPicks: true, showMoods: true, hideVideos: true))
        XCTAssertEqual(hiddenRecentsAndVideos.map(\.title), ["Quick picks", "Feel good"])

        feed.reset()
        XCTAssertFalse(feed.isLoaded(for: "acct:1"))
        XCTAssertTrue(feed.state.isLoading)
    }

    func testMixesScreenAndHomeScreenRenderWithStubbedInnerTube() async throws {
        let app = makeBrowseTestApp()
        app.settings.homeShowRecents = false
        app.settings.homeHideVideos = true

        await host(HomeScreen(), app: app, timeout: 5) {
            InnerTubeStub.requests.contains { $0.contains("FEmusic_home") }
        }
        await host(MixesScreen(), app: app, timeout: 5) {
            InnerTubeStub.requests.contains { $0.contains("FEmusic_moods_and_genres") }
        }
    }

    func testMoodSubstringMatchingIgnoresUnrelatedWords() {
        let shelves = [
            shelf("Similar to Sade", ["sade1"]),
            shelf("Ambassadors", ["amb1"]),
            shelf("Similar to Moody Blues", ["mb1"]),
            shelf("Shortstack", ["st1"]),
            shelf("Sad songs", ["sad1"])
        ]

        let filtered = HomeVisibility.filterShelves(
            shelves,
            preferences: HomeVisibilityPreferences(
                showRecents: true, showTopPicks: true, showMoods: false, hideVideos: true)
        )
        XCTAssertEqual(
            filtered.map(\.title),
            ["Similar to Sade", "Ambassadors", "Similar to Moody Blues", "Shortstack"])

        XCTAssertEqual(MixesCatalog.classifyShelf(shelf("Similar to Sade", ["sade1"])), .named)
        XCTAssertEqual(MixesCatalog.classifyShelf(shelf("Ambassadors", ["amb1"])), .named)
        XCTAssertEqual(MixesCatalog.classifyShelf(shelf("Similar to Moody Blues", ["mb1"])), .named)
        XCTAssertEqual(MixesCatalog.classifyShelf(shelf("Sad songs", ["sad1"])), .mood)

        XCTAssertEqual(
            MixesCatalog.classifyItem(
                ShelfItem(title: "Sade Radio", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil, browseId: "VL1")),
            .named)
        XCTAssertEqual(
            MixesCatalog.classifyItem(
                ShelfItem(title: "Sad Mix", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil, browseId: "VL2")),
            .mood)
    }

    func testRecentsHidesVideoItemsAndShelfSongPreservesIsVideo() {
        let videoItem = ShelfItem(
            title: "Music Video", subtitle: "Artist One", thumbnailUrl: nil, videoId: "vid1", browseId: nil,
            isVideo: true)
        let audioItem = ShelfItem(
            title: "Audio Song", subtitle: "Artist Two", thumbnailUrl: nil, videoId: "aud1", browseId: nil,
            isVideo: false)

        XCTAssertEqual(videoItem.shelfSong?.isVideo, true)
        XCTAssertEqual(audioItem.shelfSong?.isVideo, false)

        let recentsShelf = HomeShelf(title: "Recents", items: [videoItem, audioItem])
        let filtered = HomeVisibility.filterShelves(
            [recentsShelf],
            preferences: HomeVisibilityPreferences(
                showRecents: true, showTopPicks: true, showMoods: true, hideVideos: true)
        )
        XCTAssertEqual(filtered.map(\.title), ["Recents"])
        XCTAssertEqual(filtered.first?.items.compactMap(\.videoId), ["aud1"])
    }

    func testHomeScreenPagesPastFilteredEmptyFirstPageWithoutPrematureNothingVisible() async throws {
        await enableAccessibilityTree()
        let page1JSON = Data(
            #"""
            {
              "contents": {
                "singleColumnBrowseResultsRenderer": {
                  "tabs": [
                    {
                      "tabRenderer": {
                        "content": {
                          "sectionListRenderer": {
                            "contents": [
                              {
                                "musicCarouselShelfRenderer": {
                                  "header": {
                                    "musicCarouselShelfBasicHeaderRenderer": {
                                      "title": {"runs": [{"text": "Feel good"}]}
                                    }
                                  },
                                  "contents": [
                                    {
                                      "musicTwoRowItemRenderer": {
                                        "title": {"runs": [{"text": "Hidden Mood Mix"}]},
                                        "subtitle": {"runs": [{"text": "Playlist"}]},
                                        "navigationEndpoint": {"browseEndpoint": {"browseId": "VLPLmood1"}}
                                      }
                                    }
                                  ]
                                }
                              }
                            ],
                            "continuations": [
                              {"nextContinuationData": {"continuation": "page2_token"}}
                            ]
                          }
                        }
                      }
                    }
                  ]
                }
              }
            }
            """#.utf8)
        let page2JSON = Data(
            #"""
            {
              "continuationContents": {
                "sectionListContinuation": {
                  "contents": [
                    {
                      "musicCarouselShelfRenderer": {
                        "header": {
                          "musicCarouselShelfBasicHeaderRenderer": {
                            "title": {"runs": [{"text": "Quick picks"}]}
                          }
                        },
                        "contents": [
                          {
                            "musicTwoRowItemRenderer": {
                              "title": {"runs": [{"text": "Page Two Track"}]},
                              "subtitle": {"runs": [{"text": "Song • Daft Punk"}]},
                              "navigationEndpoint": {"watchEndpoint": {"videoId": "p2track1"}}
                            }
                          }
                        ]
                      }
                    }
                  ]
                }
              }
            }
            """#.utf8)
        let emptyJSON = Data("{}".utf8)
        let routes: [InnerTubeStub.Route] = [
            InnerTubeStub.Route(
                matches: { path, body in
                    path.hasSuffix("/browse") && (body["continuation"] as? String) == "page2_token"
                },
                answer: .data(page2JSON)),
            InnerTubeStub.Route(
                matches: { path, body in
                    path.hasSuffix("/browse") && (body["browseId"] as? String) == "FEmusic_home"
                },
                answer: .data(page1JSON)),
            InnerTubeStub.Route(
                matches: { path, body in
                    path.hasSuffix("/browse")
                        && ["FEmusic_new_releases", "FEmusic_explore"].contains(body["browseId"] as? String ?? "")
                },
                answer: .data(emptyJSON))
        ]

        let app = makeBrowseTestApp(repositoryRoutes: routes)
        app.settings.homeShowRecents = false
        app.settings.homeShowMoods = false
        app.settings.homeShowTopPicks = true

        let hosted = await host(HomeScreen(), app: app, inScene: true, timeout: 5) {
            InnerTubeStub.requests.contains { $0 == "/youtubei/v1/browse " }
        }
        await waitUntil("page 2 shelf renders on HomeScreen") {
            hosted.view.renderedLabels.contains("Quick picks")
                && hosted.view.renderedLabels.contains { $0.contains("Page Two Track") }
        }
        XCTAssertFalse(
            hosted.view.renderedLabels.contains { $0.contains(tr(.homeNothingVisible)) },
            "Unexpected empty message when continuation delivered visible shelves: \(hosted.view.renderedLabels)"
        )
        XCTAssertTrue(InnerTubeStub.requests.contains { $0 == "/youtubei/v1/browse " })
    }
}
