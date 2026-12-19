import BitChordCore
import InnerTube
import PlaybackQueue
import Replay
import SwiftUI
import Theming

/// Home promotes a playable shelf, retaining the feed identities used for pagination.
struct HomeScreen: View {
    @Environment(AppModel.self) var model
    @Environment(AppSettings.self) var settings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.prefersReducedMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) var typeSize
    @State var personal = HomePersonalization()
    @State var refreshID = 0
    @State var feed = HomeFeedModel()
    @State var onScreen: Set<String> = []
    @State var attemptedContinuation: String?
    @State private var showingControls = false
    @State private var annualReplayYear: ReplayYear?
    @State private var presentingAnnualReplay = false
    @State private var backdropTint = ArtworkTintModel(cache: .shared)
    @State private var weeklyHighlights = ReplayWeeklyHighlights()
    @State var currentDayKey = HomeScreen.dayKey()
    @State private var viewportWidth: CGFloat = 390

    var gridEnabled: Bool { settings.homeShowTopPicks && !typeSize.isAccessibilitySize }
    var visibilityPreferences: HomeVisibilityPreferences { HomeVisibilityPreferences(settings: settings) }

    var body: some View {
        let visible = displayed
        let leadURL = leadArtworkURL(in: visible)
        let scheme = ThemeColorScheme.matching(colorScheme)
        let palette = backdropTint.palette(for: leadURL, scheme: scheme)
        let accent = palette == .untinted(scheme) ? AppTheme.prominentAction : palette.accent.color
        let fade = backdropTint.fade(for: leadURL, reduceAnimation: settings.reduceAnimation || reduceMotion)

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HomeQuickAccessRow(onOpenMixes: { model.router.open(.mixes) })
                feedContent(visible)
            }
            .padding(.bottom, 16)
        }
        .background(alignment: .top) { topGradient(accent: accent) }
        .animation(fade.map { .easeInOut(duration: $0) }, value: palette)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { viewportWidth = $0 }
        .refreshable {
            attemptedContinuation = nil
            await feed.refresh(
                model.repository, listener: model.accounts.listenerKey, signedIn: model.accounts.isSignedIn)
            refreshID += 1
        }
        .task(id: leadURL) { await backdropTint.load(leadURL, artPixels: ArtworkSize.card) }
        .task(id: weeklyHighlightsRequest) { await loadWeeklyHighlights() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            currentDayKey = Self.dayKey()
        }
        .task(id: personalRequest) { await loadPersonalization() }
        .sheet(isPresented: $showingControls) {
            HomeVisibilitySheet().environment(settings)
        }
        .fullScreenCover(isPresented: $presentingAnnualReplay) { annualReplayCover }
        .toolbar { homeToolbar }
        .navigationTitle(tr(.listenNow))
        .navigationBarTitleDisplayMode(.large)
        .task { await loadInitialTasks() }
        .task(id: model.accounts.listenerKey) {
            guard !feed.isLoaded(for: model.accounts.listenerKey) else { return }
            reload()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.home")
    }

    @ViewBuilder
    private func feedContent(_ visible: [HomeShelf]) -> some View {
        let showRecentsSkeleton = feed.recentlyPlayedLoading && settings.homeShowRecents
        switch feed.state {
        case .loading:
            VStack(alignment: .leading, spacing: 0) {
                if gridEnabled {
                    HomeGridSkeleton(width: viewportWidth)
                } else if showRecentsSkeleton {
                    RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: viewportWidth)
                }
                FeedSkeleton(firstIsHero: false, width: viewportWidth)
            }
            .transition(.opacity)
        case .error(let message):
            BrowseMessage(message: message, actionTitle: tr(.retry)) { reload() }
            Button(DownloadsText.offlineBackup) { model.router.open(.offlineBackup) }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.prominentAction)
                .buttonBorderShape(.capsule)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("home.offlineBackup")
        case .success:
            if let message = feed.loadError {
                BrowseMessage(message: message, actionTitle: tr(.retry)) { reload() }
            }
            if visible.isEmpty && !model.accounts.isSignedIn {
                SignInBanner { model.router.present(.googleSignIn) }
            }
            if visible.isEmpty && !showRecentsSkeleton && !feed.loadingMore && feed.continuation == nil {
                BrowseMessage(message: tr(.homeNothingVisible), actionTitle: tr(.homeControls)) {
                    showingControls = true
                }
            } else {
                shelfList(visible, width: viewportWidth)
            }
        }
    }

    private func topGradient(accent: Color) -> some View {
        LinearGradient(
            colors: [accent.opacity(colorScheme == .dark ? 0.22 : 0.14), .clear],
            startPoint: .topLeading, endPoint: .bottom
        )
        .frame(height: 320)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }

    @ToolbarContentBuilder
    private var homeToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(tr(.homeControls), systemImage: "slider.horizontal.3") { showingControls = true }
                .accessibilityIdentifier("home.controls")
        }
        if ReplayFeature.isEnabled, let annualReplayYear {
            ToolbarItem(placement: .topBarTrailing) {
                ReplayYearButton(year: annualReplayYear.year) { presentingAnnualReplay = true }
            }
            if #available(iOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
        }
    }

    @ViewBuilder
    private var annualReplayCover: some View {
        if ReplayFeature.isEnabled, let annualReplayYear {
            ReplayYearStories(
                year: annualReplayYear,
                highlights: model.replayHighlights,
                mainPlayer: model.player,
                makeClipPlayer: {
                    YearClipPlayer(resolver: YearClipPlayer.liveResolver(sources: model.player.sources))
                },
                onClose: { presentingAnnualReplay = false }
            )
        }
    }

    private func shelfList(_ shelves: [HomeShelf], width: CGFloat) -> some View {
        let featured =
            shelves.first(where: HomePersonalization.isMix) ?? shelves.first(where: HomePersonalization.previewable)
        let discoverSlot = discoverInsertIndex(in: shelves)
        return LazyVStack(alignment: .leading, spacing: 0) {
            if feed.recentlyPlayedLoading && settings.homeShowRecents && !gridEnabled {
                RecentsSkeleton(listLayout: settings.homeRecentsViewType == .list, width: width)
            }
            ForEach(Array(shelves.enumerated()), id: \.element.feedKey) { index, shelf in
                if index == discoverSlot {
                    identityModules(in: shelves)
                }
                shelfSection(index: index, shelf: shelf, featured: featured, shelves: shelves, width: width)
            }
            if discoverSlot >= shelves.count {
                identityModules(in: shelves)
            }
            if feed.loadingMore || (shelves.isEmpty && feed.continuation != nil) {
                ShelfCardsSkeleton().onAppear { loadMoreIfNearEnd(shelves) }
            }
        }
        .onAppear { loadMoreIfNearEnd(shelves) }
        .onChange(of: shelves.isEmpty) { _, empty in if empty { loadMoreIfNearEnd(shelves) } }
        .onChange(of: feed.loadingMore) { _, busy in
            if !busy, feed.continuation != attemptedContinuation { loadMoreIfNearEnd(shelves) }
        }
    }

    @ViewBuilder
    private func shelfSection(
        index: Int, shelf: HomeShelf, featured: HomeShelf?, shelves: [HomeShelf], width: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if (shelf.feedKey == featured?.feedKey || HomePersonalization.isMix(shelf))
                && !typeSize.isAccessibilitySize
            {
                HomeMixPreview(
                    shelf: shelf, width: width,
                    onOpen: { openItem($0, shelfTitle: shelf.title) }, onMenu: openMenu
                )
                .id(
                    PersonalRequest(
                        listener: model.accounts.listenerKey, revision: refreshID, enabled: gridEnabled))
            } else {
                shelfView(index: index, shelf: shelf, width: width)
            }
            if !model.accounts.isSignedIn && index == min(1, shelves.count - 1) {
                SignInBanner { model.router.present(.googleSignIn) }.padding(.bottom, 12)
            }
        }
        .onAppear {
            onScreen.insert(shelf.feedKey)
            loadMoreIfNearEnd(shelves)
        }
        .onDisappear { onScreen.remove(shelf.feedKey) }
        .prefetchingShelfCovers(after: index, in: shelves)
    }

    @ViewBuilder
    private func identityModules(in shelves: [HomeShelf]) -> some View {
        let context = HomeDiscoverContext.current()
        let showDiscover =
            !settings.isHomeContentHidden(.discover)
            && shelves.contains(where: {
                !HomeVisibility.isRecentsShelf($0) && $0.items.contains { $0.shelfSong != nil }
            })
        let showHighlights = !settings.isHomeContentHidden(.highlights) && !weeklyHighlights.isEmpty
        if showHighlights {
            HomeWeeklyHighlightsCard(highlights: weeklyHighlights)
        }
        if showDiscover {
            let previewArt = firstPlayableArtwork(in: shelves)
            HomeDiscoverBanner(context: context, previewArtwork: previewArt) {
                playSurprise(from: shelves, context: context)
            }
        }
    }

    private func loadWeeklyHighlights() async {
        let request = weeklyHighlightsRequest
        let stats = model.replayStats
        let result = await Self.resolveWeeklyHighlights(for: request) {
            await Task.detached(priority: .utility) { stats.weeklyHighlights() }.value
        }
        guard !Task.isCancelled else { return }
        weeklyHighlights = result
    }

    private func loadInitialTasks() async {
        if ReplayFeature.isEnabled, let yearNumber = ReplayYear.yearShown(today: Date()) {
            let stats = model.replayStats
            let facts = model.replayFacts
            let data = await Task.detached(priority: .utility) { stats.year(yearNumber) }.value
            if !data.isEmpty {
                annualReplayYear = ReplayYear(data: data, genresForArtist: { facts.replayGenres(for: $0) })
            }
        }
        #if DEBUG
            applyDebugLaunch()
        #endif
    }

    static let recentsTitle = "Recents"
}
