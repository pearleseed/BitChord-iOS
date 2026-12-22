import BitChordCore
import InnerTube
import PlaybackPolicy
import PlaybackQueue
import Sources
import SwiftUI
import XCTest

@testable import BitChord

/// PORTING.md "Search": suggestions while typing, filters, the top result, paging, recent
/// searches; and "Swipe to queue" on its song rows.
@MainActor
final class SearchTests: XCTestCase {

}

extension SearchTests {
    private func model(_ catalog: BrowseCatalog) -> SearchModel {
        SearchModel(catalog: catalog, suggestDelay: .milliseconds(5), typeaheadDelay: .milliseconds(10))
    }

    func testSubmissionCancelsBothCompletionRequests() throws {
        let search = model(makeStubbedRepository())
        search.onQueryChange("daft punk")
        let suggestions = try XCTUnwrap(search.suggestTask)
        let typeahead = try XCTUnwrap(search.typeaheadTask)
        search.submit()
        XCTAssertTrue(suggestions.isCancelled)
        XCTAssertTrue(typeahead.isCancelled)
    }

    // MARK: - Against the real InnerTube client over recorded answers

    func testSubmittingASearchShowsTheTopResultAndGroupedSectionsFromAStubbedInnerTube() async throws {
        let search = model(makeStubbedRepository())
        search.onQueryChange("daft punk")
        search.submit()
        XCTAssertEqual(search.results, .loading)
        XCTAssertTrue(search.showsFilters, "the pills are up as soon as there's a search to narrow")

        await waitUntil("results") { search.results?.value != nil }
        let rows = try XCTUnwrap(search.results?.value)
        let sections = SearchSection.sections(rows, filter: .all)
        XCTAssertEqual(sections.first?.title, tr(.songs))
        XCTAssertTrue(sections.allSatisfy { !$0.rows.isEmpty })
        XCTAssertFalse(
            sections.contains { $0.rows.contains { if case .topTrack = $0 { true } else { false } } },
            "the top result is drawn as its own card, not inside a section")
        XCTAssertTrue(InnerTubeStub.requests.contains { $0.hasSuffix("/search daft punk") })
    }

    func testTheNextPageIsFetchedAtTheEndAndMergedWithoutRepeats() async throws {
        let search = model(makeStubbedRepository())
        search.onQueryChange("daft punk")
        search.onFilterChange(.songs)
        await waitUntil("first page") { search.results?.value != nil }
        let first = try XCTUnwrap(search.results?.value).count
        XCTAssertTrue(search.canLoadMore)

        await search.loadMore()

        let merged = try XCTUnwrap(search.results?.value)
        XCTAssertGreaterThan(merged.count, first)
        XCTAssertEqual(merged.count, Set(merged.map(SearchModel.identity)).count)
        XCTAssertEqual(SearchSection.sections(merged, filter: .songs).count, 1, "a filtered search is one untitled run")
        XCTAssertNil(SearchSection.sections(merged, filter: .songs).first?.title)
    }

    /// A result row half a page from the end asks for the next page, so it lands before the reader
    /// gets there (Android waits until the last visible row is within four of the end, and a quick
    /// scroll then reaches the bottom with the page still in flight). Rows further up ask nothing.
    func testTheNextPageIsAskedForHalfAPageFromTheEnd() async throws {
        let catalog = ScriptedCatalog()
        catalog.searchAnswer = { _, _ in .init(rows: (0..<20).map { track("r\($0)") }, continuation: "page-2") }
        catalog.continuationAnswer = { _ in .init(rows: [track("r20")], continuation: nil) }
        let search = model(catalog)
        search.onQueryChange("q")
        search.submit()
        await waitUntil("the first page") { search.results?.value != nil }

        search.rowAppeared(at: 9, of: 20)
        // Asserting that nothing is asked before the threshold.
        await settleAsyncTasks(ticks: 16)
        XCTAssertFalse(catalog.calls.contains("continuation:page-2"), "eleven rows from the end is too soon")

        search.rowAppeared(at: 10, of: 20)
        await waitUntil("the next page is asked for") { catalog.calls.contains("continuation:page-2") }
        await waitUntil("and lands") { search.results?.value?.count == 21 }
    }

    func testTypingShowsTheTypedTextThenCompletions() async throws {
        let search = model(makeStubbedRepository())
        search.onQueryChange("daft pu")
        XCTAssertNil(search.results, "typing alone never runs a search")
        await waitUntil("suggestions") { search.isSuggesting }
        XCTAssertEqual(search.suggestions.first, "daft pu", "the first row is the text as typed")
        XCTAssertLessThanOrEqual(search.visibleSuggestions.count, SearchModel.visibleSuggestions)
        XCTAssertFalse(search.visibleSuggestions.contains("daft pu"), "the echo is left out; it's in the field")
        XCTAssertFalse(search.showsFilters, "the pills hide while typing")
    }

