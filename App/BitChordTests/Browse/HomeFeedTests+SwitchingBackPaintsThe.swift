import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

extension HomeFeedTests {

    // MARK: - Switching back to a listener (beyond Android)

    func testSwitchingBackPaintsTheListenersHomeFromTheirSnapshot() async throws {
        let catalog = ScriptedCatalog()
        let feed = await feedThatLeftA(catalog)
        let gate = AsyncGate()
        answerAsAAgain(catalog, core: gate, others: gate)

        let switchBack = Task { await feed.load(catalog, listener: "acct:A", signedIn: true) }
        await waitUntil("A's core feed is asked for") { catalog.calls.filter { $0 == "home" }.count == 3 }
        let painted = feed.state.value ?? []
        let recentsSkeleton = feed.recentlyPlayedLoading
        await gate.open()
        await switchBack.value

        XCTAssertEqual(
            painted.flatMap { $0.items.compactMap(\.videoId) }.sorted(), ["a", "n", "o", "r"],
            "A's own shelves are up before A's core feed returns, and none of B's")
        XCTAssertFalse(recentsSkeleton, "the snapshot's Recents stands in for the skeleton")
        assertTheFreshPageOfA(feed)
    }

    func testOverASnapshotTheShelvesThatLandBeforeTheCoreFeedStay() async throws {
        let catalog = ScriptedCatalog()
        let feed = await feedThatLeftA(catalog)
        let core = AsyncGate()
        answerAsAAgain(catalog, core: core, others: nil)

        let switchBack = Task { await feed.load(catalog, listener: "acct:A", signedIn: true) }
        await waitUntil("the supplement and Recents landed over the snapshot") {
            let ids = Set((feed.state.value ?? []).flatMap { $0.items.compactMap(\.videoId) })
            return ids.isSuperset(of: ["n2", "r2"])
        }
        let held = feed.state.value ?? []
        await core.open()
        await switchBack.value

        XCTAssertEqual(
            held.map(\.title).sorted(), ["New releases", "Old mix", "Quick picks", "Recents"],
            "each shelf once: the fresh ones in their stand-ins' places, the snapshot's core shelves still up")
        XCTAssertTrue(
            held.contains { $0.items.first?.videoId == "a" }, "the core feed is held: its snapshot shelf stands in")
        assertTheFreshPageOfA(feed)
    }

    func testOverASnapshotTheCoreFeedLandingFirstLeavesRoomForTheRest() async throws {
        let catalog = ScriptedCatalog()
        let feed = await feedThatLeftA(catalog)
        let others = AsyncGate()
        answerAsAAgain(catalog, core: nil, others: others)

        let switchBack = Task { await feed.load(catalog, listener: "acct:A", signedIn: true) }
        await waitUntil("the core feed landed over the snapshot") {
            (feed.state.value ?? []).contains { $0.items.first?.videoId == "a2" }
        }
        let held = feed.state.value ?? []
        await others.open()
        await switchBack.value

        XCTAssertTrue(
            held.contains { $0.items.first?.videoId == "n" },
            "the supplement's snapshot shelf stays until its fresh copy lands")
        XCTAssertEqual(held.map(\.title).count, Set(held.map(\.feedKey)).count, "no shelf twice: \(held.map(\.title))")
        assertTheFreshPageOfA(feed)
    }

    func testSigningOutDropsTheHomeSnapshots() async throws {
        let catalog = ScriptedCatalog()
        let feed = await feedThatLeftA(catalog)
        catalog.homeAnswer = { HomeFeed(shelves: [shelf("Guest picks", ["g"])], continuation: nil) }
        await feed.load(catalog, listener: nil, signedIn: false)
        let gate = AsyncGate()
        answerAsAAgain(catalog, core: gate, others: gate)

        let signIn = Task { await feed.load(catalog, listener: "acct:A", signedIn: true) }
        await waitUntil("A's core feed is asked for") { catalog.calls.filter { $0 == "home" }.count == 4 }
        let paintedWhileLoading = feed.state
        await gate.open()
        await signIn.value

        XCTAssertTrue(
            paintedWhileLoading.isLoading, "after a sign-out A starts from the skeleton: \(paintedWhileLoading)")
        assertTheFreshPageOfA(feed)
    }

