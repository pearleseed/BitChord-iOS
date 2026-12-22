import BitChordCore
import Foundation
import InnerTube
import PlaybackPolicy
import Sources

extension SearchModel {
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

    func runSearch() {
        suggestTask?.cancel()
        typeaheadTask?.cancel()
        suggestions = []
        typeahead = []
        let trace = LoadingTrace()
        trace.mark("search submitted")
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
        let exact = cache.get(key)
        let preview = exact == nil ? cache.prefixMatch(query, filter: filter) : nil
        youTubeRows = exact?.rows ?? []
        previewRows = preview
        resultsAreFinal = exact != nil
        if let exact {
            trace.mark("search cache hit")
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
            guard id == newestRequestId else { return }
            trace.mark("search response")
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

    func rebuildResults() {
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
            results = .error(tr(.noResults))
        }
    }

    func currentEligibilitySnapshot() -> (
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

    var canLoadMore: Bool { session?.continuation != nil && !loadingMore }

    static let pagingLead = 10

    func rowAppeared(at index: Int, of total: Int) {
        guard index >= total - Self.pagingLead, canLoadMore else { return }
        Task { await loadMore() }
    }
}