    /// PORTING.md's done criterion: filter by Albums, open one, and it's in recent searches.
    func testFilteringByAlbumsOpeningOneAndFindingItInRecentSearches() async throws {
        let app = makeBrowseTestApp()
        let search = SearchModel(catalog: app.repository)
        search.onQueryChange("daft punk")
        search.submit()
        search.onFilterChange(.albums)
        await waitUntil("album results") { search.results?.value != nil && search.filter == .albums }
        let rows = try XCTUnwrap(search.results?.value)
        let album = try XCTUnwrap(
            rows.lazy.compactMap { row -> BrowseItem? in
                if case .browse(let item) = row, item.type == .album { return item } else { return nil }
            }.first, "albums: \(rows)")

        BrowseNavigator(app: app).openSearchHit(album)

        guard case .album(let browseId, _)? = app.router.path(for: app.router.selectedTab).last else {
            return XCTFail("the album page opens")
        }
        XCTAssertEqual(browseId, album.browseId)
        search.onQueryChange("")
        XCTAssertNil(search.results, "back on the empty field…")
        XCTAssertEqual(app.searchHistory.recent.first?.id, album.browseId, "…the album leads the recent searches")
        XCTAssertEqual(app.searchHistory.recent.first?.entityType, .album)

        // Opening it again from the recents doesn't re-record it.
        let stamp = try XCTUnwrap(app.searchHistory.recent.first?.timestamp)
        BrowseNavigator(app: app).openRecent(try XCTUnwrap(app.searchHistory.recent.first))
        XCTAssertEqual(app.searchHistory.recent.first?.timestamp, stamp)
    }

    // MARK: - Rules (scripted)

    func testTypeaheadIsCappedAndGoesAwayOnSubmit() async throws {
        let catalog = ScriptedCatalog()
        catalog.suggestionsAnswer = { input in ["\(input) one", "\(input) two"] }
        catalog.typeaheadAnswer = { _ in .init(rows: (0..<12).map { track("t\($0)") }, continuation: nil) }
        catalog.searchAnswer = { _, _ in .init(rows: [track("r1")], continuation: nil) }
        let search = model(catalog)

        search.onQueryChange("blur")
        await waitUntil("typeahead") { search.showsTypeahead }
        XCTAssertEqual(search.typeahead.count, SearchModel.typeaheadMaxResults)

        search.submit()
        XCTAssertFalse(search.isSuggesting)
        XCTAssertFalse(search.showsTypeahead)
        await waitUntil("results") { search.results?.value != nil }
    }

    func testCompletionsForTextThatWasTypedPastAreDropped() async throws {
        let catalog = ScriptedCatalog()
        let startedBl = AppAsyncSignal()
        let releaseBl = AsyncGate()
        catalog.suggestionsAnswer = { input in
            if input == "bl" {
                await startedBl.signal()
                await releaseBl.wait()
            }
            return ["\(input)!"]
        }
        let search = model(catalog)
        search.onQueryChange("bl")
        await startedBl.wait()
        search.onQueryChange("blu")
        await waitUntil("suggestions for blu") { search.suggestions.first == "blu" }
        await releaseBl.open()
        await settleAsyncTasks()
        XCTAssertEqual(search.suggestions, ["blu", "blu!"])
    }

    func testPickingASuggestionSearchesIt() async throws {
        let catalog = ScriptedCatalog()
        catalog.searchAnswer = { query, _ in .init(rows: [track(query)], continuation: nil) }
        let search = model(catalog)
        search.onQueryChange("daf")
        search.searchFor("daft punk")
        XCTAssertEqual(search.query, "daft punk")
        await waitUntil("results") { search.results?.value != nil }
        XCTAssertEqual(catalog.calls.filter { $0.hasPrefix("search:") }, ["search:ALL:daft punk"])
    }

    func testFiltersRerunTheSearchAndAnAnswerAlreadyKnownShowsAtOnce() async throws {
        let catalog = ScriptedCatalog()
        catalog.searchAnswer = { query, filter in .init(rows: [track("\(filter.rawValue)-\(query)")], continuation: nil)
        }
        let search = model(catalog)
        search.onQueryChange("air")
        search.submit()
        await waitUntil("all") { search.results?.value != nil }

        search.onFilterChange(.albums)
        XCTAssertEqual(search.filter, .albums)
        await waitUntil("albums") { search.results?.value?.first?.song?.videoId == "ALBUMS-air" }

        search.onFilterChange(.all)
        XCTAssertEqual(search.results?.value?.first?.song?.videoId, "ALL-air", "cached: no skeleton, no request")
        XCTAssertEqual(catalog.calls.filter { $0.hasPrefix("search:") }.count, 2)

        search.onFilterChange(.all)
        XCTAssertEqual(
            catalog.calls.filter { $0.hasPrefix("search:") }.count, 2, "re-picking the same filter is a no-op")
    }

    func testANarrowerQueryShowsTheBroaderAnswerWhileItLoads() async throws {
        let catalog = ScriptedCatalog()
        let gate = AsyncGate()
        catalog.searchAnswer = { query, _ in
            if query == "daft punk" { await gate.wait() }
            return .init(rows: [track(query)], continuation: nil)
        }
        let search = model(catalog)
        search.onQueryChange("daft")
        search.submit()
        await waitUntil("daft") { search.results?.value != nil }

        search.onQueryChange("daft punk")
        search.submit()
        XCTAssertEqual(search.results?.value?.first?.song?.videoId, "daft", "the earlier answer stays up")
        await gate.open()
        await waitUntil("daft punk") { search.results?.value?.first?.song?.videoId == "daft punk" }
    }

