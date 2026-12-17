import AVFoundation
import AudioCache
import AudioDSP
import Automix
import BitChordCore
import Canvas
import CryptoKit
import Downloads
import Foundation
import InnerTube
import Integrations
import ListenTogether
import Lyrics
import MediaPlayer
import NetworkLibrary
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Replay
import Sources
import StreamResolution
import SwiftUI
import Theming
import WebKit

/// Everything the app is made of, built once.
///
/// Construction is cheap: the network-facing pieces are lazy, and nothing here talks to the network
/// until a screen or the player asks. What BitChordApplication.kt did eagerly on a background
/// thread (opening the source registry, the stream resolver's disk caches) happens on first use.
@MainActor
@Observable
final class AppModel {
    /// The instance the running app uses, for entry points SwiftUI doesn't reach (App Intents,
    /// CarPlay, the widget's audio intents). Nil in unit tests that build their own.
    static var current: AppModel?

    // MARK: Core state

    let settings: AppSettings
    let likeState: LikeState
    let searchHistory: SearchHistory
    let router: AppRouter
    let firstLaunch: FirstLaunchCoordinator
    let player: PlayerController
    let accounts: YouTubeAccountManager
    let playbackDirectory: URL?
    private(set) var playbackListener: String?
    let sourceRegistry: SourceRegistry
    /// Whether the app is on screen (ui/ForegroundState.kt): work that only feeds the screen
    /// (position polling, canvas video) stops while it isn't.
    var isInForeground = true
    /// Bumped after the in-app language changes (LanguageBundle.override), so the whole tree is
    /// rebuilt with the new strings and layout direction without a relaunch.
    var languageRevision = 0

    // MARK: Services

    /// The connection, as the quality ceilings, the Wi-Fi-only gate and the canvas switch see it
    /// (`NetworkStatusProviding`, so a test can stand in `NetworkMonitor`).
    @ObservationIgnored let network: any NetworkStatusProviding
    @ObservationIgnored let innerTube: InnerTubeClient
    @ObservationIgnored let repository: YTMusicRepository
    @ObservationIgnored let streamResolver: StreamResolver
    /// YouTube's own streams (the StreamResolution walk) as a StreamResolving.
    @ObservationIgnored let youTubeStreams: YouTubeStreamResolving
    /// The app's StreamResolving: add-ons, JioSaavn, modules and YouTube raced (Sources).
    @ObservationIgnored let sourceResolver: SourceResolver
    @ObservationIgnored let audioCache: AudioStreamCache?
    @ObservationIgnored let offlineBackup: OfflineBackup
    @ObservationIgnored let qualityCeiling: PlaybackQualityCeiling
    @ObservationIgnored let engine: AudioPlayerEngine
    @ObservationIgnored let queue: PlaybackQueueController
    @ObservationIgnored let streamFacts: StreamFactsBook
    @ObservationIgnored let dspProcessors: [AudioDSPProcessor]
    @ObservationIgnored let palettes: ArtworkPaletteCache
    @ObservationIgnored let launch: AppLaunchOptions
    @ObservationIgnored let clock: @Sendable () -> Date
    @ObservationIgnored private let syncRemote: (any SavedListRemoteProviding)?
    @ObservationIgnored var restoreTask: Task<Void, Never>?
    @ObservationIgnored var listenerRestored = false
    @ObservationIgnored private var _downloadLibrary: DownloadLibrary?
    @ObservationIgnored private var _localPlaylists: LocalPlaylistStore?
    @ObservationIgnored private var _importedCataloguePlaylists: ImportedCataloguePlaylistStore?
    @ObservationIgnored private var _spotifyLibrary: SpotifyLibrarySession?
    @ObservationIgnored private var _savedListSync: SavedListSyncCoordinator?
    @ObservationIgnored private var _driveBackup: DriveBackupSession?
    @ObservationIgnored private var _replayHighlights: ReplayHighlights?

    /// Lyrics, with InnerTube's signed-in client behind the two YouTube providers.
    @ObservationIgnored private(set) lazy var lyrics = LyricsRepository(
        session: BitChordHTTP.session,
        innerTube: InnerTubeLyricsClient(client: innerTube),
        store: launch.integratesWithSystem && !launch.isUITest ? .standard : nil,
        spicyLyricsEndpoint: launch.integratesWithSystem && !launch.isUITest
            ? Bundle.main.object(forInfoDictionaryKey: "SPICY_LYRICS_ENDPOINT") as? String : nil
    )

