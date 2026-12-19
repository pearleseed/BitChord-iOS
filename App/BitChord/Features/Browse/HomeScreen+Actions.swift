import BitChordCore
import InnerTube
import PlaybackQueue
import Replay
import SwiftUI

extension HomeScreen {
    struct PersonalRequest: Hashable {
        let listener: String?
        let revision: Int
        let enabled: Bool
        var showHistory = true
        var hideVideos = false
    }

    struct WeeklyHighlightsRequest: Hashable, Sendable {
        let enabled: Bool
        let listener: String?
        let dayKey: String
        let refreshID: Int
    }

    nonisolated static func dayKey(for date: Date = Date(), calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 2000, components.month ?? 1, components.day ?? 1)
    }

    static func resolveWeeklyHighlights(
        for request: WeeklyHighlightsRequest,
        fetch: @Sendable () async -> ReplayWeeklyHighlights
    ) async -> ReplayWeeklyHighlights {
        guard request.enabled else { return ReplayWeeklyHighlights() }
        return await fetch()
    }

    var displayed: [HomeShelf] {
        guard let input = feed.state.value, feed.isLoaded(for: model.accounts.listenerKey) else { return [] }
        let account = personal.listener == model.accounts.listenerKey ? personal : HomePersonalization()
        let store = model.collectionsStore
        let imported = LibraryShelves.importedPlaylists(store.importedCataloguePlaylists).items
        let downloads = store.service.downloadedPlaylists.map {
            ShelfItem(
                title: $0.title, subtitle: $0.subtitle, thumbnailUrl: $0.thumbnailUrl,
                videoId: nil, browseId: LocalBrowseID.playlistPrefix + $0.id)
        }
        return account.compose(
            input, imported: imported + downloads, preferences: visibilityPreferences, grid: gridEnabled)
    }

    var weeklyHighlightsRequest: WeeklyHighlightsRequest {
        WeeklyHighlightsRequest(
            enabled: !settings.isHomeContentHidden(.highlights),
            listener: model.accounts.listenerKey,
            dayKey: currentDayKey,
            refreshID: refreshID)
    }

    var personalRequest: PersonalRequest {
        let listener = model.accounts.listenerKey
        let ready = feed.isLoaded(for: listener) && !feed.recentlyPlayedLoading && feed.state.value != nil
        return PersonalRequest(
            listener: ready ? listener : nil, revision: refreshID, enabled: settings.homeShowTopPicks,
            showHistory: settings.homeShowRecents, hideVideos: settings.homeHideVideos)
    }

    func leadArtworkURL(in shelves: [HomeShelf]) -> URL? {
        if let playing = model.player.currentSong?.thumbnailUrl, let url = URL(string: playing) {
            return url
        }
        return firstPlayableArtwork(in: shelves).flatMap(URL.init(string:))
    }

    func firstPlayableArtwork(in shelves: [HomeShelf]) -> String? {
        for shelf in shelves {
            if let art = shelf.items.first(where: { $0.thumbnailUrl?.isEmpty == false })?.thumbnailUrl {
                return art
            }
        }
        return nil
    }

    func discoverInsertIndex(in shelves: [HomeShelf]) -> Int {
        let order = HomeSectionKind.normalizedOrder(settings.homeSectionOrder)
        let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let discoverRank = ranks[.discover] ?? order.count
        return shelves.firstIndex { (ranks[HomeVisibility.sectionKind(for: $0)] ?? order.count) > discoverRank }
            ?? shelves.count
    }

    func playSurprise(from shelves: [HomeShelf], context: HomeDiscoverContext) {
        let recentIDs = Set(
            shelves.filter(HomeVisibility.isRecentsShelf).flatMap(\.items).compactMap(\.videoId))
        let queue = HomeDiscoverContext.surpriseQueue(from: shelves, recentIDs: recentIDs)
        guard !queue.isEmpty else { return }
        model.player.play(queue, startAt: 0, source: QueueSource(title: context.title, type: .home))
    }

    func loadPersonalization() async {
        guard let listener = personalRequest.listener, model.accounts.isSignedIn else {
            personal = HomePersonalization()
            return
        }
        guard settings.homeShowTopPicks else {
            let lists = (try? await model.repository.libraryPlaylists()) ?? []
            guard !Task.isCancelled, listener == model.accounts.listenerKey else { return }
            personal = HomePersonalization(listener: listener, library: lists)
            return
        }
        let recent =
            feed.visibleShelves(preferences: visibilityPreferences)
            .first(where: HomeVisibility.isRecentsShelf)?.items ?? []
        let result = await HomePersonalization.load(
            listener: listener, repository: model.repository,
            stats: model.replayStats, recent: recent)
        guard !Task.isCancelled, listener == model.accounts.listenerKey else { return }
        personal = result
    }

    @ViewBuilder
    func shelfView(index: Int, shelf: HomeShelf, width: CGFloat) -> some View {
        let open: (ShelfItem) -> Void = { item in openItem(item, shelfTitle: shelf.title) }
        if shelf.title.caseInsensitiveCompare(Self.recentsTitle) == .orderedSame {
            RecentShelf(shelf: shelf, width: width, onOpen: open, onMenu: openMenu)
        } else if !shelf.items.isEmpty && shelf.items.allSatisfy({ $0.videoId?.isEmpty == false }) {
            let picks = index == 0 && gridEnabled ? HomeDiscovery.picks(shelf) : []
            if !picks.isEmpty {
                HomePickGrid(items: picks, width: width, onOpen: open, onMenu: openMenu)
            }
            let remaining = HomeDiscovery.remaining(shelf, excluding: picks)
            if !remaining.items.isEmpty {
                RecentShelf(
                    shelf: remaining, width: width, onOpen: open, onMenu: openMenu,
                    headerArtwork: personal.related?.feedKey == shelf.feedKey ? personal.seedArtwork : nil,
                    playGroup: {
                        model.player.play(
                            remaining.items.compactMap(\.shelfSong), startAt: 0,
                            source: QueueSource(title: shelf.title, type: .home))
                    })
            }
        } else if shelf.items.allSatisfy({ $0.shelfBrowseItem?.type == .artist }) {
            HomeArtists(shelf: shelf, onOpen: open)
        } else {
            let compact = HomeVisibility.sectionKind(for: shelf) == .library
            HomeShelfRow(shelf: shelf, onOpen: open, onMenu: openMenu, compact: compact)
        }
    }

    func reload() {
        let catalog = model.repository
        let listener = model.accounts.listenerKey
        let signedIn = model.accounts.isSignedIn
        onScreen.removeAll()
        attemptedContinuation = nil
        Task { await feed.load(catalog, listener: listener, signedIn: signedIn) }
    }

    func loadMoreIfNearEnd(_ visible: [HomeShelf]) {
        guard !feed.loadingMore, let token = feed.continuation else { return }
        guard visible.isEmpty || visible.suffix(3).contains(where: { onScreen.contains($0.feedKey) }) else { return }
        attemptedContinuation = token
        let catalog = model.repository
        Task { await feed.loadMore(catalog) }
    }

    func openItem(_ item: ShelfItem, shelfTitle: String) {
        BrowseNavigator(app: model).openCard(item, source: QueueSource(title: shelfTitle, type: .home))
    }

    func openMenu(_ item: ShelfItem) {
        BrowseNavigator(app: model).openCardMenu(item)
    }

    #if DEBUG
        func applyDebugLaunch() {
            if BrowseDebugLaunch.take("explore") != nil || BrowseDebugLaunch.target == "moodGenre" {
                model.router.select(.explore)
            } else if let query = BrowseDebugLaunch.take("search:") {
                model.router.select(.search)
                model.router.pendingSearch = AppRouter.PendingSearch(query: query, play: false)
            } else if BrowseDebugLaunch.target?.hasPrefix("typing:") == true {
                model.router.select(.search)
            } else if BrowseDebugLaunch.take("recents") != nil {
                for song in BrowseDebugLaunch.sampleRecents {
                    model.searchHistory.record(SearchHistoryEntity(song: song))
                }
                model.searchHistory.record(
                    SearchHistoryEntity(
                        item: BrowseItem(
                            browseId: "UC_kRDKYrUlrbtrSiyu5Tflg", title: "Daft Punk", subtitle: "",
                            thumbnailUrl: nil, type: .artist)))
                model.router.select(.search)
            }
        }
    #endif
}

extension HomeShelf {
    /// A shelf's identity in a feed: titles are unique there (the feed de-duplicates by title).
    var feedKey: String { title.lowercased() }
}
