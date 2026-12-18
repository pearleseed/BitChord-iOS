import BitChordCore
import Foundation
import InnerTube
import PlaybackPolicy
import Sources

/// Search's state (ports the search half of ui/MainViewModel.kt).
@MainActor
@Observable
final class SearchModel {
    var query = ""
    var filter: SearchFilter = .all
    var results: LoadState<[SearchResult]>?
    var resultsAreFinal = false
    var loadingMore = false
    var isSearchingSources: Bool { sourceSearch.isSearching }
    var suggestions: [String] = []
    var typeahead: [SearchResult] = []
    var scrollResetTrigger = 0

    @ObservationIgnored var catalog: BrowseCatalog?
    @ObservationIgnored var history: SearchHistory?
    @ObservationIgnored var sourceRegistry: SourceRegistry?
    @ObservationIgnored var qualityCeiling: PlaybackQualityCeiling?
    @ObservationIgnored var streamRequest: (@Sendable () -> StreamRequest)?
    @ObservationIgnored let sourceSearch: SourceSearchSession
    @ObservationIgnored var searchSubmitted = false
    @ObservationIgnored var newestRequestId = 0
    @ObservationIgnored var session: Session?
    @ObservationIgnored var cache = SearchCache(capacity: SearchModel.cacheEntries)
    @ObservationIgnored var sourceCache = SourceResultCache(capacity: SearchModel.sourceCacheEntries)
    @ObservationIgnored var catalogOutcome: CatalogOutcome = .idle
    @ObservationIgnored var youTubeRows: [SearchResult] = []
    @ObservationIgnored var previewRows: [SearchResult]?
    @ObservationIgnored var lastEligibility: EligibilityKey?
    @ObservationIgnored var eligibilityTracker: ChangeTracker?
    @ObservationIgnored var networkWatch: Task<Void, Never>?
    @ObservationIgnored var suggestTask: Task<Void, Never>?
    @ObservationIgnored var typeaheadTask: Task<Void, Never>?
    @ObservationIgnored let suggestDelay: Duration
    @ObservationIgnored let typeaheadDelay: Duration
    var sourceSections: [SearchSection] = []

    nonisolated static let suggestDebounce: Duration = .milliseconds(180)
    nonisolated static let typeaheadDebounce: Duration = .milliseconds(350)
    static let typeaheadMaxResults = 8
    static let cacheEntries = 100
    static let sourceCacheEntries = 24
    static let visibleSuggestions = 3

    enum CatalogOutcome {
        case idle
        case loading
        case loaded
        case failed(Error)

        var isLoading: Bool {
            if case .loading = self { return true }
            return false
        }
    }

    struct EligibilityKey: Equatable {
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

    struct SourceCacheKey: Hashable {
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

    struct SourceResultCache {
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

    struct Session: Equatable {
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

    var isSuggesting: Bool { !suggestions.isEmpty }
    var visibleSuggestions: [String] { Array(suggestions.dropFirst().prefix(Self.visibleSuggestions)) }
    var showsTypeahead: Bool { isSuggesting && !typeahead.isEmpty }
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

    func submit() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        history?.record(SearchHistoryEntity(query: trimmed))
        searchSubmitted = true
        suggestions = []
        typeahead = []
        runSearch()
    }

    func searchFor(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            history?.record(SearchHistoryEntity(query: trimmed))
        }
        performSearch(term)
    }

    func searchFromOutside(_ term: String) {
        filter = .all
        performSearch(term)
    }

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

    func sections(for rows: [SearchResult]) -> [SearchSection] {
        if filter == .songs, !sourceSections.isEmpty {
            return sourceSections
        }
        return SearchSection.sections(rows, filter: filter)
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
            SearchSection(title: tr(.songs), rows: tracks),
            SearchSection(title: tr(.artists), rows: browse(.artist)),
            SearchSection(title: tr(.albums), rows: browse(.album)),
            SearchSection(title: tr(.playlists), rows: browse(.playlist)),
            SearchSection(title: BrowseStrings.sectionMore, rows: browse(.other))
        ].filter { !$0.rows.isEmpty }
    }
}
