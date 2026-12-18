import BitChordCore
import Downloads
import InnerTube
import NetworkLibrary
import Sources
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import BitChord

/// PORTING §2.6 "Downloads screen": Songs / Artists / Albums tabs, search, sort, and multi-select
/// delete that frees the storage.
@MainActor
final class DownloadsScreenTests: XCTestCase {
    /// The done criterion: select three downloads, delete them, and the storage is freed.
    func testSelectingThreeDownloadsAndDeletingThemFreesTheirStorage() async throws {
        let library = makeTestDownloadLibrary(self)
        let songs = try await importTones(4, into: library, test: self)
        let service = FakeDownloadsService(library: library)
        let before = library.storageUsage()
        let files = songs.compactMap { $0.localUri.flatMap(URL.init(string:)) }
        XCTAssertEqual(files.count, 4)
        XCTAssertTrue(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

        let state = LocalMusicState(isDownloads: true)
        let listed = service.songs(in: .downloads)
        // Hold the first row to start selecting, then tap two more.
        XCTAssertTrue(state.hold(listed[0], fromDrillDown: false))
        XCTAssertTrue(state.tap(listed[1]))
        XCTAssertTrue(state.tap(listed[2]))
        XCTAssertTrue(state.isSelecting)
        let chosen = state.takeSelection(from: listed)
        XCTAssertEqual(chosen.count, 3)
        XCTAssertFalse(state.isSelecting, "Delete clears the selection bar")

        let deletion = service.delete(chosen.map(\.videoId))
        XCTAssertEqual(deletion.deletedFiles, 3)
        XCTAssertGreaterThan(deletion.freedBytes, 0)
        let after = library.storageUsage()
        XCTAssertEqual(
            before.totalBytes - after.totalBytes, deletion.freedBytes, "the space reported is the space freed")
        XCTAssertEqual(
            service.songs(in: .downloads).map(\.videoId), listed.filter { !chosen.contains($0) }.map(\.videoId))
        for song in chosen {
            let file = try XCTUnwrap(song.localUri.flatMap(URL.init(string:)))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "\(file.lastPathComponent) is gone")
        }
    }

    func testTheTabsGroupSortAndFilterTheFolder() {
        let songs = [
            DownloadsFixtures.song("a", "Instant Crush", album: "Random Access Memories", added: 30),
            DownloadsFixtures.song("b", "Get Lucky", album: "Random Access Memories", added: 10),
            DownloadsFixtures.song("c", "Blinding Lights", artist: "The Weeknd", album: "After Hours", added: 20),
            DownloadsFixtures.song("d", "Loose single", artist: "The Weeknd", added: 5)
        ]
        let byTitle = LocalMusicListing(songs: songs, collections: [], sort: .titleAsc, query: "")
        XCTAssertEqual(byTitle.songs.map(\.title), ["Blinding Lights", "Get Lucky", "Instant Crush", "Loose single"])
        XCTAssertEqual(byTitle.artists.map(\.name), ["Daft Punk", "The Weeknd"])
        // A track with no album tag belongs to the Songs tab alone.
        XCTAssertEqual(byTitle.albums.map(\.title), ["After Hours", "Random Access Memories"])

        let newest = LocalMusicListing(songs: songs, collections: [], sort: .dateAdded, query: "")
        XCTAssertEqual(newest.songs.map(\.videoId), ["a", "c", "b", "d"])

        let filtered = LocalMusicListing(songs: songs, collections: [], sort: .titleAsc, query: "weeknd")
        XCTAssertEqual(filtered.songs.map(\.videoId), ["c", "d"], "songs match on the artist too")
        XCTAssertEqual(filtered.artists.map(\.name), ["The Weeknd"])
        XCTAssertEqual(filtered.albums.map(\.title), ["After Hours"], "albums match on their artist")

        // A release downloaded whole leads, and claims its tag grouping.
        let ram = DownloadedCollection(
            id: "MPREb_1", title: "Random Access Memories", subtitle: "Daft Punk",
            thumbnailUrl: "https://example.com/ram.jpg", playlist: false, songs: [songs[1], songs[0]])
        let withRelease = LocalMusicListing(songs: songs, collections: [ram], sort: .titleAsc, query: "")
        XCTAssertEqual(withRelease.albums.map(\.key), ["asked:MPREb_1", "tagged:After Hours"])
        XCTAssertEqual(albumCredit(withRelease.albums[0]), "Daft Punk · " + tr(.songCountPlural(2)))
    }

    /// A new download landing at the top of "newest first" leaves every other row's identity alone,
    /// so those rows keep their state rather than being rebuilt. A track listed twice still
    /// makes two rows.
    func testANewDownloadAtTheTopLeavesTheOtherRowsIdentitiesAlone() {
        let first = DownloadsFixtures.song("a", "A")
        let second = DownloadsFixtures.song("b", "B")
        let before = IndexedSong.list([first, second])
        let after = IndexedSong.list([DownloadsFixtures.song("new", "New"), first, second])
        XCTAssertEqual(after.dropFirst().map(\.id), before.map(\.id))
        XCTAssertEqual(after.map(\.index), [0, 1, 2], "each row still knows its place, for the tap that plays from it")

        let twice = IndexedSong.list([first, second, first])
        XCTAssertEqual(Set(twice.map(\.id)).count, 3)
    }

