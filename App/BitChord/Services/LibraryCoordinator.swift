import AudioCache
import BitChordCore
import Downloads
import Foundation
import InnerTube
import NetworkLibrary
import Observation
import PlaybackPolicy
import Sources
import StreamResolution
import WebKit

/// Owns account sessions, source registries, offline downloads, playlists, and network share pools.
@MainActor
@Observable
final class LibraryCoordinator {
    @ObservationIgnored let accounts: YouTubeAccountManager
    @ObservationIgnored let sourceRegistry: SourceRegistry
    @ObservationIgnored let sourceResolver: SourceResolver
    @ObservationIgnored var restoreTask: Task<Void, Never>?
    @ObservationIgnored var listenerRestored = false

    @ObservationIgnored var storedDownloadLibrary: DownloadLibrary?
    @ObservationIgnored var storedLocalPlaylists: LocalPlaylistStore?
    @ObservationIgnored var storedImportedCataloguePlaylists: ImportedCataloguePlaylistStore?
    @ObservationIgnored var storedSpotifyLibrary: SpotifyLibrarySession?
    @ObservationIgnored var storedDownloads: DownloadManager?
    @ObservationIgnored var storedSavedListSync: SavedListSyncCoordinator?
    @ObservationIgnored var storedCollectionsStore: CollectionsStore?
    @ObservationIgnored var storedDownloadsContext: DownloadsContext?

    @ObservationIgnored var smbPools: [SmbCredentials: SmbConnectionPool] = [:]
    @ObservationIgnored var smbSessionFactory: any SmbSessionFactory = AmSmbSessionFactory()

    private let settings: AppSettings
    private let likeState: LikeState
    private let network: any NetworkStatusProviding
    private let repository: YTMusicRepository
    private let streamResolver: StreamResolver
    private let launch: AppLaunchOptions
    private let clock: @Sendable () -> Date
    private let syncRemote: (any SavedListRemoteProviding)?

    init(
        settings: AppSettings,
        likeState: LikeState,
        network: any NetworkStatusProviding,
        innerTube: InnerTubeClient,
        repository: YTMusicRepository,
        streamResolver: StreamResolver,
        youTubeStreams: YouTubeStreamResolving,
        authStore: YouTubeAuthStore,
        launch: AppLaunchOptions,
        clock: @escaping @Sendable () -> Date,
        syncRemote: (any SavedListRemoteProviding)?,
        downloadLibrary: DownloadLibrary?,
        localPlaylists: LocalPlaylistStore?,
        importedCataloguePlaylists: ImportedCataloguePlaylistStore?,
        spotifyLibrary: SpotifyLibrarySession?
    ) {
        self.settings = settings
        self.likeState = likeState
        self.network = network
        self.repository = repository
        self.streamResolver = streamResolver
        self.launch = launch
        self.clock = clock
        self.syncRemote = syncRemote
        self.storedDownloadLibrary = downloadLibrary
        self.storedLocalPlaylists = localPlaylists
        self.storedImportedCataloguePlaylists = importedCataloguePlaylists
        self.storedSpotifyLibrary = spotifyLibrary

        self.accounts = YouTubeAccountManager(
            client: innerTube,
            repository: repository,
            store: authStore,
            clearBrowserCookies: {
                await YouTubeBrowserCookies.clearGoogleCookies(in: WKWebsiteDataStore.default().httpCookieStore)
            }
        )
        self.sourceRegistry = SourceRegistry(
            store: SourceConfigStore(
                store: .applicationSupport("Sources", excludedFromBackup: true),
                credentials: settings.credentials),
            environment: .live(
                settings: settings,
                verifiedLosslessOutput: {
                    AudioRouting.verifiedLosslessOutput(AudioRouting.currentOutputs().map(\.kind))
                },
                youTubeSearch: InnerTubeSongSearch(repository: repository),
                youTubeStreams: youTubeStreams
            ))
        self.sourceResolver = SourceResolver(registry: sourceRegistry)
    }

    var downloadLibrary: DownloadLibrary {
        if let existing = storedDownloadLibrary { return existing }
        let live = DownloadLibrary.live()
        storedDownloadLibrary = live
        return live
    }