    func testAnEarlierQuerysRowsStandInUntilTheRealAnswerLands() async throws {
        let catalog = ScriptedCatalog()
        let gate = AsyncGate()
        catalog.searchAnswer = { query, _ in
            if query == "daft punk" { await gate.wait() }
            return .init(rows: [track(query)], continuation: nil)
        }
        let search = model(catalog)
        search.onQueryChange("daft")
        search.submit()
        await waitUntil("daft") { search.results?.value != nil }
        XCTAssertTrue(search.resultsAreFinal)

        search.onQueryChange("daft punk")
        search.submit()
        XCTAssertNotNil(search.results?.value, "the earlier answer is up")
        XCTAssertFalse(search.resultsAreFinal, "but it is not the answer to what was asked")
        await gate.open()
        await waitUntil("the real answer") { search.resultsAreFinal }
        XCTAssertEqual(search.results?.value?.first?.song?.videoId, "daft punk")
    }

    func testASearchHandedOverFromOutsideIgnoresThePillChosenEarlier() async throws {
        let catalog = ScriptedCatalog()
        catalog.searchAnswer = { query, filter in .init(rows: [track("\(filter.rawValue)-\(query)")], continuation: nil)
        }
        let search = model(catalog)
        search.onQueryChange("air")
        search.onFilterChange(.albums)
        await waitUntil("albums") { search.results?.value != nil }

        search.searchFromOutside("daft punk")

        XCTAssertEqual(search.filter, .all)
        await waitUntil("the unfiltered answer") { search.results?.value?.first?.song?.videoId == "ALL-daft punk" }
        XCTAssertEqual(
            catalog.calls.filter { $0.hasPrefix("search:") }, ["search:ALBUMS:air", "search:ALL:daft punk"],
            "one request, not a throwaway for the old filter")
    }

    func testOnlyTheNewestSearchLands() async throws {
        let catalog = ScriptedCatalog()
        let startedSlow = AppAsyncSignal()
        let releaseSlow = AsyncGate()
        catalog.searchAnswer = { query, _ in
            if query == "slow" {
                await startedSlow.signal()
                await releaseSlow.wait()
            }
            return .init(rows: [track(query)], continuation: nil)
        }
        let search = model(catalog)
        search.onQueryChange("slow")
        search.submit()
        await startedSlow.wait()
        search.onQueryChange("quick")
        search.submit()
        await waitUntil("quick") { search.results?.value?.first?.song?.videoId == "quick" }
        await releaseSlow.open()
        await settleAsyncTasks()
        XCTAssertEqual(search.results?.value?.first?.song?.videoId, "quick")
    }
}

extension SearchTests {

    func testNoHitsAndFailuresAreMessagesAndClearingTheFieldGoesBackToRecents() async throws {
        let catalog = ScriptedCatalog()
        let search = model(catalog)
        search.onQueryChange("zzzz")
        search.submit()
        await waitUntil("no results") { search.results?.errorMessage != nil }
        XCTAssertEqual(search.results?.errorMessage, tr(.noResults))
        XCTAssertTrue(search.showsFilters, "the pills stay so a filter that finds nothing can be left")

        catalog.searchAnswer = { _, _ in throw URLError(.notConnectedToInternet) }
        search.onQueryChange("offline")
        search.submit()
        await waitUntil("failure") { search.results?.errorMessage == tr(.noInternetConnection) }

        search.onQueryChange("")
        XCTAssertNil(search.results, "an empty field shows recent searches again")
        XCTAssertFalse(search.showsFilters)
    }

    func testRecentSearchesKeepTwentyNewestFirstAndCanBeRemoved() {
        let suite = "bitchord.browse.history.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let history = SearchHistory(defaults: defaults)
        for index in 0..<25 {
            history.record(SearchHistoryEntity(song: Song(videoId: "v\(index)", title: "Song \(index)", artist: "A")))
        }
        XCTAssertEqual(history.recent.count, 20)
        XCTAssertEqual(history.recent.first?.id, "v24")

        history.record(
            SearchHistoryEntity(
                item: BrowseItem(browseId: "MPREb_1", title: "Album", subtitle: "", thumbnailUrl: nil, type: .album)))
        XCTAssertEqual(history.recent.first?.entityType, .album)
        history.remove(id: "MPREb_1")
        XCTAssertFalse(history.recent.contains { $0.id == "MPREb_1" })
        history.clear()
        XCTAssertTrue(history.recent.isEmpty)
    }

    // MARK: - Swipe to queue

    func testSwipingASearchHitQueuesItNextOrLastPerTheSetting() async throws {
        let harness = PlayerHarness(test: self)
        let playing = try harness.song("p1")
        let later = try harness.song("p2")
        harness.player.play([playing, later], source: QueueSource(title: "Album", type: .browse))
        await waitUntil("playing") { harness.player.currentSong?.videoId == "p1" }

        harness.settings.swipeToPlayNext = true
        harness.player.queueFromSwipe(try harness.song("next"))
        XCTAssertEqual(Array(harness.player.songs.map(\.videoId).prefix(2)), ["p1", "next"])

        harness.settings.swipeToPlayNext = false
        harness.player.queueFromSwipe(try harness.song("last"))
        let ids = harness.player.songs.map(\.videoId)
        // Add to queue: behind what was already queued by hand, not in front of it.
        XCTAssertEqual(ids.firstIndex(of: "last"), try XCTUnwrap(ids.firstIndex(of: "next")) + 1, ids.description)
    }

