import BitChordCore
import Downloads
import InnerTube
import PlaybackQueue
import Replay
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class HistoryTests: XCTestCase {
    /// PORTING.md "History": the account's history, most recent first; tapping a row plays from
    /// that point with the rest of the history behind it.
    func testTheHistoryLoadsAndTappingARowPlaysFromThere() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let harness = PlayerHarness(test: self)
        // The service hands back the account's order, newest first; the screen shows it as it comes.
        service.historySongs = try ["h3", "h2", "h1"].map { try harness.song($0) }
        let host = await host(HistoryScreen(), model: model, player: harness.player, inScene: true, settle: 0.8)
        let songs = try XCTUnwrap(store.history.value).map(\.song)
        XCTAssertEqual(songs.map(\.videoId), ["h3", "h2", "h1"])

        // The second row, tapped the way a VoiceOver user taps it.
        let title = songs[1].title
        await waitUntil("the history rows are on screen") { host.view.renderedLabels.contains { $0.contains(title) } }
        let row = try XCTUnwrap(
            host.view.element(labelContaining: title), "no row for \(title): \(host.view.renderedLabels)")
        XCTAssertTrue(row.accessibilityActivate(), "the row took no tap")
        XCTAssertEqual(harness.player.currentSong?.videoId, "h2")
        XCTAssertEqual(harness.player.songs.map(\.videoId), ["h3", "h2", "h1"], "the rest of the history is behind it")
        XCTAssertEqual(harness.player.playingFromSource?.type, .history)
    }

    func testSignedOutOrEmptyHistorySaysSo() async {
        let service = FakeCollectionsService()
        service.isSignedIn = false
        let (store, _) = makeCollectionsStore(service)
        await store.loadHistory()
        XCTAssertEqual(store.history.errorMessage, L10n.historySignInRequired)
        service.isSignedIn = true
        await store.loadHistory()
        XCTAssertEqual(store.history.errorMessage, L10n.historyEmpty)
    }

    func testFailedRemovalKeepsBothPlaysInPlaceAndCanBeRetried() async throws {
        let (store, service) = makeCollectionsStore()
        let repeatSong = CollectionsFixtures.song("a", "Repeat")
        service.historySongs = [repeatSong, CollectionsFixtures.song("b", "Middle"), repeatSong]
        await store.loadHistory()
        let rows = try XCTUnwrap(store.history.value)
        var notices: [String] = []
        store.notify = { message, _ in notices.append(message) }
        service.failWrites = true
        await store.removeFromHistory(rows[2].id)
        XCTAssertEqual(store.history.value?.map(\.id), rows.map(\.id))
        XCTAssertEqual(notices, [L10n.removeFromHistoryFailed])

        service.failWrites = false
        await store.removeFromHistory(rows[2].id)
        XCTAssertEqual(store.history.value?.map(\.song.videoId), ["a", "b"])
        XCTAssertEqual(service.calls.filter { $0 == "history" }.count, 2)
        await store.loadHistory()
        XCTAssertEqual(store.history.value?.map(\.song.videoId), ["a", "b"])
    }

    func testPendingRemovalCannotRepeatOrRefreshOverTheNextProfile() async throws {
        let (store, service) = makeCollectionsStore()
        service.historySongs = [CollectionsFixtures.song("a", "First")]
        await store.loadHistory()
        let row = try XCTUnwrap(store.history.value?.first)
        service.beforeHistoryResponse = {
            await store.removeFromHistory(row.id)
            service.listenerKey = "second"
            service.historySongs = [CollectionsFixtures.song("b", "Second")]
            await store.loadHistory()
        }
        await store.removeFromHistory(row.id)
        await store.removeFromHistory(row.id)
        XCTAssertEqual(service.calls, ["history", "removeHistory", "history"])
        XCTAssertEqual(store.history.value?.map(\.song.videoId), ["b"])
    }

    func testMenuRatingCannotFollowAListenerSwitch() async {
        let (store, service) = makeCollectionsStore()
        service.menus["d"] = SongMenu(
            likeStatus: .dislike, inLibrary: false, addToLibraryToken: nil, removeFromLibraryToken: nil)
        service.beforeMenuResponse = { service.listenerKey = "second" }
        await store.loadSongMenu("d")
        XCTAssertNil(store.likeState.status(for: "d"))
        XCTAssertNil(store.songMenu)
    }

    func testHistoryActionDeletesTheSelectedPlayFromTheSheet() async throws {
        await enableAccessibilityTree()
        let (model, store, service) = makeCollectionsTestModel(self)
        let recent = SearchHistoryEntity(id: "a", title: "First", subtitle: "", artworkUrl: nil, entityType: .track)
        model.searchHistory.record(recent)
        let card = ReplayHeroCard(label: "Minutes listened", value: "5,231", page: .minutes)
        service.cards = [card]
        await store.loadReplay()
        service.historySongs = [CollectionsFixtures.song("a", "First")]
        await store.loadHistory()
        let row = try XCTUnwrap(store.history.value?.first)
        let host = await host(
            SongActionsSheet(song: row.song, historyEntryID: row.id), model: model, inNavigation: false,
            inScene: true, settle: 0.8)
        let control = await host.view.control(
            identifier: "songActions.removeFromHistory", label: L10n.removeFromHistory)
        XCTAssertTrue(try XCTUnwrap(control).accessibilityActivate())
        await waitUntil("the last play is removed") { store.history.errorMessage == L10n.historyEmpty }
        XCTAssertEqual(model.searchHistory.recent, [recent])
        XCTAssertEqual(store.replayCards, [card])
    }

    func testTheHistoryRenders() async {
        let service = FakeCollectionsService()
        service.historySongs = [CollectionsFixtures.song("h1", "One")]
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let host = await host(HistoryScreen(), model: model)
        XCTAssertEqual(store.history.value?.count, 1)
        XCTAssertGreaterThan(host.view.bounds.height, 0)
    }
}

