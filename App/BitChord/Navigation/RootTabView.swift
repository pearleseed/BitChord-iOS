import BitChordCore
import SwiftUI

// Ports the scaffold of MainActivity.kt: four tabs (FloatingBottomBar), each with its own page
// stack, the mini player riding above the tab bar, the queue-action toast, sheets over everything,
// and Now Playing rising from the mini player.

/// The app's tab shell.
struct RootTabView: View {
    @Environment(AppRouter.self) private var router
    @Environment(PlayerController.self) private var player
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(LikeState.self) private var likeState
    @Environment(SearchHistory.self) private var searchHistory
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var downloadsReady = false

    var body: some View {
        @Bindable var router = router
        tabContent
            .sheet(item: $router.sheet) { sheet in
                presented(SheetDestination(sheet: sheet))
            }
            .fullScreenCover(isPresented: router.nowPlaying.presentation) {
                // Not themed: the player is always dark, and a forced Light theme from here would
                // compete with its own `.preferredColorScheme(.dark)`.
                presented(
                    NowPlayingScreen(
                        restoring: settings.lastPlayerScreen,
                        lyrics: model.currentLyrics,
                        initialArtworkURL: PlayerArtworkLoader.url(for: player.currentSong)),
                    themed: false
                )
                // The tabs stay drawn under the player, so pulling it down shows them.
                .presentationBackground(.clear)
            }
            .onGeometryChange(
                for: CGFloat.self, of: { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom },
                action: {
                    router.nowPlaying.travel = $0
                }
            )
            .onChange(of: player.currentSong == nil) { _, nothingLoaded in
                // The queue was cleared under an open player.
                if nothingLoaded { router.nowPlaying.close() }
            }
            .environment(\.downloadsReady, downloadsReady)
            // The account menu's answer for the identity requests act as (MainViewModel's
            // `loadAccount` after every identity change): the top bar's photo and the account card.
            .task(id: model.accounts.listenerKey) {
                guard model.accounts.isSignedIn, model.accounts.account == nil else { return }
                await model.accounts.refreshAccount()
            }
            .task {
                // AppModel opens the download manager a moment after launch, off the first frame; the
                // top bar's batch indicator reads it only after that.
                try? await Task.sleep(for: .seconds(2.5))
                downloadsReady = true
            }
            #if DEBUG
                .task { openAccountDebugTarget() }
                .dockProbe()
            #endif
    }