    var localPlaylists: LocalPlaylistStore {
        if let existing = storedLocalPlaylists { return existing }
        let store: LocalPlaylistStore
        if let library = storedDownloadLibrary {
            store = LocalPlaylistStore(directory: library.store.root, now: clock)
        } else if launch.integratesWithSystem && !launch.isUITest {
            store = LocalPlaylistStore.live()
        } else {
            store = LocalPlaylistStore(store: nil, now: clock)
        }
        storedLocalPlaylists = store
        return store
    }

    var importedCataloguePlaylists: ImportedCataloguePlaylistStore {
        if let existing = storedImportedCataloguePlaylists { return existing }
        let store: ImportedCataloguePlaylistStore
        if launch.integratesWithSystem && !launch.isUITest {
            store = .live()
        } else {
            store = ImportedCataloguePlaylistStore(store: nil, now: clock)
        }
        storedImportedCataloguePlaylists = store
        return store
    }

    var spotifyLibrary: SpotifyLibrarySession {
        if let existing = storedSpotifyLibrary { return existing }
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
        storedSpotifyLibrary = session
        return session
    }

    func downloads(downloadLyrics: @escaping DownloadLyricsProvider) -> DownloadManager {
        if let existing = storedDownloads { return existing }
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
        manager.localPlaylist = { SourceManifestFiles.standard.playlistText(for: $0) }
        manager.onManualDownload = { [weak self, library] ids in
            if let sync = self?.storedSavedListSync {
                sync.markManualTracks(ids)
            } else {
                SavedListSyncCoordinator.recordManualTracks(ids, in: library)
            }
        }
        storedDownloads = manager
        return manager
    }

    func savedListSync(downloadLyrics: @escaping DownloadLyricsProvider) -> SavedListSyncCoordinator {
        if let existing = storedSavedListSync { return existing }
        let coordinator = SavedListSyncCoordinator(
            settings: settings,
            network: network,
            manager: downloads(downloadLyrics: downloadLyrics),
            remote: syncRemote ?? InnerTubeSavedListRemote(repository: repository),
            now: clock
        )
        coordinator.setProfileKey(accounts.isSignedIn ? accounts.listenerKey : nil)
        storedSavedListSync = coordinator
        return coordinator
    }

    func savedFile(for song: Song) -> SavedAudioFile? {
        let library = downloadLibrary
        guard let url = library.savedFileURL(for: song.videoId) else { return nil }
        let record = library.records[song.videoId]
        let isYouTube =
            record.map {
                $0.origin == .download && url.pathExtension.lowercased() == "m4a"
                    && ($0.downloadFormat?.hasPrefix("AAC") ?? true)
            } ?? false
        return SavedAudioFile(url: url, isYouTubeOrigin: isYouTube)
    }

    func networkSource(for song: Song) -> (any AudioRangeDataSource)? {
        if SmbConfig.isSmbId(song.videoId), let stream = song.localUri, SmbConfig.isSmbUrl(stream),
            settings.isSMBConfigured
        {
            let credentials = SmbCredentials(
                host: settings.smbHost, share: settings.smbShare, basePath: settings.smbBasePath,
                username: settings.smbUsername, password: settings.smbPassword)
            let client = SmbClient(credentials: credentials, pool: smbPool(for: credentials))
            let source = SmbAudioSource(streamURL: stream, client: client)
            return NetworkShareAudioSource(
                contentInfo: { try await source.contentInfo() }, read: { try await source.read($0) })
        }
        if WebDavConfig.isWebDavId(song.videoId), let file = WebDavConfig.fileUrlOf(song.videoId),
            settings.isWebDAVConfigured
        {
            let credentials = WebDavCredentials(
                url: settings.webdavUrl, username: settings.webdavUsername, password: settings.webdavPassword)
            let source = WebDavAudioSource(fileURL: file, client: WebDavClient(), credentials: credentials)
            return NetworkShareAudioSource(
                contentInfo: { try await source.contentInfo() }, read: { try await source.read($0) })
        }
        return nil
    }

    func smbPool(for credentials: SmbCredentials) -> SmbConnectionPool {
        if let pool = smbPools[credentials] { return pool }
        let pool = SmbConnectionPool(credentials: credentials, factory: smbSessionFactory)
        smbPools[credentials] = pool
        return pool
    }
}