    /// The playing track's lyrics, looked up as the track changes and shared by everything that
    /// shows them (Android: MainViewModel's lyrics state). Follows the player from ``start()``.
    @ObservationIgnored lazy var currentLyrics = CurrentTrackLyrics(repository: lyrics)

    /// The playing track's animated cover for the lock screen: the engine needs its
    /// `MPMediaItemAnimatedArtwork` resolved as the track and the ``CanvasPolicy`` inputs change,
    /// whether or not Now Playing is open. Follows the player from ``start()`` like
    /// ``currentLyrics`` does.
    @ObservationIgnored lazy var currentCanvas = CurrentTrackCanvas(app: self)

    /// Lyrics for a download's tags.
    @ObservationIgnored private lazy var downloadLyrics: DownloadLyricsProvider = { [lyrics, settings] song in
        let preferences = await MainActor.run { LyricsPreferences(settings: settings) }
        let track = LyricsTrack(
            videoId: song.videoId, title: song.title, artist: song.artist, album: song.albumName,
            durationMs: song.durationMillis)
        guard let result = await lyrics.lyricsForExport(for: track, preferences: preferences) else { return nil }
        return DownloadLyrics(
            plain: LRCFormat.lrc(from: result.lines),
            enhanced: result.isWordSynced ? LRCFormat.enhancedLRC(from: result.lines) : nil)
    }

    /// Downloads: a background URLSession plus the library in Application Support. Created on
    /// first use, and at the latest shortly after launch (``start()``), before iOS can ask about
    /// finished background transfers.
    @ObservationIgnored lazy var downloads: DownloadManager = {
        let resolver = streamResolver
        let library = downloadLibrary
        let manager = DownloadManager.live(
            settings: settings,
            resolver: sourceResolver,
            network: network,
            library: library,
            lyricsProvider: downloadLyrics,
            refusalHandler: { url, status in await resolver.onPlaybackRefused(url: url, statusCode: status) }
        )
        // An add-on's DASH stream arrives as a converted playlist on this device (`bitchord-hls://`).
        manager.localPlaylist = { SourceManifestFiles.standard.playlistText(for: $0) }
        manager.onManualDownload = { [weak self, library] ids in
            if let sync = self?._savedListSync {
                sync.markManualTracks(ids)
            } else {
                SavedListSyncCoordinator.recordManualTracks(ids, in: library)
            }
        }
        return manager
    }()

    /// Reconciles Liked Music (`VLLM`) and downloaded playlists when enabled.
    @ObservationIgnored var savedListSync: SavedListSyncCoordinator {
        if let existing = _savedListSync { return existing }
        let coordinator = SavedListSyncCoordinator(
            settings: settings,
            network: network,
            manager: downloads,
            remote: syncRemote ?? InnerTubeSavedListRemote(repository: repository),
            now: clock
        )
        coordinator.setProfileKey(accounts.isSignedIn ? accounts.listenerKey : nil)
        _savedListSync = coordinator
        return coordinator
    }

    var activeSavedListSync: SavedListSyncCoordinator? { _savedListSync }

    /// Google Drive backup and per-device Replay partition sync (kept in its own defaults suite
    /// and Keychain token so restoring ``AppSettings`` never disconnects Drive).
    @ObservationIgnored var driveBackup: DriveBackupSession {
        if let existing = _driveBackup { return existing }
        let defaults: UserDefaults =
            if launch.integratesWithSystem && !launch.isUITest {
                UserDefaults(suiteName: DriveBackupCoordinator.standardSuiteName) ?? .standard
            } else {
                UserDefaults(suiteName: "bitchord.drive.ephemeral.\(UUID().uuidString)") ?? .standard
            }
        let syncedDirectory: URL =
            if launch.integratesWithSystem && !launch.isUITest {
                ReplaySyncEngine.standardSyncedDirectory()
            } else {
                FileManager.default.temporaryDirectory
                    .appending(path: "bitchord-drive-synced-\(UUID().uuidString)", directoryHint: .isDirectory)
            }
        let session = DriveBackupSession.live(
            settings: settings,
            stats: replayStats,
            peers: replayPeers,
            syncedDirectory: syncedDirectory,
            searchHistory: searchHistory,
            clock: clock,
            defaults: defaults
        )
        session.coordinator.onStateChanged = { [weak self] in
            guard let self else { return }
            #if os(iOS)
                DriveBackupRefreshScheduler.scheduleIfNeeded(for: self)
            #endif
        }
        _driveBackup = session
        return session
    }