    // MARK: - Rendering

    func testSearchRendersRecentsTypingAndResults() async {
        let app = makeBrowseTestApp()
        app.searchHistory.record(
            SearchHistoryEntity(song: Song(videoId: "v1", title: "Around the World", artist: "Daft Punk")))
        await host(SearchScreen(), app: app, timeout: 0.5)

        app.router.pendingSearch = AppRouter.PendingSearch(query: "daft punk", play: false)
        await host(SearchScreen(), app: app, timeout: 5) {
            InnerTubeStub.requests.contains { $0.hasSuffix("/search daft punk") }
        }
        XCTAssertTrue(
            InnerTubeStub.requests.contains { $0.hasSuffix("/search daft punk") }, "a handed-over search runs")
        XCTAssertNil(app.router.pendingSearch, "and is consumed")
        await host(
            SearchScreen().environment(\.dynamicTypeSize, .accessibility2), app: app, colorScheme: .light, timeout: 0.5)
    }

    func testSubmittingAndSuggestionRecordRecentQueriesAndEditFillsWithoutSubmitting() async throws {
        let suite = "bitchord.search.edit.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let history = SearchHistory(defaults: defaults)
        let catalog = ScriptedCatalog()
        catalog.suggestionsAnswer = { input in ["\(input) alive"] }
        catalog.searchAnswer = { query, _ in .init(rows: [track(query)], continuation: nil) }
        let search = SearchModel(
            catalog: catalog, history: history, suggestDelay: .milliseconds(5), typeaheadDelay: .milliseconds(10))

        search.onQueryChange("daft")
        search.submit()
        await waitUntil("submitted search") { search.results?.value != nil }
        XCTAssertEqual(history.recent.map(\.id), ["query:daft"])
        XCTAssertEqual(history.recent.first?.entityType, .query)

        search.searchFor("justice")
        await waitUntil("suggestion search") { search.results?.value?.first?.song?.videoId == "justice" }
        XCTAssertEqual(history.recent.map(\.title), ["justice", "daft"])

        let stamp = try XCTUnwrap(history.recent.last?.timestamp)
        let searchCountBeforeEdit = catalog.calls.filter { $0.hasPrefix("search:") }.count
        search.editQuery("daft")
        XCTAssertEqual(search.query, "daft")
        XCTAssertTrue(search.isSuggesting)
        XCTAssertNil(search.results)
        XCTAssertEqual(catalog.calls.filter { $0.hasPrefix("search:") }.count, searchCountBeforeEdit)
        XCTAssertEqual(history.recent.map(\.title), ["justice", "daft"])
        XCTAssertEqual(history.recent.last?.timestamp, stamp)

        await waitUntil("suggestions for edited query") { search.visibleSuggestions == ["daft alive"] }
        XCTAssertEqual(catalog.calls.filter { $0.hasPrefix("search:") }.count, searchCountBeforeEdit)

        let navigator = BrowseNavigator(player: PlayerHarness(test: self).player, router: AppRouter(), history: history)
        navigator.openRecent(try XCTUnwrap(history.recent.last))
        XCTAssertEqual(navigator.router.selectedTab, .search)
        XCTAssertEqual(navigator.router.pendingSearch, AppRouter.PendingSearch(query: "daft", play: false))
        XCTAssertEqual(history.recent.last?.timestamp, stamp)
    }

    func testRecentTextSearchRowEditPopulatesFieldWithoutSubmitting() async throws {
        await enableAccessibilityTree()
        let app = makeBrowseTestApp()
        let queryEntry = SearchHistoryEntity(query: "daft punk", timestamp: 42)
        app.searchHistory.record(queryEntry)
        let search = SearchModel(catalog: app.repository, history: app.searchHistory)
        let hosted = await host(SearchScreen(search: search), app: app, timeout: 0.5)

        let editButton = await hosted.view.control(
            identifier: "search.recent.edit", label: tr(.recentSearchEdit("daft punk")))
        XCTAssertNotNil(editButton)
        let removeButton = await hosted.view.control(
            identifier: "search.recent.remove", label: tr(.recentSearchRemove("daft punk")))
        XCTAssertNotNil(removeButton)
        XCTAssertTrue(try XCTUnwrap(editButton).accessibilityActivate())

        await waitUntil("edit populates field") { search.query == "daft punk" && search.isSuggesting }
        XCTAssertNil(search.results)
        XCTAssertEqual(app.searchHistory.recent, [queryEntry])
    }

    // MARK: - Direct source search

