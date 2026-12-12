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
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let found = accessibleControls(identifier: identifier, label: label).first { return found }
            try? await Task.sleep(for: .milliseconds(50))
        } while Date() < deadline
        return nil
    }
}