@MainActor
final class SongActionsMenuTests: XCTestCase {
    /// PORTING.md "Song actions menu" done criterion: every row works on a song from Search. Each
    /// row is tapped the way a VoiceOver user taps it, and its action reaches the player, the
    /// queue, the downloads or the pages.
    func testEveryRowWorksOnASongFromSearch() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        var song = CollectionsFixtures.song("search1", "Instant Crush")
        song.albumId = "MPREb_ram"
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        var enqueued: [[Song]] = []
        store.enqueueDownloads = { songs, _ in enqueued.append(songs) }

        let host = await host(
            SongActionsSheet(song: song), model: model, inNavigation: false, inScene: true, settle: 0.8)
        XCTAssertTrue(service.calls.contains("menu:search1"), "the menu refreshes the rating as it opens")
        func tap(_ identifier: String, _ label: String) async throws {
            let found = await host.view.control(identifier: identifier, label: label)
            let row = try XCTUnwrap(found, "the \(label) row is not on screen: \(host.view.renderedLabels)")
            XCTAssertTrue(row.accessibilityActivate(), "the \(label) row took no tap")
        }

        // Like: the player's rating, which the sheet shows in place.
        try await tap("songActions.like", L10n.like)
        await waitUntil("the song is liked") { model.player.likeStatus(of: song) == .like }
        // Download.
        try await tap("songActions.download", L10n.download)
        XCTAssertEqual(enqueued.first?.map(\.videoId), ["search1"])
        // Play next / add to queue go through the player's queue.
        try await tap("songActions.playNext", L10n.playNext)
        XCTAssertEqual(model.player.notice?.message, L10n.songWillPlayNext)
        try await tap("songActions.addToQueue", L10n.addToQueue)
        XCTAssertEqual(model.player.notice?.message, L10n.songAddedToQueue)
        // Open album / artist route to their pages.
        try await tap("songActions.openAlbum", L10n.openAlbum)
        try await tap("songActions.openArtist", L10n.openArtist)
        XCTAssertEqual(model.router.path(for: model.router.selectedTab).map(\.browseId), ["MPREb_ram", "UCartist"])
        // Share builds the track's link; the row is a ShareLink, which a test cannot tap.
        XCTAssertEqual(
            DetailText.shareURL(videoId: song.videoId)?.absoluteString, "https://music.youtube.com/watch?v=search1")
    }

    /// "Remove from this playlist" appears only on an editable playlist page for a row with an
    /// entry id — checked through the sheet's own rule.
    func testRemoveFromPlaylistIsOfferedOnlyOnTheAccountsOwnPlaylist() async {
        let service = FakeCollectionsService()
        service.playlists = [UserPlaylist(playlistId: "PLmine", title: "Mine", subtitle: "", thumbnailUrl: nil)]
        service.owned["VLPLmine"] = true
        let (_, store, _) = makeCollectionsTestModel(self, service: service)
        await store.loadPlaylists()
        await store.resolvePlaylistOwnership("VLPLmine")
        XCTAssertNotNil(store.editablePlaylist("VLPLmine"))
        XCTAssertNil(store.editablePlaylist("VLPLother"))
    }

    /// The sleep timer picker's rows arm and cancel the timer.
    func testTheSleepTimerPickerArmsAndCancels() async throws {
        await enableAccessibilityTree()
        let (model, _, _) = makeCollectionsTestModel(self)
        let host = await host(
            SleepTimerPicker(accent: .red, divider: .gray) {}, model: model, inNavigation: false,
            inScene: true, settle: 0.8)
        func tap(_ identifier: String, _ label: String) async throws {
            let found = await host.view.control(identifier: identifier, label: label)
            let row = try XCTUnwrap(found, "the \(label) row is not on screen: \(host.view.renderedLabels)")
            XCTAssertTrue(row.accessibilityActivate(), "the \(label) row took no tap")
        }

        try await tap("sleepTimer.afterThisSong", L10n.afterThisSong)
        XCTAssertEqual(model.player.sleepTimer?.afterTrack, true)
        try await tap("sleepTimer.off", L10n.turnOffTimer)
        XCTAssertNil(model.player.sleepTimer)
    }

    func testSongInfoRowAppearsOnOnlineTracksAndStaysHiddenOffline() async throws {
        await enableAccessibilityTree()
        let stubClient = InnerTubeClient(session: OfflineSongInfoProtocol.session(), retryBaseDelay: .milliseconds(1))
        let defaults = UserDefaults(suiteName: "bitchord.songactions.tests.\(UUID().uuidString)")!
        var launch = AppLaunchOptions()
        launch.restoresQueue = false
        launch.integratesWithSystem = false
        let model = AppModel(
            settings: makeTestSettings(),
            likeState: LikeState(),
            searchHistory: SearchHistory(defaults: defaults),
            network: NetworkMonitor(),
            innerTube: stubClient,
            audioCache: nil,
            launch: launch
        )
        let store = CollectionsStore(service: FakeCollectionsService(), likeState: model.likeState)
        CollectionsStore.install(store, for: model)
        let engine = model.engine
        addTeardownBlock { @MainActor in engine.shutdown() }

        let online = CollectionsFixtures.song("online01", "Digital Love")
        let onlineHost = await host(
            SongActionsSheet(song: online), model: model, inNavigation: false, inScene: true, settle: 0.6)
        let infoControl = await onlineHost.view.control(identifier: "songActions.songInfo", label: L10n.songInfo)
        let infoButton = try XCTUnwrap(infoControl, "Song info row missing: \(onlineHost.view.renderedLabels)")
        XCTAssertTrue(infoButton.accessibilityActivate())
        await waitUntil("Song info panel is shown") {
            onlineHost.view.renderedLabels.contains { $0.contains("42") }
        }
        XCTAssertTrue(onlineHost.view.renderedLabels.contains(L10n.songInfo))

        var offline = CollectionsFixtures.song("offline01", "Local File")
        offline.localUri = "file:///tmp/local.m4a"
        let offlineHost = await host(
            SongActionsSheet(song: offline), model: model, inNavigation: false, inScene: true, settle: 0.6)
        XCTAssertFalse(offlineHost.view.renderedIdentifiers.contains("songActions.songInfo"))
        XCTAssertFalse(offlineHost.view.renderedLabels.contains(L10n.songInfo))
    }
}