    func testHoldingSelectsOnlyInTheDownloadsFolderAndBackUndoesInOrder() {
        let song = DownloadsFixtures.song("a", "A", album: "X")
        let album = LocalLibraryListing.albums(in: [song], collections: [])[0]

        let localMusic = LocalMusicState(isDownloads: false)
        XCTAssertFalse(localMusic.hold(song, fromDrillDown: false), "elsewhere a hold opens the song menu")
        XCTAssertFalse(localMusic.hold(album))
        XCTAssertFalse(localMusic.tap(song), "a tap plays")

        let downloads = LocalMusicState(isDownloads: true)
        downloads.select(.albums)
        downloads.tap(album)
        XCTAssertEqual(downloads.drillDown?.label, "X")
        // Holding a row from the drill-down keeps the drill-down; Back first clears the selection.
        XCTAssertTrue(downloads.hold(song, fromDrillDown: true))
        XCTAssertTrue(downloads.inDrillDown)
        XCTAssertTrue(downloads.back())
        XCTAssertFalse(downloads.isSelecting)
        XCTAssertTrue(downloads.inDrillDown)
        XCTAssertTrue(downloads.back())
        XCTAssertFalse(downloads.inDrillDown)
        XCTAssertFalse(downloads.back(), "nothing left to undo: Back leaves the page")

        // Holding a song on the Songs tab puts the page back on Songs.
        downloads.select(.artists)
        XCTAssertTrue(downloads.hold(song, fromDrillDown: false))
        XCTAssertEqual(downloads.tab, .songs)
    }

    func testAlbumSelectionIsKeptApartFromTheTracksItShares() throws {
        let shared = DownloadsFixtures.song("s", "Shared")
        let other = DownloadsFixtures.song("o", "Other")
        let groups = LocalLibraryListing.albums(
            in: [shared, other],
            collections: [
                DownloadedCollection(
                    id: "1", title: "Album", subtitle: "", thumbnailUrl: nil, playlist: false, songs: [shared]),
                DownloadedCollection(
                    id: "2", title: "Mix", subtitle: "", thumbnailUrl: nil, playlist: true, songs: [shared, other])
            ])
        let album = try XCTUnwrap(groups.first { $0.key == "asked:1" })
        let playlist = try XCTUnwrap(groups.first { $0.key == "asked:2" })
        let state = LocalMusicState(isDownloads: true)

        XCTAssertTrue(state.hold(playlist))
        XCTAssertTrue(state.isSelected(playlist))
        XCTAssertFalse(state.isSelected(album), "holding a playlist doesn't appear to select an album sharing a track")
        state.tap(playlist)
        XCTAssertFalse(state.isSelecting)

        state.selectAll([shared, other])
        XCTAssertTrue(state.allSelected(of: [shared, other]))
        XCTAssertEqual(state.takeSelection(from: [other, shared]).map(\.videoId), ["o", "s"], "in list order")
    }

    /// Render smoke test: the Downloads folder hosted in a navigation stack, with its search field,
    /// tabs and every row drawn; the Albums tab and grid view draw too.
    func testTheDownloadsScreenRendersItsTabsAndRows() async throws {
        let library = makeTestDownloadLibrary(self)
        _ = try await importTones(3, into: library, test: self)
        let service = FakeDownloadsService(library: library)
        let (model, _) = makeDownloadsTestModel(self, service: service)

        let controller = await host(DownloadsScreen(), model: model, settle: 0.8)
        assertDrew(controller)
        XCTAssertEqual(service.folderReads.first, .downloads, "the page read its folder when it appeared")
        let listing = LocalMusicListing(
            songs: service.songs(in: .downloads), collections: [], sort: model.settings.downloadedMusicSort, query: "")
        XCTAssertEqual(listing.songs.map(\.title), ["Tone 1", "Tone 2", "Tone 3"])

        model.settings.downloadedMusicViewType = .grid
        let grid = await host(DownloadsScreen(), model: model, colorScheme: .light, settle: 0.8)
        assertDrew(grid)
        let local = await host(DownloadsScreen(folder: .localMusic), model: model, settle: 0.6)
        assertDrew(local)
        XCTAssertTrue(service.folderReads.contains(.localMusic))
    }

    /// The shell's `.localMusic` route reaches the Local Music folder, not Downloads:
    /// the destination — not just the browse-id mapping — reads `local:all`'s folder.
    func testTheLocalMusicRouteReadsTheLocalMusicFolder() async throws {
        let library = makeTestDownloadLibrary(self)
        // One track, so the folder isn't empty: an empty Local Music page opens the Files picker,
        // which this test isn't about and shouldn't present.
        _ = try await importTones(1, into: library, test: self)
        let service = FakeDownloadsService(library: library)
        let (model, _) = makeDownloadsTestModel(self, service: service)

        let controller = await host(RouteDestination(route: .localMusic), model: model, settle: 0.6)
        assertDrew(controller)
        XCTAssertTrue(service.folderReads.contains(.localMusic), "the Local music route read the Local Music folder")
        XCTAssertFalse(service.folderReads.contains(.downloads), "and never the Downloads folder")
    }

