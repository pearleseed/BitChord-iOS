import BitChordCore
import InnerTube
import SwiftUI
import XCTest

@testable import BitChord

extension HomeVisibilityTests {
    func testMixedShelvesPreserveVisibleAndUnknownItemsAcrossAllContentTypeToggles() {
        let playlist = ShelfItem(
            title: "Mix Playlist", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil, browseId: "VL1")
        let song = ShelfItem(
            title: "Only Song", subtitle: "Song • Artist", thumbnailUrl: nil, videoId: "vid1", browseId: nil)
        let unknown = ShelfItem(
            title: "Podcast", subtitle: "Episode", thumbnailUrl: nil, videoId: nil, browseId: "MPED1")
        let album = ShelfItem(
            title: "Album One", subtitle: "Album", thumbnailUrl: nil, videoId: nil, browseId: "MPREb1")
        let artist = ShelfItem(
            title: "Artist One", subtitle: "Artist", thumbnailUrl: nil, videoId: nil, browseId: "UC1")

        let playlistFirst = HomeShelf(title: "Mixed A", items: [playlist, song, unknown])
        let songFirst = HomeShelf(title: "Mixed B", items: [song, playlist, unknown])
        let allFour = HomeShelf(title: "Mixed C", items: [song, album, playlist, artist, unknown])

        XCTAssertNil(HomeVisibility.contentType(for: playlistFirst))
        XCTAssertNil(HomeVisibility.contentType(for: songFirst))
        XCTAssertNil(HomeVisibility.contentType(for: HomeShelf(title: "Unknown Only", items: [unknown])))
        XCTAssertEqual(HomeVisibility.contentType(for: HomeShelf(title: "Songs", items: [song])), .songs)
        XCTAssertEqual(HomeVisibility.contentType(for: HomeShelf(title: "Albums", items: [album])), .albums)
        XCTAssertEqual(HomeVisibility.contentType(for: HomeShelf(title: "Playlists", items: [playlist])), .playlists)
        XCTAssertEqual(HomeVisibility.contentType(for: HomeShelf(title: "Artists", items: [artist])), .artists)

        // Both orders behave identically when hiding playlists or songs.
        let noPlaylists = HomeVisibility.filterShelves(
            [playlistFirst, songFirst],
            preferences: HomeVisibilityPreferences(hiddenContentTypes: [.playlists]))
        XCTAssertEqual(noPlaylists.map { $0.items.map(\.title) }, [["Only Song", "Podcast"], ["Only Song", "Podcast"]])

        let noSongs = HomeVisibility.filterShelves(
            [playlistFirst, songFirst],
            preferences: HomeVisibilityPreferences(hiddenContentTypes: [.songs]))
        XCTAssertEqual(
            noSongs.map { $0.items.map(\.title) }, [["Mix Playlist", "Podcast"], ["Mix Playlist", "Podcast"]])

        // Every single-type toggle removes only its own items and preserves unknown items.
        let expectations: [(HomeContentType, [String])] = [
            (.songs, ["Album One", "Mix Playlist", "Artist One", "Podcast"]),
            (.albums, ["Only Song", "Mix Playlist", "Artist One", "Podcast"]),
            (.playlists, ["Only Song", "Album One", "Artist One", "Podcast"]),
            (.artists, ["Only Song", "Album One", "Mix Playlist", "Podcast"])
        ]
        for (hiddenType, remaining) in expectations {
            let filtered = HomeVisibility.filterShelves(
                [allFour], preferences: HomeVisibilityPreferences(hiddenContentTypes: [hiddenType]))
            XCTAssertEqual(filtered.first?.items.map(\.title), remaining, "hiding \(hiddenType)")
        }

        // Hiding all known types keeps only the unknown item, and a shelf with only hidden items disappears.
        let allHidden = HomeVisibility.filterShelves(
            [allFour, HomeShelf(title: "Only Songs", items: [song])],
            preferences: HomeVisibilityPreferences(hiddenContentTypes: [.songs, .albums, .playlists, .artists]))
        XCTAssertEqual(allHidden.map(\.title), ["Mixed C"])
        XCTAssertEqual(allHidden.first?.items.map(\.title), ["Podcast"])
    }

