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

/// Composition root owning the 4 domain coordinators (`PlaybackCoordinator`,
/// `LibraryCoordinator`, `SyncCoordinator`, `SocialCoordinator`).
@MainActor
@Observable
final class AppModel {
    /// The instance the running app uses, for entry points SwiftUI doesn't reach (App Intents,
    /// CarPlay, the widget's audio intents). Nil in unit tests that build their own.
    static var current: AppModel?

    // MARK: Core state & coordinators

    let settings: AppSettings
    let searchHistory: SearchHistory
    let router: AppRouter
    let firstLaunch: FirstLaunchCoordinator
    var isInForeground = true
    var languageRevision = 0

    let playbackCoordinator: PlaybackCoordinator
    let libraryCoordinator: LibraryCoordinator
    let syncCoordinator: SyncCoordinator
    let socialCoordinator: SocialCoordinator

    @ObservationIgnored let network: any NetworkStatusProviding
    @ObservationIgnored let innerTube: InnerTubeClient
    @ObservationIgnored let repository: YTMusicRepository
    @ObservationIgnored let streamResolver: StreamResolver
    @ObservationIgnored let youTubeStreams: YouTubeStreamResolving
    @ObservationIgnored let audioCache: AudioStreamCache?
    @ObservationIgnored let launch: AppLaunchOptions
    @ObservationIgnored let clock: @Sendable () -> Date
    @ObservationIgnored var started = false

    @ObservationIgnored lazy var currentCanvas = CurrentTrackCanvas(app: self)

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

    // MARK: Coordinator Forwarding

    var likeState: LikeState { playbackCoordinator.likeState }
    var player: PlayerController { playbackCoordinator.player }
    var engine: AudioPlayerEngine { playbackCoordinator.engine }
    var queue: PlaybackQueueController { playbackCoordinator.queue }
    var playbackDirectory: URL? { playbackCoordinator.playbackDirectory }
    var playbackListener: String? {
        get { playbackCoordinator.playbackListener }
        set { playbackCoordinator.playbackListener = newValue }
    }
    var streamFacts: StreamFactsBook { playbackCoordinator.streamFacts }
    var dspProcessors: [AudioDSPProcessor] { playbackCoordinator.dspProcessors }
    var palettes: ArtworkPaletteCache { playbackCoordinator.palettes }
    var lyrics: LyricsRepository { playbackCoordinator.lyrics }
    var currentLyrics: CurrentTrackLyrics { playbackCoordinator.currentLyrics }
    var automixRenditions: AudioCacheRenditions? { playbackCoordinator.automixRenditions }
    var automix: AutomixTransitionPlanner { playbackCoordinator.automix }
    var versionAlignment: VersionAlignmentService { playbackCoordinator.versionAlignment }
    var qualityCeiling: PlaybackQualityCeiling { playbackCoordinator.qualityCeiling }
    var qualityUpgrades: QualityUpgradeController { playbackCoordinator.qualityUpgrades }
    var automixStopped: AtomicFlag { playbackCoordinator.automixStopped }
    var automixBudget: LockedValue<AutomixAnalysisBudget> { playbackCoordinator.automixBudget }
    var premiumAudioSetting: AtomicFlag { playbackCoordinator.premiumAudioSetting }
    var historyTracker: PlaybackHistoryTracker { playbackCoordinator.historyTracker }
    var artworkWarmer: PlayerArtworkWarmer { playbackCoordinator.artworkWarmer }
    var observers: [PlaybackEventObserver] {
        get { playbackCoordinator.observers }
        set { playbackCoordinator.observers = newValue }
    }
    var trackers: [ChangeTracker] {
        get { playbackCoordinator.trackers }
        set { playbackCoordinator.trackers = newValue }
    }

