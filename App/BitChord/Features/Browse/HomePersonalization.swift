import BitChordCore
import Foundation
import InnerTube
import Replay

/// Optional account data augments Home without delaying the first page.
struct HomePersonalization {
    var listener: String?
    var library: [ShelfItem] = []
    var repeats: [ShelfItem] = []
    var rediscover: [ShelfItem] = []
    var related: HomeShelf?
    var seedArtwork: String?

    static func item(_ song: Song) -> ShelfItem {
        ShelfItem(
            title: song.title, subtitle: song.artist, thumbnailUrl: song.thumbnailUrl,
            videoId: song.videoId, browseId: nil, isVideo: song.isVideo)
    }

    static func load(
        listener: String, repository: YTMusicRepository, stats: ReplayListeningStats,
        recent: [ShelfItem]
    ) async -> Self {
        async let playlists = try? repository.libraryPlaylists()
        async let favorites = try? repository.browseSongs(browseId: YTMusicRepository.likedMusicBrowseId)
        async let radio = recommendations(repository, recent: recent)
        let rankings = await Task.detached(priority: .utility) {
            (stats.summary(for: .thisMonth).songs, stats.summary(for: .allTime).songs)
        }.value
        let liked = (await favorites)?.songs.filter { $0.privateUploadOwner == nil }.map(item) ?? []
        var result = Self(listener: listener)
        result.library = (await playlists ?? []).filter { $0.shelfBrowseItem?.type == .playlist }
        if result.library.isEmpty { result.library = Array(liked.prefix(12)) }
        result.related = await radio
        result.seedArtwork = recent.first?.thumbnailUrl
        result.rank(recent: recent, liked: liked, month: rankings.0, all: rankings.1)
        return result
    }

    mutating func rank(recent: [ShelfItem], liked: [ShelfItem], month: [ReplayRankedSong], all: [ReplayRankedSong]) {
        // Replay belongs to the device. Only present metadata from this listener's own catalog.
        let allowed = Dictionary(
            (recent + liked).compactMap { entry in
                entry.videoId.map { ($0, entry) }
            }, uniquingKeysWith: { first, _ in first })
        let current = Set(recent.compactMap(\.videoId) + month.map { $0.song.videoId })
        repeats = month.filter { $0.plays >= 2 }.sorted { $0.plays > $1.plays }
            .compactMap { allowed[$0.song.videoId] }
        rediscover = all.filter { $0.plays >= 2 && !current.contains($0.song.videoId) }
            .compactMap { allowed[$0.song.videoId] }
    }

    private static func recommendations(_ repository: YTMusicRepository, recent: [ShelfItem]) async -> HomeShelf? {
        guard let seed = recent.first?.shelfSong, !seed.artist.isEmpty,
            let songs = try? await repository.radio(videoId: seed.videoId)
        else { return nil }
        let known = Set(recent.compactMap(\.videoId))
        let tracks = songs.filter { !known.contains($0.videoId) && $0.privateUploadOwner == nil }
        return HomeShelf(title: "Similar to " + seed.artist, items: tracks.prefix(12).map(item))
    }

    /// Preserve server sections when present. Only use local alternatives to fill gaps.
    func compose(
        _ input: [HomeShelf], imported: [ShelfItem], preferences: HomeVisibilityPreferences,
        grid: Bool
    ) -> [HomeShelf] {
        var shelves = HomeVisibility.filterShelves(input, preferences: preferences)
        func insert(_ shelf: HomeShelf, at slot: Int) {
            guard !shelf.items.isEmpty,
                !shelves.contains(where: {
                    ShelfLocalization.title($0.title).lowercased() == ShelfLocalization.title(shelf.title).lowercased()
                }), let visible = HomeVisibility.filterShelves([shelf], preferences: preferences).first
            else { return }
            shelves.insert(visible, at: min(slot, shelves.count))
        }
        if preferences.showTopPicks {
            if let related { insert(related, at: 3) }
            insert(HomeShelf(title: "100% on repeat", items: Array(repeats.prefix(12))), at: 4)
            insert(HomeShelf(title: "Forgotten favorites", items: Array(rediscover.prefix(12))), at: 7)
        }
        var seenLists = Set<String>()
        let collections = (imported + library).filter { entry in
            guard let id = entry.browseId else { return imported.isEmpty }
            return seenLists.insert(id).inserted
        }
        insert(HomeShelf(title: "From your library", items: collections), at: 5)
        var ordered = HomeDiscovery.ordered(shelves, enableGrid: grid)
        let preview = ordered.firstIndex(where: Self.isMix) ?? ordered.firstIndex(where: Self.previewable)
        if let preview, preview > 1 {
            ordered.insert(ordered.remove(at: preview), at: 1)
        }
        let sectionOrder = HomeSectionKind.normalizedOrder(preferences.sectionOrder)
        if sectionOrder != HomeSectionKind.defaultOrder {
            let ranks = Dictionary(uniqueKeysWithValues: sectionOrder.enumerated().map { ($1, $0) })
            ordered = ordered.enumerated()
                .sorted { lhs, rhs in
                    let leftRank = ranks[HomeVisibility.sectionKind(for: lhs.element)] ?? Int.max
                    let rightRank = ranks[HomeVisibility.sectionKind(for: rhs.element)] ?? Int.max
                    return leftRank != rightRank ? leftRank < rightRank : lhs.offset < rhs.offset
                }
                .map(\.element)
        }
        var seen = Set<String>()
        return ordered.compactMap { original in
            var shelf = original
            // Keep listening history intact, including songs also present in recommendations.
            if !HomeVisibility.isRecentsShelf(shelf) {
                shelf.items.removeAll { entry in
                    guard let id = entry.videoId, !id.isEmpty else { return false }
                    return !seen.insert(id).inserted
                }
            }
            return shelf.items.isEmpty ? nil : shelf
        }
    }

    static func isMix(_ shelf: HomeShelf) -> Bool {
        let title = shelf.title.lowercased()
        return (title.contains("mix") || title.contains("ミックス") || title.contains("dành riêng cho bạn"))
            && previewable(shelf)
    }

    static func previewable(_ shelf: HomeShelf) -> Bool {
        !shelf.items.isEmpty
            && shelf.items.allSatisfy {
                $0.videoId == nil && $0.browseId?.hasPrefix("VL") == true && $0.shelfBrowseItem?.type == .playlist
            }
    }
}