    func testMixPreviewHidesSongsWithoutFetchingAndFiltersContinuationVideos() async throws {
        let track = Song(videoId: "trk1", title: "Audio Track", artist: "Artist", isVideo: false)
        let video = Song(videoId: "vid1", title: "Music Video", artist: "Artist", isVideo: true)
        let page = YTMusicRepository.SongPage(songs: [track, video], continuation: "tok")

        XCTAssertEqual(
            HomeMixPreview.visibleSongs(in: page, hideVideos: false, hideSongs: false).map(\.videoId),
            ["trk1", "vid1"])
        XCTAssertEqual(
            HomeMixPreview.visibleSongs(in: page, hideVideos: true, hideSongs: false).map(\.videoId),
            ["trk1"])
        XCTAssertEqual(
            HomeMixPreview.visibleSongs(in: page, hideVideos: false, hideSongs: true),
            [])
        XCTAssertEqual(
            HomeMixPreview.filterContinuation([track, video], hideVideos: true).map(\.videoId),
            ["trk1"])

        let routes: [InnerTubeStub.Route] = [
            InnerTubeStub.Route(
                matches: { path, body in
                    path.hasSuffix("/browse") && (body["browseId"] as? String) == "VLMIX1"
                },
                answer: .data(Data("{}".utf8)))
        ]
        let app = makeBrowseTestApp(repositoryRoutes: routes)
        app.settings.homeHiddenContentTypes = [.songs]
        let mixShelf = HomeShelf(
            title: "Mixed for you",
            items: [
                ShelfItem(
                    title: "My Mix", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil, browseId: "VLMIX1")
            ])
        let preview = HomeMixPreview(shelf: mixShelf, width: 390, onOpen: { _ in }, onMenu: { _ in })
            .environment(app.settings)
        _ = await host(preview, app: app, inScene: true, timeout: 1) { false }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(
            InnerTubeStub.requests.contains { $0.contains("VLMIX1") },
            "preview fetch must be skipped when songs are hidden on Home")
    }

    func testAllFourRecentsLabelsShareOneClassifierAcrossFilteringOrderingAndSurpriseMe() {
        let labels = ["Recents", "Recently played", "Gần đây", "最近"]
        let sharedSong = ShelfItem(
            title: "Shared Song", subtitle: "Artist", thumbnailUrl: nil, videoId: "shared1", browseId: nil)
        let freshSong = ShelfItem(
            title: "Fresh Song", subtitle: "Artist", thumbnailUrl: nil, videoId: "fresh1", browseId: nil)

        for label in labels {
            let recents = HomeShelf(title: label, items: [sharedSong])
            let picks = HomeShelf(title: "Quick picks", items: [sharedSong, freshSong])
            XCTAssertTrue(HomeVisibility.isRecentsShelf(recents), label)
            XCTAssertEqual(HomeVisibility.sectionKind(for: recents), .recents, label)
            XCTAssertNil(HomeVisibility.contentType(for: recents), label)

            // Hidden recents removes all four labels.
            XCTAssertEqual(
                HomeVisibility.filterShelves(
                    [recents, picks], preferences: HomeVisibilityPreferences(showRecents: false)
                ).map(\.title),
                ["Quick picks"], label)

            // Composition preserves recents even when the same track appears in recommendations.
            for grid in [false, true] {
                let composed = HomePersonalization().compose(
                    [picks, recents], imported: [], preferences: .init(), grid: grid)
                let composedRecents = composed.first { HomeVisibility.isRecentsShelf($0) }
                XCTAssertEqual(composedRecents?.items.map(\.videoId), ["shared1"], "\(label) grid=\(grid)")
            }

            // Surprise Me skips recents shelves across all four labels.
            let surprise = HomeDiscoverContext.surpriseQueue(from: [recents, picks], recentIDs: ["shared1"])
            XCTAssertEqual(surprise.first?.videoId, "fresh1", label)
            XCTAssertEqual(surprise.count, 2, label)
        }
    }
}
