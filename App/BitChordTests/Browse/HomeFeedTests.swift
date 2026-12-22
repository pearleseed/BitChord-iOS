import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

/// PORTING.md "Home feed": YouTube Music's shelves, Recents first when signed in, more shelves as
/// the end nears, pull to refresh; a song card starts a one-off, a collection opens its page.
@MainActor
final class HomeFeedTests: XCTestCase {

}

extension HomeFeedTests {
    // MARK: - Against the real InnerTube client over recorded answers

    /// The regression for "Home stays on its skeletons forever": the model must reach .success
    /// from a real InnerTubeClient + YTMusicRepository answering FEmusic_home.
    func testHomeReachesSuccessAgainstAStubbedInnerTube() async throws {
        let repository = makeStubbedRepository()
        let feed = HomeFeedModel()

        await feed.load(repository, listener: nil, signedIn: false)

        let shelves = try XCTUnwrap(feed.state.value, "state: \(feed.state)")
        XCTAssertFalse(shelves.isEmpty)
        XCTAssertTrue(shelves.contains { $0.title.contains("biggest hits") }, shelves.map(\.title).description)
        XCTAssertNotNil(feed.continuation, "FEmusic_home's own continuation is kept for paging")
        XCTAssertFalse(feed.loadingMore, "every first-page request settled")
        XCTAssertFalse(feed.recentlyPlayedLoading)
        let requested = InnerTubeStub.requests.joined(separator: "\n")
        XCTAssertTrue(requested.contains("FEmusic_home"))
        XCTAssertTrue(requested.contains("FEmusic_new_releases"), "supplements are fetched alongside")
        XCTAssertFalse(requested.contains("FEmusic_history"), "signed out: no Recents request")
        // Titles are unique across the core feed and its supplements.
        let titles = shelves.map { $0.title.lowercased() }
        XCTAssertEqual(titles.count, Set(titles).count)
    }

    func testMoreShelvesAreAppendedFromTheContinuation() async throws {
        let repository = makeStubbedRepository()
        let feed = HomeFeedModel()
        await feed.load(repository, listener: nil, signedIn: false)
        let before = try XCTUnwrap(feed.state.value).count

        await feed.loadMore(repository)

        let after = try XCTUnwrap(feed.state.value)
        XCTAssertGreaterThan(after.count, before, "the continuation page's shelves land at the tail")
        XCTAssertTrue(InnerTubeStub.requests.contains { $0.hasSuffix("/browse ") }, "a continuation request was made")
    }

    func testAFailingHomeShowsAFriendlyErrorAndRetryRecovers() async throws {
        let offline = [InnerTubeStub.Route]() // every request fails as "no connection"
        let failing = makeStubbedRepository(routes: offline)
        let feed = HomeFeedModel()
        await feed.load(failing, listener: nil, signedIn: false)
        XCTAssertEqual(feed.state.errorMessage, tr(.noInternetConnection))

        let working = makeStubbedRepository()
        await feed.load(working, listener: nil, signedIn: false)
        XCTAssertNotNil(feed.state.value)
    }

    // MARK: - Feed rules (scripted)

    func testRecentsLeadWhenSignedInAndReplaceAStaleCopyFromTheFeed() async throws {
        let catalog = ScriptedCatalog()
        catalog.homeAnswer = {
            HomeFeed(shelves: [shelf("Quick picks", ["a"]), shelf("recents", ["old"])], continuation: nil)
        }
        catalog.recentAnswer = {
            await Task.yield()
            return shelf("Recents", ["r1", "r2"])
        }
        let feed = HomeFeedModel(supplementIds: [])

        await feed.load(catalog, listener: "account-1", signedIn: true)

        let shelves = try XCTUnwrap(feed.state.value)
        XCTAssertEqual(shelves.map(\.title), ["Recents", "Quick picks"])
        XCTAssertEqual(shelves[0].items.compactMap(\.videoId), ["r1", "r2"])
        XCTAssertFalse(feed.recentlyPlayedLoading)
        XCTAssertTrue(feed.isLoaded(for: "account-1"))
        XCTAssertFalse(feed.isLoaded(for: nil), "signing out is a different listener and reloads")
    }

