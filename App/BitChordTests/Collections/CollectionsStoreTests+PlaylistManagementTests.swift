import BitChordCore
import Downloads
import InnerTube
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class PlaylistManagementTests: XCTestCase {
    /// PORTING.md "Playlist management" done criterion: create a playlist, add two songs, rename it;
    /// each step shows on the library card, the picker and the open page.
    func testCreatingAddingTwoSongsAndRenamingShowsEverywhere() async throws {
        let (store, service) = makeCollectionsStore()
        service.libraryPage = LibraryPage(
            likedSongs: [], librarySongs: [],
            shelves: [HomeShelf(title: "Albums", items: [CollectionsFixtures.card("MPREb_1", "A")])])
        await store.loadLibrary()

        let first = CollectionsFixtures.song("n1", "First")
        await store.createPlaylist(title: " Road trip ", privacy: .unlisted, songs: [first])
        XCTAssertEqual(service.createdPlaylists.first?.title, "Road trip")
        XCTAssertEqual(service.createdPlaylists.first?.privacy, .unlisted)
        XCTAssertEqual(service.createdPlaylists.first?.videoIds, ["n1"])
        let created = try XCTUnwrap(store.playlists.first)
        XCTAssertEqual(created.browseId, "VLPLnew1")
        XCTAssertNotNil(store.editablePlaylist(created.browseId), "the creator owns it at once")
        // A first playlist: the shelf appears, leading the page.
        XCTAssertEqual(store.library.value?.shelves.first?.title, YTMusicRepository.playlistsShelfTitle)
        XCTAssertEqual(store.library.value?.shelves.first?.items.first?.browseId, "VLPLnew1")

        // Open it, then add two songs (the first is already there and isn't sent again).
        service.songPages["VLPLnew1"] = .init(songs: [first], continuation: nil, owned: true)
        await store.openPage("VLPLnew1", seed: nil, type: .playlist)
        let already = await store.addToPlaylist(created, songs: [first])
        XCTAssertEqual(already, true)
        let result = await store.addToPlaylist(
            created, songs: [CollectionsFixtures.song("n2", "Second"), CollectionsFixtures.song("n3", "Third")])
        XCTAssertEqual(result, false)
        XCTAssertEqual(service.added.last?.videoIds, ["n2", "n3"])
        XCTAssertEqual(store.page("VLPLnew1")?.songs.value?.map(\.videoId), ["n1", "n2", "n3"])
        XCTAssertEqual(
            store.page("VLPLnew1")?.songs.value?.last?.setVideoId, "set-n3", "a new row can be removed at once")

        await store.renamePlaylist(created, to: "Summer")
        XCTAssertEqual(service.renamed.last?.title, "Summer")
        XCTAssertEqual(store.playlists.first?.title, "Summer")
        XCTAssertEqual(store.library.value?.shelves.first?.items.first?.title, "Summer")
        XCTAssertEqual(store.page("VLPLnew1")?.title, "Summer")
    }

    /// Removing a row takes it off the page at once; deleting a playlist takes its card, its picker
    /// row and its page away.
    func testRemovingASongAndDeletingAPlaylist() async throws {
        var closed: [String] = []
        let (store, service) = makeCollectionsStore()
        store.closePages = { closed.append($0) }
        let mine = UserPlaylist(playlistId: "PLmine", title: "Mine", subtitle: "", thumbnailUrl: nil)
        service.playlists = [mine]
        service.owned["VLPLmine"] = true
        service.libraryPage = LibraryPage(
            likedSongs: [], librarySongs: [],
            shelves: [HomeShelf(title: "Playlists", items: [CollectionsFixtures.card("VLPLmine", "Mine")])])
        service.songPages[CollectionsFixtures.playlistId] = .init(
            songs: CollectionsFixtures.playlistSongs, continuation: nil, owned: true)
        await store.loadLibrary()
        await store.loadPlaylists()
        await store.openPage(CollectionsFixtures.playlistId, seed: nil, type: .playlist)
        XCTAssertNotNil(store.editablePlaylist(CollectionsFixtures.playlistId))

        await store.removeFromPlaylist(CollectionsFixtures.playlistId, song: CollectionsFixtures.playlistSongs[1])
        XCTAssertEqual(service.removed.first?.entries, [PlaylistEntryRef(setVideoId: "s2", videoId: "p2")])
        XCTAssertEqual(store.page(CollectionsFixtures.playlistId)?.songs.value?.map(\.videoId), ["p1", "p3"])

        await store.deletePlaylist(mine)
        XCTAssertEqual(service.deleted, ["PLmine"])
        XCTAssertTrue(store.playlists.isEmpty)
        XCTAssertNil(
            store.library.value?.shelves.first { $0.title == "Playlists" },
            "an emptied shelf goes; the create tile stays")
        XCTAssertNil(store.page(CollectionsFixtures.playlistId))
        XCTAssertEqual(closed, [CollectionsFixtures.playlistId])
    }

    /// Adding a suggestion moves it from Suggested into the track list.
    func testAddingASuggestedSongMovesItIntoThePlaylist() async {
        let (store, service) = makeCollectionsStore()
        let suggestion = CollectionsFixtures.song("sg", "Suggested")
        service.songPages[CollectionsFixtures.playlistId] = .init(
            songs: CollectionsFixtures.playlistSongs, continuation: nil, suggested: [suggestion])
        await store.openPage(CollectionsFixtures.playlistId, seed: nil, type: .playlist)
        await store.addSuggestedSong(CollectionsFixtures.playlistId, song: suggestion)
        XCTAssertEqual(service.added.first?.playlistId, "PLmine")
        XCTAssertTrue(store.page(CollectionsFixtures.playlistId)?.suggestedSongs.isEmpty ?? false)
        XCTAssertEqual(store.page(CollectionsFixtures.playlistId)?.songs.value?.last?.videoId, "sg")
    }

    /// Only a playlist confirmed as the account's own is editable; a saved stranger's is not.
    func testOnlyTheAccountsOwnPlaylistsAreEditable() async {
        let (store, service) = makeCollectionsStore()
        service.playlists = [UserPlaylist(playlistId: "PLtheirs", title: "Theirs", subtitle: "", thumbnailUrl: nil)]
        service.owned["VLPLtheirs"] = false
        await store.loadPlaylists()
        XCTAssertNil(store.editablePlaylist("VLPLtheirs"), "unknown is not yes")
        await store.resolvePlaylistOwnership("VLPLtheirs")
        XCTAssertNil(store.editablePlaylist("VLPLtheirs"))
        XCTAssertEqual(store.playlistOwned["VLPLtheirs"], false)
        await store.resolvePlaylistOwnership("VLPLnotInLibrary")
        XCTAssertFalse(service.calls.contains("owned:VLPLnotInLibrary"))
    }

    /// The playlists and who made them belong to the listener they were fetched for: after a switch,
    /// the last listener's playlist is neither editable nor listed, and its ownership is asked again.
    func testAnotherListenersPlaylistsAreNotEditableAfterASwitch() async {
        let (store, service) = makeCollectionsStore()
        service.playlists = [UserPlaylist(playlistId: "PLmine", title: "Mine", subtitle: "", thumbnailUrl: nil)]
        service.owned["VLPLmine"] = true
        await store.loadPlaylists()
        await store.resolvePlaylistOwnership("VLPLmine")
        XCTAssertNotNil(store.editablePlaylist("VLPLmine"))

        service.listenerKey = "listener-2"
        XCTAssertNil(store.editablePlaylist("VLPLmine"), "listener 1's verdict is not listener 2's")
        service.playlists = [UserPlaylist(playlistId: "PLtheirs", title: "Theirs", subtitle: "", thumbnailUrl: nil)]
        await store.loadPlaylistsIfNeeded()
        XCTAssertEqual(store.playlists.map(\.playlistId), ["PLtheirs"], "listener 1's list is not kept as listener 2's")

        service.playlists.append(UserPlaylist(playlistId: "PLmine", title: "Mine", subtitle: "", thumbnailUrl: nil))
        service.owned["VLPLmine"] = false
        await store.loadPlaylists()
        await store.resolvePlaylistOwnership("VLPLmine")
        XCTAssertEqual(service.calls.filter { $0 == "owned:VLPLmine" }.count, 2, "asked again for the new listener")
        XCTAssertNil(store.editablePlaylist("VLPLmine"))
    }

    /// A → B → A while A's first load is still out: that older answer must not replace the newer
    /// load's playlists once it finally arrives.
    func testAnOlderPlaylistLoadDoesNotOverwriteANewerOneAfterSwitchingBack() async {
        let (store, service) = makeCollectionsStore()
        func playlist(_ id: String) -> UserPlaylist {
            UserPlaylist(playlistId: id, title: id, subtitle: "", thumbnailUrl: nil)
        }

        service.playlists = [playlist("PLold")]
        service.holdNextPlaylists = true
        let entered = expectation(description: "A's first load is out")
        service.playlistsEntered = entered
        let first = Task { await store.loadPlaylists() }
        await fulfillment(of: [entered], timeout: 5)
        defer { service.releasePlaylists() }

        service.listenerKey = "listener-2"
        service.playlists = [playlist("PLb")]
        await store.loadPlaylists()
        service.listenerKey = "listener-1"
        service.playlists = [playlist("PLnew")]
        await store.loadPlaylists()
        XCTAssertEqual(store.playlists.map(\.playlistId), ["PLnew"])

        service.releasePlaylists()
        await first.value
        XCTAssertEqual(store.playlists.map(\.playlistId), ["PLnew"], "the older load's answer is dropped")
    }

    /// Pinning is on the device only, in pin order, and refused past five rather than evicting.
    func testPinningIsCappedAtFive() {
        let settings = makeTestSettings()
        for index in 1...5 { XCTAssertTrue(settings.togglePinnedPlaylist("VL\(index)")) }
        XCTAssertFalse(settings.togglePinnedPlaylist("VL6"))
        XCTAssertEqual(settings.pinnedPlaylists, ["VL1", "VL2", "VL3", "VL4", "VL5"])
        XCTAssertFalse(settings.togglePinnedPlaylist("VL1"))
        XCTAssertEqual(settings.pinnedPlaylists.first, "VL2")
    }

    func testThePickerRendersTheListAndTheForm() async {
        let service = FakeCollectionsService()
        service.playlists = [UserPlaylist(playlistId: "PL1", title: "One", subtitle: "3 songs", thumbnailUrl: nil)]
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let picker = await host(
            PlaylistPickerSheet(songs: [CollectionsFixtures.song("x", "X")]), model: model, inNavigation: false)
        XCTAssertEqual(store.playlists.count, 1)
        XCTAssertGreaterThan(picker.view.bounds.height, 0)
        let form = await self.host(
            PlaylistPickerSheet(songs: []), model: model, colorScheme: .light, inNavigation: false)
        XCTAssertGreaterThan(form.view.bounds.height, 0)
    }

    // MARK: - Reorder playlist order (T25)

    func testOnlyOwnedFullyLoadedPlaylistsWithSetVideoIdsCanReorder() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        let mine = UserPlaylist(playlistId: "PLmine", title: "Mine", subtitle: "", thumbnailUrl: nil)
        let theirs = UserPlaylist(playlistId: "PLtheirs", title: "Theirs", subtitle: "", thumbnailUrl: nil)
        service.playlists = [mine, theirs]
        service.owned["VLPLmine"] = true
        service.owned["VLPLtheirs"] = false

        // Unowned playlist cannot reorder (and Sort/More menus omit Edit order).
        service.songPages["VLPLtheirs"] = .init(
            songs: CollectionsFixtures.playlistSongs, continuation: nil, owned: false)
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        await store.loadPlaylists()
        await store.openPage("VLPLtheirs", seed: nil, type: .playlist)
        XCTAssertFalse(store.canBeginPlaylistReorder("VLPLtheirs"))
        XCTAssertFalse(store.beginPlaylistReorder("VLPLtheirs"))

        let unownedSortHost = await host(
            SongSortPanel(
                selected: .default,
                showEditOrder: store.isOwnedPlaylist("VLPLtheirs"),
                editOrderEnabled: store.canBeginPlaylistReorder("VLPLtheirs"),
                onSelect: { _ in },
                onFlipDate: {},
                onEditOrder: { store.beginPlaylistReorder("VLPLtheirs") }
            ),
            model: model, inNavigation: false, inScene: true, settle: 0.4)
        XCTAssertTrue(
            unownedSortHost.view.accessibleControls(identifier: "detail.editOrder", label: tr(.editOrder)).isEmpty)

        // Album cannot reorder even if songs carry setVideoIds.
        service.songPages[CollectionsFixtures.albumId] = CollectionsFixtures.albumPage
        await store.openPage(CollectionsFixtures.albumId, seed: nil, type: .album)
        XCTAssertFalse(store.canBeginPlaylistReorder(CollectionsFixtures.albumId))

        // Owned playlist with missing setVideoId cannot reorder.
        service.songPages["VLPLnoset"] = .init(
            songs: [CollectionsFixtures.song("x1", "One", setVideoId: "s1"), CollectionsFixtures.song("x2", "Two")],
            continuation: nil, owned: true)
        await store.openPage("VLPLnoset", seed: nil, type: .playlist)
        XCTAssertFalse(store.canBeginPlaylistReorder("VLPLnoset"))

        // Owned playlist with failed continuation cannot reorder until all pages load.
        service.songPages["VLPLpartial"] = .init(
            songs: [
                CollectionsFixtures.song("p1", "One", setVideoId: "s1"),
                CollectionsFixtures.song("p2", "Two", setVideoId: "s2")
            ],
            continuation: "t1", owned: true)
        service.continuationFailures["t1"] = 1
        await store.openPage("VLPLpartial", seed: nil, type: .playlist)
        XCTAssertFalse(store.areAllPlaylistPagesLoaded("VLPLpartial"))
        XCTAssertFalse(store.canBeginPlaylistReorder("VLPLpartial"))

        // Fully loaded owned playlist offers Edit order in SortMenus and BrowseActionsSheet.
        service.songPages["VLPLmine"] = .init(songs: CollectionsFixtures.playlistSongs, continuation: nil, owned: true)
        await store.openPage("VLPLmine", seed: nil, type: .playlist)
        XCTAssertTrue(store.canBeginPlaylistReorder("VLPLmine"))

        let ownedSortHost = await host(
            SongSortPanel(
                selected: .default,
                showEditOrder: store.isOwnedPlaylist("VLPLmine"),
                editOrderEnabled: store.canBeginPlaylistReorder("VLPLmine"),
                onSelect: { _ in },
                onFlipDate: {},
                onEditOrder: { store.beginPlaylistReorder("VLPLmine") }
            ),
            model: model, inNavigation: false, inScene: true, settle: 0.4)
        let editOrderControl = await ownedSortHost.view.control(identifier: "detail.editOrder", label: tr(.editOrder))
        XCTAssertNotNil(editOrderControl)

        // BrowseActionsSheet opened from the owned playlist page also exposes Edit order and enters reorder mode.
        store.pageMenuContext = ("VLPLmine", CollectionsFixtures.playlistSongs)
        let ownedSheetHost = await host(
            BrowseActionsSheet(
                item: BrowseItem(
                    browseId: "VLPLmine", title: "Mine", subtitle: "", thumbnailUrl: nil, type: .playlist)
            ),
            model: model, inNavigation: false, inScene: true, settle: 0.4)
        let sheetEditControl = await ownedSheetHost.view.control(
            identifier: "browseActions.editOrder", label: tr(.editOrder))
        let sheetEditButton = try XCTUnwrap(sheetEditControl)
        XCTAssertTrue(sheetEditButton.accessibilityActivate())
        XCTAssertTrue(store.isReordering("VLPLmine"))
        store.cancelPlaylistReorder("VLPLmine")
    }

    func testMultiPagePlaylistWithDuplicatesReordersSeparatelyFromDisplaySortAndConfirmsOnRefetch() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.playlists = [UserPlaylist(playlistId: "PLdup", title: "Dupes", subtitle: "", thumbnailUrl: nil)]
        service.owned["VLPLdup"] = true
        service.songPages["VLPLdup"] = .init(
            songs: [
                CollectionsFixtures.song("dup", "Zebra", setVideoId: "s1"),
                CollectionsFixtures.song("v2", "apple", setVideoId: "s2")
            ],
            continuation: "p2",
            owned: true
        )
        service.continuations["p2"] = .init(
            songs: [
                CollectionsFixtures.song("dup", "Zebra", setVideoId: "s3"),
                CollectionsFixtures.song("v3", "Mango", setVideoId: "s4")
            ],
            continuation: nil
        )

        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        model.settings.setDetailSongSort(.titleAsc, for: "VLPLdup")
        let screenHost = await host(
            AlbumPlaylistScreen(browseId: "VLPLdup", seed: nil), model: model, inScene: true, settle: 0.5)

        // All 4 rows including duplicate videoId ("dup") with distinct setVideoIds loaded.
        XCTAssertEqual(store.page("VLPLdup")?.songs.value?.compactMap(\.setVideoId), ["s1", "s2", "s3", "s4"])
        XCTAssertTrue(store.canBeginPlaylistReorder("VLPLdup"))

        // Reorder mode edits canonical server order regardless of display SongSort (.titleAsc).
        XCTAssertTrue(store.beginPlaylistReorder("VLPLdup"))
        XCTAssertEqual(
            store.reorderSession(for: "VLPLdup")?.draftSongs.compactMap(\.setVideoId),
            ["s1", "s2", "s3", "s4"])
        XCTAssertEqual(model.settings.detailSongSort(for: "VLPLdup"), .titleAsc)

        // Save starts disabled when unchanged.
        let foundSaveDisabled = await screenHost.view.control(identifier: "detail.reorderSave", label: tr(.save))
        let saveDisabled = try XCTUnwrap(foundSaveDisabled)
        XCTAssertTrue(saveDisabled.accessibilityTraits.contains(.notEnabled))

        // Move first duplicate ("s1") to the end -> desired: ["s2", "s3", "s4", "s1"] (1 move to end).
        store.movePlaylistReorderRow("VLPLdup", from: IndexSet(integer: 0), to: 4)
        await waitUntil("reorder save becomes enabled") {
            let control = screenHost.view.accessibleControls(identifier: "detail.reorderSave", label: tr(.save)).first
            return control?.accessibilityTraits.contains(.notEnabled) == false
        }
        let foundSaveEnabled = await screenHost.view.control(identifier: "detail.reorderSave", label: tr(.save))
        let saveEnabled = try XCTUnwrap(foundSaveEnabled)
        XCTAssertFalse(saveEnabled.accessibilityTraits.contains(.notEnabled))
        XCTAssertTrue(saveEnabled.accessibilityActivate())

        await waitUntil("reorder save finishes") {
            !store.isReordering("VLPLdup")
                && store.page("VLPLdup")?.songs.value?.compactMap(\.setVideoId) == ["s2", "s3", "s4", "s1"]
        }
        XCTAssertEqual(service.moved.count, 1)
        XCTAssertEqual(service.moved.first?.setVideoId, "s1")
        XCTAssertNil(service.moved.first?.beforeSetVideoId)
        XCTAssertEqual(model.settings.detailSongSort(for: "VLPLdup"), .titleAsc, "display sort stays separate")

        // Refetch multi-page list from server and confirm canonical order + duplicates survived.
        await store.openPage("VLPLdup", seed: nil, type: .playlist)
        XCTAssertEqual(store.page("VLPLdup")?.songs.value?.compactMap(\.setVideoId), ["s2", "s3", "s4", "s1"])
        XCTAssertEqual(store.page("VLPLdup")?.songs.value?.filter { $0.videoId == "dup" }.count, 2)
    }

    func testSaveIsDisabledWhenOwnerOrRevisionChangesDuringEditing() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.playlists = [UserPlaylist(playlistId: "PLmine", title: "Mine", subtitle: "", thumbnailUrl: nil)]
        service.owned["VLPLmine"] = true
        service.songPages["VLPLmine"] = .init(
            songs: CollectionsFixtures.playlistSongs, continuation: nil, owned: true)

        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let screenHost = await host(
            AlbumPlaylistScreen(browseId: "VLPLmine", seed: nil), model: model, inScene: true, settle: 0.4)

        XCTAssertTrue(store.beginPlaylistReorder("VLPLmine"))
        store.movePlaylistReorderRow("VLPLmine", from: IndexSet(integer: 0), to: 3)
        XCTAssertTrue(store.canSavePlaylistReorder("VLPLmine"))

        // Owner changes mid-edit (e.g. account/profile switch).
        service.listenerKey = "listener-2"
        await store.loadPlaylistsIfNeeded()
        XCTAssertFalse(store.canSavePlaylistReorder("VLPLmine"))
        XCTAssertTrue(store.isReorderSessionStale("VLPLmine"))
        let foundStaleSave = await screenHost.view.control(identifier: "detail.reorderSave", label: tr(.save))
        let staleSave = try XCTUnwrap(foundStaleSave)
        XCTAssertTrue(staleSave.accessibilityTraits.contains(.notEnabled))
        let didSaveAfterSwitch = await store.savePlaylistReorder("VLPLmine")
        XCTAssertFalse(didSaveAfterSwitch)
        XCTAssertTrue(service.moved.isEmpty)

        // Restore listener and start fresh edit; then mutate playlist revision mid-edit.
        service.listenerKey = "listener-1"
        await store.openPage("VLPLmine", seed: nil, type: .playlist)
        XCTAssertTrue(store.beginPlaylistReorder("VLPLmine"))
        store.movePlaylistReorderRow("VLPLmine", from: IndexSet(integer: 0), to: 3)
        XCTAssertTrue(store.canSavePlaylistReorder("VLPLmine"))

        await store.removeFromPlaylist("VLPLmine", song: CollectionsFixtures.playlistSongs[1])
        XCTAssertFalse(store.canSavePlaylistReorder("VLPLmine"))
        XCTAssertTrue(store.isReorderSessionStale("VLPLmine"))
        let didSaveAfterRevision = await store.savePlaylistReorder("VLPLmine")
        XCTAssertFalse(didSaveAfterRevision)
        XCTAssertTrue(service.moved.isEmpty)
    }

    func testPartialFailureMidSequenceRefetchesAuthoritativeServerOrderAndSurfacesError() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.playlists = [
            UserPlaylist(playlistId: "PLpartialFail", title: "Partial", subtitle: "", thumbnailUrl: nil)
        ]
        service.owned["VLPLpartialFail"] = true
        service.songPages["VLPLpartialFail"] = .init(
            songs: [
                CollectionsFixtures.song("dup", "Dup A", setVideoId: "s1"),
                CollectionsFixtures.song("v2", "Two", setVideoId: "s2")
            ],
            continuation: "page2",
            owned: true
        )
        service.continuations["page2"] = .init(
            songs: [
                CollectionsFixtures.song("dup", "Dup B", setVideoId: "s3"),
                CollectionsFixtures.song("v3", "Three", setVideoId: "s4")
            ],
            continuation: nil
        )
        service.failMoveAtAttempt = 2

        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        var notices: [String] = []
        store.notify = { message, _ in notices.append(message) }

        let screenHost = await host(
            AlbumPlaylistScreen(browseId: "VLPLpartialFail", seed: nil), model: model, inScene: true, settle: 0.4)

        XCTAssertTrue(store.beginPlaylistReorder("VLPLpartialFail"))
        // Reverse order: ["s4", "s3", "s2", "s1"] takes 3 moves; move 1 succeeds and move 2 fails.
        store.movePlaylistReorderRow("VLPLpartialFail", from: IndexSet(integer: 3), to: 0)
        store.movePlaylistReorderRow("VLPLpartialFail", from: IndexSet(integer: 3), to: 1)
        store.movePlaylistReorderRow("VLPLpartialFail", from: IndexSet(integer: 3), to: 2)
        let desired = ["s4", "s3", "s2", "s1"]
        let planned = PlaylistMoves.plan(original: ["s1", "s2", "s3", "s4"], desired: desired)
        XCTAssertEqual(planned.count, 3)

        let foundSaveButton = await screenHost.view.control(identifier: "detail.reorderSave", label: tr(.save))
        let saveButton = try XCTUnwrap(foundSaveButton)
        XCTAssertTrue(saveButton.accessibilityActivate())

        await waitUntil("partial save refetches authoritative server order and surfaces error") {
            !notices.isEmpty && store.reorderSession(for: "VLPLpartialFail")?.isSaving == false
        }

        // Only move 1 was committed on server; move 2 failed; refetch read back post-move-1 state.
        XCTAssertEqual(service.moved.count, 1)
        let expectedPostMoveOne = ["s2", "s3", "s4", "s1"] // first back-to-front move puts "s1" at end
        XCTAssertEqual(store.page("VLPLpartialFail")?.songs.value?.compactMap(\.setVideoId), expectedPostMoveOne)
        XCTAssertEqual(
            store.reorderSession(for: "VLPLpartialFail")?.draftSongs.compactMap(\.setVideoId),
            expectedPostMoveOne)
        XCTAssertFalse(store.canSavePlaylistReorder("VLPLpartialFail"))
        XCTAssertNotNil(store.reorderSession(for: "VLPLpartialFail")?.errorMessage)
        await waitUntil("error banner renders") {
            screenHost.view.renderedLabels.contains(notices[0])
        }
    }

    func testReorderBannerShowsErrorMessageWhenMoveAndRefetchBothFail() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.playlists = [
            UserPlaylist(playlistId: "PLbothFail", title: "Both Fail", subtitle: "", thumbnailUrl: nil)
        ]
        service.owned["VLPLbothFail"] = true
        service.songPages["VLPLbothFail"] = .init(
            songs: CollectionsFixtures.playlistSongs, continuation: nil, owned: true)

        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let screenHost = await host(
            AlbumPlaylistScreen(browseId: "VLPLbothFail", seed: nil), model: model, inScene: true, settle: 0.4)

        XCTAssertTrue(store.beginPlaylistReorder("VLPLbothFail"))
        store.movePlaylistReorderRow("VLPLbothFail", from: IndexSet(integer: 0), to: 3)

        // Make both the move mutation and the fallback authoritative refetch fail.
        service.failWrites = true
        service.songPages.removeValue(forKey: "VLPLbothFail")

        let foundSaveButton = await screenHost.view.control(identifier: "detail.reorderSave", label: tr(.save))
        let saveButton = try XCTUnwrap(foundSaveButton)
        XCTAssertTrue(saveButton.accessibilityActivate())

        await waitUntil("reorder save surfaces move error despite refetch failure") {
            let session = store.reorderSession(for: "VLPLbothFail")
            return session?.isSaving == false && session?.refetchFailed == true
        }

        let expectedError = FakeCollectionsService.Failure().localizedDescription
        XCTAssertEqual(store.reorderSession(for: "VLPLbothFail")?.errorMessage, expectedError)
        await waitUntil("banner shows real move error rather than generic playlistOrderChanged") {
            screenHost.view.renderedLabels.contains(expectedError)
        }
        XCTAssertFalse(screenHost.view.renderedLabels.contains(tr(.playlistOrderChanged)))
    }
}

