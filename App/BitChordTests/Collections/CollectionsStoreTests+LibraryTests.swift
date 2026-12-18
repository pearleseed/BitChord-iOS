import BitChordCore
import Downloads
import InnerTube
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class LibraryTests: XCTestCase {
    func libraryPage() -> LibraryPage {
        LibraryPage(
            likedSongs: [CollectionsFixtures.song("liked1", "Liked")],
            librarySongs: [],
            shelves: [
                HomeShelf(
                    title: "Playlists",
                    items: [
                        CollectionsFixtures.card("VLLM", "Liked Music"), CollectionsFixtures.card("VLPLmine", "Mine")
                    ]),
                HomeShelf(title: "Albums", items: [CollectionsFixtures.card("MPREb_1", "Discovery")]),
                HomeShelf(title: "Subscriptions", items: [CollectionsFixtures.card("UCartist", "Daft Punk")])
            ],
            likedContinuation: "liked-more"
        )
    }

    /// PORTING.md "Library": the signed-in library's shelves, Liked Music among the playlists, and
    /// the rest of Liked Music synced into the ratings behind it.
    func testASignedInListenerSeesTheirShelvesWithLikedMusicAsAPlaylist() async throws {
        let (store, service) = makeCollectionsStore()
        service.libraryPage = libraryPage()
        await store.loadLibraryIfNeeded()
        let page = try XCTUnwrap(store.library.value)
        XCTAssertEqual(page.shelves.map(\.title), ["Playlists", "Albums", "Subscriptions"])
        // YouTube lists Liked Music among the playlist cards; the Library opens it as a playlist.
        let liked = try XCTUnwrap(page.shelves[0].items.first { $0.title == "Liked Music" })
        XCTAssertEqual(liked.shelfBrowseItem?.type, .playlist)
        XCTAssertNil(page.likedContinuation, "the continuation is consumed, never kept as page state")
        await waitUntil("liked continuation synced") { service.calls.contains("syncLiked:liked-more") }
        XCTAssertTrue(service.calls.contains("syncLiked:liked-more"))

        // Shown again with nothing changed: no second fetch.
        await store.loadLibraryIfNeeded()
        XCTAssertEqual(service.calls.filter { $0 == "library" }.count, 1)
    }

    /// Signed out, nothing is fetched: the page shows the sign-in prompt instead.
    func testSignedOutTheLibraryIsNotFetched() async {
        let service = FakeCollectionsService()
        service.isSignedIn = false
        let (store, _) = makeCollectionsStore(service)
        await store.loadLibraryIfNeeded()
        XCTAssertTrue(store.library.isLoading)
        XCTAssertFalse(service.calls.contains("library"))
    }

    /// A write marks the library stale; the next visit fetches it again. A different listener's
    /// library is never shown to the next.
    func testAStaleOrSomeoneElsesLibraryIsFetchedAgain() async {
        let (store, service) = makeCollectionsStore()
        service.libraryPage = libraryPage()
        await store.loadLibraryIfNeeded()
        store.libraryStale = true
        await store.libraryShown()
        XCTAssertEqual(service.calls.filter { $0 == "library" }.count, 2)
        XCTAssertFalse(store.libraryStale)

        service.listenerKey = "listener-2"
        await store.loadLibraryIfNeeded()
        XCTAssertEqual(service.calls.filter { $0 == "library" }.count, 3)
    }

    /// A → B → A paints A's page from the snapshot while A's second fetch is still
    /// open, and the snapshot is never seeded from B — the identity guard stays the owner of
    /// whose data is whose.
    func testSwitchingBackPaintsFromTheSnapshotWhileTheRefreshRuns() async throws {
        let (store, service) = makeCollectionsStore()
        service.libraryPage = libraryPage()
        await store.loadLibraryIfNeeded()
        XCTAssertEqual(service.calls.filter { $0 == "library" }.count, 1)

        // A → B: A's page is snapshotted on the way out; B fetches its own.
        service.listenerKey = "listener-2"
        service.libraryPage = LibraryPage(
            likedSongs: [], librarySongs: [],
            shelves: [
                HomeShelf(title: "B's shelf", items: [CollectionsFixtures.card("Bcard", "B only")])
            ])
        await store.loadLibraryIfNeeded()
        XCTAssertEqual(service.calls.filter { $0 == "library" }.count, 2)
        XCTAssertEqual(store.library.value?.shelves.map(\.title), ["B's shelf"])

        // B → A with A's second fetch held open: the snapshot paints before it returns.
        service.listenerKey = "listener-1"
        service.libraryPage = libraryPage()
        service.holdLibrary = true
        let entered = expectation(description: "A's refresh fetch entered")
        service.libraryEntered = entered
        let switchBack = Task { await store.loadLibraryIfNeeded() }
        await fulfillment(of: [entered], timeout: 5)
        // A failed assertion still lets the held fetch finish, so the fake is never left suspended.
        defer { service.releaseLibrary() }

        let painted = try XCTUnwrap(store.library.value, "A's page is up from the snapshot")
        XCTAssertEqual(
            painted.shelves.map(\.title), ["Playlists", "Albums", "Subscriptions"],
            "A's snapshot holds A's data, never B's")
        XCTAssertEqual(service.calls.filter { $0 == "library" }.count, 3)

        // Distinct refresh data: the assertions below only pass if the fetch behind the snapshot
        // is applied, not dropped (e.g. by a regressed listener-identity guard).
        service.libraryPage = LibraryPage(
            likedSongs: [], librarySongs: [],
            shelves: [
                HomeShelf(title: "Refreshed Albums", items: [CollectionsFixtures.card("MPREb_2", "Homework")])
            ])
        service.releaseLibrary()
        await switchBack.value
        XCTAssertEqual(
            service.calls.filter { $0 == "library" }.count, 3, "one refresh behind the snapshot, no extra fetch")
        XCTAssertEqual(
            store.library.value?.shelves.map(\.title), ["Refreshed Albums"],
            "the refresh that ran behind the snapshot was applied")
    }

    /// Back to A while B's first fetch is still out. The page on screen is B's spinner,
    /// not A's, so A's snapshot paints at once instead of a second spinner.
    func testSwitchingBackWhileTheOtherListenersFetchIsOutStillPaintsTheSnapshot() async throws {
        let (store, service) = makeCollectionsStore()
        service.libraryPage = libraryPage()
        await store.loadLibraryIfNeeded() // A

        // A → B, with B's first fetch held open.
        service.listenerKey = "listener-2"
        service.holdLibrary = true
        let bEntered = expectation(description: "B's fetch entered")
        service.libraryEntered = bEntered
        let toB = Task { await store.loadLibraryIfNeeded() }
        await fulfillment(of: [bEntered], timeout: 5)
        defer { service.releaseLibrary() }
        XCTAssertTrue(store.library.isLoading, "B's page is loading")

        // Back to A before B answers.
        service.listenerKey = "listener-1"
        let aEntered = expectation(description: "A's refresh fetch entered")
        service.libraryEntered = aEntered
        let backToA = Task { await store.loadLibraryIfNeeded() }
        await fulfillment(of: [aEntered], timeout: 5)

        let painted = try XCTUnwrap(store.library.value, "A's page is up from the snapshot, not a spinner")
        XCTAssertEqual(painted.shelves.map(\.title), ["Playlists", "Albums", "Subscriptions"])

        service.releaseLibrary()
        await toB.value
        await backToA.value
        XCTAssertEqual(store.library.value?.shelves.map(\.title), ["Playlists", "Albums", "Subscriptions"])
        XCTAssertEqual(service.calls.filter { $0 == "library" }.count, 3, "A, B, and A's refresh")
    }

    /// Signing out drops the snapshots. The listener who signs back in fetches fresh
    /// instead of painting what was on screen before the sign-out.
    func testSigningOutClearsTheSnapshots() async throws {
        let (store, service) = makeCollectionsStore()
        service.libraryPage = libraryPage()
        await store.loadLibraryIfNeeded() // A
        service.listenerKey = "listener-2"
        service.libraryPage = LibraryPage(
            likedSongs: [], librarySongs: [],
            shelves: [
                HomeShelf(title: "B's shelf", items: [CollectionsFixtures.card("Bcard", "B only")])
            ])
        await store.loadLibraryIfNeeded() // B
        service.listenerKey = "listener-1"
        service.libraryPage = libraryPage()
        await store.loadLibraryIfNeeded() // back to A: painted from the snapshot
        XCTAssertEqual(service.calls.filter { $0 == "library" }.count, 3)
        XCTAssertEqual(store.library.value?.shelves.map(\.title), ["Playlists", "Albums", "Subscriptions"])

        // Sign out: the Library screen's task runs against the nil listener.
        service.isSignedIn = false
        service.listenerKey = nil
        await store.loadLibraryIfNeeded()

        // Sign back in as the same listener: no snapshot is left, so the page loads from the fetch.
        service.isSignedIn = true
        service.listenerKey = "listener-1"
        service.holdLibrary = true
        let entered = expectation(description: "the post-sign-out fetch entered")
        service.libraryEntered = entered
        let reload = Task { await store.loadLibraryIfNeeded() }
        await fulfillment(of: [entered], timeout: 5)
        XCTAssertTrue(store.library.isLoading, "the snapshot died with the sign-out")
        service.releaseLibrary()
        await reload.value
        XCTAssertEqual(service.calls.filter { $0 == "library" }.count, 4)
        XCTAssertEqual(store.library.value?.shelves.map(\.title), ["Playlists", "Albums", "Subscriptions"])
    }

    func testAnEmptyLibrarySaysSo() async {
        let (store, _) = makeCollectionsStore()
        await store.loadLibrary()
        XCTAssertEqual(store.library.errorMessage, tr(.libraryEmpty))
    }

    func testTheLibraryRendersSignedInAndSignedOut() async {
        let service = FakeCollectionsService()
        service.libraryPage = libraryPage()
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let host = await host(LibraryScreen(), model: model)
        XCTAssertNotNil(store.library.value)
        XCTAssertGreaterThan(host.view.bounds.height, 0)

        let signedOut = FakeCollectionsService()
        signedOut.isSignedIn = false
        let (outModel, outStore, _) = makeCollectionsTestModel(self, service: signedOut)
        _ = await self.host(LibraryScreen(), model: outModel, colorScheme: .light)
        XCTAssertTrue(outStore.library.isLoading)
        XCTAssertFalse(signedOut.calls.contains("library"))
    }

    /// "Show all" reads the shelf live, pins first; the Playlists grid keeps its New playlist tile.
    func testShowAllRendersTheWholeShelf() async {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.libraryPage = libraryPage()
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        await store.loadLibrary()
        // "Mine" sits behind "Liked Music" on the shelf; pinned, it leads.
        XCTAssertTrue(model.settings.togglePinnedPlaylist("VLPLmine"))
        let host = await host(
            LibraryShowAllScreen(browseId: LibraryShelves.keyPrefix + "Playlists", title: "Playlists"), model: model,
            inScene: true, settle: 0.8)
        await waitUntil("the shelf's cards are on screen") { host.view.renderedLabels.contains { $0.contains("Mine") } }
        let labels = host.view.renderedLabels
        let create = labels.firstIndex { $0.contains(tr(.newPlaylist)) }
        let mine = labels.firstIndex { $0.contains("Mine") }
        let liked = labels.firstIndex { $0.contains("Liked Music") }
        XCTAssertNotNil(create, "the New playlist tile is kept: \(labels)")
        XCTAssertNotNil(mine, "\(labels)")
        XCTAssertNotNil(liked, "\(labels)")
        if let create, let mine, let liked {
            XCTAssertLessThan(create, mine, "the New playlist tile leads the grid")
            XCTAssertLessThan(mine, liked, "the pinned playlist comes first")
        }
    }
}