    var activeDriveBackup: DriveBackupSession? { _driveBackup }

    /// What is saved on this device (downloads and Files imports). Opened on first use: the
    /// first track that needs to know whether it is saved.
    @ObservationIgnored var downloadLibrary: DownloadLibrary {
        if let existing = _downloadLibrary { return existing }
        let live = DownloadLibrary.live()
        _downloadLibrary = live
        return live
    }

    /// Account-independent offline playlists and Local Favorites, stored alongside
    /// ``downloadLibrary``.
    @ObservationIgnored var localPlaylists: LocalPlaylistStore {
        if let existing = _localPlaylists { return existing }
        let store: LocalPlaylistStore
        if let library = _downloadLibrary {
            store = LocalPlaylistStore(directory: library.store.root, now: clock)
        } else if launch.integratesWithSystem && !launch.isUITest {
            store = LocalPlaylistStore.live()
        } else {
            store = LocalPlaylistStore(store: nil, now: clock)
        }
        _localPlaylists = store
        return store
    }

    /// Account-independent local catalogue playlists (for example imported from public Spotify links),
    /// kept completely separate from T26 offline downloads and ``localPlaylists``.
    @ObservationIgnored var importedCataloguePlaylists: ImportedCataloguePlaylistStore {
        if let existing = _importedCataloguePlaylists { return existing }
        let store: ImportedCataloguePlaylistStore
        if launch.integratesWithSystem && !launch.isUITest {
            store = .live()
        } else {
            store = ImportedCataloguePlaylistStore(store: nil, now: clock)
        }
        _importedCataloguePlaylists = store
        return store
    }