@MainActor
final class MultiPlaylistAddTests: XCTestCase {
    func playlist(_ id: String, _ title: String) -> UserPlaylist {
        UserPlaylist(playlistId: id, title: title, subtitle: "", thumbnailUrl: nil)
    }

    /// PORTING.md "Playlist management" done criterion: one tap adds a song to every ticked
    /// playlist. Three ticked rows — one already has it, one refuses — go out one at a time, in the
    /// picker's order, and the duplicate is never sent.
    func testABatchAddsToEachTickedPlaylistInOrderSkippingADuplicate() async throws {
        let service = FakeCollectionsService()
        let (store, _) = makeCollectionsStore(service)
        let song = CollectionsFixtures.song("x", "X")
        let hasIt = playlist("PLhas", "Has it")
        let open = playlist("PLopen", "Open")
        let refuses = playlist("PLrefuses", "Refuses")
        service.allSongsById[hasIt.browseId] = [song]
        service.addFailures = [refuses.playlistId]

        let summary = await store.addToPlaylists([hasIt, open, refuses], songs: [song])
        let result = try XCTUnwrap(summary)

        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.alreadyThere, 1)
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(
            service.calls.filter { $0.hasPrefix("add:") }, ["add:PLopen", "add:PLrefuses"],
            "in the order they were ticked, and the playlist that already has the song is never sent")
        XCTAssertEqual(service.added.map { $0.playlistId }, ["PLopen"])
    }

    /// The batch leaves one notice, naming the outcome that matters most: what went in, else that
    /// it was all there already, else that it didn't work (MainActivity's `onAdd`).
    func testTheBatchNoticeSaysWhatHappenedToTheMostPlaylists() {
        XCTAssertEqual(PlaylistBatchNotice.text(added: 2, alreadyThere: 0, failed: 1), "Added to 2 playlists")
        XCTAssertEqual(PlaylistBatchNotice.text(added: 1, alreadyThere: 1, failed: 1), "Added to playlist")
        XCTAssertEqual(PlaylistBatchNotice.text(added: 0, alreadyThere: 2, failed: 0), "Already in playlist")
        XCTAssertEqual(PlaylistBatchNotice.text(added: 0, alreadyThere: 1, failed: 1), "Failed")
        XCTAssertEqual(PlaylistBatchNotice.text(added: 0, alreadyThere: 0, failed: 3), "Failed")
    }

    /// The sheet's button counts the ticks and stays off until there is one; the ticks are the
    /// rows' ids, so a refreshed list keeps them.
    func testThePickerButtonCountsTheTicksAndIsOffUntilOneIsTicked() {
        var selection = PlaylistPickerSelection()
        XCTAssertEqual(selection.buttonTitle, "Add to playlist")
        XCTAssertTrue(selection.isEmpty, "nothing ticked: the button is disabled")

        selection.toggle("PL1")
        selection.toggle("PL2")
        XCTAssertEqual(selection.buttonTitle, "Add to 2 playlists")
        XCTAssertFalse(selection.isEmpty)
        XCTAssertEqual(
            selection.picked(from: [playlist("PL2", "Two"), playlist("PL1", "One")]).map(\.playlistId),
            ["PL2", "PL1"], "the list's order, not the ticks'")

        selection.toggle("PL1")
        XCTAssertEqual(selection.buttonTitle, "Add to 1 playlist")
        selection.toggle("PL2")
        XCTAssertEqual(selection.buttonTitle, "Add to playlist")
        XCTAssertTrue(selection.isEmpty)
    }

    /// A row toggles its tick in place: the sheet stays up, and only the button closes it.
    func testTappingAPlaylistRowTicksItWithoutClosingTheSheet() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.playlists = [playlist("PL1", "One"), playlist("PL2", "Two")]
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        let songs = [CollectionsFixtures.song("x", "X")]
        model.router.present(.playlistPicker(songs))
        let host = await host(
            PlaylistPickerSheet(songs: songs), model: model, inNavigation: false,
            inScene: true, settle: 0.8)
        let screen = { host.view.renderedLabels }

        let buttonControl = await host.view.control(identifier: "picker.add", label: "Add to playlist")
        let button = try XCTUnwrap(buttonControl, "the button is not on screen: \(screen())")
        XCTAssertTrue(button.accessibilityTraits.contains(.notEnabled), "nothing is ticked: the button is off")

        let rowControl = await host.view.control(identifier: "picker.playlist", label: "One")
        let row = try XCTUnwrap(rowControl, "the row is not on screen: \(screen())")
        XCTAssertTrue(row.accessibilityActivate(), "the row took no tap")
        let tickedControl = await host.view.control(identifier: "picker.playlist", label: "One")
        let ticked = try XCTUnwrap(tickedControl, "the row left the screen: \(screen())")
        XCTAssertTrue(ticked.accessibilityTraits.contains(.selected), "the row shows its tick: \(screen())")
        XCTAssertNotNil(model.router.sheet, "a tick is not a choice: the sheet has to stay up")

        let countedControl = await host.view.control(identifier: "picker.add", label: "Add to 1 playlist")
        let add = try XCTUnwrap(countedControl, "the button does not count the tick: \(screen())")
        XCTAssertFalse(add.accessibilityTraits.contains(.notEnabled), "one is ticked: the button is on")
        XCTAssertTrue(add.accessibilityActivate(), "the button took no tap")
        await waitUntil("the button closes the sheet") { model.router.sheet == nil }
        XCTAssertNil(model.router.sheet, "the button is what closes the sheet")
    }
}