    /// A's first page (Recents, two core shelves, one supplement), then B's: A has a snapshot.
    private func feedThatLeftA(_ catalog: ScriptedCatalog) async -> HomeFeedModel {
        catalog.homeAnswer = {
            HomeFeed(shelves: [shelf("Quick picks", ["a"]), shelf("Old mix", ["o"])], continuation: nil)
        }
        catalog.supplementAnswers["FEmusic_new_releases"] = { [shelf("New releases", ["n"])] }
        catalog.recentAnswer = { shelf("Recents", ["r"]) }
        let feed = HomeFeedModel(supplementIds: ["FEmusic_new_releases"])
        await feed.load(catalog, listener: "acct:A", signedIn: true)

        catalog.homeAnswer = { HomeFeed(shelves: [shelf("B picks", ["b"])], continuation: nil) }
        catalog.supplementAnswers["FEmusic_new_releases"] = { [shelf("B releases", ["bn"])] }
        catalog.recentAnswer = { shelf("Recents", ["rb"]) }
        await feed.load(catalog, listener: "acct:B", signedIn: true)
        XCTAssertEqual(Set(feed.state.value?.map(\.title) ?? []), ["Recents", "B picks", "B releases"])
        return feed
    }

    /// A's fresh first page: the core feed no longer carries "Old mix". `core` holds the core
    /// feed open and `others` the supplement and Recents.
    private func answerAsAAgain(_ catalog: ScriptedCatalog, core: AsyncGate?, others: AsyncGate?) {
        catalog.homeAnswer = {
            await core?.wait()
            return HomeFeed(shelves: [shelf("Quick picks", ["a2"]), shelf("recents", ["stale"])], continuation: nil)
        }
        catalog.supplementAnswers["FEmusic_new_releases"] = {
            await others?.wait()
            return [shelf("New releases", ["n2"])]
        }
        catalog.recentAnswer = {
            await others?.wait()
            return shelf("Recents", ["r2"])
        }
    }

    /// Recents first, then the core shelf and the supplement, each once and fresh; nothing of B's
    /// and nothing the fresh page dropped.
    private func assertTheFreshPageOfA(_ feed: HomeFeedModel, file: StaticString = #filePath, line: UInt = #line) {
        let shelves = feed.state.value ?? []
        XCTAssertEqual(shelves.first?.title, "Recents", "\(shelves.map(\.title))", file: file, line: line)
        XCTAssertEqual(
            shelves.map(\.title).sorted(), ["New releases", "Quick picks", "Recents"], file: file, line: line)
        XCTAssertEqual(
            shelves.flatMap { $0.items.compactMap(\.videoId) }.sorted(), ["a2", "n2", "r2"], file: file, line: line)
    }

    // MARK: - Cards

    func testASongCardIsCreditedToItsArtistAndACollectionOpensByItsBrowseId() {
        let song = ShelfItem(
            title: "Crush", subtitle: "Song • Chelsea Wolfe • 2.1M plays", thumbnailUrl: nil, videoId: "v1",
            browseId: nil)
        XCTAssertEqual(song.shelfSong?.artist, "Chelsea Wolfe")
        XCTAssertNil(song.shelfBrowseItem)

        let album = ShelfItem(
            title: "Birth of Violence", subtitle: "Album • Chelsea Wolfe", thumbnailUrl: nil, videoId: nil,
            browseId: "MPREb_x")
        XCTAssertNil(album.shelfSong)
        XCTAssertEqual(album.shelfBrowseItem?.type, .album)
        XCTAssertEqual(
            ShelfItem(title: "A", subtitle: "", thumbnailUrl: nil, videoId: nil, browseId: "UCabc").shelfBrowseItem?
                .type, .artist)
    }

    func testTappingASongCardStartsAOneOffFromIt() async throws {
        let harness = PlayerHarness(test: self)
        let queued = try harness.song("q1")
        harness.player.play([queued], source: QueueSource(title: "Album", type: .browse))
        let card = try harness.song("card1")
        let item = ShelfItem(
            title: card.title, subtitle: "Song • \(card.artist)", thumbnailUrl: nil, videoId: card.videoId,
            browseId: nil)

        // What HomeScreen.openItem does for a song card.
        harness.player.playSong(try XCTUnwrap(item.shelfSong), source: QueueSource(title: "Quick picks", type: .home))

        await waitUntil("the card plays") { harness.player.currentSong?.videoId == "card1" }
        XCTAssertEqual(harness.player.playingFrom?.caption.isEmpty, false)
    }

