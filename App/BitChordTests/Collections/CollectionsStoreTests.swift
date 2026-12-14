import BitChordCore
import Downloads
import InnerTube
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

// The Collections view models (CollectionsStore) against a fake YouTube Music, one class per
// PORTING.md feature.

@MainActor
final class AlbumPlaylistPageTests: XCTestCase {
    /// PORTING.md "Album and playlist pages" done criterion: the user opens an album, taps Shuffle,
    /// and the queue is that album, shuffled.
    func testOpeningAnAlbumAndTappingShuffleQueuesThatAlbumShuffled() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.songPages[CollectionsFixtures.albumId] = CollectionsFixtures.albumPage
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        let harness = PlayerHarness(test: self)
        let host = await host(
            AlbumPlaylistScreen(browseId: CollectionsFixtures.albumId, seed: nil), model: model,
            player: harness.player, inScene: true, settle: 0.8)

        let found = await host.view.control(identifier: "detail.shuffle", label: L10n.shuffle)
        let shuffle = try XCTUnwrap(found, "the Shuffle button is not on screen: \(host.view.renderedLabels)")
        XCTAssertTrue(shuffle.accessibilityActivate(), "the button took no tap")

        let songs = CollectionsFixtures.albumSongs
        XCTAssertTrue(harness.player.shuffleEnabled)
        XCTAssertEqual(Set(harness.player.songs.map(\.videoId)), Set(songs.map(\.videoId)))
        XCTAssertEqual(harness.player.songs.count, songs.count)
        XCTAssertEqual(harness.player.playingFromSource?.id, CollectionsFixtures.albumId)
    }

    /// The page is drawn from what the card knew, then filled in from the header: an album's
    /// header subtitle (with its year) replaces the card's, the description is kept for About.
    func testAnOpenedAlbumTakesItsHeaderAndDescription() async {
        let (store, service) = makeCollectionsStore()
        service.songPages[CollectionsFixtures.albumId] = CollectionsFixtures.albumPage
        let seed = BrowseItem(
            browseId: CollectionsFixtures.albumId, title: "Discovery", subtitle: "Daft Punk", thumbnailUrl: nil,
            type: .album)
        await store.openPage(CollectionsFixtures.albumId, seed: seed, type: .album)
        let page = store.page(CollectionsFixtures.albumId)
        XCTAssertEqual(page?.title, "Discovery")
        XCTAssertEqual(page?.subtitle, "Album • Daft Punk • 2001")
        XCTAssertEqual(page?.type, .album)
        XCTAssertNotNil(page?.description)
        XCTAssertEqual(page?.library?.saved, false)
    }

    /// A long playlist carries on behind the reader: continuations are appended, suggestions kept
    /// apart, and a page that repeats itself ends the walk.
    func testALongPlaylistIsFilledInFromItsContinuations() async {
        let (store, service) = makeCollectionsStore()
        service.songPages["VLPLlong"] = .init(songs: [CollectionsFixtures.song("a", "A")], continuation: "t1")
        service.continuations["t1"] = .init(
            songs: [CollectionsFixtures.song("b", "B")], continuation: "t2",
            suggested: [CollectionsFixtures.song("s", "Suggested")])
        service.continuations["t2"] = .init(songs: [CollectionsFixtures.song("b", "B")], continuation: "t3")
        await store.openPage("VLPLlong", seed: nil, type: .playlist)
        XCTAssertEqual(store.page("VLPLlong")?.songs.value?.map(\.videoId), ["a", "b"])
        XCTAssertEqual(store.page("VLPLlong")?.suggestedSongs.map(\.videoId), ["s"])
        XCTAssertFalse(service.calls.contains("more:t3"))
    }

    /// Playing a partially paged playlist while `fillIn` is delayed hands off the continuation cleanly
    /// to `PlaybackQueueController` (through `PlayerController`), coalesces the in-flight page load,
    /// lets Play Next consume first, and avoids duplicating tracks on either screen or queue.
    func testPlayingAPartiallyPagedPlaylistCoalescesContinuationAndRespectsPlayNext() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.songPages["VLPLdelayed"] = .init(
            songs: [
                CollectionsFixtures.song("p1", "Page 1 A"),
                CollectionsFixtures.song("p2", "Page 1 B")
            ],
            continuation: "t1"
        )
        service.continuations["t1"] = .init(
            songs: [
                CollectionsFixtures.song("p2", "Page 1 B"),
                CollectionsFixtures.song("p3", "Page 2 A"),
                CollectionsFixtures.song("p4", "Page 2 B")
            ],
            continuation: nil
        )
        service.holdContinuationToken = "t1"
        let entered = expectation(description: "continuation t1 started")
        service.continuationEntered = entered

        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let harness = PlayerHarness(test: self)
        let host = await host(
            AlbumPlaylistScreen(browseId: "VLPLdelayed", seed: nil), model: model,
            player: harness.player, inScene: true, settle: 0.2)
        await fulfillment(of: [entered], timeout: 5)

        // Page 1 is rendered while page 2 ("t1") is still in flight via fillIn.
        XCTAssertEqual(store.page("VLPLdelayed")?.songs.value?.map(\.videoId), ["p1", "p2"])

        let foundPlay = await host.view.control(identifier: "detail.play", label: L10n.play)
        let playButton = try XCTUnwrap(foundPlay, "Play button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(playButton.accessibilityActivate())
        XCTAssertEqual(harness.player.songs.map(\.videoId), ["p1", "p2"])

        // Insert Play Next while page 2 is still held.
        let manual = CollectionsFixtures.song("m1", "Manual Next")
        XCTAssertEqual(harness.player.playNext([manual]), .added(count: 1))
        XCTAssertEqual(harness.player.songs.map(\.videoId), ["p1", "m1", "p2"])

        // Release page 2: coalesced single network call updates both page and queue without duplicates.
        service.releaseContinuation()
        await waitUntil("page 2 appended to player queue") {
            harness.player.songs.map(\.videoId) == ["p1", "m1", "p2", "p3", "p4"]
        }
        XCTAssertEqual(service.calls.filter { $0 == "more:t1" }.count, 1)
        XCTAssertEqual(store.page("VLPLdelayed")?.songs.value?.map(\.videoId), ["p1", "p2", "p3", "p4"])
        XCTAssertEqual(
            harness.player.songs.map(\.queueTier),
            [.context, .userQueue, .context, .context, .context]
        )
    }

    /// If eager UI fillIn failed on page 2, starting playback still receives the pending token and
    /// retries without duplicating page 1.
    func testPlayingAfterAFailedFillInRetriesContinuationWithoutDuplicates() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.songPages["VLPLretry"] = .init(
            songs: [
                CollectionsFixtures.song("p1", "Page 1 A"),
                CollectionsFixtures.song("p2", "Page 1 B")
            ],
            continuation: "t1"
        )
        service.continuationFailures["t1"] = 1
        service.continuations["t1"] = .init(
            songs: [CollectionsFixtures.song("p2", "Page 1 B"), CollectionsFixtures.song("p3", "Page 2 A")],
            continuation: nil
        )

        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let harness = PlayerHarness(test: self)
        let host = await host(
            AlbumPlaylistScreen(browseId: "VLPLretry", seed: nil), model: model,
            player: harness.player, inScene: true, settle: 0.4)

        XCTAssertEqual(service.calls.filter { $0 == "more:t1" }.count, 1)
        XCTAssertEqual(store.page("VLPLretry")?.songs.value?.map(\.videoId), ["p1", "p2"])

        let foundPlay = await host.view.control(identifier: "detail.play", label: L10n.play)
        let playButton = try XCTUnwrap(foundPlay, "Play button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(playButton.accessibilityActivate())

        await waitUntil("retried page 2 appended to queue and screen") {
            harness.player.songs.map(\.videoId) == ["p1", "p2", "p3"]
                && store.page("VLPLretry")?.songs.value?.map(\.videoId) == ["p1", "p2", "p3"]
        }
        XCTAssertEqual(service.calls.filter { $0 == "more:t1" }.count, 2)
    }

    /// A 3-page playlist (`t1 -> t2 -> nil`) where `fillIn` and playback race on `t1`: coalescing
    /// must not double-apply `t1` as a cycle or drop page 3 (`t2`).
    func testThreePageCoalescedContinuationLoadsAllPagesWhenFillInAndPlaybackRace() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.songPages["VLPL3page"] = .init(
            songs: [
                CollectionsFixtures.song("p1", "Page 1 A"),
                CollectionsFixtures.song("p2", "Page 1 B")
            ],
            continuation: "t1"
        )
        service.continuations["t1"] = .init(
            songs: [
                CollectionsFixtures.song("p2", "Page 1 B"),
                CollectionsFixtures.song("p3", "Page 2 A")
            ],
            continuation: "t2"
        )
        service.continuations["t2"] = .init(
            songs: [
                CollectionsFixtures.song("p4", "Page 3 A"),
                CollectionsFixtures.song("p5", "Page 3 B")
            ],
            continuation: nil
        )
        service.holdContinuationToken = "t1"
        let entered = expectation(description: "3-page continuation t1 started")
        service.continuationEntered = entered

        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let harness = PlayerHarness(test: self)
        let host = await host(
            AlbumPlaylistScreen(browseId: "VLPL3page", seed: nil), model: model,
            player: harness.player, inScene: true, settle: 0.2)
        await fulfillment(of: [entered], timeout: 5)

        let foundPlay = await host.view.control(identifier: "detail.play", label: L10n.play)
        let playButton = try XCTUnwrap(foundPlay, "Play button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(playButton.accessibilityActivate())

        let manual = CollectionsFixtures.song("m1", "Manual Next")
        XCTAssertEqual(harness.player.playNext([manual]), .added(count: 1))

        service.releaseContinuation()
        await waitUntil("all three pages load into queue and store") {
            harness.player.songs.map(\.videoId) == ["p1", "m1", "p2", "p3", "p4", "p5"]
                && store.page("VLPL3page")?.songs.value?.map(\.videoId) == ["p1", "p2", "p3", "p4", "p5"]
        }
        XCTAssertEqual(service.calls.filter { $0 == "more:t1" }.count, 1)
        XCTAssertEqual(service.calls.filter { $0 == "more:t2" }.count, 1)
        XCTAssertEqual(
            harness.player.songs.map(\.queueTier),
            [.context, .userQueue, .context, .context, .context, .context]
        )
    }

    /// When page 1 has >= 12 tracks, starting playback at track 0 defers `PlaybackQueueController`
    /// refill until upcoming context tracks drop below 12; if background `fillIn` already resolved
    /// `t1 -> t2 -> nil` meanwhile, the cached `t1` must still hand `t2` to playback so page 3 loads.
    func testLargeFirstPageDefersPlaybackRefillAndStillLoadsAllThreePagesAfterFillInCompletes() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.songPages["VLPLlarge3"] = .init(
            songs: (1...15).map { CollectionsFixtures.song("p\($0)", "Song \($0)") },
            continuation: "t1"
        )
        service.continuations["t1"] = .init(
            songs: [
                CollectionsFixtures.song("p16", "Song 16"),
                CollectionsFixtures.song("p17", "Song 17")
            ],
            continuation: "t2"
        )
        service.continuations["t2"] = .init(
            songs: [
                CollectionsFixtures.song("p18", "Song 18"),
                CollectionsFixtures.song("p19", "Song 19")
            ],
            continuation: nil
        )
        service.holdContinuationToken = "t1"
        let entered = expectation(description: "large 3-page continuation t1 started")
        service.continuationEntered = entered

        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let harness = PlayerHarness(test: self)
        let host = await host(
            AlbumPlaylistScreen(browseId: "VLPLlarge3", seed: nil), model: model,
            player: harness.player, inScene: true, settle: 0.2)
        await fulfillment(of: [entered], timeout: 5)

        // Start playback at track 0 (14 upcoming context tracks >= 12): queue defers fetching t1.
        let foundPlay = await host.view.control(identifier: "detail.play", label: L10n.play)
        let playButton = try XCTUnwrap(foundPlay, "Play button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(playButton.accessibilityActivate())
        XCTAssertEqual(harness.player.songs.count, 15)

        // Release t1: fillIn fetches both t1 and t2 to exhaustion while playback is still at index 0.
        service.releaseContinuation()
        await waitUntil("fillIn completes all 3 pages while playback stays deferred") {
            store.page("VLPLlarge3")?.songs.value?.count == 19
                && store.pageContinuations["VLPLlarge3"]?.isExhausted == true
        }
        XCTAssertEqual(harness.player.songs.count, 15)

        // Advance past index 3 so upcoming context drops below 12: cached t1 hands t2 cleanly and
        // loads both page 2 and page 3 without extra network requests.
        for _ in 0..<4 {
            XCTAssertTrue(harness.player.next())
        }
        await waitUntil("playback loads both cached page 2 and page 3") {
            harness.player.songs.map(\.videoId) == (1...19).map { "p\($0)" }
        }
        XCTAssertEqual(service.calls.filter { $0 == "more:t1" }.count, 1)
        XCTAssertEqual(service.calls.filter { $0 == "more:t2" }.count, 1)
    }

    /// Saving to the library is optimistic and rolled back when YouTube refuses.
    func testSavingToTheLibraryIsOptimisticAndRolledBackOnRefusal() async {
        let (store, service) = makeCollectionsStore()
        service.songPages[CollectionsFixtures.albumId] = CollectionsFixtures.albumPage
        await store.openPage(CollectionsFixtures.albumId, seed: nil, type: .album)

        await store.toggleLibrary(CollectionsFixtures.albumId)
        XCTAssertEqual(store.page(CollectionsFixtures.albumId)?.library?.saved, true)
        XCTAssertTrue(service.calls.contains("saved:OLAK5uy_album:true"))
        XCTAssertTrue(store.libraryStale)

        service.failWrites = true
        await store.toggleLibrary(CollectionsFixtures.albumId)
        XCTAssertEqual(store.page(CollectionsFixtures.albumId)?.library?.saved, true, "a refused write is rolled back")
    }

    /// An empty page says so rather than drawing nothing; a failed one shows its error.
    func testAnEmptyOrFailedPageSaysSo() async {
        let (store, service) = makeCollectionsStore()
        service.songPages["VLPLempty"] = .init(songs: [], continuation: nil)
        await store.openPage("VLPLempty", seed: nil, type: .playlist)
        XCTAssertEqual(store.page("VLPLempty")?.songs.errorMessage, L10n.noTracksHere)
        await store.openPage("VLPLmissing", seed: nil, type: .playlist)
        XCTAssertNotNil(store.page("VLPLmissing")?.songs.errorMessage)
    }

    /// Hosted and laid out: the page asks for its tracks as it appears and draws them.
    func testTheAlbumPageRenders() async {
        let service = FakeCollectionsService()
        service.songPages[CollectionsFixtures.albumId] = CollectionsFixtures.albumPage
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let host = await host(AlbumPlaylistScreen(browseId: CollectionsFixtures.albumId, seed: nil), model: model)
        XCTAssertTrue(service.calls.contains("browse:\(CollectionsFixtures.albumId)"))
        XCTAssertEqual(store.page(CollectionsFixtures.albumId)?.songs.value?.count, 4)
        XCTAssertGreaterThan(host.view.bounds.height, 0)
        let light = await self.host(
            AlbumPlaylistScreen(browseId: CollectionsFixtures.albumId, seed: nil), model: model, colorScheme: .light)
        XCTAssertGreaterThan(light.view.bounds.height, 0)
    }

    /// DetailScreen.kt's header canvas: an album asks for its looping clip by title and credit once
    /// the header has said whose it is; a playlist never does, nor does anything with the setting off.
    func testAnAlbumHeaderLooksUpItsCanvasAndAPlaylistDoesNot() async {
        let service = FakeCollectionsService()
        service.songPages[CollectionsFixtures.albumId] = CollectionsFixtures.albumPage
        service.songPages[CollectionsFixtures.playlistId] = YTMusicRepository.SongPage(
            songs: CollectionsFixtures.playlistSongs, continuation: nil, library: nil,
            header: InnerTubeParser.BrowseHeader(title: "Mine", subtitle: "Playlist • Me", thumbnailUrl: nil),
            description: nil)
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        model.settings.animatedCanvas = true

        _ = await host(AlbumPlaylistScreen(browseId: CollectionsFixtures.albumId, seed: nil), model: model)
        XCTAssertEqual(service.albumCanvasRequests.last, "Discovery|Daft Punk")
        XCTAssertFalse(
            service.albumCanvasRequests.contains { $0.hasPrefix("|") || $0.hasSuffix("|") },
            "never asked before the title and credit are known")

        service.albumCanvasRequests = []
        _ = await host(AlbumPlaylistScreen(browseId: CollectionsFixtures.playlistId, seed: nil), model: model)
        XCTAssertEqual(service.albumCanvasRequests, [])

        // The same album, whose title and credit are known: only the setting keeps it from asking.
        model.settings.animatedCanvas = false
        _ = await host(AlbumPlaylistScreen(browseId: CollectionsFixtures.albumId, seed: nil), model: model)
        XCTAssertEqual(service.albumCanvasRequests, [])
    }

    func testAnAlbumHeaderSkipsCanvasLookupWhenDetailArtworkIsHidden() async {
        let service = FakeCollectionsService()
        service.songPages[CollectionsFixtures.albumId] = CollectionsFixtures.albumPage
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        model.settings.animatedCanvas = true
        model.settings.showDetailArtwork = false

        _ = await host(AlbumPlaylistScreen(browseId: CollectionsFixtures.albumId, seed: nil), model: model)
        XCTAssertEqual(service.albumCanvasRequests, [])
    }

    func testCompactHeaderUsesTopInsetThresholdBeforeScrollingToNavigationTitle() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        var albumPage = CollectionsFixtures.albumPage
        albumPage.songs = (1...40).map { CollectionsFixtures.song("x\($0)", "Song \($0)") }
        service.songPages[CollectionsFixtures.albumId] = albumPage
        service.artistPages[CollectionsFixtures.artistId] = CollectionsFixtures.artistPage

        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        model.settings.showDetailArtwork = false
        let harness = PlayerHarness(test: self)

        func allViews(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(allViews) }
        func allIdentifiers(in root: UIView) -> Set<String> {
            var found = Set<String>()
            let selector = #selector(getter: UIView.accessibilityIdentifier)
            func walk(_ element: Any) {
                if let view = element as? UIView {
                    if let id = view.accessibilityIdentifier, !id.isEmpty { found.insert(id) }
                    view.subviews.forEach(walk)
                }
                if let object = element as? NSObject {
                    if let id = (object as? UIAccessibilityIdentification)?.accessibilityIdentifier, !id.isEmpty {
                        found.insert(id)
                    } else if object.responds(to: selector),
                        let id = object.perform(selector)?.takeUnretainedValue() as? String,
                        !id.isEmpty
                    {
                        found.insert(id)
                    }
                    for child in object.accessibilityElements ?? [] { walk(child) }
                }
            }
            walk(root)
            return found
        }

        func verifyCompactScrollThreshold(
            _ screen: some View, expectedTitle: String
        ) async throws {
            let host = await host(
                screen, model: model, player: harness.player, inScene: true, settle: 0.8)
            host.additionalSafeAreaInsets = UIEdgeInsets(top: 60, left: 0, bottom: 0, right: 0)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300))

            func barTitle() -> String {
                allViews(host.view).compactMap { $0 as? UINavigationBar }.first?.topItem?.title ?? ""
            }

            let scroll = try XCTUnwrap(
                allViews(host.view).compactMap { $0 as? UIScrollView }
                    .max { $0.contentSize.height < $1.contentSize.height })
            XCTAssertGreaterThan(host.view.safeAreaInsets.top, 44)
            XCTAssertTrue(allIdentifiers(in: host.view).contains("detail.title"))
            XCTAssertEqual(barTitle(), "", "compact header must not mark page scrolled at rest")

            scroll.setContentOffset(CGPoint(x: 0, y: 1500), animated: false)
            host.view.layoutIfNeeded()
            await waitUntil("bar title appears after scrolling compact header") {
                barTitle() == expectedTitle
            }
            XCTAssertEqual(barTitle(), expectedTitle)

            scroll.setContentOffset(.zero, animated: false)
            host.view.layoutIfNeeded()
            await waitUntil("bar title clears after scrolling back to top") {
                barTitle().isEmpty
            }
            XCTAssertEqual(barTitle(), "")
        }

        try await verifyCompactScrollThreshold(
            AlbumPlaylistScreen(browseId: CollectionsFixtures.albumId, seed: nil),
            expectedTitle: "Discovery")
        try await verifyCompactScrollThreshold(
            ArtistScreen(browseId: CollectionsFixtures.artistId, seed: nil),
            expectedTitle: "Daft Punk")
    }
}

