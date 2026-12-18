import BitChordCore
import Foundation
import InnerTube

extension SearchModel {
    private func stillWanted(_ input: String) -> Bool { query == input && !searchSubmitted }

    func requestCompletions(for input: String) {
        suggestTask?.cancel()
        typeaheadTask?.cancel()
        guard let catalog else { return }
        let suggestDelay = self.suggestDelay
        let typeaheadDelay = self.typeaheadDelay
        suggestTask = Task {
            try? await Task.sleep(for: suggestDelay)
            guard !Task.isCancelled, stillWanted(input) else { return }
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

    static func cacheKey(_ query: String, _ filter: SearchFilter) -> String { "\(filter.rawValue):\(query)" }

    static func identity(_ row: SearchResult) -> String {
        switch row {
        case .topTrack(let song), .track(let song): return "v:\(song.videoId)"
        case .browse(let item): return "b:\(item.browseId)"
        }
    }
}