    func testOnlySubmittedSongsQueriesFanOutToEligibleSourcesNeverTypeaheadOrOtherFilters() async throws {
        let catalog = ScriptedCatalog()
        catalog.suggestionsAnswer = { input in ["\(input) one"] }
        catalog.typeaheadAnswer = { _ in .init(rows: [track("typeahead-1")], continuation: nil) }
        catalog.searchAnswer = { _, filter in
            .init(rows: [track("yt-\(filter.rawValue)")], continuation: nil)
        }

        let addonCalls = LockedCount()
        let jioCalls = LockedCount()
        let registry = makeTestSourceRegistry { config in
            switch config.kind {
            case .addon:
                return TestSearchSource(config) { _, _ in
                    addonCalls.increment()
                    return [Song(videoId: "a1", title: "Addon Hit", artist: "Artist")]
                }
            case .jioSaavn:
                return TestSearchSource(config) { _, _ in
                    jioCalls.increment()
                    return [Song(videoId: "j1", title: "Jio Hit", artist: "Artist")]
                }
            default:
                return TestSearchSource(config, songs: [])
            }
        }
        registry.add(SourceConfig(id: "nas", kind: .addon, label: "NAS FLAC", baseUrl: "https://nas.test"))
        let jioId = try XCTUnwrap(registry.configs.first { $0.kind == .jioSaavn }?.id)
        registry.setEnabled(jioId, true)

        let search = SearchModel(
            catalog: catalog,
            sourceRegistry: registry,
            sourceTimeout: .seconds(4),
            suggestDelay: .milliseconds(5),
            typeaheadDelay: .milliseconds(10))

        // Typing (suggestions + typeahead) never fans out to sources.
        search.onQueryChange("daft")
        await waitUntil("typeahead") { search.showsTypeahead }
        XCTAssertEqual(addonCalls.value, 0)
        XCTAssertEqual(jioCalls.value, 0)

        // Submitting under All never fans out.
        search.submit()
        await waitUntil("all results") { search.results?.value != nil }
        XCTAssertEqual(addonCalls.value, 0)
        XCTAssertEqual(jioCalls.value, 0)

        // Switching to Albums never fans out.
        search.onFilterChange(.albums)
        await waitUntil("album results") { search.results?.value != nil && search.filter == .albums }
        XCTAssertEqual(addonCalls.value, 0)
        XCTAssertEqual(jioCalls.value, 0)

        // Switching to Songs fans out to eligible sources in configured rank with provenance headers.
        search.onFilterChange(.songs)
        await waitUntil("source sections") {
            let rows = search.results?.value ?? []
            return search.sections(for: rows).count == 3
        }
        XCTAssertEqual(addonCalls.value, 1)
        XCTAssertEqual(jioCalls.value, 1)

        let rows = try XCTUnwrap(search.results?.value)
        let sections = search.sections(for: rows)
        XCTAssertEqual(sections.map(\.title), ["NAS FLAC", SourceKind.jioSaavn.label, SourceKind.youtube.label])
        XCTAssertEqual(sections[0].rows.compactMap(\.song?.videoId), ["src:nas::a1"])
        XCTAssertEqual(sections[1].rows.compactMap(\.song?.videoId), ["src:\(jioId)::j1"])
        XCTAssertEqual(sections[2].rows.compactMap(\.song?.videoId), ["yt-SONGS"])
    }

    func testSlowAddonTimeoutAndFailureKeepYouTubeResultsUsableAndPaginatedIndependently() async throws {
        let catalog = ScriptedCatalog()
        catalog.searchAnswer = { _, _ in
            .init(rows: (0..<20).map { track("yt-\($0)") }, continuation: "page-2")
        }
        catalog.continuationAnswer = { _ in
            .init(rows: [track("yt-0"), track("yt-20")], continuation: nil)
        }

        let fastSongs = (1...18).map { Song(videoId: "f\($0)", title: "Fast \($0)", artist: "Artist") }
        let registry = makeTestSourceRegistry { config in
            switch config.id {
            case "fast":
                return TestSearchSource(config, songs: fastSongs)
            case "slow":
                return TestSearchSource(
                    config, delay: .seconds(5), songs: [Song(videoId: "s1", title: "Slow", artist: "A")])
            case "broken":
                return TestSearchSource(config, error: URLError(.timedOut))
            default:
                return TestSearchSource(config, songs: [])
            }
        }
        registry.add(SourceConfig(id: "fast", kind: .addon, label: "Fast NAS", baseUrl: "https://fast.test"))
        registry.add(SourceConfig(id: "slow", kind: .addon, label: "Slow Addon", baseUrl: "https://slow.test"))
        registry.add(SourceConfig(id: "broken", kind: .addon, label: "Broken Addon", baseUrl: "https://broken.test"))

        let started = ContinuousClock.now
        let search = SearchModel(
            catalog: catalog,
            sourceRegistry: registry,
            sourceTimeout: .milliseconds(80),
            suggestDelay: .milliseconds(5),
            typeaheadDelay: .milliseconds(10))

        search.onQueryChange("daft")
        search.onFilterChange(.songs)

        // YouTube + Fast NAS land right away without waiting for Slow Addon.
        await waitUntil("fast and youtube land") {
            let rows = search.results?.value ?? []
            let sections = search.sections(for: rows)
            return sections.count == 2 && sections.last?.rows.count == 20
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))

        // Wait past the 80ms provider deadline so slow settles out cleanly.
        try await Task.sleep(for: .milliseconds(140))
        let beforePageRows = try XCTUnwrap(search.results?.value)
        let beforePageSections = search.sections(for: beforePageRows)
        XCTAssertEqual(beforePageSections.map(\.title), ["Fast NAS", SourceKind.youtube.label])
        XCTAssertEqual(beforePageSections[0].rows.count, 12, "each source is capped at 12 results")
        XCTAssertEqual(beforePageSections[1].rows.count, 20)
        XCTAssertTrue(search.canLoadMore)

        await search.loadMore()