    /// Profile-scoped connected Spotify library session (completely isolated from Canvas `sp_dc`
    /// and public T29 imports).
    @ObservationIgnored var spotifyLibrary: SpotifyLibrarySession {
        if let existing = _spotifyLibrary { return existing }
        let repository = self.repository
        let session = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: accounts.isSignedIn ? accounts.listenerKey : nil,
            configuration: .resolved(),
            client: SpotifyWebLibraryClient(session: BitChordHTTP.session),
            tokenSession: BitChordHTTP.session
        ) { query in
            try await repository.searchSongsForImport(query: query)
        }
        _spotifyLibrary = session
        return session
    }

    /// Artist pictures, pages and genres, kept on this device. Loaded at launch (`start()`).
    @ObservationIgnored lazy var replayFacts = ReplayArtistFacts.standard(
        genresEnabled: ReplayText.genresAvailable(settings: settings)
    )
    /// Synced peer devices' monthly Replay buckets, kept apart from local listening storage.
    @ObservationIgnored private(set) lazy var replayPeers: PeerListeningStore =
        if launch.integratesWithSystem && !launch.isUITest {
            PeerListeningStore.standard()
        } else {
            PeerListeningStore(
                directory: FileManager.default.temporaryDirectory
                    .appending(path: "bitchord-replay-peers-\(UUID().uuidString)", directoryHint: .isDirectory)
            )
        }
    @ObservationIgnored private(set) lazy var replayStats = ReplayListeningStats.standard(
        facts: replayFacts,
        peers: replayPeers
    )
    @ObservationIgnored lazy var replayRecorder = ReplayListeningRecorder(sink: replayStats)
    /// The lookups behind Replay: the album a track belongs to, and each artist's picture, page
    /// and genres.
    @ObservationIgnored lazy var replayEnrichment: ReplayEnrichment = {
        let repository = self.repository
        let lastFMKey = (Bundle.main.object(forInfoDictionaryKey: "LASTFM_API_KEY") as? String) ?? ""
        return ReplayEnrichment(
            stats: replayStats,
            facts: replayFacts,
            trackLinks: { try await repository.trackLinks(videoId: $0) },
            searchArtist: { name in
                let rows = (try? await repository.search(query: name, filter: .artists)) ?? []
                for case .browse(let item) in rows {
                    return ReplayArtistCard(title: item.title, imageUrl: item.thumbnailUrl, browseId: item.browseId)
                }
                return nil
            },
            topTags: { await LastFMArtistTags.fetch(artist: $0, apiKey: lastFMKey, session: BitChordHTTP.session) }
        )
    }()
    /// Disk-cached YouTube heatmap + synced-lyrics highlight locator, shared by Now Playing and
    /// annual Replay clips.
    @ObservationIgnored var replayHighlights: ReplayHighlights {
        if let existing = _replayHighlights { return existing }
        let service = ReplayHighlights.live(
            innerTube: innerTube,
            lyrics: lyrics,
            settings: settings,
            persistsToDisk: launch.integratesWithSystem && !launch.isUITest,
            clock: clock
        )
        _replayHighlights = service
        return service
    }

    /// Animated cover art (Apple Music, Tidal, community, Spotify).
    @ObservationIgnored private(set) lazy var canvas = CanvasRepository(
        session: BitChordHTTP.session,
        tokens: CanvasSpotifyTokenStore(
            session: BitChordHTTP.session,
            cookie: { [settings] in await settings.spotifySpdcToken },
            harvester: SpotifyTokenHarvester(enabled: { [settings] in !settings.disableSpotifyCanvas }),
            enabled: { [settings] in await !settings.disableSpotifyCanvas }),
        spotifyEnabled: { [settings] in await !settings.disableSpotifyCanvas })

    /// Listen Together: party membership and the socket. The sync coordinator starts once a party
    /// is joined (see ``partySync``).
    @ObservationIgnored private(set) lazy var partyStore = PartyServerStore.standard(
        defaultServer: Self.defaultPartyServer)
    @ObservationIgnored lazy var party = PartyClient(
        store: partyStore,
        urlSession: BitChordHTTP.session,
        identityProvider: PartyIdentityFromAccount(accounts: accounts, store: partyStore)
    )
    @ObservationIgnored private(set) lazy var partyBridge = PartyPlaybackBridge(player: player)
    @ObservationIgnored private(set) lazy var partySync = PartySyncCoordinator(
        client: party,
        bridge: partyBridge,
        stash: PartyQueueStashAdapter(queue: queue, player: player)
    )
    /// Listen Together for the Social screens: create/join/leave, members, host controls. Starting
    /// and stopping ``partySync``, the queue's party context and the personal-queue stash follow
    /// from its state by themselves.
    @ObservationIgnored lazy var listenTogether = ListenTogetherSession(
        client: party, sync: partySync, player: player)

    // MARK: Automix, versions, upgrades

    /// The playback cache's renditions as files Automix can decode (nil without a cache).
    @ObservationIgnored let automixRenditions: AudioCacheRenditions?
    /// Automix's planner behind the engine's transitions (the engine holds it weakly).
    @ObservationIgnored let automix: AutomixTransitionPlanner
    /// Song ↔ music video alignment behind ``PlayerController/switchVersion()``.
    @ObservationIgnored let versionAlignment: VersionAlignmentService
    /// The second look for a better copy of a track that started below the request.
    @ObservationIgnored let qualityUpgrades: QualityUpgradeController
    /// Read off the main actor by the analyzer: whether it may measure, and how hard.
    @ObservationIgnored let automixStopped: AtomicFlag
    @ObservationIgnored let automixBudget: LockedValue<AutomixAnalysisBudget>
    @ObservationIgnored let premiumAudioSetting: AtomicFlag

    /// Play-history pings, so plays show in the account's YouTube Music history.
    @ObservationIgnored lazy var historyTracker: PlaybackHistoryTracker = {
        let resolver = streamResolver
        let network = self.network
        return PlaybackHistoryTracker(
            session: BitChordHTTP.session,
            auth: InnerTubeStreamAuth(client: innerTube),
            signatureTimestamp: { await resolver.signatureTimestamp() },
            isNetworkAvailable: { network.status.isOnline },
            language: { InnerTubeLocale.currentLanguage() }
        )
    }()

    /// Where Listen Together's party server lives unless the listener typed another (Android's
    /// `LISTEN_TOGETHER_SERVER` build default).
    static let defaultPartyServer = "https://bitchord-listen-together.onrender.com"

    @ObservationIgnored var started = false
    @ObservationIgnored var observers: [PlaybackEventObserver] = []
    @ObservationIgnored var discordObserver: DiscordPresenceObserver?
    @ObservationIgnored var trackers: [ChangeTracker] = []
    @ObservationIgnored let artworkWarmer = PlayerArtworkWarmer()

    init(
        settings: AppSettings,
        likeState: LikeState,
        searchHistory: SearchHistory,
        network: any NetworkStatusProviding,
        innerTube: InnerTubeClient,
        audioCache: AudioStreamCache?,
        launch: AppLaunchOptions,
        authStore: YouTubeAuthStore = YouTubeAuthStore(),
        playbackDirectory: URL? = nil,
        downloadLibrary: DownloadLibrary? = nil,
        localPlaylists: LocalPlaylistStore? = nil,
        importedCataloguePlaylists: ImportedCataloguePlaylistStore? = nil,
        spotifyLibrary: SpotifyLibrarySession? = nil,
        driveBackup: DriveBackupSession? = nil,
        replayHighlights: ReplayHighlights? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        syncRemote: (any SavedListRemoteProviding)? = nil,
        existingInstall: Bool? = nil
    ) {
        self.settings = settings
        self.likeState = likeState
        self.searchHistory = searchHistory
        self.network = network
        self.innerTube = innerTube
        self.audioCache = audioCache
        self.launch = launch
        self.playbackDirectory = playbackDirectory
        self._downloadLibrary = downloadLibrary
        self._localPlaylists = localPlaylists
        self._importedCataloguePlaylists = importedCataloguePlaylists
        self._spotifyLibrary = spotifyLibrary
        self._driveBackup = driveBackup
        self._replayHighlights = replayHighlights
        self.clock = now
        self.syncRemote = syncRemote
        palettes = .shared
        router = AppRouter()
        firstLaunch = FirstLaunchCoordinator(
            settings: settings,
            defaults: settings.storageDefaults,
            existingInstall: existingInstall,
            hasStoredAccounts: !authStore.sessions.isEmpty,
            hasPlaybackQueue: FirstLaunchPolicy.hasSavedPlaybackQueue(in: playbackDirectory),
            suppressOnboarding: launch.isUITest && !launch.showsOnboardingInUITest,
            forceSetup: launch.isUITest && launch.showsOnboardingInUITest
        )

        let repository = YTMusicRepository(client: innerTube, likeState: likeState)
        self.repository = repository
        accounts = YouTubeAccountManager(
            client: innerTube,
            repository: repository,
            store: authStore,
            clearBrowserCookies: {
                await YouTubeBrowserCookies.clearGoogleCookies(in: WKWebsiteDataStore.default().httpCookieStore)
            }
        )
        let premiumAudioSetting = AtomicFlag(settings.premiumAudioEnabled(for: accounts.listenerKey))
        self.premiumAudioSetting = premiumAudioSetting

        let ceiling = PlaybackQualityCeiling(settings: settings, network: network)
        qualityCeiling = ceiling
        streamResolver = StreamResolver.standard(
            session: BitChordHTTP.session,
            configuration: Self.streamConfiguration(ceiling: ceiling),
            poTokens: WebViewPoTokenProvider(),
            auth: InnerTubeStreamAuth(client: innerTube, settings: settings)
        )
        youTubeStreams = YouTubeStreamResolving(resolver: streamResolver)
        sourceRegistry = SourceRegistry(
            environment: .live(
                settings: settings,
                verifiedLosslessOutput: {
                    AudioRouting.verifiedLosslessOutput(AudioRouting.currentOutputs().map(\.kind))
                },
                youTubeSearch: InnerTubeSongSearch(repository: repository),
                youTubeStreams: youTubeStreams
            ))
        sourceResolver = SourceResolver(registry: sourceRegistry)

        // Tests share no figures through the real defaults.
        let facts = StreamFactsBook(defaults: launch.integratesWithSystem ? .standard : nil)
        streamFacts = facts
        let processors = PlaybackDeckID.allCases.map { _ in AudioDSPProcessor(facts: facts) }
        dspProcessors = processors
        engine = AudioPlayerEngine(
            configuration: AudioPlayerEngine.Configuration(
                audioProcessorFactory: { deck in processors[deck == .deckA ? 0 : 1] },
                integratesWithSystem: launch.integratesWithSystem,
                remoteCommandCenter: launch.integratesWithSystem
                    ? SystemRemoteCommandCenter(showsSkipIntervals: false, showsFeedbackCommands: true) : nil,
                artworkSession: BitChordHTTP.session
            ))
        queue = PlaybackQueueController(
            settings: settings,
            radioSource: InnerTubeRadioSource(repository: repository),
            sleepTimer: SleepTimer()
        )
        queue.continuationLoader = { [repository] token in
            let page = try await repository.moreSongs(token: token)
            return QueueContinuation.Page(songs: page.songs, continuation: page.continuation)
        }
        let resolver = streamResolver
        let sources = PlaybackSourceFactory(
            resolver: sourceResolver,
            youTube: youTubeStreams,
            cache: audioCache,
            facts: facts,
            request: { ceiling.currentRequest },
            atmosAllowed: { DeviceCodecs.shared.playsDolbyAtmos && Self.atmosSetting.value },
            onRefused: { url, status in Task { await resolver.onPlaybackRefused(url: url, statusCode: status) } }
        )
        sources.isOffline = { [network] in !network.status.isOnline }
        sources.premiumEnabled = { [premiumAudioSetting] in premiumAudioSetting.value }
        // An add-on's lossless and Atmos arrive as playlists: laid out as one file each, so the
        // cache fetches them once and keeps them.
        sources.segmented = SegmentedSources(session: BitChordHTTP.session) {
            SourceManifestFiles.standard.playlistText(for: $0)
        }
        sources.isUnmetered = { [network] in network.status.isOnline && network.status.isMetered != true }
        player = PlayerController(
            engine: engine, queue: queue, settings: settings, sources: sources, likeState: likeState,
            processors: processors)
        sources.isPlaying = { [weak player = self.player] videoId in player?.currentSong?.videoId == videoId }
        // A couple of seconds of sound: the track playing has its start before anything ahead is looked up.
        sources.isSounding = { [weak player = self.player] in player.map { $0.isPlaying && $0.position >= 2 } ?? true }
        // Off: JioSaavn, quick enough to ask for the next track before it plays.
        let quickSources = sourceResolver
        sources.quickCopy = { song, request in
            try await quickSources.prefetchSubstitute(TrackMatcher.targetOf(song), request: request)
        }
        offlineBackup = OfflineBackup(
            cache: audioCache, file: launch.integratesWithSystem && !launch.isUITest ? OfflineBackup.defaultFile : nil)

        // Automix: the analyzer reads the cache's renditions; the planner answers the engine.
        let youTube = youTubeStreams
        let headSource: @Sendable (String) -> (any AudioRangeDataSource)? = { videoId in
            HTTPAudioSource(
                onRefused: { url, status in
                    Task { await resolver.onPlaybackRefused(url: url, statusCode: status) }
                },
                resolve: {
                    try await youTube.resolveStream(
                        for: Song(videoId: videoId, title: "", artist: ""), request: ceiling.currentRequest)
                })
        }
        let playingKeys = sources.playingKeys
        let renditions = audioCache.map { cache in
            AudioCacheRenditions(cache: cache, headSource: headSource, playingKey: { playingKeys.key(for: $0) })
        }
        automixRenditions = renditions
        let stopped = AtomicFlag(false)
        let budget = LockedValue(AutomixAnalysisBudget.balanced)
        automixStopped = stopped
        automixBudget = budget
        let search = InnerTubeSongSearch(repository: repository)
        automix = AutomixTransitionPlanner(
            isStopped: { stopped.value },
            canAnalyzeModels: AutomixTransitionPlanner.bundledModelsAvailable,
            analyzer: {
                TrackAnalyzer(
                    renditions: renditions,
                    store: AutomixAnalysisStore(),
                    catalogMatcher: AutomixYouTubeMatcher(search: { try await search.searchSongs($0) }),
                    isStopped: { stopped.value },
                    budget: { budget.value }
                )
            })

        versionAlignment = VersionAlignmentService(
            aligner: VersionAlignmentService.makeAligner(renditions: renditions, session: BitChordHTTP.session),
            cache: audioCache,
            renditions: renditions,
            headSource: headSource,
            remoteStream: { videoId in
                try? await youTube.resolveStream(
                    for: Song(videoId: videoId, title: "", artist: ""), request: ceiling.currentRequest)
            }
        )

        let upgradeSearch = SourceUpgradeSearch(
            resolver: sourceResolver, registry: sourceRegistry, request: { ceiling.currentRequest })
        qualityUpgrades = QualityUpgradeController(
            upgrade: QualityUpgrade(search: upgradeSearch, requestForNow: { ceiling.currentRequest }),
            search: upgradeSearch,
            settings: settings
        )

        sources.savedFile = { [weak self] song in self?.savedFile(for: song) }
        sources.forgetMissing = { [weak self] song in self?.downloadLibrary.forgetMissing(song.videoId) }
        // One pass that also drops records whose file is gone, so those tracks stay in the backup.
        offlineBackup.savedSongs = { [weak self] in self?.downloadLibrary.songs(includeImported: false) ?? [] }
        offlineBackup.atmosAllowed = sources.atmosAllowed
        sources.networkSource = { [weak self] song in self?.networkSource(for: song) }
        sources.canSubstitute = { [sourceResolver] request in sourceResolver.canSubstituteForYouTube(request) }
        player.rate = { [weak self] videoId, status in
            guard let self, await self.innerTube.isSignedIn else { return }
            try await self.repository.rate(videoId: videoId, status: status)
            let shouldSync = await MainActor.run { () -> Bool in
                guard self.settings.autoDownloadLikedSongs else { return false }
                self.savedListSync.setProfileKey(self.accounts.listenerKey)
                return true
            }
            if shouldSync {
                _ = await self.savedListSync.reconcileAfterLike(status: status)
            }
        }
        player.versionFinder = { [weak self] song in await self?.otherVersion(of: song) }
        engine.transitionPlanner = automix
        player.automix = automix
        player.qualityUpgrades = qualityUpgrades
        qualityUpgrades.follow(ceiling)
        let alignment = versionAlignment
        player.versionAligner = { source, target in await alignment.offset(from: source, to: target) }
        alignment.publishStatus(to: player)
        accounts.onIdentityChange = { [weak self] _ in
            self?.installListener()
            Task { [weak self] in await self?.streamResolver.onSessionChanged() }
        }
        firstLaunch.onDeliverLink = { [weak self] link in
            self?.deliver(link)
        }
    }

    func restoreListener() async {
        if let active = restoreTask {
            await active.value
            return
        }
        let task = Task {
            await accounts.restore()
            listenerRestored = true
            installListener()
        }
        restoreTask = task
        await task.value
        restoreTask = nil
    }

    func ensureListenerRestored() async {
        if let active = restoreTask {
            await active.value
            return
        }
        if !listenerRestored {
            await restoreListener()
        }
    }

    /// nil pauses delivery while credentials are unresolved. Signed-out listening has its own queue.
    var confirmedListener: String? {
        guard playbackListener == currentListener else { return nil }
        return playbackListener
    }

    private var currentListener: String? {
        if accounts.isSignedIn { return accounts.listenerKey }
        return accounts.activeAccountId == nil ? "guest" : nil
    }

    private func installListener() {
        let syncProfile = accounts.isSignedIn ? accounts.listenerKey : nil
        _spotifyLibrary?.switchProfile(to: syncProfile)
        if let sync = _savedListSync {
            sync.setProfileKey(syncProfile)
        } else if syncProfile != nil, settings.autoDownloadLikedSongs || settings.autoSyncSavedPlaylists {
            savedListSync.setProfileKey(syncProfile)
        }
        let listener = currentListener
        premiumAudioSetting.value = settings.premiumAudioEnabled(for: accounts.listenerKey)
        guard listener != playbackListener else { return }
        likeState.clear()
        playbackListener = listener
        let store = listener.flatMap { key -> JSONFileStore? in
            guard let playbackDirectory else { return nil }
            let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
            return JSONFileStore(directory: playbackDirectory.appending(path: name))
        }
        queue.selectListener(store: store)
        if isInForeground, syncProfile != nil, settings.autoDownloadLikedSongs || settings.autoSyncSavedPlaylists {
            Task { [weak self] in
                _ = await self?.savedListSync.reconcileForegroundIfNeeded()
            }
        }
    }

    /// Changes the in-app language (nil follows the system) and rebuilds the UI in it.
    func setLanguage(_ code: String?) {
        LanguageBundle.override = code
        languageRevision += 1
    }

    @ObservationIgnored var smbPools: [SmbCredentials: SmbConnectionPool] = [:]
    /// What dials a share; tests stand in a share held in memory. Set before the first read.
    @ObservationIgnored var smbSessionFactory: any SmbSessionFactory = AmSmbSessionFactory()

    /// The Dolby Atmos switch, readable from the stream factory's background closures.
    nonisolated static let atmosSetting = AtomicFlag(true)

}
