import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import InnerTube

final class SpotifyImportTests: XCTestCase {

    // MARK: - Required RED/GREEN boundary checks

    func testPartialMatch() {
        XCTAssertEqual(SpotifyImport.matchedIDs(inOrder: ["yt1", nil, "yt3"]), ["yt1", "yt3"])
    }

    func testMatchingPreservesInputOrderDespiteOutOfOrderAndTimedOutLookups() async throws {
        let tracks = [
            SpotifyTrack(
                position: 0,
                spotifyTrackId: "sp0",
                title: "First Song",
                artist: "Artist One",
                artists: ["Artist One"],
                album: "Album One",
                durationMillis: 200_000
            ),
            SpotifyTrack(
                position: 1,
                spotifyTrackId: "sp1",
                title: "Slow Timeout Song",
                artist: "Artist Two",
                artists: ["Artist Two"],
                album: "Album Two",
                durationMillis: 210_000
            ),
            SpotifyTrack(
                position: 2,
                spotifyTrackId: "sp2",
                title: "Fast Third Song",
                artist: "Artist Three",
                artists: ["Artist Three"],
                album: "Album Three",
                durationMillis: 180_000
            )
        ]

        let results = try await SpotifyImport.matchTracks(
            tracks,
            maxConcurrency: 3,
            perTrackTimeout: .milliseconds(80)
        ) { query in
            if query.contains("Slow Timeout Song") {
                try await AsyncSignal().wait(timeout: .seconds(5))
                return [
                    Song(
                        videoId: "yt_timeout_never",
                        title: "Slow Timeout Song",
                        artist: "Artist Two",
                        durationText: "3:30",
                        albumName: "Album Two"
                    )
                ]
            }
            if query.contains("First Song") {
                // Intentionally finish AFTER track 2 so completion order != input order.
                for _ in 0..<8 { await Task.yield() }
                return [
                    Song(
                        videoId: "yt1",
                        title: "First Song",
                        artist: "Artist One",
                        durationText: "3:20",
                        albumName: "Album One"
                    )
                ]
            }
            return [
                Song(
                    videoId: "yt3",
                    title: "Fast Third Song",
                    artist: "Artist Three",
                    durationText: "3:00",
                    albumName: "Album Three"
                )
            ]
        }

        XCTAssertEqual(results.map(\.index), [0, 1, 2])
        XCTAssertEqual(results.map { $0.source.title }, ["First Song", "Slow Timeout Song", "Fast Third Song"])

        guard case .matched(let firstMatch, _) = results[0].status else {
            return XCTFail("Expected track 0 to match, got \(results[0].status)")
        }
        XCTAssertEqual(firstMatch.videoId, "yt1")

        XCTAssertEqual(results[1].status, .unmatched(.timedOut))
        XCTAssertNil(results[1].selectedSong)

        guard case .matched(let thirdMatch, _) = results[2].status else {
            return XCTFail("Expected track 2 to match, got \(results[2].status)")
        }
        XCTAssertEqual(thirdMatch.videoId, "yt3")

        XCTAssertEqual(SpotifyImport.matchedIDs(inOrder: results.map { $0.selectedSong?.videoId }), ["yt1", "yt3"])
    }

    // MARK: - URL Validation & ID Extraction