    func testWhileRecentsLoadsItsSkeletonOwnsTheHeadOfThePage() async throws {
        let catalog = ScriptedCatalog()
        let gate = AsyncGate()
        catalog.homeAnswer = { HomeFeed(shelves: [shelf("Quick picks", ["a"])], continuation: nil) }
        catalog.recentAnswer = {
            await gate.wait()
            return nil
        }
        let feed = HomeFeedModel(supplementIds: [])
        let load = Task { await feed.load(catalog, listener: "k", signedIn: true) }
        await waitUntil("core feed published") { feed.state.value != nil }
        XCTAssertTrue(feed.recentlyPlayedLoading)
        await gate.open()
        await load.value
        XCTAssertFalse(feed.recentlyPlayedLoading)
        XCTAssertEqual(feed.state.value?.map(\.title), ["Quick picks"], "no history: no Recents shelf")
    }

    func testSupplementsJoinTheFeedWithoutRepeatingATitle() async throws {
        let catalog = ScriptedCatalog()
        catalog.homeAnswer = {
            HomeFeed(shelves: [shelf("Quick picks", ["a"]), shelf("New releases", ["b"])], continuation: "t1")
        }
        catalog.supplementAnswers["FEmusic_new_releases"] = {
            await Task.yield()
            return [shelf("new releases", ["c"]), shelf("Albums & singles", ["d"])]
        }
        let feed = HomeFeedModel(supplementIds: ["FEmusic_new_releases"])
        await feed.load(catalog, listener: nil, signedIn: false)
        XCTAssertEqual(feed.state.value?.map(\.title), ["Quick picks", "New releases", "Albums & singles"])
    }

    func testTheCoreFeedFailingIsOnlyAnErrorWhenNothingElseArrived() async throws {
        let catalog = ScriptedCatalog()
        catalog.homeAnswer = { throw InnerTubeError.httpStatus(403, endpoint: "browse") }
        let feed = HomeFeedModel(supplementIds: [])
        await feed.load(catalog, listener: nil, signedIn: false)
        XCTAssertEqual(feed.state.errorMessage, tr(.youtubeRequestRejected))

        catalog.supplementAnswers["FEmusic_explore"] = { [shelf("Charts", ["x"])] }
        let withSupplement = HomeFeedModel(supplementIds: ["FEmusic_explore"])
        catalog.homeAnswer = {
            await Task.yield()
            throw URLError(.timedOut)
        }
        await withSupplement.load(catalog, listener: nil, signedIn: false)
        XCTAssertEqual(withSupplement.state.value?.map(\.title), ["Charts"], "a supplement already on screen stays")
    }

    func testAHome400KeepsTheSameListenersShelvesWhileRetrying() async {
        let catalog = ScriptedCatalog()
        catalog.homeAnswer = { HomeFeed(shelves: [shelf("Quick picks", ["a"])], continuation: nil) }
        let feed = HomeFeedModel(supplementIds: [])
        await feed.load(catalog, listener: nil, signedIn: false)

        catalog.homeAnswer = { throw InnerTubeError.httpStatus(400, endpoint: "browse") }
        await feed.load(catalog, listener: nil, signedIn: false)
        XCTAssertEqual(feed.state.value?.map(\.title), ["Quick picks"])
        XCTAssertEqual(feed.loadError, tr(.somethingWentWrong))

        catalog.homeAnswer = { HomeFeed(shelves: [shelf("Fresh picks", ["b"])], continuation: nil) }
        await feed.load(catalog, listener: nil, signedIn: false)
        XCTAssertEqual(feed.state.value?.map(\.title), ["Fresh picks"])
        XCTAssertNil(feed.loadError)
    }

