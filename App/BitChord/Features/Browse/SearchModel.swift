import BitChordCore
import Foundation
import InnerTube
import PlaybackPolicy
import Sources

/// Search's state (ports the search half of ui/MainViewModel.kt: `onQueryChange`, `submitSearch`,
/// `searchFor`, `onFilterChange`, the search / suggestion / typeahead pipelines and
/// `loadMoreSearchResults`).
///
/// Typing never runs a search: it asks for text completions (after 180 ms) and a handful of live
/// results (after 350 ms), shown while the field is mid-edit. A search runs only on a deliberate
/// act — the keyboard's Search key, a suggestion, a filter pill — and shows at once whatever an
/// earlier search already knows (the exact query, or the longest earlier query it extends), so the
/// spinner is only for something genuinely new. Every request carries an id; an answer to anything
/// but the newest is dropped, whether it succeeded or failed.
@MainActor
@Observable
final class SearchModel {
    /// What is in the field.
    private(set) var query = ""
    private(set) var filter: SearchFilter = .all
    /// Nil until something has been searched (the page then shows recent searches).
    private(set) var results: LoadState<[SearchResult]>?
    /// Whether `results` answer the query in the field. False while an earlier, shorter query's
    /// rows stand in for it until the real answer lands.
    private(set) var resultsAreFinal = false
    private(set) var loadingMore = false
    var isSearchingSources: Bool { sourceSearch.isSearching }
    /// The typed text first, then YouTube's completions; non-empty only while the field is mid-edit.
    private(set) var suggestions: [String] = []
    /// Live media rows under the completions while typing.
    private(set) var typeahead: [SearchResult] = []
    /// Bumped for every new request, so the list returns to the top.
    private(set) var scrollResetTrigger = 0

    @ObservationIgnored var catalog: BrowseCatalog?
    @ObservationIgnored var history: SearchHistory?
    @ObservationIgnored private var sourceRegistry: SourceRegistry?
    @ObservationIgnored private var qualityCeiling: PlaybackQualityCeiling?
    @ObservationIgnored private var streamRequest: (@Sendable () -> StreamRequest)?
    @ObservationIgnored private let sourceSearch: SourceSearchSession
    @ObservationIgnored private var searchSubmitted = false
    @ObservationIgnored private var newestRequestId = 0
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var cache = SearchCache(capacity: SearchModel.cacheEntries)
    @ObservationIgnored private var sourceCache = SourceResultCache(capacity: SearchModel.sourceCacheEntries)
    @ObservationIgnored private var catalogOutcome: CatalogOutcome = .idle
    @ObservationIgnored private var youTubeRows: [SearchResult] = []
    @ObservationIgnored private var previewRows: [SearchResult]?
    @ObservationIgnored private var lastEligibility: EligibilityKey?
    @ObservationIgnored private var eligibilityTracker: ChangeTracker?
    @ObservationIgnored private var networkWatch: Task<Void, Never>?
    @ObservationIgnored private var suggestTask: Task<Void, Never>?
    @ObservationIgnored private var typeaheadTask: Task<Void, Never>?
    @ObservationIgnored private let suggestDelay: Duration
    @ObservationIgnored private let typeaheadDelay: Duration
    private(set) var sourceSections: [SearchSection] = []

    /// `SUGGEST_DEBOUNCE_MS`: long enough that "cold" isn't four lookups, short enough that the
    /// list is up before the next letter.
    nonisolated static let suggestDebounce: Duration = .milliseconds(180)
    /// `TYPEAHEAD_MEDIA_DEBOUNCE_MS`: a media lookup is heavier than a completion.
    nonisolated static let typeaheadDebounce: Duration = .milliseconds(350)
    /// `TYPEAHEAD_MAX_RESULTS`.
    static let typeaheadMaxResults = 8
    /// `SEARCH_CACHE_ENTRIES`.
    static let cacheEntries = 100
    static let sourceCacheEntries = 24
    /// How many completions show under the field (the typed text itself is left out; it's in the field).
    static let visibleSuggestions = 3