    func testTappingAnAlbumCardOpensItAndHoldingItOpensItsMenu() throws {
        let app = makeBrowseTestApp()
        let navigator = BrowseNavigator(app: app)
        let album = ShelfItem(
            title: "Discovery", subtitle: "Album • Daft Punk", thumbnailUrl: nil, videoId: nil,
            browseId: "MPREb_discovery")

        navigator.openCard(album, source: QueueSource(title: "New releases", type: .home))
        guard case .album(let browseId, _)? = app.router.path(for: app.router.selectedTab).last else {
            return XCTFail("expected the album page, got \(app.router.path(for: app.router.selectedTab))")
        }
        XCTAssertEqual(browseId, "MPREb_discovery")

        navigator.openCardMenu(album)
        XCTAssertEqual(app.router.sheet, .browseActions(try XCTUnwrap(album.shelfBrowseItem)))
        app.router.dismissSheet()
        navigator.openCardMenu(
            ShelfItem(title: "Daft Punk", subtitle: "Artist", thumbnailUrl: nil, videoId: nil, browseId: "UCabc"))
        XCTAssertNil(app.router.sheet, "holding an artist does nothing")
        let song = ShelfItem(
            title: "One More Time", subtitle: "Song • Daft Punk", thumbnailUrl: nil, videoId: "v1", browseId: nil)
        navigator.openCardMenu(song)
        XCTAssertEqual(app.router.sheet, .songActions(try XCTUnwrap(song.shelfSong)))
    }

    // MARK: - Rendering

    func testHomeRendersItsShelvesFromAStubbedInnerTube() async throws {
        let app = makeBrowseTestApp()
        await host(HomeScreen(), app: app, timeout: 5) {
            InnerTubeStub.requests.contains { $0.contains("FEmusic_home") }
        }
        XCTAssertTrue(
            InnerTubeStub.requests.contains { $0.contains("FEmusic_home") }, "Home's .task asked for the feed")
        // Landscape, light mode and the largest accessibility text size lay out too.
        await host(HomeScreen(), app: app, size: CGSize(width: 852, height: 393), timeout: 1)
        await host(
            HomeScreen().environment(\.dynamicTypeSize, .accessibility3), app: app, colorScheme: .light, timeout: 1)
    }
}

extension HomeFeedTests {
    private static func continuationRequests() -> Int {
        InnerTubeStub.requests.filter { $0.hasSuffix("/browse ") }.count
    }

    /// Review fix: the screen used to ask for the next page every time a page settled, wherever
    /// the reader was, so opening Home walked the whole continuation chain with the list at the
    /// top. HomeScreen.kt only pages while one of the last three shelves is on screen.
    ///
    /// The recorded first page is short (four shelves, the tail on screen), so it legitimately
    /// asks for page two once. That page adds two shelves and pushes the tail below the fold: no
    /// further request may follow while the reader stays at the top.
    func testHomeDoesNotPageWhileTheTailIsOffScreen() async throws {
        let app = makeBrowseTestApp()
        await host(HomeScreen(), app: app, timeout: 5) { Self.continuationRequests() > 0 }
        // Let page two land and the page settle: the count must hold still for a stretch long
        // enough that a further request, if Home still walked the chain, would have shown up.
        var seen = Self.continuationRequests()
        var quietSince = Date()
        let giveUp = Date().addingTimeInterval(20)
        while Date().timeIntervalSince(quietSince) < 1.5, Date() < giveUp {
            try await Task.sleep(for: .milliseconds(100))
            let now = Self.continuationRequests()
            if now != seen {
                seen = now
                quietSince = Date()
            }
        }
        XCTAssertEqual(Self.continuationRequests(), 1, InnerTubeStub.requests.joined(separator: "\n"))
    }

    /// With the whole feed on screen (a very tall window), the real shelves' rows appear — so the
    /// success branch drew its shelves rather than the skeleton — and the next page is asked for.
    func testHomePagesOnceItsLastShelvesAreOnScreen() async throws {
        let app = makeBrowseTestApp()
        await host(HomeScreen(), app: app, size: CGSize(width: 393, height: 20_000), timeout: 8) {
            Self.continuationRequests() > 0
        }
        XCTAssertGreaterThan(Self.continuationRequests(), 0, InnerTubeStub.requests.joined(separator: "\n"))
    }
}

/// A one-shot latch for ordering async test steps.
actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}
