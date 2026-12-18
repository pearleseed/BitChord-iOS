import BitChordCore
import InnerTube
import PlaybackQueue
import Replay
import SwiftUI

/// Home (ports ui/screens/HomeScreen.kt and how MainActivity.kt places it on the Home tab).
///
/// Top to bottom, as on Android: the page title ("Listen Now", here the navigation bar's large
/// title — the iOS form of a big in-list heading that hands over to the bar as it scrolls away),
/// the sign-in banner when signed out, then YouTube Music's shelves. "Recents" leads when signed
/// in, as a sideways row of four-track columns or big cards (toggled in its heading); otherwise the first
/// shelf is the big-card hero; every other shelf is a row of square cards. More shelves load as
/// the end nears, and pulling down refreshes in place.
///
/// Tapping a song card plays it as a one-off (MainActivity's `playRadio`: it plays, the listener's
/// queue follows, AutoPlay carries on); tapping any other card opens its page. Holding a card opens
/// the song or album/playlist menu (none for artists). There is no toolbar of its own: the shared
/// top bar is the only chrome.
struct HomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var feed = HomeFeedModel()
    /// The shelves on screen (by `feedKey`), so paging only runs while the tail is in view.
    @State private var onScreen: Set<String> = []
    @State private var attemptedContinuation: String?
    @State private var showingControls = false
    @State private var annualReplayYear: ReplayYear?
    @State private var presentingAnnualReplay = false
    @State private var viewportWidth: CGFloat = 390

    private var visibilityPreferences: HomeVisibilityPreferences {
        HomeVisibilityPreferences(settings: settings)
    }

    var body: some View {
        let state = feed.state
        let showRecentsSkeleton = feed.recentlyPlayedLoading && settings.homeShowRecents
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !model.accounts.isSignedIn {
                    SignInBanner { model.router.present(.googleSignIn) }
                        .padding(.bottom, 8)
                }
                HomeQuickAccessRow(
                    onOpenMixes: { model.router.open(.mixes) },
                    onOpenControls: { showingControls = true }
                )
                // Each state gets a container of its own. The shell's version switched states
                // inside one LazyVStack, skeletons as `ForEach(0..<4, id: \.self)` and shelves as
                // `ForEach(…, id: \.offset)`: the same ids, so the lazy stack kept the skeleton
                // rows it already had and Home stayed on its skeleton over a loaded feed.
                switch state {
                case .loading:
                    VStack(alignment: .leading, spacing: 0) {
                        if showRecentsSkeleton {
                            RecentsSkeleton(
                                listLayout: settings.homeRecentsViewType == .list, width: viewportWidth)
                            // Recents owns the leading layout while it loads, so the feed
                            // behind it starts with ordinary shelves rather than a hero.
                            FeedSkeleton(firstIsHero: false, width: viewportWidth)
                        } else {
                            FeedSkeleton(width: viewportWidth)
                        }
                    }
                    .transition(.opacity)
                case .error(let message):
                    BrowseMessage(message: message, actionTitle: tr(.retry)) { reload() }
                    // The feed needs a connection; what's already on the device doesn't.
                    Button(DownloadsText.offlineBackup) { model.router.open(.offlineBackup) }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.prominentAction)
                        .buttonBorderShape(.capsule)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("home.offlineBackup")
                case .success(let shelves):
                    if let message = feed.loadError {
                        BrowseMessage(message: message, actionTitle: tr(.retry)) { reload() }
                    }
                    let visible = HomeVisibility.filterShelves(shelves, preferences: visibilityPreferences)
                    if visible.isEmpty && !showRecentsSkeleton && !feed.loadingMore && feed.continuation == nil {
                        BrowseMessage(message: tr(.homeNothingVisible), actionTitle: tr(.homeControls)) {
                            showingControls = true
                        }
                    } else {
                        shelfList(visible, width: viewportWidth)
                    }
                }
            }
            .padding(.bottom, 16)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { viewportWidth = $0 }
        .refreshable {
            attemptedContinuation = nil
            await feed.refresh(
                model.repository, listener: model.accounts.listenerKey, signedIn: model.accounts.isSignedIn)
        }
        .sheet(isPresented: $showingControls) {
            HomeVisibilitySheet()
                .environment(settings)
        }
        .fullScreenCover(isPresented: $presentingAnnualReplay) {
            if ReplayFeature.isEnabled, let annualReplayYear {
                ReplayYearStories(
                    year: annualReplayYear,
                    highlights: model.replayHighlights,
                    mainPlayer: model.player,
                    makeClipPlayer: {
                        YearClipPlayer(resolver: YearClipPlayer.liveResolver(sources: model.player.sources))
                    },
                    onClose: {
                        presentingAnnualReplay = false
                    }
                )
            }
        }
        .toolbar {
            if ReplayFeature.isEnabled, let annualReplayYear {
                ToolbarItem(placement: .topBarTrailing) {
                    ReplayYearButton(year: annualReplayYear.year) {
                        presentingAnnualReplay = true
                    }
                }
                if #available(iOS 26.0, *) {
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                }
            }
        }
        .navigationTitle(tr(.listenNow))
        .navigationBarTitleDisplayMode(.large)
        .task {
            if ReplayFeature.isEnabled, let yearNumber = ReplayYear.yearShown(today: Date()) {
                let stats = model.replayStats
                let facts = model.replayFacts
                let data = await Task.detached(priority: .utility) { stats.year(yearNumber) }.value
                if !data.isEmpty {
                    annualReplayYear = ReplayYear(data: data, genresForArtist: { facts.replayGenres(for: $0) })
                }
            }
            #if DEBUG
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
            #endif
        }
        .task(id: model.accounts.listenerKey) {
            // A different listener (sign-in, profile switch, sign-out) gets their own feed.
            guard !feed.isLoaded(for: model.accounts.listenerKey) else { return }
            reload()
        }
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.home")
    }

    private func shelfList(_ shelves: [HomeShelf], width: CGFloat) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if feed.recentlyPlayedLoading && settings.homeShowRecents {
                RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: width)
            }
            // Keyed by position and title, like HomeScreen.kt's `shelf.title + index`.
            ForEach(Array(shelves.enumerated()), id: \.element.feedKey) { index, shelf in
                shelfView(index: index, shelf: shelf, width: width)
                    .onAppear {
                        onScreen.insert(shelf.feedKey)
                        // Re-checked for every shelf that comes into view rather than on the edge
                        // of "the tail is visible": a page that appends a shelf or two leaves the
                        // list still near its end, and must ask again (HomeScreen.kt).
                        loadMoreIfNearEnd()
                    }
                    .onDisappear { onScreen.remove(shelf.feedKey) }
                    .prefetchingShelfCovers(after: index, in: shelves)
            }
            if feed.loadingMore || (shelves.isEmpty && feed.continuation != nil) {
                ShelfCardsSkeleton()
                    .onAppear { loadMoreIfNearEnd() }
            }
        }
        .onAppear { loadMoreIfNearEnd() }
        .onChange(of: shelves.isEmpty) { _, empty in
            if empty { loadMoreIfNearEnd() }
        }
        .onChange(of: feed.loadingMore) { _, busy in
            // A page that settled with the tail still on screen (or filtered to empty) asks for the
            // next one straight away (HomeScreen.kt restarts its check on `loadingMore`). Skip if the
            // same continuation token just failed so an offline error cannot spin.
            if !busy, feed.continuation != attemptedContinuation { loadMoreIfNearEnd() }
        }
    }

    @ViewBuilder
    private func shelfView(index: Int, shelf: HomeShelf, width: CGFloat) -> some View {
        let open: (ShelfItem) -> Void = { item in openItem(item, shelfTitle: shelf.title) }
        if index == 0 && shelf.title.caseInsensitiveCompare(Self.recentsTitle) == .orderedSame {
            RecentShelf(shelf: shelf, width: width, onOpen: open, onMenu: openMenu)
        } else if index == 0 && !(feed.recentlyPlayedLoading && settings.homeShowRecents) {
            // The loading skeleton already owns the hero slot until Recents lands.
            HeroShelf(shelf: shelf, width: width, onOpen: open, onMenu: openMenu)
        } else {
            HomeShelfRow(shelf: shelf, onOpen: open, onMenu: openMenu)
        }
    }

    /// The Recents shelf's title as the repository names it (HomeScreen.kt's `RECENTS_TITLE`).
    static let recentsTitle = "Recents"

    private func reload() {
        let catalog = model.repository
        let listener = model.accounts.listenerKey
        let signedIn = model.accounts.isSignedIn
        onScreen.removeAll()
        attemptedContinuation = nil
        // Unstructured, like Android's viewModelScope: leaving the tab mid-load must not cancel
        // the requests and strand the page on its skeleton.
        Task { await feed.load(catalog, listener: listener, signedIn: signedIn) }
    }

    /// HomeScreen.kt's paging check: nothing in flight (a continuation page or a first-page
    /// request), a page left to ask for, and either everything filtered out or one of the last
    /// three shelves on screen.
    private func loadMoreIfNearEnd() {
        let visible = feed.visibleShelves(preferences: visibilityPreferences)
        guard !feed.loadingMore, let token = feed.continuation else { return }
        guard visible.isEmpty || visible.suffix(3).contains(where: { onScreen.contains($0.feedKey) }) else { return }
        attemptedContinuation = token
        let catalog = model.repository
        Task { await feed.loadMore(catalog) }
    }

    /// MainActivity's Home `onItemClick`: a song card starts a one-off from itself; any other card
    /// opens its page.
    private func openItem(_ item: ShelfItem, shelfTitle: String) {
        BrowseNavigator(app: model).openCard(item, source: QueueSource(title: shelfTitle, type: .home))
    }

    /// MainActivity's `onShelfLongPress`.
    private func openMenu(_ item: ShelfItem) {
        BrowseNavigator(app: model).openCardMenu(item)
    }
}