    private enum CatalogOutcome {
        case idle
        case loading
        case loaded
        case failed(Error)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }
    }

    private struct EligibilityKey: Equatable {
        struct SourceEntry: Equatable {
            let id: String
            let kind: SourceKind
            let displayName: String
            let quality: String?
            let baseUrl: String
        }

        let tier: StreamRequest.Tier
        let permittedSources: Set<SourceKind>
        let sources: [SourceEntry]
    }

    private struct SourceCacheKey: Hashable {
        let queryKey: String
        let eligibility: EligibilityKey

        func hash(into hasher: inout Hasher) {
            hasher.combine(queryKey)
            hasher.combine(eligibility.tier)
            hasher.combine(eligibility.permittedSources)
            for entry in eligibility.sources {
                hasher.combine(entry.id)
                hasher.combine(entry.kind)
                hasher.combine(entry.displayName)
                hasher.combine(entry.quality)
                hasher.combine(entry.baseUrl)
            }
        }
    }

    private struct SourceResultCache {
        let capacity: Int
        private var entries: [SourceCacheKey: [SourceSearchSection]] = [:]
        private var order: [SourceCacheKey] = []

        init(capacity: Int) { self.capacity = capacity }

        mutating func get(_ key: SourceCacheKey) -> [SourceSearchSection]? {
            guard let entry = entries[key] else { return nil }
            touch(key)
            return entry
        }

        mutating func put(_ key: SourceCacheKey, _ value: [SourceSearchSection]) {
            entries[key] = value
            touch(key)
            while order.count > capacity {
                entries.removeValue(forKey: order.removeFirst())
            }
        }

        private mutating func touch(_ key: SourceCacheKey) {
            order.removeAll { $0 == key }
            order.append(key)
        }
    }

    private struct Session: Equatable {
        let key: String
        let requestId: Int
        let filter: SearchFilter
        var continuation: String?
    }

    init(
        catalog: BrowseCatalog? = nil,
        history: SearchHistory? = nil,
        sourceRegistry: SourceRegistry? = nil,
        qualityCeiling: PlaybackQualityCeiling? = nil,
        streamRequest: (@Sendable () -> StreamRequest)? = nil,
        sourceTimeout: Duration = SourceSearchOrder.defaultTimeout,
        sourceLimit: Int = SourceSearchOrder.maxResultsPerSource,
        suggestDelay: Duration = SearchModel.suggestDebounce,
        typeaheadDelay: Duration = SearchModel.typeaheadDebounce
    ) {
        self.catalog = catalog
        self.history = history
        self.suggestDelay = suggestDelay
        self.typeaheadDelay = typeaheadDelay
        self.sourceSearch = SourceSearchSession(timeout: sourceTimeout, limit: sourceLimit)
        if sourceRegistry != nil || qualityCeiling != nil || streamRequest != nil {
            configureSources(registry: sourceRegistry, qualityCeiling: qualityCeiling, streamRequest: streamRequest)
        }
    }

    deinit {
        networkWatch?.cancel()
    }

    func configure(
        catalog: BrowseCatalog,
        sourceRegistry: SourceRegistry,
        qualityCeiling: PlaybackQualityCeiling,
        history: SearchHistory? = nil
    ) {
        if self.catalog == nil { self.catalog = catalog }
        if self.history == nil, let history { self.history = history }
        if self.sourceRegistry == nil && self.qualityCeiling == nil {
            configureSources(registry: sourceRegistry, qualityCeiling: qualityCeiling, streamRequest: nil)
        }
    }

    private func configureSources(
        registry: SourceRegistry?,
        qualityCeiling: PlaybackQualityCeiling?,
        streamRequest: (@Sendable () -> StreamRequest)?
    ) {
        self.sourceRegistry = registry
        self.qualityCeiling = qualityCeiling
        self.streamRequest = streamRequest
        lastEligibility = currentEligibilitySnapshot()?.key
        eligibilityTracker?.cancel()
        eligibilityTracker = ChangeTracker.track(
            { [weak self] in self?.currentEligibilitySnapshot()?.key },
            initial: false,
            apply: { [weak self] _ in
                self?.refreshSourcesEligibility()
            })
        networkWatch?.cancel()
        if let qualityCeiling {
            networkWatch = Task { @MainActor [weak self] in
                for await _ in qualityCeiling.networkUpdates() {
                    guard let self, !Task.isCancelled else { return }
                    self.refreshSourcesEligibility()
                }
            }
        }
    }

    /// The field is mid-edit: completions replace the results, and the filter pills hide.
    var isSuggesting: Bool { !suggestions.isEmpty }
    /// The completions to draw (the echo of the typed text dropped, at most three).
    var visibleSuggestions: [String] { Array(suggestions.dropFirst().prefix(Self.visibleSuggestions)) }
    /// Live rows show only alongside completions, never under committed results.
    var showsTypeahead: Bool { isSuggesting && !typeahead.isEmpty }
    /// The filter pills: once there's a result set to narrow (an empty or failed one included, so
    /// the control to leave it stays), and not while typing.
    var showsFilters: Bool { results != nil && !isSuggesting }

    // MARK: - Input

    func onQueryChange(_ newValue: String) {
        guard newValue != query else { return }
        query = newValue
        if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchSubmitted = false
            suggestions = []
            typeahead = []
            results = nil
            resultsAreFinal = false
            newestRequestId += 1
            session = nil
            loadingMore = false
            catalogOutcome = .idle
            youTubeRows = []
            previewRows = nil
            sourceSections = []
            sourceSearch.cancel()
            scrollResetTrigger += 1
            suggestTask?.cancel()
            typeaheadTask?.cancel()
            return
        }
        searchSubmitted = false
        requestCompletions(for: newValue)
    }

    /// The Search key: runs what's in the field.
    func submit() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        history?.record(SearchHistoryEntity(query: trimmed))
        searchSubmitted = true
        suggestions = []
        typeahead = []
        runSearch()
    }

    /// A term picked from a list (a suggestion): as deliberate as submitting, so it searches now.
    func searchFor(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            history?.record(SearchHistoryEntity(query: trimmed))
        }
        performSearch(term)
    }

    /// A search handed over from outside the screen (a link, Siri, or re-running a recent text
    /// search): whatever pill was up before doesn't narrow it, and recents aren't re-bumped.
    func searchFromOutside(_ term: String) {
        filter = .all
        performSearch(term)
    }

    /// Fills the field from a recent text search and returns to typing/suggestions without
    /// submitting a search or modifying `SearchHistory`.
    func editQuery(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        query = term
        searchSubmitted = false
        typeahead = []
        results = nil
        resultsAreFinal = false
        newestRequestId += 1
        session = nil
        loadingMore = false
        catalogOutcome = .idle
        youTubeRows = []
        previewRows = nil
        sourceSections = []
        sourceSearch.cancel()
        scrollResetTrigger += 1
        suggestTask?.cancel()
        typeaheadTask?.cancel()
        guard !trimmed.isEmpty else {
            suggestions = []
            return
        }
        suggestions = [term]
        requestCompletions(for: term)
    }

    private func performSearch(_ term: String) {
        query = term
        searchSubmitted = true
        suggestions = []
        typeahead = []
        runSearch()
    }

    func onFilterChange(_ value: SearchFilter) {
        guard value != filter else { return }
        filter = value
        searchSubmitted = true
        runSearch()
    }

    /// Sections for the current `results`, using configured source rank & provenance on `.songs`
    /// when non-YouTube sources have results, and falling back to standard sections otherwise.
    func sections(for rows: [SearchResult]) -> [SearchSection] {
        if filter == .songs, !sourceSections.isEmpty {
            return sourceSections
        }
        return SearchSection.sections(rows, filter: filter)
    }

    /// Re-evaluates eligible sources when network, quality, audio route, or registry config changes.
    func refreshSourcesEligibility() {
        guard let snapshot = currentEligibilitySnapshot() else { return }
        let previous = lastEligibility
        guard snapshot.key != previous else { return }
        lastEligibility = snapshot.key

        guard searchSubmitted, filter == .songs, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        var forceRestartIDs: Set<String> = []
        if let previous {
            let prevByID = Dictionary(
                previous.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for entry in snapshot.sources where entry.kind != .youtube {
                let id = entry.configId
                let currConfig = snapshot.key.sources.first { $0.id == id }
                let prevConfig = prevByID[id]
                if previous.tier != snapshot.key.tier
                    || prevConfig?.quality != currConfig?.quality
                    || prevConfig?.baseUrl != currConfig?.baseUrl
                {
                    forceRestartIDs.insert(id)
                }
            }
        }
        if sourceSearch.activeQuery == nil {
            sourceSearch.start(query: query, sources: snapshot.sources, tier: snapshot.request.tier) { [weak self] in
                self?.rebuildResults()
            }
        } else {
            sourceSearch.updateEligibility(
                sources: snapshot.sources,
                tier: snapshot.request.tier,
                forceRestartIDs: forceRestartIDs
            ) { [weak self] in
                self?.rebuildResults()
            }
        }
    }

    // MARK: - Searching

    private func runSearch() {
        let query = self.query
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            newestRequestId += 1
            session = nil
            loadingMore = false
            catalogOutcome = .idle
            youTubeRows = []
            previewRows = nil
            sourceSections = []
            sourceSearch.cancel()
            results = nil
            resultsAreFinal = false
            return
        }
        newestRequestId += 1
        let id = newestRequestId
        scrollResetTrigger += 1
        session = nil
        loadingMore = false
        sourceSearch.cancel()
        sourceSections = []

        let filter = self.filter
        let key = Self.cacheKey(query, filter)
        // Something to look at immediately: the exact answer if this query ran before, else the
        // closest earlier one. Only fall back to the skeleton with neither.
        let exact = cache.get(key)
        let preview = exact == nil ? cache.prefixMatch(query, filter: filter) : nil
        youTubeRows = exact?.rows ?? []
        previewRows = preview
        resultsAreFinal = exact != nil
        if let exact {
            session = Session(key: key, requestId: id, filter: filter, continuation: exact.continuation)
            catalogOutcome = .loaded
        } else {
            catalogOutcome = (catalog == nil && sourceRegistry != nil) ? .loaded : .loading
        }

        var shouldRunSources = false
        var sourceSnapshot: (key: EligibilityKey, sources: [MusicSource], request: StreamRequest)?
        if filter == .songs, let snapshot = currentEligibilitySnapshot() {
            lastEligibility = snapshot.key
            sourceSnapshot = snapshot
            if let cachedSources = sourceCache.get(SourceCacheKey(queryKey: key, eligibility: snapshot.key)) {
                sourceSearch.seed(query: query, sources: snapshot.sources, sections: cachedSources)
            } else {
                shouldRunSources = true
            }
        }

        if shouldRunSources, let sourceSnapshot {
            sourceSearch.start(query: query, sources: sourceSnapshot.sources, tier: sourceSnapshot.request.tier) {
                [weak self] in
                guard let self, self.newestRequestId == id else { return }
                self.rebuildResults()
            }
        } else {
            rebuildResults()
        }

        guard exact == nil, let catalog else { return }
        Task {
            let outcome: Result<InnerTubeParser.SearchPage, Error>
            do {
                outcome = .success(try await catalog.searchPage(query: query, filter: filter))
            } catch {
                outcome = .failure(error)
            }
            // A search that has been superseded doesn't land, whatever its outcome.
            guard id == newestRequestId else { return }
            previewRows = nil
            switch outcome {
            case .success(let page):
                youTubeRows = page.rows
                catalogOutcome = .loaded
                if !page.rows.isEmpty {
                    cache.put(key, SearchCache.Entry(rows: page.rows, continuation: page.continuation))
                    session = Session(key: key, requestId: id, filter: filter, continuation: page.continuation)
                }
            case .failure(let error):
                youTubeRows = []
                catalogOutcome = .failed(error)
            }
            resultsAreFinal = true
            rebuildResults()
        }
    }

    private func rebuildResults() {
        let currentSourceSections = sourceSearch.orderedSections
        if filter == .songs, !currentSourceSections.isEmpty {
            let snapshot = currentEligibilitySnapshot()
            let youtubeSource = snapshot?.sources.first { $0.kind == .youtube }
            let youtubeID = youtubeSource?.configId ?? "youtube"
            let youtubeLabel = youtubeSource?.displayName ?? SourceKind.youtube.label
            var rankedIDs = snapshot?.sources.map(\.configId) ?? sourceSearch.rankedIDs
            if !rankedIDs.contains(youtubeID) { rankedIDs.append(youtubeID) }

            var byID: [String: SearchSection] = [:]
            for section in currentSourceSections {
                byID[section.id] = SearchSection(
                    id: "source:\(section.id)",
                    title: section.label,
                    rows: section.songs.map { .track($0) },
                    isYouTube: false)
            }
            if !youTubeRows.isEmpty {
                byID[youtubeID] = SearchSection(
                    id: "source:\(youtubeID)",
                    title: youtubeLabel,
                    rows: youTubeRows,
                    isYouTube: true)
            }
            let orderedIDs = SourceSearchOrder.orderedIDs(ranked: rankedIDs, available: Array(byID.keys))
            let builtSections = orderedIDs.compactMap { byID[$0] }
            sourceSections = builtSections
            previewRows = nil
            results = .success(builtSections.flatMap(\.rows))
            if !sourceSearch.isSearching, !sourceSearch.hadIncomplete,
                let snapshotKey = snapshot?.key, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                sourceCache.put(
                    SourceCacheKey(queryKey: Self.cacheKey(query, filter), eligibility: snapshotKey),
                    currentSourceSections)
            }
            return
        }

        sourceSections = []
        if !youTubeRows.isEmpty {
            previewRows = nil
            results = .success(youTubeRows)
            if filter == .songs, !sourceSearch.isSearching, !sourceSearch.hadIncomplete,
                let snapshotKey = lastEligibility, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                sourceCache.put(
                    SourceCacheKey(queryKey: Self.cacheKey(query, filter), eligibility: snapshotKey),
                    [])
            }
            return
        }
        if let previewRows, !previewRows.isEmpty {
            results = .success(previewRows)
            return
        }
        let sourcesLoading = filter == .songs && sourceSearch.isSearching
        if catalogOutcome.isLoading || sourcesLoading {
            results = .loading
            return
        }
        if case .failed(let error) = catalogOutcome {
            results = .error(BrowseErrorText.friendly(error))
        } else {
            results = .error(L10n.noResults)
        }
    }

    private func currentEligibilitySnapshot() -> (
        key: EligibilityKey, sources: [MusicSource], request: StreamRequest
    )? {
        guard let sourceRegistry else { return nil }
        let request = streamRequest?() ?? qualityCeiling?.currentRequest ?? .playback(.lossless)
        let configsByID = Dictionary(
            sourceRegistry.configs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let active = sourceRegistry.activeForPlayback(request)
        let entries = active.map { source in
            let config = configsByID[source.configId]
            return EligibilityKey.SourceEntry(
                id: source.configId,
                kind: source.kind,
                displayName: source.displayName,
                quality: config?.quality,
                baseUrl: config?.baseUrl ?? ""
            )
        }
        let key = EligibilityKey(
            tier: request.tier,
            permittedSources: request.permittedSources,
            sources: entries)
        return (key, active, request)
    }

    /// The next page, only once the list reaches its end.
    func loadMore() async {
        guard let session, let token = session.continuation, !loadingMore, let catalog else { return }
        loadingMore = true
        let next = try? await catalog.searchContinuation(token: token, filter: session.filter)
        guard self.session == session, session.requestId == newestRequestId else { return }
        if let next {
            var seen = Set<String>()
            let merged = (youTubeRows + next.rows).filter { seen.insert(Self.identity($0)).inserted }
            cache.put(session.key, SearchCache.Entry(rows: merged, continuation: next.continuation))
            self.session?.continuation = next.continuation
            youTubeRows = merged
            rebuildResults()
        }
        loadingMore = false
    }

    /// Whether another page can be asked for.
    var canLoadMore: Bool { session?.continuation != nil && !loadingMore }

    /// How many rows from the end a row coming into view asks for the next page: half of a page of
    /// about 20, so it lands before the reader gets there. Android waits until the last visible row
    /// is within four of the end, and a quick scroll then reaches the bottom with the page in flight.
    static let pagingLead = 10

    /// The row at `index` of `total` came into view.
    func rowAppeared(at index: Int, of total: Int) {
        guard index >= total - Self.pagingLead, canLoadMore else { return }
        Task { await loadMore() }
    }

    // MARK: - Completions and typeahead

    /// Whether a list for `input` is still wanted: not once the field moved on or searched.
    private func stillWanted(_ input: String) -> Bool { query == input && !searchSubmitted }

    private func requestCompletions(for input: String) {
        suggestTask?.cancel()
        typeaheadTask?.cancel()
        guard let catalog else { return }
        let suggestDelay = self.suggestDelay
        let typeaheadDelay = self.typeaheadDelay
        suggestTask = Task {
            try? await Task.sleep(for: suggestDelay)
            guard !Task.isCancelled, stillWanted(input) else { return }
            // A failure is left on the floor: the typed text is a working first row regardless.
            guard let fetched = try? await catalog.searchSuggestions(input: input),
                !Task.isCancelled, stillWanted(input)
            else { return }
            suggestions = [input] + fetched.filter { $0.caseInsensitiveCompare(input) != .orderedSame }
        }
        typeaheadTask = Task {
            try? await Task.sleep(for: typeaheadDelay)
            guard !Task.isCancelled else { return }
            if searchSubmitted {
                typeahead = []
                return
            }
            let page = try? await catalog.searchTypeahead(input: input)
            guard !Task.isCancelled else { return }
            guard query == input else {
                typeahead = []
                return
            }
            typeahead = Array((page?.rows ?? []).prefix(Self.typeaheadMaxResults))
        }
    }

    // MARK: - Helpers

    static func cacheKey(_ query: String, _ filter: SearchFilter) -> String { "\(filter.rawValue):\(query)" }

    static func identity(_ row: SearchResult) -> String {
        switch row {
        case .topTrack(let song), .track(let song): return "v:\(song.videoId)"
        case .browse(let item): return "b:\(item.browseId)"
        }
    }
}