    @ViewBuilder
    private var tabContent: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: tabSelection) {
                ForEach(AppTab.allCases) { tab in
                    Tab(tab.title, systemImage: tab.symbol, value: tab) {
                        TabStack(tab: tab, hostsMiniPlayer: !usesNativeTabAccessory)
                            .toolbar(
                                TabStack.hidesBottomChrome(for: router.path(for: tab)) ? .hidden : .visible,
                                for: .tabBar)
                    }
                }
            }
            .modifier(NativeMiniPlayerAccessory(isEnabled: showsNativeMiniPlayer, tab: router.selectedTab))
        } else {
            TabView(selection: tabSelection) {
                ForEach(AppTab.allCases) { tab in
                    TabStack(tab: tab, hostsMiniPlayer: !usesNativeTabAccessory)
                        .toolbar(
                            TabStack.hidesBottomChrome(for: router.path(for: tab)) ? .hidden : .visible, for: .tabBar
                        )
                        .tabItem { Label(tab.title, systemImage: tab.symbol) }
                        .tag(tab)
                }
            }
            .modifier(NativeMiniPlayerAccessory(isEnabled: showsNativeMiniPlayer, tab: router.selectedTab))
        }
    }

    /// A sheet or cover hung from the TabView, given the environment this view reads. On a Mac
    /// (Catalyst) such a presentation does not inherit it, and its first view reading `AppModel`
    /// stops the app. Passed on from what is here rather than rebuilt from `AppModel`, so a host
    /// that wires its own player or settings keeps them.
    private func presented<Content: View>(_ content: Content, themed: Bool = true) -> some View {
        content
            .modifier(
                AppEnvironmentModifier(
                    model: model,
                    router: router,
                    player: player,
                    settings: settings,
                    likeState: likeState,
                    searchHistory: searchHistory,
                    locale: locale,
                    layoutDirection: layoutDirection,
                    themed: themed
                ))
    }

    #if DEBUG
        /// `-accountOpen …` (AccountDebugLaunch): the account pages open on the Home tab, stacked the
        /// way they are reached (Settings → Account & integrations → Discord).
        private func openAccountDebugTarget() {
            switch AccountDebugLaunch.target {
            case .account, .listenBrainzToken, .lastfmLogin:
                router.open(.settings)
                router.open(.account)
            case .discord, .discordToken, .discordStatus, .discordLogin:
                router.open(.settings)
                router.open(.account)
                router.open(.discord)
            case .profiles: router.present(.profileSwitcher)
            case .signIn: router.present(.googleSignIn)
            case .library: router.selectedTab = .library
            case nil: break
            }
        }
    #endif

    /// Goes through the router so re-selecting a tab pops it to its root and the Search tab
    /// focuses its field.
    private var tabSelection: Binding<AppTab> {
        Binding(
            get: { router.selectedTab },
            set: { tab in
                if tab != router.selectedTab { Haptics.shared.play(.select) }
                router.select(tab)
            }
        )
    }

    // `.tabViewBottomAccessory(isEnabled:)` was introduced in the iOS 26.1 SDK (while `.glassEffect`
    // in `MiniPlayer` / `AdaptiveSurfaces` is available starting in iOS 26.0).
    private var usesNativeTabAccessory: Bool {
        if #available(iOS 26.1, *) { return true }
        return false
    }

    private var showsNativeMiniPlayer: Bool {
        player.currentSong != nil && !TabStack.hidesBottomChrome(for: router.path(for: router.selectedTab))
    }
}

private struct NativeMiniPlayerAccessory: ViewModifier {
    let isEnabled: Bool
    let tab: AppTab

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
                .tabViewBottomAccessory(isEnabled: isEnabled) {
                    MiniPlayer(tab: tab, style: .tabBarAccessory)
                }
                .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}

/// One tab: its root screen in a NavigationStack over the router's path for it, with the mini
/// player and the queue notice inset above the tab bar so every page scrolls clear of them.
struct TabStack: View {
    let tab: AppTab
    var hostsMiniPlayer: Bool = true
    @Environment(AppRouter.self) private var router

    var body: some View {
        let path = router.path(for: tab)
        NavigationStack(path: pathBinding) {
            root
                .appTopBar(TopBarPlacement(tab: tab, route: nil, path: path))
                .navigationDestination(for: AppRoute.self) { route in
                    RouteDestination(route: route)
                        .appTopBar(TopBarPlacement(tab: tab, route: route, path: path))
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomAccessory(tab: tab, showsMiniPlayer: hostsMiniPlayer && !Self.hidesBottomChrome(for: path))
        }
    }

    static func hidesBottomChrome(for path: [AppRoute]) -> Bool {
        path.contains { route in
            switch route {
            case .settings, .settingsCategory: return true
            default: return false
            }
        }
    }

    private var pathBinding: Binding<[AppRoute]> {
        Binding(get: { router.path(for: tab) }, set: { router.setPath($0, for: tab) })
    }

    @ViewBuilder
    private var root: some View {
        switch tab {
        case .home: HomeScreen()
        case .explore: ExploreScreen()
        case .library: LibraryScreen()
        case .search: SearchScreen()
        }
    }
}

/// The queue notice and the mini player, stacked above the tab bar.
private struct BottomAccessory: View {
    @Environment(\.prefersReducedMotion) private var reduceMotion
    let tab: AppTab
    let showsMiniPlayer: Bool
    @Environment(PlayerController.self) private var player

    private var hasMiniPlayer: Bool {
        showsMiniPlayer && player.currentSong != nil
    }