    func testPagingStopsWhenAPageAddsNothingNew() async throws {
        let catalog = ScriptedCatalog()
        catalog.homeAnswer = { HomeFeed(shelves: [shelf("Quick picks", ["a"])], continuation: "t1") }
        catalog.moreAnswer = { token in
            token == "t1"
                ? HomeFeed(shelves: [shelf("Mixed for you", ["m"])], continuation: "t2")
                : HomeFeed(shelves: [shelf("Quick picks", ["a"])], continuation: "t3")
        }
        let feed = HomeFeedModel(supplementIds: [])
        await feed.load(catalog, listener: nil, signedIn: false)

        await feed.loadMore(catalog)
        XCTAssertEqual(feed.state.value?.map(\.title), ["Quick picks", "Mixed for you"])
        XCTAssertEqual(feed.continuation, "t2")

        await feed.loadMore(catalog)
        XCTAssertNil(feed.continuation, "a page of repeats means the feed looped: stop, don't spin")
        await feed.loadMore(catalog)
        XCTAssertEqual(catalog.calls.filter { $0.hasPrefix("more:") }, ["more:t1", "more:t2"])
    }

    func testPullToRefreshKeepsTheFeedOnScreenAndSwapsItInPlace() async throws {
        let catalog = ScriptedCatalog()
        var round = 0
        catalog.homeAnswer = {
            round += 1
            return HomeFeed(shelves: [shelf("Round \(round)", ["a"])], continuation: nil)
        }
        let feed = HomeFeedModel(supplementIds: [])
        await feed.load(catalog, listener: nil, signedIn: false)
        XCTAssertEqual(feed.state.value?.map(\.title), ["Round 1"])

        let refreshStarted = AppAsyncSignal()
        let refreshGate = AsyncGate()
        catalog.homeAnswer = {
            await refreshStarted.signal()
            await refreshGate.wait()
            return HomeFeed(shelves: [shelf("Round 2", ["b"])], continuation: nil)
        }
        let refresh = Task { await feed.refresh(catalog, listener: nil, signedIn: false) }
        await refreshStarted.wait()
        XCTAssertTrue(feed.refreshing)
        XCTAssertEqual(feed.state.value?.map(\.title), ["Round 1"], "no skeleton during a refresh")
        await refreshGate.open()
        await refresh.value
        XCTAssertEqual(feed.state.value?.map(\.title), ["Round 2"])
        XCTAssertFalse(feed.refreshing)
    }

    func testARefreshFinishesWhenTheTaskThatAskedForItIsCancelled() async throws {
        let catalog = ScriptedCatalog()
        catalog.homeAnswer = { HomeFeed(shelves: [shelf("Round 1", ["a"])], continuation: nil) }
        let feed = HomeFeedModel(supplementIds: [])
        await feed.load(catalog, listener: nil, signedIn: false)

        let refreshStarted = AppAsyncSignal()
        let refreshGate = AsyncGate()
        catalog.homeAnswer = {
            await refreshStarted.signal()
            await refreshGate.wait()
            return HomeFeed(shelves: [shelf("Round 2", ["b"])], continuation: nil)
        }
        let pull = Task { await feed.refresh(catalog, listener: nil, signedIn: false) }
        await refreshStarted.wait()
        pull.cancel()
        await refreshGate.open()
        await pull.value
        XCTAssertEqual(feed.state.value?.map(\.title), ["Round 2"])
        XCTAssertFalse(feed.refreshing)
    }

    func testAnOlderLoadCannotOverwriteANewerOne() async throws {
        let catalog = ScriptedCatalog()
        let loadStarted = AppAsyncSignal()
        let loadGate = AsyncGate()
        catalog.homeAnswer = {
            await loadStarted.signal()
            await loadGate.wait()
            XCTAssertTrue(Task.isCancelled, "Stop spending bandwidth on the previous account")
            return HomeFeed(shelves: [shelf("Old account", ["a"])], continuation: nil)
        }
        let feed = HomeFeedModel(supplementIds: [])
        let first = Task { await feed.load(catalog, listener: "old", signedIn: false) }
        await loadStarted.wait()
        catalog.homeAnswer = { HomeFeed(shelves: [shelf("New account", ["b"])], continuation: nil) }
        await feed.load(catalog, listener: "new", signedIn: false)
        await loadGate.open()
        await first.value
        XCTAssertEqual(feed.state.value?.map(\.title), ["New account"])
    }
}