@MainActor
final class LikesAndDislikesTests: XCTestCase {
    /// PORTING.md "Likes and dislikes": clearing the heart takes the song out of Liked Music at
    /// once — the library's list and the open Liked Music page — and out of the library too, since
    /// liking and saving are two flags on YouTube's side.
    func testUnlikingDropsTheSongFromLikedMusicAndTheLibrary() async {
        let (store, service) = makeCollectionsStore()
        let song = CollectionsFixtures.song("liked1", "Liked")
        service.libraryPage = LibraryPage(
            likedSongs: [song], librarySongs: [], shelves: [HomeShelf(title: "Playlists", items: [])])
        service.songPages[YTMusicRepository.likedMusicBrowseId] = .init(
            songs: [song, CollectionsFixtures.song("liked2", "Other")], continuation: nil)
        service.menus["liked1"] = SongMenu(
            likeStatus: .like, inLibrary: true, addToLibraryToken: "add", removeFromLibraryToken: "remove-token")
        await store.loadLibrary()
        await store.openPage(YTMusicRepository.likedMusicBrowseId, seed: nil, type: .playlist)

        await store.ratingChanged("liked1", from: .like, to: .indifferent)
        XCTAssertEqual(store.library.value?.likedSongs.count, 0)
        XCTAssertEqual(store.page(YTMusicRepository.likedMusicBrowseId)?.songs.value?.map(\.videoId), ["liked2"])
        XCTAssertEqual(service.libraryTokens, ["remove-token"])
        XCTAssertTrue(store.libraryStale)
    }