    var body: some View {
        VStack(spacing: 8) {
            if let notice = player.notice {
                QueueNoticeView(notice: notice)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice.id) {
                        try? await Task.sleep(for: .seconds(2.5))
                        guard !Task.isCancelled, player.notice?.id == notice.id else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { player.notice = nil }
                    }
            }
            if hasMiniPlayer {
                MiniPlayer(tab: tab)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, !hasMiniPlayer && player.notice == nil ? 0 : 8)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3), value: player.notice?.id)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3), value: hasMiniPlayer)
    }
}

/// The screen for a pushed route.
struct RouteDestination: View {
    let route: AppRoute
    @Environment(\.locale) private var locale

    private var localizedRoute: AppRoute {
        _ = locale
        return route
    }

    var body: some View {
        switch localizedRoute {
        case .album(let browseId, let seed), .playlist(let browseId, let seed):
            AlbumPlaylistScreen(browseId: browseId, seed: seed)
        case .artist(let browseId, let seed):
            ArtistScreen(browseId: browseId, seed: seed)
        case .moodGenre(let moodGenre):
            MoodGenreScreen(moodGenre: moodGenre)
        case .mixes:
            MixesScreen()
        case .history:
            HistoryScreen()
        case .offlineBackup:
            OfflineBackupScreen()
        case .folder(let folder):
            DownloadsScreen(folder: folder)
        case .networkLibrary(let kind):
            NetworkLibraryScreen(kind: kind)
        case .settings:
            SettingsScreen()
        case .settingsCategory(let category):
            SettingsCategoryScreen(category: category)
        case .driveBackup:
            DriveBackupScreen()
        case .driveDevices:
            DriveDevicesScreen()
        case .equalizer:
            EqualizerScreen()
        case .sources:
            SourcesScreen()
        case .account:
            AccountScreen()
        case .spotifyLibrary(let playlistId):
            SpotifyLibraryScreen(initialPlaylistId: playlistId)
        case .discord:
            DiscordScreen()
        case .listenTogether:
            ListenTogetherScreen()
        case .replay:
            ReplayScreen()
        case .libraryShowAll(let browseId, let title):
            LibraryShowAllScreen(browseId: browseId, title: title)
        }
    }
}

/// The view for a sheet.
struct SheetDestination: View {
    let sheet: AppSheet

    var body: some View {
        switch sheet {
        case .historySongActions(let song, let id):
            SongActionsSheet(song: song, historyEntryID: id)
                .presentationDetents([.medium, .large])
        case .songActions(let song):
            SongActionsSheet(song: song)
                .presentationDetents([.medium, .large])
        case .browseActions(let item):
            BrowseActionsSheet(item: item)
                .presentationDetents([.medium, .large])
        case .playlistPicker(let songs):
            PlaylistPickerSheet(songs: songs)
                .presentationDetents([.medium, .large])
        case .queuePlaylistPicker(let songs):
            PlaylistPickerSheet(songs: songs, showsLocalPlaylists: true)
                .presentationDetents([.medium, .large])
        case .spotifyImport:
            SpotifyImportSheet()
                .presentationDetents([.large])
        case .downloadManager:
            DownloadManagerSheet()
                .presentationDetents([.medium, .large])
        case .lyricsSources:
            LyricsSourcesSheet()
        case .lyricsProvider:
            LyricsProviderSheet()
                .presentationDetents([.medium, .large])
        case .lyricsOffset:
            LyricsOffsetSheet()
                .presentationDetents([.medium])
        case .translationLanguage:
            TranslationLanguageSheet()
        case .profileSwitcher:
            ProfileSwitcher()
                .presentationDetents([.medium, .large])
        case .googleSignIn:
            // Android covers the whole app; a full-height sheet is the iOS form of an in-app
            // sign-in page, and swiping it down is the back gesture that closed Android's.
            GoogleSignInScreen()
                .presentationDetents([.large])
        case .partyInvite:
            NavigationStack { ListenTogetherScreen() }
        }
    }
}