        let afterPageRows = try XCTUnwrap(search.results?.value)
        let afterPageSections = search.sections(for: afterPageRows)
        XCTAssertEqual(afterPageSections.map(\.title), ["Fast NAS", SourceKind.youtube.label])
        XCTAssertEqual(afterPageSections[0].rows.count, 12, "paginating YouTube does not duplicate or touch Fast NAS")
        XCTAssertEqual(afterPageSections[1].rows.count, 21, "YouTube dedupes yt-0 and appends yt-20")
        XCTAssertEqual(afterPageSections[1].rows.last?.song?.videoId, "yt-20")
    }

    func testDistinctSourcesWithSameTrackIdStayDistinctAndPreserveSourceSelectionIntoPlayback() async throws {
        let catalog = ScriptedCatalog()
        catalog.searchAnswer = { _, _ in .init(rows: [track("yt-1")], continuation: nil) }

        let dir = makeTemporaryDirectory(self)
        let audioA = try TestAudio.tone(seconds: 10, format: .wav, in: dir, name: "nasA")
        let audioB = try TestAudio.tone(seconds: 10, format: .wav, in: dir, name: "nasB")
        let sourceA = TestSearchSource(
            SourceConfig(id: "nas-a", kind: .addon, label: "NAS A", baseUrl: "https://a.test"),
            songs: [
                Song(
                    videoId: "42", title: "Shared Track", artist: "Artist", durationText: "0:10",
                    sourceQuality: .lossless)
            ],
            streamURL: audioA)
        let sourceB = TestSearchSource(
            SourceConfig(id: "nas-b", kind: .addon, label: "NAS B", baseUrl: "https://b.test"),
            songs: [
                Song(
                    videoId: "42", title: "Shared Track", artist: "Artist", durationText: "0:10",
                    sourceQuality: .lossless)
            ],
            streamURL: audioB)
        let sourcesByID = ["nas-a": sourceA, "nas-b": sourceB]

        let registry = makeTestSourceRegistry { config in
            sourcesByID[config.id] ?? TestSearchSource(config, songs: [])
        }
        registry.add(sourceA.config!)
        registry.add(sourceB.config!)

        let search = SearchModel(
            catalog: catalog,
            sourceRegistry: registry,
            sourceTimeout: .seconds(4),
            suggestDelay: .milliseconds(5),
            typeaheadDelay: .milliseconds(10))
        search.onQueryChange("shared")
        search.onFilterChange(.songs)
        await waitUntil("all three sources") {
            let rows = search.results?.value ?? []
            return search.sections(for: rows).count == 3
        }

        let rows = try XCTUnwrap(search.results?.value)
        XCTAssertEqual(Set(rows.map(SearchModel.identity)).count, 3, "src:<configId>::<trackId> keeps sources distinct")
        let sections = search.sections(for: rows)
        let selectedSong = try XCTUnwrap(sections[1].rows.first?.song)
        XCTAssertEqual(selectedSong.videoId, "src:nas-b::42")

        let resolver = SourceResolver(registry: registry)
        let harness = PlayerHarness(test: self, streams: resolver)
        let navigator = BrowseNavigator(
            player: harness.player,
            router: AppRouter(),
            history: SearchHistory(defaults: UserDefaults(suiteName: "bitchord.test.history.\(UUID().uuidString)")!))

        navigator.playSearchHit(selectedSong)

        await waitUntil("source B streams", timeout: 10) { harness.player.currentStream != nil }
        XCTAssertEqual(harness.player.currentSong?.videoId, "src:nas-b::42")
        XCTAssertEqual(harness.player.currentStream?.sourceConfigId, "nas-b")
        XCTAssertEqual(sourceB.streamedIds, ["42"])
        XCTAssertEqual(sourceA.streamedIds, [])
    }

    func testMidSearchQueryNetworkAndQualityChangesDiscardStaleRowsAndExcludeIneligibleSources() async throws {
        let catalog = ScriptedCatalog()
        catalog.searchAnswer = { query, _ in .init(rows: [track("yt-\(query)")], continuation: nil) }

        let settings = makeTestSettings()
        settings.audioQualityWifi = .lossless
        settings.audioQualityCellular = .high
        let network = FakeNetworkStatusProvider(.wifi)
        let ceiling = PlaybackQualityCeiling(settings: settings, network: network)

        let staleFirstStarted = AppAsyncSignal()
        let staleGate = AsyncGate()
        let registry = makeTestSourceRegistry { config in
            switch config.kind {
            case .addon:
                return TestSearchSource(config) { query, _ in
                    if query == "first" || query == "midflight" {
                        await staleFirstStarted.signal()
                        await staleGate.wait()
                    }
                    return [Song(videoId: "a-\(query)", title: "Addon \(query)", artist: "Artist")]
                }
            case .jioSaavn:
                return TestSearchSource(config) { query, _ in
                    [Song(videoId: "j-\(query)", title: "Jio \(query)", artist: "Artist")]
                }
            default:
                return TestSearchSource(config, songs: [])
            }
        }
        registry.add(SourceConfig(id: "nas", kind: .addon, label: "NAS", baseUrl: "https://nas.test"))
        let jioId = try XCTUnwrap(registry.configs.first { $0.kind == .jioSaavn }?.id)
        registry.setEnabled(jioId, true)

        let search = SearchModel(
            catalog: catalog,
            sourceRegistry: registry,
            qualityCeiling: ceiling,
            sourceTimeout: .seconds(4),
            suggestDelay: .milliseconds(5),
            typeaheadDelay: .milliseconds(10))

        // 1. New query cancels/discards stale rows from an earlier slow provider.
        search.onQueryChange("first")
        search.onFilterChange(.songs)
        await staleFirstStarted.wait()

        search.searchFor("second")
        await waitUntil("second settles") {
            let rows = search.results?.value ?? []
            return search.sections(for: rows).count == 3
                && rows.compactMap(\.song?.videoId).contains("src:nas::a-second")
        }
        await staleGate.open()
        await settleAsyncTasks()
        let afterStale = try XCTUnwrap(search.results?.value).compactMap(\.song?.videoId)
        XCTAssertFalse(afterStale.contains("src:nas::a-first"))

        // 2. Network change mid-search (Wi-Fi Lossless -> Cellular High) excludes addon and discards late rows.
        let gate2 = AsyncGate()
        let midflightStarted = AppAsyncSignal()
        let midSearchRegistry = makeTestSourceRegistry { config in
            switch config.kind {
            case .addon:
                return TestSearchSource(config) { query, _ in
                    await midflightStarted.signal()
                    await gate2.wait()
                    return [Song(videoId: "late-\(query)", title: "Late Addon", artist: "Artist")]
                }
            case .jioSaavn:
                return TestSearchSource(config) { query, _ in
                    [Song(videoId: "j-\(query)", title: "Jio \(query)", artist: "Artist")]
                }
            default:
                return TestSearchSource(config, songs: [])
            }
        }
        midSearchRegistry.add(SourceConfig(id: "nas", kind: .addon, label: "NAS", baseUrl: "https://nas.test"))
        let midJioId = try XCTUnwrap(midSearchRegistry.configs.first { $0.kind == .jioSaavn }?.id)
        midSearchRegistry.setEnabled(midJioId, true)

        let search2 = SearchModel(
            catalog: catalog,
            sourceRegistry: midSearchRegistry,
            qualityCeiling: ceiling,
            sourceTimeout: .seconds(4),
            suggestDelay: .milliseconds(5),
            typeaheadDelay: .milliseconds(10))

        search2.onQueryChange("midflight")
        search2.onFilterChange(.songs)
        await midflightStarted.wait()

        network.send(.cellular)
        await waitUntil("cellular high drops addon") {
            let rows = search2.results?.value ?? []
            let titles = search2.sections(for: rows).compactMap(\.title)
            return titles == [SourceKind.jioSaavn.label, SourceKind.youtube.label]
        }
        await gate2.open()
        await settleAsyncTasks()
        XCTAssertFalse((search2.results?.value ?? []).compactMap(\.song?.videoId).contains("src:nas::late-midflight"))

        // 3. Changing cellular quality to Medium excludes JioSaavn too, leaving YouTube only.
        settings.audioQualityCellular = .medium
        await waitUntil("medium leaves youtube only") {
            let rows = search2.results?.value ?? []
            let sections = search2.sections(for: rows)
            return sections.count == 1 && sections.first?.title == nil
                && rows.compactMap(\.song?.videoId) == ["yt-midflight"]
        }
    }

    func testSearchScreenRendersSourceSectionsCleanly() async {
        let app = makeBrowseTestApp()
        let addon = TestSearchSource(
            SourceConfig(id: "nas", kind: .addon, label: "NAS FLAC", baseUrl: "https://nas.test"),
            songs: [Song(videoId: "a1", title: "Digital Love", artist: "Daft Punk", durationText: "4:58")])
        let registry = makeTestSourceRegistry { config in
            config.id == "nas" ? addon : TestSearchSource(config, songs: [])
        }
        registry.add(addon.config!)
        let search = SearchModel(catalog: app.repository, sourceRegistry: registry, qualityCeiling: app.qualityCeiling)
        search.onQueryChange("daft punk")
        search.onFilterChange(.songs)
        await waitUntil("screen sections") {
            let rows = search.results?.value ?? []
            return search.sections(for: rows).count == 2
        }
        await host(SearchScreen(search: search), app: app, timeout: 1)
    }

    func testFastFailingRealAddonSearchIsNotCachedAsEmptyAndRetriesOnRecovery() async throws {
        let host = "addon-recover-\(UUID().uuidString.lowercased()).test"
        let searchCalls = LockedCount()
        let failMode = LockedValue<String?>("503")
        AddonSearchStubURLProtocol.register(host: host) { request in
            let path = request.url?.path(percentEncoded: true) ?? ""
            if path == "/manifest.json" {
                return (200, #"{"id":"nas-real","name":"Real NAS","resources":["search","stream"]}"#)
            }
            guard path == "/search" else { return (404, "{}") }
            searchCalls.increment()
            switch failMode.value {
            case "503":
                return (503, "{}")
            case "offline":
                throw URLError(.notConnectedToInternet)
            default:
                let query =
                    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "q" }?.value ?? ""
                return (
                    200,
                    #"{"tracks":[{"id":"ok-\#(query)","title":"Recovered \#(query)","artist":"Artist","duration":180}]}"#
                )
            }
        }
        defer { AddonSearchStubURLProtocol.unregister(host: host) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AddonSearchStubURLProtocol.self]
        let registry = SourceRegistry(
            store: nil,
            environment: SourceEnvironment(
                verifiedLosslessOutput: { true },
                session: URLSession(configuration: config),
                dolbyAtmosEnabled: { false }))
        registry.add(SourceConfig(id: "nas-real", kind: .addon, label: "Real NAS", baseUrl: "https://\(host)"))

        let catalog = ScriptedCatalog()
        catalog.searchAnswer = { query, _ in .init(rows: [track("yt-\(query)")], continuation: nil) }

        let search = SearchModel(
            catalog: catalog,
            sourceRegistry: registry,
            sourceTimeout: .seconds(4),
            suggestDelay: .milliseconds(5),
            typeaheadDelay: .milliseconds(10))

        // 1. Fast HTTP 503 leaves only YouTube visible and does NOT cache an empty result for "recover".
        search.onQueryChange("recover")
        search.onFilterChange(.songs)
        await waitUntil("http 503 lands youtube only") {
            searchCalls.value == 1 && !search.isSearchingSources
                && search.results?.value?.compactMap(\.song?.videoId) == ["yt-recover"]
        }
        XCTAssertEqual(search.sections(for: try XCTUnwrap(search.results?.value)).map(\.title), [nil])

        // 2. Server recovers; toggling filters out and back to .songs retries and displays the addon track.
        failMode.value = nil
        search.onFilterChange(.albums)
        await waitUntil("albums settled") { search.results?.value?.compactMap(\.song?.videoId) == ["yt-recover"] }
        search.onFilterChange(.songs)
        await waitUntil("recovered track appears after filter toggle") {
            let rows = search.results?.value ?? []
            return rows.compactMap(\.song?.videoId).contains("src:nas-real::ok-recover")
        }
        XCTAssertEqual(searchCalls.value, 2)
        XCTAssertEqual(
            search.sections(for: try XCTUnwrap(search.results?.value)).map(\.title),
            ["Real NAS", SourceKind.youtube.label])

        // 3. Offline URLError is likewise not cached and retries on re-submit after recovery.
        failMode.value = "offline"
        search.onQueryChange("offline")
        search.submit()
        await waitUntil("offline lands youtube only") {
            searchCalls.value == 3 && !search.isSearchingSources
                && search.results?.value?.compactMap(\.song?.videoId) == ["yt-offline"]
        }

        failMode.value = nil
        search.submit()
        await waitUntil("recovered track appears after re-submit") {
            let rows = search.results?.value ?? []
            return rows.compactMap(\.song?.videoId).contains("src:nas-real::ok-offline")
        }
        XCTAssertEqual(searchCalls.value, 4)
    }
}