    func testValidAndInvalidPublicSpotifyPlaylistLinks() {
        XCTAssertEqual(
            SpotifyImport.extractPlaylistID(from: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc123"),
            "37i9dQZF1DXcBWIGoYBM5M"
        )
        XCTAssertEqual(
            SpotifyImport.extractPlaylistID(
                from: "  https://open.spotify.com/intl-de/playlist/37i9dQZF1DXcBWIGoYBM5M/  "),
            "37i9dQZF1DXcBWIGoYBM5M"
        )
        XCTAssertEqual(
            SpotifyImport.extractPlaylistID(from: "https://open.spotify.com/embed/playlist/37i9dQZF1DXcBWIGoYBM5M"),
            "37i9dQZF1DXcBWIGoYBM5M"
        )
        XCTAssertEqual(
            SpotifyImport.extractPlaylistID(from: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"),
            "37i9dQZF1DXcBWIGoYBM5M"
        )

        XCTAssertNil(SpotifyImport.extractPlaylistID(from: "https://open.spotify.com/track/37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertNil(SpotifyImport.extractPlaylistID(from: "https://open.spotify.com/album/37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertNil(SpotifyImport.extractPlaylistID(from: "https://example.com/playlist/37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertNil(SpotifyImport.extractPlaylistID(from: "spotify:track:37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertNil(SpotifyImport.extractPlaylistID(from: "https://open.spotify.com/playlist/bad-id!"))
        XCTAssertNil(SpotifyImport.extractPlaylistID(from: "   "))
    }

    // MARK: - Public Fetching, Pagination, Partial-Page Resilience, No Auth/Cookies

    func testFetchPaginatedPublicPlaylistSendsNoCookiesOrAuth() async throws {
        let stub = URLProtocolStub()
        let page1HTML = try Fixtures.text("spotify_playlist_page1.html")
        let page2JSON = try Fixtures.text("spotify_playlist_page2.json")

        stub.register(
            url: URL(string: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")!,
            response: .text(page1HTML, headers: ["Content-Type": "text/html"])
        )
        stub.register(
            url: URL(string: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?offset=3&limit=3")!,
            response: .json(page2JSON)
        )

        let playlist = try await SpotifyImport.fetchPublicPlaylist(
            from: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=share123",
            session: stub.makeSession()
        )

        XCTAssertEqual(playlist.id, "37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertEqual(playlist.title, "Synthwave Nights")
        XCTAssertEqual(playlist.subtitle, "Curated by BitChord")
        XCTAssertEqual(playlist.thumbnailUrl, "https://i.scdn.co/image/ab67706f00000003synthwavecover")
        XCTAssertFalse(playlist.isPartial)
        XCTAssertNil(playlist.partialWarning)
        XCTAssertEqual(playlist.tracks.count, 5)
        XCTAssertEqual(playlist.tracks.map(\.position), [0, 1, 2, 3, 4])
        XCTAssertEqual(
            playlist.tracks.map(\.title),
            ["Instant Crush", "Midnight City", "Nightcall", "Resonance", "A Real Hero"]
        )
        XCTAssertEqual(playlist.tracks[4].artists, ["College", "Electric Youth"])
        XCTAssertEqual(playlist.tracks[4].album, "Drive (Original Motion Picture Soundtrack)")
        XCTAssertEqual(playlist.tracks[4].durationSeconds, 267)

        for request in stub.requests {
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertFalse(request.httpShouldHandleCookies)
        }
    }

    func testMissingSecondPagePreservesPage1TracksAndSurfacesPartialWarning() async throws {
        let stub = URLProtocolStub()
        let page1HTML = try Fixtures.text("spotify_playlist_page1.html")

        stub.register(
            url: URL(string: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")!,
            response: .text(page1HTML, headers: ["Content-Type": "text/html"])
        )
        stub.register(
            url: URL(string: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?offset=3&limit=3")!,
            response: .status(404)
        )

        let playlist = try await SpotifyImport.fetchPublicPlaylist(
            from: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M",
            session: stub.makeSession()
        )

        XCTAssertTrue(playlist.isPartial)
        XCTAssertNotNil(playlist.partialWarning)
        XCTAssertEqual(playlist.totalTrackCount, 5)
        XCTAssertEqual(playlist.tracks.map(\.title), ["Instant Crush", "Midnight City", "Nightcall"])
    }

    func testInitialStateHTMLAndEmbedFallbackWorkWithoutAuth() async throws {
        let stub = URLProtocolStub()
        let initialStateHTML = try Fixtures.text("spotify_playlist_initial_state.html")
        stub.register(
            url: URL(string: "https://open.spotify.com/playlist/4abcDEF1234567890xyzAB")!,
            response: .text("<html><body>empty shell</body></html>", headers: ["Content-Type": "text/html"])
        )
        stub.register(
            url: URL(string: "https://open.spotify.com/embed/playlist/4abcDEF1234567890xyzAB")!,
            response: .text(initialStateHTML, headers: ["Content-Type": "text/html"])
        )

        let playlist = try await SpotifyImport.fetchPublicPlaylist(
            from: "https://open.spotify.com/playlist/4abcDEF1234567890xyzAB",
            session: stub.makeSession()
        )

        XCTAssertEqual(playlist.title, "Late Night Coding")
        XCTAssertEqual(playlist.subtitle, "BitChord Community")
        XCTAssertEqual(playlist.tracks.map(\.title), ["Veridis Quo", "Giorgio by Moroder"])
        XCTAssertEqual(playlist.tracks[0].album, "Discovery")
        XCTAssertEqual(playlist.tracks[0].durationText, "5:45")
    }

    func testPrivateOrMissingPlaylistSurfacesTypedError() async {
        let stub = URLProtocolStub()
        stub.register(
            url: URL(string: "https://open.spotify.com/playlist/missing123")!,
            response: .status(404)
        )
        stub.register(
            url: URL(string: "https://open.spotify.com/playlist/private123")!,
            response: .status(403)
        )

        do {
            _ = try await SpotifyImport.fetchPublicPlaylist(
                from: "https://open.spotify.com/playlist/missing123",
                session: stub.makeSession()
            )
            XCTFail("Expected playlistNotFound")
        } catch let error as SpotifyImportError {
            XCTAssertEqual(error, .playlistNotFound)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await SpotifyImport.fetchPublicPlaylist(
                from: "https://open.spotify.com/playlist/private123",
                session: stub.makeSession()
            )
            XCTFail("Expected playlistPrivateOrUnavailable")
        } catch let error as SpotifyImportError {
            XCTAssertEqual(error, .playlistPrivateOrUnavailable)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - Scoring & Classification (.matched, .ambiguous, .unmatched)

    func testScoringUsesTitleArtistDurationAndAlbumToResolveOrFlagAmbiguous() {
        let source = SpotifyTrack(
            position: 0,
            spotifyTrackId: "sp1",
            title: "Instant Crush (feat. Julian Casablancas)",
            artist: "Daft Punk, Julian Casablancas",
            artists: ["Daft Punk", "Julian Casablancas"],
            album: "Random Access Memories",
            durationMillis: 337_000,
            isExplicit: false
        )

        let wrongVersion = Song(
            videoId: "yt_live",
            title: "Instant Crush (Live)",
            artist: "Daft Punk",
            durationText: "5:37",
            albumName: "Random Access Memories"
        )
        let wrongAlbum = Song(
            videoId: "yt_comp",
            title: "Instant Crush",
            artist: "Daft Punk, Julian Casablancas",
            durationText: "5:37",
            albumName: "Summer Hits Compilation"
        )
        let exactMatch = Song(
            videoId: "yt_exact",
            title: "Instant Crush",
            artist: "Daft Punk, Julian Casablancas",
            durationText: "5:37",
            albumName: "Random Access Memories",
            isExplicit: false
        )

        let matched = SpotifyImport.classifyMatch(for: source, among: [wrongVersion, wrongAlbum, exactMatch])
        guard case .matched(let chosen, _) = matched else {
            return XCTFail("Expected album tie-break to yield .matched, got \(matched)")
        }
        XCTAssertEqual(chosen.videoId, "yt_exact")

        // When Spotify omits album and two valid editions tie closely, surface .ambiguous.
        let noAlbumSource = SpotifyTrack(
            position: 1,
            spotifyTrackId: "sp2",
            title: "Midnight City",
            artist: "M83",
            artists: ["M83"],
            album: nil,
            durationMillis: 243_000
        )
        let candA = Song(
            videoId: "yt_a",
            title: "Midnight City",
            artist: "M83",
            durationText: "4:03",
            albumName: "Hurry Up, We're Dreaming"
        )
        let candB = Song(
            videoId: "yt_b",
            title: "Midnight City",
            artist: "M83",
            durationText: "4:04",
            albumName: "Midnight City Single"
        )
        let ambiguous = SpotifyImport.classifyMatch(for: noAlbumSource, among: [candA, candB])
        guard case .ambiguous(let candidates, _) = ambiguous else {
            return XCTFail("Expected close tie to produce .ambiguous, got \(ambiguous)")
        }
        XCTAssertEqual(candidates.map(\.videoId), ["yt_a", "yt_b"])

        // Completely wrong duration or artist -> .unmatched.
        let wrongLength = Song(
            videoId: "yt_long",
            title: "Midnight City",
            artist: "M83",
            durationText: "10:30"
        )
        XCTAssertEqual(
            SpotifyImport.classifyMatch(for: noAlbumSource, among: [wrongLength]), .unmatched(.lowConfidence))
        XCTAssertEqual(SpotifyImport.classifyMatch(for: noAlbumSource, among: []), .unmatched(.noResults))
    }

    // MARK: - YTMusicRepository Integration

    @MainActor
    func testRepositoryImportPreviewEndToEndOverStubbedInnerTube() async throws {
        let stub = InnerTubeStub()
        try stub.on("search", fixture: "search_songs.json")
        let repository = YTMusicRepository(client: stub.makeClient(), likeState: LikeState())

        let playlist = SpotifyPublicPlaylist(
            id: "testpl",
            sourceURL: URL(string: "https://open.spotify.com/playlist/testpl")!,
            title: "Daft Punk Mix",
            tracks: [
                SpotifyTrack(
                    position: 0,
                    spotifyTrackId: "s0",
                    title: "Get Lucky",
                    artist: "Daft Punk",
                    artists: ["Daft Punk"],
                    album: "Random Access Memories",
                    durationMillis: 248_000
                ),
                SpotifyTrack(
                    position: 1,
                    spotifyTrackId: "s1",
                    title: "Nonexistent Track XYZ 999",
                    artist: "Nobody",
                    artists: ["Nobody"],
                    durationMillis: 190_000
                )
            ]
        )

        let preview = try await repository.importPreview(for: playlist)
        XCTAssertEqual(preview.rows.count, 2)
        XCTAssertEqual(preview.rows[0].index, 0)
        XCTAssertEqual(preview.rows[1].index, 1)
        XCTAssertEqual(preview.rows[1].status, .unmatched(.lowConfidence))
        XCTAssertNotNil(preview.rows[0].selectedSong)
    }

    // MARK: - ImportedCataloguePlaylistStore Separation & Persistence

    @MainActor
    func testImportedCataloguePlaylistStorePersistsAndStripsOfflineFields() throws {
        let dir = try makeTemporaryDirectory()
        let store = ImportedCataloguePlaylistStore(directory: dir)

        let dirtyCatalogueSong = Song(
            videoId: "yt_cat_1",
            title: "Instant Crush",
            artist: "Daft Punk",
            durationText: "5:37",
            albumName: "Random Access Memories",
            localUri: "file:///should/be/stripped.m4a",
            downloadFormat: "FLAC",
            localPath: "/should/be/stripped.m4a",
            localDateAddedSeconds: 123,
            localDateModifiedSeconds: 456
        )
        let bogusLocalSong = Song(
            videoId: "local:imported:abc",
            title: "Not A Catalogue Track",
            artist: "Local"
        )
        let secondCatalogueSong = Song(
            videoId: "yt_cat_2",
            title: "Midnight City",
            artist: "M83",
            durationText: "4:03"
        )

        let saved = try XCTUnwrap(
            store.savePlaylist(
                title: "  Synthwave Nights  ",
                subtitle: "Imported from Spotify",
                sourceURL: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M",
                sourcePlaylistId: "37i9dQZF1DXcBWIGoYBM5M",
                tracks: [dirtyCatalogueSong, bogusLocalSong, secondCatalogueSong]
            )
        )

        XCTAssertEqual(saved.title, "Synthwave Nights")
        XCTAssertTrue(LocalBrowseID.isCataloguePlaylist(saved.browseId))
        XCTAssertTrue(LocalBrowseID.isLocal(saved.browseId))
        XCTAssertEqual(BrowseType.of(browseId: saved.browseId), .playlist)
        XCTAssertEqual(saved.tracks.map(\.videoId), ["yt_cat_1", "yt_cat_2"])
        XCTAssertNil(saved.tracks[0].localUri)
        XCTAssertNil(saved.tracks[0].localPath)
        XCTAssertNil(saved.tracks[0].downloadFormat)

        let reopened = ImportedCataloguePlaylistStore(directory: dir)
        let loaded = try XCTUnwrap(reopened.playlist(browseId: saved.browseId))
        XCTAssertEqual(loaded.tracks.map(\.videoId), ["yt_cat_1", "yt_cat_2"])

        XCTAssertTrue(reopened.renamePlaylist(id: saved.id, to: "Night Drive"))
        XCTAssertEqual(reopened.playlist(id: saved.id)?.title, "Night Drive")

        XCTAssertTrue(reopened.deletePlaylist(id: saved.id))
        XCTAssertTrue(reopened.playlists.isEmpty)

        // Corrupt JSON recovers cleanly.
        let badDir = try makeTemporaryDirectory()
        try Data("{corrupt".utf8).write(to: badDir.appending(path: ImportedCataloguePlaylistStore.fileName))
        let recovered = ImportedCataloguePlaylistStore(directory: badDir)
        XCTAssertTrue(recovered.playlists.isEmpty)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: badDir.appending(path: ImportedCataloguePlaylistStore.fileName).appendingPathExtension(
                    "corrupt"
                )
                .path
            )
        )
    }

    func testCompoundNeutralParentheticalMatchesWhileGenuineRemixStaysDistinct() {
        let track = SpotifyTrack(
            position: 0,
            spotifyTrackId: "sp_gl",
            title: "Get Lucky",
            artist: "Daft Punk",
            artists: ["Daft Punk"],
            album: "Random Access Memories",
            durationMillis: 248_000
        )
        let radioEditWithFeat = Song(
            videoId: "yt_radio",
            title: "Get Lucky (Radio Edit - feat. Pharrell Williams and Nile Rodgers)",
            artist: "Daft Punk, Pharrell Williams & Nile Rodgers",
            durationText: "4:09",
            albumName: "Get Lucky"
        )
        let remix = Song(
            videoId: "yt_remix",
            title: "Get Lucky (Extended Mix)",
            artist: "Daft Punk",
            durationText: "4:09",
            albumName: "Random Access Memories"
        )

        guard case .matched(let chosen, _) = SpotifyImport.classifyMatch(for: track, among: [remix, radioEditWithFeat])
        else {
            return XCTFail("Expected neutral radio-edit feat candidate to match")
        }
        XCTAssertEqual(chosen.videoId, "yt_radio")
    }

    func testCancellingMatchTracksPropagatesCancellationError() async throws {
        let tracks = [
            SpotifyTrack(position: 0, spotifyTrackId: "sp0", title: "Track Zero", artist: "Artist")
        ]
        let started = AsyncSignal()
        let task = Task {
            try await SpotifyImport.matchTracks(tracks, maxConcurrency: 1, perTrackTimeout: .seconds(5)) { _ in
                await started.signal()
                try await AsyncSignal().wait(timeout: .seconds(5))
                return []
            }
        }
        try await started.wait()
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    func testUnparenthesizedWithPreservesTitleWhileParentheticalWithStripsCredit() {
        let withOrWithout = SpotifyTrack(
            position: 0,
            spotifyTrackId: "sp_u2",
            title: "With or Without You",
            artist: "U2",
            artists: ["U2"],
            album: "The Joshua Tree",
            durationMillis: 296_000
        )
        XCTAssertEqual(
            SpotifyImport.searchQueries(for: withOrWithout), ["With or Without You U2", "With or Without You"])
        let u2Match = Song(
            videoId: "yt_u2",
            title: "With or Without You",
            artist: "U2",
            durationText: "4:56",
            albumName: "The Joshua Tree"
        )
        guard case .matched(let matchedU2, _) = SpotifyImport.classifyMatch(for: withOrWithout, among: [u2Match]) else {
            return XCTFail("Expected 'With or Without You' to match instead of truncating to empty core")
        }
        XCTAssertEqual(matchedU2.videoId, "yt_u2")

        let dieWithASmile = SpotifyTrack(
            position: 1,
            spotifyTrackId: "sp_dwas",
            title: "Die With A Smile",
            artist: "Lady Gaga, Bruno Mars",
            artists: ["Lady Gaga", "Bruno Mars"],
            durationMillis: 251_000
        )
        XCTAssertEqual(
            SpotifyImport.searchQueries(for: dieWithASmile),
            ["Die With A Smile Lady Gaga", "Die With A Smile"]
        )
        let wrongTruncated = Song(
            videoId: "yt_wrong",
            title: "Die",
            artist: "Lady Gaga, Bruno Mars",
            durationText: "4:11"
        )
        let exactSmile = Song(
            videoId: "yt_smile",
            title: "Die With A Smile",
            artist: "Lady Gaga & Bruno Mars",
            durationText: "4:11"
        )
        guard
            case .matched(let matchedSmile, _) = SpotifyImport.classifyMatch(
                for: dieWithASmile, among: [wrongTruncated, exactSmile])
        else {
            return XCTFail("Expected 'Die With A Smile' to match full title")
        }
        XCTAssertEqual(matchedSmile.videoId, "yt_smile")

        // Parenthetical `(with ...)` inside brackets still strips credit and ignores version words inside it.
        let parentheticalWith = SpotifyTrack(
            position: 2,
            spotifyTrackId: "sp_paren",
            title: "Instant Crush (with Julian Casablancas)",
            artist: "Daft Punk",
            artists: ["Daft Punk"],
            album: "Random Access Memories",
            durationMillis: 337_000
        )
        let crushMatch = Song(
            videoId: "yt_crush",
            title: "Instant Crush",
            artist: "Daft Punk",
            durationText: "5:37",
            albumName: "Random Access Memories"
        )
        guard
            case .matched(let matchedCrush, _) = SpotifyImport.classifyMatch(
                for: parentheticalWith, among: [crushMatch])
        else {
            return XCTFail("Expected parenthetical '(with ...)' credit to be stripped cleanly")
        }
        XCTAssertEqual(matchedCrush.videoId, "yt_crush")
    }
}