/// An LRU of search answers (Android's `LruCache<String, SearchCacheEntry>`).
struct SearchCache {
    struct Entry: Equatable {
        var rows: [SearchResult]
        var continuation: String?
    }

    let capacity: Int
    private var entries: [String: Entry] = [:]
    private var order: [String] = []

    init(capacity: Int) { self.capacity = capacity }

    mutating func get(_ key: String) -> Entry? {
        guard let entry = entries[key] else { return nil }
        touch(key)
        return entry
    }

    mutating func put(_ key: String, _ entry: Entry) {
        entries[key] = entry
        touch(key)
        while order.count > capacity {
            entries.removeValue(forKey: order.removeFirst())
        }
    }

    /// The rows of the longest earlier query (same filter) that `query` starts with.
    func prefixMatch(_ query: String, filter: SearchFilter) -> [SearchResult]? {
        let prefix = "\(filter.rawValue):"
        return
            entries
            .filter { key, _ in
                guard key.hasPrefix(prefix) else { return false }
                let earlier = String(key.dropFirst(prefix.count))
                return query.lowercased().hasPrefix(earlier.lowercased())
            }
            .max { $0.key.count < $1.key.count }?
            .value.rows
    }

    private mutating func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}

/// Ports `searchSections`: the unfiltered page split by kind so its mix reads at a glance; any
/// other filter is one untitled run.
struct SearchSection: Identifiable, Equatable {
    let id: String
    let title: String?
    let rows: [SearchResult]
    let isYouTube: Bool

    init(id: String? = nil, title: String?, rows: [SearchResult], isYouTube: Bool = true) {
        self.id = id ?? title ?? "all"
        self.title = title
        self.rows = rows
        self.isYouTube = isYouTube
    }

    static func sections(_ rows: [SearchResult], filter: SearchFilter) -> [SearchSection] {
        guard filter == .all else { return [SearchSection(title: nil, rows: rows)] }
        func browse(_ type: BrowseType) -> [SearchResult] {
            rows.filter { if case .browse(let item) = $0 { return item.type == type } else { return false } }
        }
        let tracks = rows.filter { if case .track = $0 { return true } else { return false } }
        return [
            SearchSection(title: L10n.songs, rows: tracks),
            SearchSection(title: L10n.artists, rows: browse(.artist)),
            SearchSection(title: L10n.albums, rows: browse(.album)),
            SearchSection(title: L10n.playlists, rows: browse(.playlist)),
            SearchSection(title: BrowseStrings.sectionMore, rows: browse(.other))
        ].filter { !$0.rows.isEmpty }
    }
}