private final class OfflineSongInfoProtocol: URLProtocol {
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body: Data
        if request.url?.path == "/youtubei/v1/player" {
            body = Data(
                #"{"videoDetails":{"videoId":"online01","title":"Digital Love","author":"Daft Punk","viewCount":"42"}}"#
                    .utf8)
        } else {
            body = Data(#"{}"#.utf8)
        }
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://music.youtube.com")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineSongInfoProtocol.self]
        return URLSession(configuration: config)
    }
}

@MainActor
final class BrowseActionsMenuTests: XCTestCase {
    /// PORTING.md "Album and playlist actions menu" done criterion: "Download all" on an album saves
    /// every track — filed under the album, each row stamped with the album's name and cover.
    func testDownloadAllOnAnAlbumCardQueuesEveryTrack() async throws {
        let (store, service) = makeCollectionsStore()
        service.allSongsById["MPREb_card"] = CollectionsFixtures.albumSongs
        var batches: [([Song], DownloadTarget?)] = []
        store.enqueueDownloads = { batches.append(($0, $1)) }
        let card = BrowseItem(
            browseId: "MPREb_card", title: "Discovery", subtitle: "Daft Punk", thumbnailUrl: "https://x/cover.jpg",
            type: .album)

        let tracks = try await store.songs(for: card, known: []).get()
        store.downloadAll(tracks, item: card)
        let batch = try XCTUnwrap(batches.first)
        XCTAssertEqual(batch.0.map(\.videoId), CollectionsFixtures.albumSongs.map(\.videoId))
        XCTAssertTrue(batch.0.allSatisfy { $0.albumName == "Discovery" && $0.thumbnailUrl == "https://x/cover.jpg" })
        XCTAssertTrue(batch.0.allSatisfy { $0.playbackSourceType == .browse && $0.playbackSourceId == "MPREb_card" })
        XCTAssertEqual(batch.1?.id, "MPREb_card")
        XCTAssertEqual(batch.1?.playlist, false)
    }