extension HomeShelf {
    /// A shelf's identity in a feed: titles are unique there (the feed de-duplicates by title).
    var feedKey: String { title.lowercased() }
}

/// Common.kt's `SignInBanner`: a rounded panel inviting the guest to sign in.
struct SignInBanner: View {
    let onSignIn: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        // Side by side as on Android; at the accessibility text sizes the button drops under the
        // text, or the pair runs off the screen's edge.
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let stroke = AppTheme.borderStroke(Color.primary.opacity(0.08), contrast: colorSchemeContrast)
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(tr(.signInYoutubeMusic))
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                Text(tr(.personalizedRecommendations))
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(tr(.signIn), action: onSignIn)
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.prominentAction)
                .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemBackground), in: shape)
        .overlay(shape.strokeBorder(stroke.color, lineWidth: stroke.width))
        .contentShape(shape)
        .onTapGesture(perform: onSignIn)
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSignIn() }
        .accessibilityIdentifier("home.signInBanner")
    }
}

/// Common.kt's `MessageState`: a centred line of text and, optionally, one action under it.
struct BrowseMessage: View {
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .tint(.primary)
                    .buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BrowseMetrics.gutter + 12)
        .padding(.vertical, 48)
        .accessibilityIdentifier("browse.message")
    }
}