@MainActor
final class ArtistPageTests: XCTestCase {
    /// PORTING.md "Artist pages" done criterion: the user sees top songs, and subscribing survives
    /// a refresh.
    func testSubscribingToAnArtistSurvivesARefresh() async {
        let (store, service) = makeCollectionsStore()
        service.artistPages[CollectionsFixtures.artistId] = CollectionsFixtures.artistPage
        await store.openPage(CollectionsFixtures.artistId, seed: nil, type: .artist)
        XCTAssertEqual(store.page(CollectionsFixtures.artistId)?.songs.value?.count, 25)
        XCTAssertEqual(store.page(CollectionsFixtures.artistId)?.title, "Daft Punk")
        XCTAssertEqual(store.page(CollectionsFixtures.artistId)?.subscription?.subscribed, false)

        await store.toggleSubscription(CollectionsFixtures.artistId)
        XCTAssertEqual(store.page(CollectionsFixtures.artistId)?.subscription?.subscribed, true)

        // Refresh: the page is read again from YouTube.
        await store.openPage(CollectionsFixtures.artistId, seed: nil, type: .artist)
        XCTAssertEqual(store.page(CollectionsFixtures.artistId)?.subscription?.subscribed, true)
        XCTAssertTrue(service.calls.contains("subscribed:UCartist:true"))
    }