    /// Queue rows work from a card whose page was never opened (the listing is fetched), and a card
    /// with nothing behind it says so.
    func testQueueRowsFetchTheListingForACard() async throws {
        let (store, service) = makeCollectionsStore()
        service.allSongsById["VLPLcard"] = CollectionsFixtures.playlistSongs
        let card = BrowseItem(browseId: "VLPLcard", title: "Mix", subtitle: "", thumbnailUrl: nil, type: .playlist)
        let songs = try await store.songs(for: card, known: []).get()
        XCTAssertEqual(songs.map(\.videoId), ["p1", "p2", "p3"])
        XCTAssertTrue(songs.allSatisfy { $0.albumName == nil })

        let harness = PlayerHarness(test: self)
        harness.player.addToQueue(songs)
        XCTAssertEqual(harness.player.songs.count, 3)

        let empty = await store.songs(
            for: BrowseItem(browseId: "VLPLnothing", title: "", subtitle: "", thumbnailUrl: nil, type: .playlist),
            known: [])
        if case .success = empty { XCTFail("an empty listing is an error") }
    }

    /// The page's own overflow hands the sheet its rows (no Play/Shuffle/Open); a card does not.
    func testTheSheetFromThePageUsesThePagesRows() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let item = BrowseItem(
            browseId: CollectionsFixtures.albumId, title: "Discovery", subtitle: "", thumbnailUrl: nil, type: .album)
        store.pageMenuContext = (CollectionsFixtures.albumId, CollectionsFixtures.albumSongs)
        let page = await host(
            BrowseActionsSheet(item: item), model: model, inNavigation: false, inScene: true, settle: 0.8)
        let queueRow = await page.view.control(identifier: "browseActions.playNext", label: L10n.playNext)
        XCTAssertNotNil(queueRow, "the page's sheet drew no rows: \(page.view.renderedLabels)")
        func draws(_ host: UIHostingController<AnyView>, _ identifier: String, _ label: String) -> Bool {
            !host.view.accessibleControls(identifier: identifier, label: label).isEmpty
        }
        let openLabel = DetailText.openLabel(of: .album)
        XCTAssertTrue(draws(page, "browseActions.downloadAll", L10n.downloadAll), "\(page.view.renderedLabels)")
        XCTAssertFalse(draws(page, "browseActions.play", L10n.play), "the page has Play beside the menu already")
        XCTAssertFalse(
            draws(page, "browseActions.shuffle", L10n.shuffle), "the page has Shuffle beside the menu already")
        XCTAssertFalse(draws(page, "browseActions.open", openLabel), "the page is already open")