@MainActor
private func makeTestSourceRegistry(
    factory: @escaping @Sendable (SourceConfig) -> MusicSource
) -> SourceRegistry {
    SourceRegistry(
        store: nil,
        environment: SourceEnvironment(session: URLSession(configuration: .ephemeral), dolbyAtmosEnabled: { false }),
        factory: { config, _ in factory(config) })
}

private final class LockedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0

    var value: Int { lock.withLock { stored } }
    func increment() { lock.withLock { stored += 1 } }
}

private final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ initial: Value) { stored = initial }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private final class TestSearchSource: MusicSource, @unchecked Sendable {
    let config: SourceConfig?
    var configId: String { sourceConfig.id }
    var kind: SourceKind { sourceConfig.kind }
    var displayName: String { sourceConfig.displayName }

    private let sourceConfig: SourceConfig
    private let delay: Duration
    private let error: Error?
    private let streamURL: URL?
    private let handler: (@Sendable (String, StreamRequest.Tier?) async -> [Song])?
    private let lock = NSLock()
    private var _streamed: [String] = []

    init(
        _ config: SourceConfig,
        delay: Duration = .zero,
        songs: [Song] = [],
        error: Error? = nil,
        streamURL: URL? = nil,
        handler: (@Sendable (String, StreamRequest.Tier?) async -> [Song])? = nil
    ) {
        self.config = config
        self.sourceConfig = config
        self.delay = delay
        self.error = error
        self.streamURL = streamURL
        self.handler = handler ?? { _, _ in songs }
    }

    var streamedIds: [String] { lock.withLock { _streamed } }

    func health() async -> SourceHealth { .available() }

    func search(_ query: String, limit: Int, waitForAll: Bool, tier: StreamRequest.Tier?) async throws -> [Song] {
        if delay > .zero {
            try await Task.sleep(for: delay)
        }
        if let error { throw error }
        return await handler?(query, tier) ?? []
    }

    func stream(trackId: String, tier: StreamRequest.Tier) async throws -> ResolvedStream? {
        lock.withLock { _streamed.append(trackId) }
        guard let streamURL else { return nil }
        return ResolvedStream(
            url: streamURL,
            origin: kind == .addon ? .addon : .jioSaavn,
            mimeType: "audio/wav",
            format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16))
    }
}

private final class AddonSearchStubURLProtocol: URLProtocol {
    typealias Responder = @Sendable (URLRequest) throws -> (status: Int, json: String)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var responders: [String: Responder] = [:]

    static func register(host: String, _ responder: @escaping Responder) {
        lock.withLock { responders[host] = responder }
    }

    static func unregister(host: String) {
        lock.withLock { _ = responders.removeValue(forKey: host) }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let host = url.host() ?? ""
        let responder = Self.lock.withLock { Self.responders[host] }
        do {
            let reply = try responder?(request) ?? (status: 404, json: "{}")
            let response = HTTPURLResponse(
                url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