    /// Disliking a song also drops it from Liked Music, but doesn't touch the library save.
    func testDislikingDropsFromLikedMusicOnly() async {
        let (store, service) = makeCollectionsStore()
        let song = CollectionsFixtures.song("liked1", "Liked")
        service.libraryPage = LibraryPage(
            likedSongs: [song], librarySongs: [], shelves: [HomeShelf(title: "Playlists", items: [])])
        await store.loadLibrary()
        await store.ratingChanged("liked1", from: .like, to: .dislike)
        XCTAssertEqual(store.library.value?.likedSongs.count, 0)
        XCTAssertTrue(service.libraryTokens.isEmpty)
    }

    /// The menu's lookup states a rating the library couldn't know (a dislike); it is remembered.
    /// A watch queue's silence is not read as "not liked".
    func testTheSongMenuRemembersAStatedRatingButNotSilence() async {
        let (store, service) = makeCollectionsStore()
        service.menus["d"] = SongMenu(
            likeStatus: .dislike, inLibrary: false, addToLibraryToken: nil, removeFromLibraryToken: nil)
        await store.loadSongMenu("d")
        XCTAssertEqual(store.likeState.status(for: "d"), .dislike)

        store.likeState.set(.like, for: "l")
        service.menus["l"] = SongMenu(
            likeStatus: nil, inLibrary: true, addToLibraryToken: nil, removeFromLibraryToken: nil)
        await store.loadSongMenu("l")
        XCTAssertEqual(store.likeState.status(for: "l"), .like)
    }

    /// Disliking the playing song skips it (the player's rule, reached from the song menu).
    func testDislikingThePlayingSongFromTheMenuSkipsIt() async throws {
        let harness = PlayerHarness(test: self)
        let songs = try ["x1", "x2"].map { try harness.song($0) }
        harness.player.play(songs, startAt: 0)
        await waitUntil("first song current") { harness.player.currentSong?.videoId == "x1" }
        harness.player.toggleDislike(songs[0])
        await waitUntil("skipped to the next") { harness.player.currentSong?.videoId == "x2" }
        XCTAssertEqual(harness.player.likeStatus(of: songs[0]), .dislike)
    }
}