        let cardItem = BrowseItem(browseId: "VLPLx", title: "X", subtitle: "", thumbnailUrl: nil, type: .playlist)
        let card = await self.host(
            BrowseActionsSheet(item: cardItem), model: model, colorScheme: .light, inNavigation: false,
            inScene: true, settle: 0.8)
        let cardQueueRow = await card.view.control(identifier: "browseActions.playNext", label: L10n.playNext)
        XCTAssertNotNil(cardQueueRow, "the card's sheet drew no rows: \(card.view.renderedLabels)")
        XCTAssertTrue(draws(card, "browseActions.play", L10n.play), "\(card.view.renderedLabels)")
        XCTAssertTrue(draws(card, "browseActions.shuffle", L10n.shuffle), "\(card.view.renderedLabels)")
        XCTAssertTrue(
            draws(card, "browseActions.open", DetailText.openLabel(of: .playlist)), "\(card.view.renderedLabels)")
    }
}

/// The bar takes the page's title only once the header's own title has scrolled under it
/// (MainActivity's `detailScrolled`), and gives it back on the way up.
@MainActor
final class DetailScrollTitleTests: XCTestCase {
    func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }

    private func check(_ screen: some View, model: AppModel, title: String) async throws {
        let host = await host(screen, model: model, settle: 1)
        let scroll = try XCTUnwrap(
            all(host.view).compactMap { $0 as? UIScrollView }.max { $0.contentSize.height < $1.contentSize.height })
        // A root page with no title and nothing in its bar may have no bar drawn at all yet.
        func barTitle() -> String { all(host.view).compactMap { $0 as? UINavigationBar }.first?.topItem?.title ?? "" }
        XCTAssertEqual(barTitle(), "", "the header shows the title at the top of the page")
        scroll.setContentOffset(CGPoint(x: 0, y: 1500), animated: false)
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertEqual(barTitle(), title)
        scroll.setContentOffset(.zero, animated: false)
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertEqual(barTitle(), "")
    }

    func testTheAlbumBarTakesTheTitleOnceTheHeaderScrollsAway() async throws {
        let service = FakeCollectionsService()
        var page = CollectionsFixtures.albumPage
        page.songs = (1...40).map { CollectionsFixtures.song("x\($0)", "Song \($0)") }
        service.songPages[CollectionsFixtures.albumId] = page
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        try await check(
            AlbumPlaylistScreen(browseId: CollectionsFixtures.albumId, seed: nil), model: model, title: "Discovery")
    }

    func testTheArtistBarTakesTheNameOnceTheHeaderScrollsAway() async throws {
        let service = FakeCollectionsService()
        service.artistPages[CollectionsFixtures.artistId] = CollectionsFixtures.artistPage
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        try await check(
            ArtistScreen(browseId: CollectionsFixtures.artistId, seed: nil), model: model, title: "Daft Punk")
    }
}