    var accounts: YouTubeAccountManager { libraryCoordinator.accounts }
    var sourceRegistry: SourceRegistry { libraryCoordinator.sourceRegistry }
    var sourceResolver: SourceResolver { libraryCoordinator.sourceResolver }
    var restoreTask: Task<Void, Never>? {
        get { libraryCoordinator.restoreTask }
        set { libraryCoordinator.restoreTask = newValue }
    }
    var listenerRestored: Bool {
        get { libraryCoordinator.listenerRestored }
        set { libraryCoordinator.listenerRestored = newValue }
    }
    var downloadLibrary: DownloadLibrary { libraryCoordinator.downloadLibrary }
    var localPlaylists: LocalPlaylistStore { libraryCoordinator.localPlaylists }
    var importedCataloguePlaylists: ImportedCataloguePlaylistStore { libraryCoordinator.importedCataloguePlaylists }
    var spotifyLibrary: SpotifyLibrarySession { libraryCoordinator.spotifyLibrary }
    var downloads: DownloadManager { libraryCoordinator.downloads(downloadLyrics: downloadLyrics) }
    var savedListSync: SavedListSyncCoordinator { libraryCoordinator.savedListSync(downloadLyrics: downloadLyrics) }
    var activeSavedListSync: SavedListSyncCoordinator? { libraryCoordinator.storedSavedListSync }
    var collectionsStore: CollectionsStore {
        if let existing = libraryCoordinator.storedCollectionsStore { return existing }
        let created = CollectionsStore.makeDefault(for: self)
        libraryCoordinator.storedCollectionsStore = created
        return created
    }
    func installCollectionsStore(_ store: CollectionsStore) {
        libraryCoordinator.storedCollectionsStore = store
    }
    var downloadsContext: DownloadsContext {
        if let existing = libraryCoordinator.storedDownloadsContext { return existing }
        let created = DownloadsContext.makeDefault(for: self)
        libraryCoordinator.storedDownloadsContext = created
        return created
    }
    func installDownloadsContext(_ context: DownloadsContext) {
        libraryCoordinator.storedDownloadsContext = context
    }
    var smbPools: [SmbCredentials: SmbConnectionPool] {
        get { libraryCoordinator.smbPools }
        set { libraryCoordinator.smbPools = newValue }
    }
    var smbSessionFactory: any SmbSessionFactory {
        get { libraryCoordinator.smbSessionFactory }
        set { libraryCoordinator.smbSessionFactory = newValue }
    }

    var offlineBackup: OfflineBackup { syncCoordinator.offlineBackup }
    var driveBackup: DriveBackupSession {
        syncCoordinator.driveBackup { [weak self] in
            guard let self else { return }
            #if os(iOS)
                DriveBackupRefreshScheduler.scheduleIfNeeded(for: self)
            #endif
        }
    }
    var activeDriveBackup: DriveBackupSession? { syncCoordinator.storedDriveBackup }
    var replayFacts: ReplayArtistFacts { syncCoordinator.replayFacts }
    var replayPeers: PeerListeningStore { syncCoordinator.replayPeers }
    var replayStats: ReplayListeningStats { syncCoordinator.replayStats }
    var replayRecorder: ReplayListeningRecorder { syncCoordinator.replayRecorder }
    var replayEnrichment: ReplayEnrichment { syncCoordinator.replayEnrichment }
    var replayHighlights: ReplayHighlights { syncCoordinator.replayHighlights }

    @ObservationIgnored private(set) lazy var canvas = CanvasRepository(
        session: BitChordHTTP.session,
        tokens: CanvasSpotifyTokenStore(
            session: BitChordHTTP.session,
            cookie: { [settings] in await settings.spotifySpdcToken },
            harvester: SpotifyTokenHarvester(enabled: { [settings] in !settings.disableSpotifyCanvas }),
            enabled: { [settings] in await !settings.disableSpotifyCanvas }),
        network: network,
        spotifyEnabled: { [settings] in await !settings.disableSpotifyCanvas })

    var partyStore: PartyServerStore { socialCoordinator.partyStore }
    var party: PartyClient { socialCoordinator.party }
    var partyBridge: PartyPlaybackBridge { socialCoordinator.partyBridge }
    var partySync: PartySyncCoordinator { socialCoordinator.partySync }
    var listenTogether: ListenTogetherSession { socialCoordinator.listenTogether }
    var discordObserver: DiscordPresenceObserver? {
        get { socialCoordinator.discordObserver }
        set { socialCoordinator.discordObserver = newValue }
    }