    /// Top songs stop at twenty, four to a column; a release shelf shows five cards and "Show all".
    func testTopSongsAndReleaseShelvesAreCapped() {
        let page = CollectionsFixtures.artistPage
        XCTAssertEqual(page.songs.count, 25)
        let columns = CollectionsLimits.columns(of: CollectionsLimits.topSongs(of: page.songs))
        XCTAssertEqual(columns.map(\.count), [4, 4, 4, 4, 4])
        XCTAssertEqual(columns.first?.first?.videoId, "a1")
        XCTAssertEqual(columns.last?.last?.videoId, "a20")

        let releases = page.sections[0].items
        XCTAssertEqual(releases.count, 7)
        let capped = CollectionsLimits.releaseRow(releases)
        XCTAssertEqual(capped.shown.map(\.title), (1...5).map { "Album \($0)" })
        XCTAssertTrue(capped.canShowAll)
        let short = CollectionsLimits.releaseRow(Array(releases.prefix(5)))
        XCTAssertEqual(short.shown.count, 5)
        XCTAssertFalse(short.canShowAll, "a shelf of exactly five has nothing more to show")
    }

    /// A card on an artist page opens as an album unless its id says otherwise (MainActivity's
    /// `onSectionItemClick` → `openDetail` → `browseTypeOf`): a related artist opens an artist page,
    /// a "Featured on" playlist a playlist.
    func testACardOnAnArtistPageOpensAsWhatItsIdSays() {
        func route(_ id: String) -> AppRoute? {
            ArtistScreen.route(for: ShelfItem(title: "x", subtitle: "", thumbnailUrl: nil, videoId: nil, browseId: id))
        }
        guard case .album(let album, _)? = route("MPREb_1") else { return XCTFail("album card") }
        XCTAssertEqual(album, "MPREb_1")
        guard case .artist(let artist, _)? = route("UCother") else { return XCTFail("artist card") }
        XCTAssertEqual(artist, "UCother")
        guard case .playlist(let playlist, _)? = route("VLPLfeatured") else { return XCTFail("playlist card") }
        XCTAssertEqual(playlist, "VLPLfeatured")
        XCTAssertNil(route(""))
    }

    func testAFailedSubscribeIsRolledBack() async {
        let (store, service) = makeCollectionsStore()
        service.artistPages[CollectionsFixtures.artistId] = CollectionsFixtures.artistPage
        await store.openPage(CollectionsFixtures.artistId, seed: nil, type: .artist)
        service.failWrites = true
        await store.toggleSubscription(CollectionsFixtures.artistId)
        XCTAssertEqual(store.page(CollectionsFixtures.artistId)?.subscription?.subscribed, false)
    }

    func testTheArtistPageRenders() async {
        let service = FakeCollectionsService()
        service.artistPages[CollectionsFixtures.artistId] = CollectionsFixtures.artistPage
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let host = await host(ArtistScreen(browseId: CollectionsFixtures.artistId, seed: nil), model: model)
        XCTAssertTrue(service.calls.contains("artist:\(CollectionsFixtures.artistId)"))
        XCTAssertEqual(store.page(CollectionsFixtures.artistId)?.sections.count, 1)
        XCTAssertGreaterThan(host.view.bounds.height, 0)
    }
}