    func testAnEmptyDownloadsFolderSaysSo() async {
        let service = FakeDownloadsService(library: makeTestDownloadLibrary(self))
        let (model, _) = makeDownloadsTestModel(self, service: service)
        let controller = await host(DownloadsScreen(), model: model, settle: 0.6)
        assertDrew(controller)
        XCTAssertTrue(service.songs(in: .downloads).isEmpty)
        XCTAssertEqual(LocalFolder.downloads.emptyMessage, DownloadsText.noDownloadedTracks)
        XCTAssertNotEqual(DownloadsText.noDownloadedTracks, "no_downloaded_tracks", "the string table is bundled")
    }

    func testFilesImportFeedsTheSameLibrary() async throws {
        let library = makeTestDownloadLibrary(self)
        let service = FakeDownloadsService(library: library)
        let directory = makeTemporaryDirectory(self)
        let file = try TestAudio.tone(seconds: 2, format: .m4a, in: directory, name: "Picked in Files")
        let result = await service.importFiles(at: [file])
        XCTAssertEqual(result.imported.count, 1)
        XCTAssertEqual(service.songs(in: .localMusic).map(\.title), ["Picked in Files"])
        XCTAssertTrue(LocalMusicImporter.isImportedID(result.imported[0].videoId))
    }

    func testLocalMusicStatePlaylistsTabDrillDownAndFiltering() {
        let networkState = LocalMusicState(isDownloads: false, showsPlaylists: false)
        XCTAssertEqual(networkState.visibleTabs, [.songs, .artists, .albums])
        networkState.select(.playlists)
        XCTAssertEqual(networkState.tab, .songs, "playlists tab stays disabled on remote libraries")

        let state = LocalMusicState(isDownloads: true, showsPlaylists: true)
        XCTAssertEqual(state.visibleTabs, [.songs, .artists, .albums, .playlists])
        state.select(.playlists)
        XCTAssertEqual(state.tab, .playlists)

        let favorites = LocalPlaylist.makeFavorites(trackIDs: ["f1"])
        let mix = LocalPlaylist(id: "mix-1", title: "Night Drive", trackIDs: ["f1"])
        XCTAssertEqual(
            LocalMusicState.filteredPlaylists([favorites, mix], query: "").map(\.id),
            [LocalPlaylist.favoritesID, "mix-1"]
        )
        XCTAssertEqual(
            LocalMusicState.filteredPlaylists([favorites, mix], query: "drive").map(\.id),
            ["mix-1"]
        )

        let song = DownloadsFixtures.song("f1", "Track 1")
        state.open(favorites, songs: [song])
        XCTAssertEqual(state.drillDown?.kind, .favorites)
        XCTAssertEqual(state.drillDown?.playlistID, LocalPlaylist.favoritesID)
        XCTAssertTrue(state.back())
        XCTAssertNil(state.drillDown)
    }