    static let defaultPartyServer = "https://bitchord-listen-together.onrender.com"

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
        self.searchHistory = searchHistory
        self.network = network
        self.innerTube = innerTube
        self.audioCache = audioCache
        self.launch = launch
        self.clock = now
        self.router = AppRouter()
        self.firstLaunch = FirstLaunchCoordinator(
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
        let ceiling = PlaybackQualityCeiling(settings: settings, network: network)
        let resolver = StreamResolver.standard(
            session: BitChordHTTP.session,
            configuration: Self.streamConfiguration(ceiling: ceiling),
            poTokens: WebViewPoTokenProvider(),
            auth: InnerTubeStreamAuth(client: innerTube, settings: settings)
        )
        self.streamResolver = resolver
        let youTubeStreams = YouTubeStreamResolving(resolver: resolver)
        self.youTubeStreams = youTubeStreams

        let libraryCoord = LibraryCoordinator(
            settings: settings, likeState: likeState, network: network, innerTube: innerTube,
            repository: repository, streamResolver: resolver, youTubeStreams: youTubeStreams,
            authStore: authStore, launch: launch, clock: now, syncRemote: syncRemote,
            downloadLibrary: downloadLibrary, localPlaylists: localPlaylists,
            importedCataloguePlaylists: importedCataloguePlaylists, spotifyLibrary: spotifyLibrary)
        self.libraryCoordinator = libraryCoord

        let premiumSetting = AtomicFlag(settings.premiumAudioEnabled(for: libraryCoord.accounts.listenerKey))
        let playbackCoord = PlaybackCoordinator(
            settings: settings, likeState: likeState, network: network, innerTube: innerTube,
            repository: repository, streamResolver: resolver, youTubeStreams: youTubeStreams,
            sourceRegistry: libraryCoord.sourceRegistry, sourceResolver: libraryCoord.sourceResolver,
            audioCache: audioCache, launch: launch, playbackDirectory: playbackDirectory,
            qualityCeiling: ceiling,
            premiumAudioSetting: premiumSetting,
            atmosAllowed: { DeviceCodecs.shared.playsDolbyAtmos && Self.atmosSetting.value })
        self.playbackCoordinator = playbackCoord

        let syncCoord = SyncCoordinator(
            settings: settings, innerTube: innerTube, repository: repository,
            lyrics: playbackCoord.lyrics, searchHistory: searchHistory, audioCache: audioCache,
            launch: launch, clock: now, driveBackup: driveBackup, replayHighlights: replayHighlights)
        self.syncCoordinator = syncCoord

        self.socialCoordinator = SocialCoordinator(
            defaultPartyServer: Self.defaultPartyServer, accounts: libraryCoord.accounts,
            player: playbackCoord.player, queue: playbackCoord.queue)

        wireCoordinatorLinks()
    }
}

extension AppModel {
    func wireCoordinatorLinks() {
        let sources = playbackCoordinator.sources
        sources.readAheadScope = { [weak self] in
            guard let self else { return 0 }
            var scope = Hasher()
            scope.combine(self.accounts.listenerKey)
            scope.combine(self.sourceRegistry.configs)
            scope.combine(self.settings.premiumAudioEnabled(for: self.accounts.listenerKey))
            scope.combine(self.settings.dolbyAtmos)
            scope.combine(self.player.sources.request())
            return scope.finalize()
        }
        sources.savedFile = { [weak self] song in self?.savedFile(for: song) }
        sources.forgetMissing = { [weak self] song in self?.downloadLibrary.forgetMissing(song.videoId) }
        sources.networkSource = { [weak self] song in self?.networkSource(for: song) }
        sources.canSubstitute = { [sourceResolver = libraryCoordinator.sourceResolver] request in
            sourceResolver.canSubstituteForYouTube(request)
        }
        offlineBackup.savedSongs = { [weak self] in self?.downloadLibrary.songs(includeImported: false) ?? [] }
        offlineBackup.atmosAllowed = sources.atmosAllowed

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
        accounts.onIdentityChange = { [weak self] _ in
            self?.installListener()
            Task { [weak self] in await self?.streamResolver.onSessionChanged() }
        }
        firstLaunch.onDeliverLink = { [weak self] link in
            self?.deliver(link)
        }
        settings.onImportPrefs = { [weak searchHistory] in searchHistory?.reload() }
    }

    func savedFile(for song: Song) -> SavedAudioFile? { libraryCoordinator.savedFile(for: song) }
    func networkSource(for song: Song) -> (any AudioRangeDataSource)? { libraryCoordinator.networkSource(for: song) }
    func smbPool(for credentials: SmbCredentials) -> SmbConnectionPool { libraryCoordinator.smbPool(for: credentials) }

    func otherVersion(of song: Song) async -> Song? {
        guard song.privateUploadOwner == nil else { return nil }
        if song.isVideo {
            let audio = await repository.resolveAudio(for: song, using: TrackMatcherVersions())
            return audio.videoId == song.videoId ? nil : audio
        }
        return await repository.resolveVideo(for: song, using: TrackMatcherVersions())
    }
}