extension UIView {
    /// The controls under this view that speak `label` and carry `identifier` — what a tap from a
    /// VoiceOver user lands on, never a plain view — then those that only speak the one or only
    /// carry the other. The sheet's heading reads "Add to playlist" too, so a match is a button.
    func accessibleControls(identifier: String, label: String) -> [NSObject] {
        var both: [NSObject] = []
        var named: [NSObject] = []
        var identified: [NSObject] = []
        func walk(_ element: Any) {
            if let object = element as? NSObject {
                let isButton = object.accessibilityTraits.contains(.button)
                if !(object is UIView) {
                    let name = object.accessibilityLabel
                    let id = (object as? UIAccessibilityIdentification)?.accessibilityIdentifier
                    let speaks = name == label || name?.hasPrefix(label + ",") == true
                    if isButton && speaks && id == identifier {
                        both.append(object)
                    } else if isButton && speaks {
                        named.append(object)
                    } else if id == identifier {
                        identified.append(object)
                    }
                }
                for child in object.accessibilityElements ?? [] { walk(child) }
            }
            if let view = element as? UIView {
                for child in view.subviews { walk(child) }
            }
        }
        walk(self)
        return both + named + identified
    }

    /// The first accessibility element whose label contains `text`, for a row that is tapped
    /// rather than a button.
    func element(labelContaining text: String) -> NSObject? {
        func walk(_ element: Any) -> NSObject? {
            if let object = element as? NSObject {
                if !(object is UIView), let label = object.accessibilityLabel, label.contains(text) { return object }
                for child in object.accessibilityElements ?? [] { if let found = walk(child) { return found } }
            }
            if let view = element as? UIView {
                for child in view.subviews { if let found = walk(child) { return found } }
            }
            return nil
        }
        return walk(self)
    }

    /// Waits for SwiftUI's accessibility tree — it builds it after the first layout, and rebuilds
    /// it after a state change — then returns the first control for `identifier`/`label`.
    func control(identifier: String, label: String, timeout: TimeInterval = 5) async -> NSObject? {
        _ = await pollOnMain(timeout: timeout, step: .milliseconds(50)) {
            !self.accessibleControls(identifier: identifier, label: label).isEmpty
        }
        return accessibleControls(identifier: identifier, label: label).first
    }
}