    func testOfflinePlaylistsAndFavoritesSurviveMissingFilesAndDeletingListPreservesAudio() async throws {
        let library = makeTestDownloadLibrary(self)
        let dir = makeTemporaryDirectory(self)
        let src1 = try TestAudio.tone(seconds: 1.0, format: .m4a, in: dir, name: "Track One")
        let src2 = try TestAudio.tone(seconds: 1.5, format: .m4a, in: dir, name: "Track Two")
        let imported = await LocalMusicImporter(library: library).importItems(at: [src1, src2])
        XCTAssertEqual(imported.imported.count, 2)
        let first = imported.imported[0]
        let second = imported.imported[1]

        let service = FakeDownloadsService(library: library)
        let (model, context) = makeDownloadsTestModel(self, service: service)
        XCTAssertFalse(model.accounts.isSignedIn, "signed out offline baseline")

        // Local Favorites keeps newest favorited track first.
        XCTAssertTrue(context.toggleLocalFavorite(first))
        XCTAssertTrue(context.toggleLocalFavorite(second))
        XCTAssertEqual(service.localPlaylists.favorites.trackIDs, [second.videoId, first.videoId])

        // Named offline playlist supports create, rename, add/remove while signed out.
        let created = try XCTUnwrap(
            service.localPlaylists.createPlaylist(title: "Offline Mix", trackIDs: [first.videoId, second.videoId]))
        XCTAssertTrue(service.localPlaylists.renamePlaylist(id: created.id, to: "Renamed Mix"))

        // Render the Playlists tab in DownloadsScreen.
        let screen = await host(DownloadsScreen(folder: .localMusic), model: model, settle: 0.6)
        assertDrew(screen)

        // Delete file 1 on disk to simulate missing media: file 2 stays visible & playable.
        let file1 = try XCTUnwrap(library.savedFileURL(for: first.videoId))
        try FileManager.default.removeItem(at: file1)
        let afterMissing = service.playlistSongs()
        XCTAssertEqual(afterMissing.map(\.videoId), [second.videoId])
        let visibleAfterLoss = service.visibleSongs(
            for: try XCTUnwrap(service.localPlaylists.playlist(id: created.id)), among: afterMissing)
        XCTAssertEqual(visibleAfterLoss.map(\.videoId), [second.videoId])
        XCTAssertEqual(model.player.play(visibleAfterLoss, startAt: 0), .done)
        XCTAssertEqual(model.player.currentSong?.videoId, second.videoId)

        // Restore file 1 via re-import: same fingerprint brings it back at slot 0.
        let reimported = await service.importFiles(at: [src1])
        XCTAssertEqual(reimported.imported.map(\.videoId), [first.videoId])
        let restoredStore = LocalPlaylistStore(directory: library.store.root)
        let restoredPlaylist = try XCTUnwrap(restoredStore.playlist(id: created.id))
        XCTAssertEqual(
            service.visibleSongs(for: restoredPlaylist, among: service.playlistSongs()).map(\.videoId),
            [first.videoId, second.videoId]
        )

        // Deleting the named playlist leaves all audio files intact on disk and in DownloadLibrary.
        XCTAssertTrue(service.localPlaylists.deletePlaylist(id: created.id))
        XCTAssertEqual(library.songs().count, 2)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: try XCTUnwrap(library.savedFileURL(for: first.videoId)).path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: try XCTUnwrap(library.savedFileURL(for: second.videoId)).path))
    }

    func testSongActionsSheetShowsOfflineActionsAndHidesOnlineYouTubeActionsOnLocalTracks() async throws {
        await enableAccessibilityTree()
        let library = makeTestDownloadLibrary(self)
        let songs = try await importTones(1, into: library, test: self)
        let localSong = try XCTUnwrap(songs.first)
        let service = FakeDownloadsService(library: library)
        let playlist = try XCTUnwrap(service.localPlaylists.createPlaylist(title: "Offline Set"))

        let (model, context) = makeDownloadsTestModel(self, service: service)
        let fakeCollections = FakeCollectionsService()
        fakeCollections.isSignedIn = true
        fakeCollections.downloaded = [localSong.videoId]
        let collectionsStore = CollectionsStore(service: fakeCollections, likeState: model.likeState)
        CollectionsStore.install(collectionsStore, for: model)

        let sheet = await host(
            SongActionsSheet(song: localSong), model: model, inNavigation: false, inScene: true, settle: 0.8)
        let labels = sheet.view.renderedLabels
        XCTAssertFalse(labels.contains(tr(.like)), "YouTube Like stays hidden on local tracks: \(labels)")
        XCTAssertFalse(labels.contains(tr(.dislike)), "YouTube Dislike stays hidden on local tracks: \(labels)")
        XCTAssertFalse(labels.contains(tr(.addToPlaylist)), "YouTube playlist picker stays hidden: \(labels)")
        XCTAssertFalse(labels.contains(tr(.share)), "YouTube Share stays hidden on local tracks: \(labels)")

        let favControl = await sheet.view.control(
            identifier: "songActions.localFavorite", label: tr(.addToLocalFavorites))
        let favButton = try XCTUnwrap(favControl, "Local favorite toggle missing: \(labels)")
        XCTAssertTrue(favButton.accessibilityActivate())
        XCTAssertTrue(context.isLocalFavorite(localSong))

        let playlistsControl = await sheet.view.control(
            identifier: "songActions.localPlaylists", label: tr(.addToOfflinePlaylist))
        let playlistsButton = try XCTUnwrap(playlistsControl, "Offline playlists row missing: \(labels)")
        XCTAssertTrue(playlistsButton.accessibilityActivate())

        let rowControl = await sheet.view.control(identifier: "localPicker.playlist", label: "Offline Set")
        let rowButton = try XCTUnwrap(rowControl, "Offline Set row missing: \(sheet.view.renderedLabels)")
        XCTAssertTrue(rowButton.accessibilityActivate())
        XCTAssertTrue(context.contains(localSong, inLocalPlaylist: playlist.id))

        // Tapping again removes it from the offline playlist.
        XCTAssertTrue(rowButton.accessibilityActivate())
        XCTAssertFalse(context.contains(localSong, inLocalPlaylist: playlist.id))

        // Opened from a playlist drill-down: "Remove from this playlist" is shown and removes membership only.
        _ = context.toggle(localSong, inLocalPlaylist: playlist.id)
        context.activeLocalPlaylistID = playlist.id
        let drillSheet = await host(
            SongActionsSheet(song: localSong), model: model, inNavigation: false, inScene: true, settle: 0.8)
        let removeControl = await drillSheet.view.control(
            identifier: "songActions.removeFromLocalPlaylist", label: tr(.removeFromPlaylist))
        let removeButton = try XCTUnwrap(
            removeControl, "Remove from offline playlist missing: \(drillSheet.view.renderedLabels)")
        XCTAssertTrue(removeButton.accessibilityActivate())
        XCTAssertFalse(context.contains(localSong, inLocalPlaylist: playlist.id))
        XCTAssertEqual(library.songs().count, 1, "removing from playlist preserves the audio file")

        // Remote SMB tracks still hide both YouTube actions and on-device offline playlist actions.
        let smbSong = Song(
            videoId: SmbConfig.idFor(host: "nas.local", share: "Music", path: "Artist/Track.flac"),
            title: "SMB Track",
            artist: "Artist",
            localUri: "smb://nas.local/Music/Artist/Track.flac"
        )
        let smbSheet = await host(
            SongActionsSheet(song: smbSong), model: model, inNavigation: false, inScene: true, settle: 0.8)
        let smbIds = smbSheet.view.renderedIdentifiers
        XCTAssertFalse(smbIds.contains("songActions.localFavorite"))
        XCTAssertFalse(smbIds.contains("songActions.localPlaylists"))
        XCTAssertFalse(smbIds.contains("songActions.like"))
    }

    func testLocalMusicViewPlaylistsTabShowsFavoritesFirstAndRendersListAndGrid() async throws {
        await enableAccessibilityTree()
        let library = makeTestDownloadLibrary(self)
        let songs = try await importTones(2, into: library, test: self)
        let service = FakeDownloadsService(library: library)
        _ = service.localPlaylists.toggleFavorite(songs[0].videoId)
        _ = service.localPlaylists.createPlaylist(title: "Weekend", trackIDs: [songs[1].videoId])
        let (model, _) = makeDownloadsTestModel(self, service: service)

        let view = LocalMusicView(
            title: tr(.localMusic),
            browseId: LocalBrowseID.all,
            songs: songs,
            isDownloads: false,
            showsPlaylists: true
        )
        let host = await host(view, model: model, inScene: true, settle: 0.8)
        let tab = await host.view.control(identifier: "downloads.tab.playlists", label: tr(.playlists))
        let playlistsTab = try XCTUnwrap(tab, "Playlists tab missing: \(host.view.renderedLabels)")
        XCTAssertTrue(playlistsTab.accessibilityActivate())
        await pollOnMain(timeout: 2, step: .milliseconds(50)) {
            host.view.renderedLabels.contains { $0.contains(tr(.localFavorites)) }
        }

        let labels = host.view.renderedLabels
        let favIndex = labels.firstIndex { $0.contains(tr(.localFavorites)) }
        let namedIndex = labels.firstIndex { $0.contains("Weekend") }
        XCTAssertNotNil(favIndex, "Local Favorites missing: \(labels)")
        XCTAssertNotNil(namedIndex, "Named playlist missing: \(labels)")
        if let favIndex, let namedIndex {
            XCTAssertLessThan(favIndex, namedIndex, "Local Favorites must appear first")
        }
        let newButton = await host.view.control(identifier: "downloads.newPlaylist", label: tr(.newPlaylist))
        let unwrappedNew = try XCTUnwrap(newButton, "New playlist button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(unwrappedNew.accessibilityActivate())

        model.settings.localMusicViewType = .grid
        let gridHost = await self.host(view, model: model, colorScheme: .light, settle: 0.6)
        assertDrew(gridHost)
    }

    func testEmptyLocalFavoritesDrillDownOmitsEmptyMoreMenu() async {
        await enableAccessibilityTree()
        let service = FakeDownloadsService(library: makeTestDownloadLibrary(self))
        let (model, _) = makeDownloadsTestModel(self, service: service)

        let emptyFavoritesHost = await host(
            DrillDownHeader(
                drill: LocalMusicState.DrillDown(
                    label: tr(.localFavorites), songs: [], artworkUrl: nil, kind: .favorites,
                    playlistID: LocalPlaylist.favoritesID),
                onBack: {},
                onMore: {},
                playlistActions: DrillDownHeader.PlaylistActions(
                    canEdit: false, hasSongs: false,
                    onPlayNext: {}, onAddToQueue: {}, onRename: {}, onDelete: {}
                )
            ),
            model: model, inNavigation: false, inScene: true, settle: 0.4
        )
        let emptyBack = await emptyFavoritesHost.view.control(identifier: "downloads.drillDown.back", label: tr(.back))
        XCTAssertNotNil(emptyBack)
        XCTAssertFalse(emptyFavoritesHost.view.renderedIdentifiers.contains("downloads.drillDown.more"))
        XCTAssertFalse(emptyFavoritesHost.view.renderedLabels.contains(tr(.more)))
        let emptyMore = await emptyFavoritesHost.view.control(
            identifier: "downloads.drillDown.more", label: tr(.more), timeout: 0.2)
        XCTAssertNil(emptyMore)

        let filledFavoritesHost = await host(
            DrillDownHeader(
                drill: LocalMusicState.DrillDown(
                    label: tr(.localFavorites), songs: [DownloadsFixtures.song("f1", "Liked")],
                    artworkUrl: nil, kind: .favorites, playlistID: LocalPlaylist.favoritesID),
                onBack: {},
                onMore: {},
                playlistActions: DrillDownHeader.PlaylistActions(
                    canEdit: false, hasSongs: true,
                    onPlayNext: {}, onAddToQueue: {}, onRename: {}, onDelete: {}
                )
            ),
            model: model, inNavigation: false, inScene: true, settle: 0.4
        )
        let filledMore = await filledFavoritesHost.view.control(
            identifier: "downloads.drillDown.more", label: tr(.more))
        XCTAssertNotNil(
            filledMore, "filled favorites should show More menu: \(filledFavoritesHost.view.renderedLabels)")

        let emptyNamedHost = await host(
            DrillDownHeader(
                drill: LocalMusicState.DrillDown(
                    label: "Empty Mix", songs: [], artworkUrl: nil, kind: .playlist, playlistID: "mix-empty"),
                onBack: {},
                onMore: {},
                playlistActions: DrillDownHeader.PlaylistActions(
                    canEdit: true, hasSongs: false,
                    onPlayNext: {}, onAddToQueue: {}, onRename: {}, onDelete: {}
                )
            ),
            model: model, inNavigation: false, inScene: true, settle: 0.4
        )
        let emptyNamedMore = await emptyNamedHost.view.control(
            identifier: "downloads.drillDown.more", label: tr(.more))
        XCTAssertNotNil(
            emptyNamedMore, "empty editable named playlist should show More menu: \(emptyNamedHost.view.renderedLabels)"
        )
    }

    func testLiveDownloadsServiceHonorsConfigurableFolderFilterAndEnforcesExportPolicy() async throws {
        let dir = makeTemporaryDirectory(self)
        let storeRoot = dir.appending(path: "Downloads", directoryHint: .isDirectory)
        let store = DownloadStore(root: storeRoot)
        try store.prepare()

        // Seed files in Tracks/ and persist library.json covering normal, segmented, protected,
        // T10-disallowed add-on, and T10-permitted add-on downloads.
        let normalFile = try TestAudio.tone(seconds: 1.0, format: .m4a, in: store.tracksDirectory, name: "Normal")
        let segFile = try TestAudio.tone(seconds: 1.5, format: .m4a, in: store.tracksDirectory, name: "Segmented")
        let privFile = try TestAudio.tone(seconds: 2.0, format: .m4a, in: store.tracksDirectory, name: "Private")
        let blockedFile = try TestAudio.tone(seconds: 2.5, format: .m4a, in: store.tracksDirectory, name: "Blocked")
        let allowedFile = try TestAudio.tone(seconds: 3.0, format: .m4a, in: store.tracksDirectory, name: "Allowed")

        let persisted: [String: Any] = [
            "saved": [
                "norm1": "Tracks/\(normalFile.lastPathComponent)",
                "seg1": "Tracks/\(segFile.lastPathComponent)",
                "priv1": "Tracks/\(privFile.lastPathComponent)",
                "src:addon-blocked::t1": "Tracks/\(blockedFile.lastPathComponent)",
                "src:addon-allowed::t2": "Tracks/\(allowedFile.lastPathComponent)"
            ],
            "records": [
                "norm1": [
                    "videoId": "norm1", "title": "Normal", "artist": "Artist",
                    "path": "Tracks/\(normalFile.lastPathComponent)", "origin": "DOWNLOAD"
                ],
                "seg1": [
                    "videoId": "seg1", "title": "Segmented", "artist": "Artist",
                    "path": "Tracks/\(segFile.lastPathComponent)", "origin": "DOWNLOAD",
                    "isSegmented": true
                ],
                "priv1": [
                    "videoId": "priv1", "title": "Private", "artist": "Artist",
                    "path": "Tracks/\(privFile.lastPathComponent)", "origin": "DOWNLOAD",
                    "isProtected": true
                ],
                "src:addon-blocked::t1": [
                    "videoId": "src:addon-blocked::t1", "title": "Blocked Addon", "artist": "Artist",
                    "path": "Tracks/\(blockedFile.lastPathComponent)", "origin": "DOWNLOAD",
                    "sourceOrigin": "addon", "sourceConfigId": "addon-blocked"
                ],
                "src:addon-allowed::t2": [
                    "videoId": "src:addon-allowed::t2", "title": "Allowed Addon", "artist": "Artist",
                    "path": "Tracks/\(allowedFile.lastPathComponent)", "origin": "DOWNLOAD",
                    "sourceOrigin": "addon", "sourceConfigId": "addon-allowed"
                ]
            ],
            "collections": [:]
        ]
        let libraryData = try JSONSerialization.data(withJSONObject: persisted)
        try libraryData.write(to: storeRoot.appending(path: "library.json"))

        let library = DownloadLibrary(store: store)
        let settings = makeTestSettings()
        var launch = AppLaunchOptions()
        launch.restoresQueue = false
        launch.integratesWithSystem = false
        let suite = "bitchord.downloads.live.tests.\(UUID().uuidString)"
        let model = AppModel(
            settings: settings,
            likeState: LikeState(),
            searchHistory: SearchHistory(defaults: UserDefaults(suiteName: suite)!),
            network: NetworkMonitor(),
            innerTube: InnerTubeClient(),
            audioCache: nil,
            launch: launch,
            downloadLibrary: library
        )
        let engine = model.engine
        addTeardownBlock { @MainActor in engine.shutdown() }

        let registry = SourceRegistry(
            store: nil,
            environment: SourceEnvironment(verifiedLosslessOutput: { true }, dolbyAtmosEnabled: { true }))
        let blockedJSON = """
            {
              "id": "addon-blocked",
              "kind": "ADDON",
              "label": "No Export Addon",
              "baseUrl": "https://blocked.example",
              "enabled": true,
              "addonPolicy": {
                "allowDownloads": false,
                "checkValidLossless": false,
                "bitchordAuth": false,
                "accessDenied": false
              }
            }
            """
        let allowedJSON = """
            {
              "id": "addon-allowed",
              "kind": "ADDON",
              "label": "Permitted Addon",
              "baseUrl": "https://allowed.example",
              "enabled": true,
              "addonPolicy": {
                "allowDownloads": true,
                "checkValidLossless": false,
                "bitchordAuth": false,
                "accessDenied": false
              }
            }
            """
        registry.add(try JSONDecoder().decode(SourceConfig.self, from: Data(blockedJSON.utf8)))
        registry.add(try JSONDecoder().decode(SourceConfig.self, from: Data(allowedJSON.utf8)))

        let live = LiveDownloadsService(model: model, sourceRegistry: registry)

        // Export policy: single-file downloads & permitted add-ons allowed; segmented, protected,
        // and T10 allowDownloads == false add-ons denied.
        XCTAssertTrue(live.exportEligibility(for: Song(videoId: "norm1", title: "Normal", artist: "Artist")).isAllowed)
        XCTAssertEqual(
            live.exportEligibility(for: Song(videoId: "seg1", title: "Segmented", artist: "Artist")),
            FileTransferPolicy.ExportEligibility.denied(.segmented))
        XCTAssertEqual(
            live.exportEligibility(for: Song(videoId: "priv1", title: "Private", artist: "Artist")),
            FileTransferPolicy.ExportEligibility.denied(.protected))
        XCTAssertEqual(
            live.exportEligibility(
                for: Song(
                    videoId: "norm1", title: "Normal", artist: "Artist", privateUploadOwner: "acct-1:p1")),
            FileTransferPolicy.ExportEligibility.denied(.protected))
        XCTAssertEqual(
            live.exportEligibility(
                for: Song(videoId: "src:addon-blocked::t1", title: "Blocked Addon", artist: "Artist")),
            FileTransferPolicy.ExportEligibility.denied(.sourceNotPermitted))
        XCTAssertTrue(
            live.exportEligibility(
                for: Song(videoId: "src:addon-allowed::t2", title: "Allowed Addon", artist: "Artist")
            ).isAllowed)

        // Configurable folder import filter: honors settings.filterNonMusicAudio.
        let importFolder = dir.appending(path: "FolderImport", directoryHint: .isDirectory)
        let recordings = importFolder.appending(path: "Recordings", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
        _ = try TestAudio.tone(seconds: 2.0, format: .m4a, in: importFolder, name: "Short Clip")
        _ = try TestAudio.tone(seconds: 2.5, format: .wav, in: recordings, name: "Voice Note")

        XCTAssertTrue(settings.filterNonMusicAudio, "filter defaults to ON")
        let filteredOutcome = await live.importFiles(at: [importFolder])
        XCTAssertTrue(filteredOutcome.imported.isEmpty)

        settings.filterNonMusicAudio = false
        let unfilteredOutcome = await live.importFiles(at: [importFolder])
        XCTAssertEqual(Set(unfilteredOutcome.imported.map { $0.title }), ["Short Clip", "Voice Note"])
    }

    func testExportedAudioDocumentPreservesEmbeddedTagsAndRejectsIneligibleFile() async throws {
        let dir = makeTemporaryDirectory(self)
        let source = try TestAudio.tone(seconds: 1.5, format: .m4a, in: dir, name: "Tagged")
        let tagged = try XCTUnwrap(
            Mp4Tagger.tag(
                try Data(contentsOf: source),
                title: "Signal",
                artist: "Orbit",
                album: "Telemetry",
                lyrics: "[00:00.50]Hello",
                cover: nil,
                coverIsPng: false
            ))
        try tagged.write(to: source)

        let doc = ExportedAudioDocument(sourceURL: source, suggestedFileName: "Orbit - Signal.m4a")
        XCTAssertEqual(doc.contentType, .mpeg4Audio)
        let wrapper = try doc.makeFileWrapper()
        XCTAssertEqual(wrapper.preferredFilename, "Orbit - Signal.m4a")
        let exportedBytes = try XCTUnwrap(wrapper.regularFileContents)
        XCTAssertEqual(exportedBytes, tagged)

        let written = dir.appending(path: "Orbit - Signal.m4a")
        try exportedBytes.write(to: written)
        let readBack = await EmbeddedTags.read(from: written)
        XCTAssertTrue(readBack.isPlayable)
        XCTAssertEqual(readBack.title, "Signal")
        XCTAssertEqual(readBack.artist, "Orbit")
        XCTAssertEqual(readBack.album, "Telemetry")
        XCTAssertEqual(readBack.lyrics, "[00:00.50]Hello")

        let missingDoc = ExportedAudioDocument(
            sourceURL: dir.appending(path: "Missing.m4a"), suggestedFileName: "Missing.m4a")
        XCTAssertThrowsError(try missingDoc.makeFileWrapper())
        XCTAssertTrue(ExportedAudioDocument.contentType(forExtension: "caf").conforms(to: .audio))
        XCTAssertTrue(ExportedAudioDocument.contentType(forExtension: "txt").conforms(to: .audio))
        XCTAssertEqual(ExportedAudioDocument.contentType(forExtension: ""), .audio)
    }

    func testSongActionsSheetShowsExportToFilesEnabledForEligibleAndUnavailableForDeniedTracks() async throws {
        await enableAccessibilityTree()
        let library = makeTestDownloadLibrary(self)
        let songs = try await importTones(1, into: library, test: self)
        let localSong = try XCTUnwrap(songs.first)
        let service = FakeDownloadsService(library: library)
        let (model, _) = makeDownloadsTestModel(self, service: service)
        let fakeCollections = FakeCollectionsService()
        fakeCollections.downloaded = [localSong.videoId]
        CollectionsStore.install(CollectionsStore(service: fakeCollections, likeState: model.likeState), for: model)

        let allowedSheet = await host(
            SongActionsSheet(song: localSong), model: model, inNavigation: false, inScene: true, settle: 0.8)
        let allowedControl = await allowedSheet.view.control(
            identifier: "songActions.exportToFiles", label: DownloadsText.exportToFiles)
        let allowedButton = try XCTUnwrap(
            allowedControl, "Export to Files row missing: \(allowedSheet.view.renderedLabels)")
        XCTAssertFalse(allowedButton.accessibilityTraits.contains(.notEnabled))

        service.exportEligibilityOverride = { _ in .denied(.sourceNotPermitted) }
        let deniedSheet = await host(
            SongActionsSheet(song: localSong), model: model, inNavigation: false, inScene: true, settle: 0.8)
        let deniedLabels = deniedSheet.view.renderedLabels
        XCTAssertTrue(
            deniedLabels.contains { $0.contains(DownloadsText.exportToFiles) },
            "Export to Files row missing when denied: \(deniedLabels)")
        XCTAssertTrue(
            deniedLabels.contains { $0.contains(DownloadsText.exportUnavailable) },
            "Unavailable status missing when denied: \(deniedLabels)")
        let deniedControl = await deniedSheet.view.control(
            identifier: "songActions.exportToFiles", label: DownloadsText.exportToFiles)
        let deniedButton = try XCTUnwrap(deniedControl)
        XCTAssertTrue(deniedButton.accessibilityTraits.contains(.notEnabled))
    }

    func testSongActionsSheetExportCompletionClosesOnSuccessAndErrorButStaysOpenOnCancel() {
        var notices: [(String, String?)] = []
        var closeCount = 0

        SongActionsSheet.handleExportCompletion(
            .success(URL(fileURLWithPath: "/tmp/Artist - Signal.m4a")),
            notify: { notices.append(($0, $1)) },
            close: { closeCount += 1 }
        )
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices[0].0, DownloadsText.exportedToFiles("Artist - Signal.m4a"))
        XCTAssertEqual(notices[0].1, "checkmark.circle")
        XCTAssertEqual(closeCount, 1)

        notices.removeAll()
        closeCount = 0
        SongActionsSheet.handleExportCompletion(
            .failure(CocoaError(.userCancelled)),
            notify: { notices.append(($0, $1)) },
            close: { closeCount += 1 }
        )
        SongActionsSheet.handleExportCompletion(
            .failure(CancellationError()),
            notify: { notices.append(($0, $1)) },
            close: { closeCount += 1 }
        )
        XCTAssertTrue(notices.isEmpty, "user cancel must not post an error notice")
        XCTAssertEqual(closeCount, 0, "user cancel must keep SongActionsSheet open")

        let ioError = CocoaError(.fileWriteOutOfSpace)
        SongActionsSheet.handleExportCompletion(
            .failure(ioError),
            notify: { notices.append(($0, $1)) },
            close: { closeCount += 1 }
        )
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices[0].0, tr(.exportFailed(ioError.localizedDescription)))
        XCTAssertEqual(notices[0].1, AppSymbol.error)
        XCTAssertEqual(closeCount, 1)
    }
}
