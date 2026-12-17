import AVFoundation
import AudioCache
import AudioDSP
import Automix
import BitChordCore
import Canvas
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

extension AppModel {

    /// The live app: shared settings, the Keychain, the shared InnerTube client, the disk cache.
    static func live(launch: AppLaunchOptions = .current) -> AppModel {
        let playbackDirectory = launch.restoresQueue ? JSONFileStore.applicationSupport("Playback").directory : nil
        // Evaluate upgrade vs clean install before AppSettings.shared and VersionUpdateWipe
        // write first-launch defaults keys.
        let existingInstallAtLaunch = FirstLaunchPolicy.isExistingInstall(
            defaults: .standard,
            hasStoredAccounts: !YouTubeAuthStore().sessions.isEmpty,
            hasPlaybackQueue: FirstLaunchPolicy.hasSavedPlaybackQueue(in: playbackDirectory)
        )
        // Before anything that logs: the file opens with the build and the device, or stays off.
        DiagnosticLog.shared.setEnabled(AppSettings.shared.keepDiagnosticLog, header: DiagnosticLog.launchHeader())
        // First, before any cache opens: the first launch of a new build drops what the old one
        // wrote, the audio cache an earlier build left in Caches included.
        VersionUpdateWipe.run(settings: .shared)
        // Then whatever is still in Caches (where iOS may purge it) moves to the audio cache's home.
        AudioStreamCache.moveCache()
        let cache: AudioStreamCache?
        do {
            let opened = try AudioStreamCache(
                configuration: .standard(limitBytes: AppSettings.shared.audioCacheLimitBytes))
            cache = opened
            // Nothing plays yet, so no partial add-on copy has anyone to finish it (Android's start-up
            // `dropForeignEntries(keep = emptySet())`). Whole ones stay.
            Task { await opened.dropPartialAddonEntries(keepingTracks: []) }
        } catch {
            DebugLog.e("App", "the audio cache could not be opened; streaming uncached", error: error)
            cache = nil
        }
        let model = AppModel(
            settings: .shared,
            likeState: .shared,
            searchHistory: .shared,
            network: NetworkMonitor(),
            innerTube: .shared,
            audioCache: cache,
            launch: launch,
            playbackDirectory: playbackDirectory,
            existingInstall: existingInstallAtLaunch
        )
        current = model
        return model
    }

    /// The resolver's walk (StreamResolution's default catalog: VISIONOS first, then the embedded
    /// player and the cipher tier) and the playback ceiling read live from the per-network setting.
    nonisolated static func streamConfiguration(ceiling: PlaybackQualityCeiling) -> StreamResolver.Configuration {
        var configuration = StreamResolver.Configuration()
        configuration.catalog = streamCatalog
        configuration.playbackCeilingKbps = { ceiling.effectiveQuality.maxKbps ?? Int.max }
        configuration.language = { InnerTubeLocale.currentLanguage() }
        return configuration
    }

    /// StreamResolution's default walk, in its order.
    nonisolated static var streamCatalog: [StreamClientProfile] {
        StreamClientProfile.defaultCatalog
    }

    // MARK: - Startup

    /// Everything that can wait until the first frame: restoring the signed-in session and last
    /// session's queue, the cache following its size setting, playback observers.
    func start() {
        guard !started else { return }
        started = true
        Self.atmosSetting.value = settings.dolbyAtmos
        trackers.append(
            ChangeTracker.track(
                { [settings] in settings.dolbyAtmos }, apply: { enabled in Self.atmosSetting.value = enabled }))
        premiumAudioSetting.value = settings.premiumAudioEnabled(for: accounts.listenerKey)
        trackers.append(
            ChangeTracker.track(
                { [settings, accounts] in settings.premiumAudioEnabled(for: accounts.listenerKey) },
                apply: { [premiumAudioSetting] enabled in premiumAudioSetting.value = enabled }))
        if let audioCache { _ = audioCache.followLimit(of: settings) }
        // The settings switch: off deletes the log file, on starts a fresh one.
        trackers.append(
            ChangeTracker.track(
                { [settings] in settings.keepDiagnosticLog }, initial: false,
                apply: { enabled in
                    DiagnosticLog.shared.setEnabled(enabled, header: DiagnosticLog.launchHeader())
                }))
        trackers.append(
            ChangeTracker.track(
                { [settings] in settings.autoDownloadLikedSongs }, initial: false,
                apply: { [weak self] enabled in
                    guard let self else { return }
                    #if os(iOS)
                        SavedListRefreshScheduler.scheduleIfNeeded(for: self)
                    #endif
                    guard enabled, self.accounts.isSignedIn else { return }
                    self.savedListSync.setProfileKey(self.accounts.listenerKey)
                    Task { [weak self] in
                        _ = await self?.savedListSync.handleOptInChanged(likedSongs: true, savedPlaylists: false)
                    }
                }))
        trackers.append(
            ChangeTracker.track(
                { [settings] in settings.autoSyncSavedPlaylists }, initial: false,
                apply: { [weak self] enabled in
                    guard let self else { return }
                    #if os(iOS)
                        SavedListRefreshScheduler.scheduleIfNeeded(for: self)
                    #endif
                    guard enabled, self.accounts.isSignedIn else { return }
                    self.savedListSync.setProfileKey(self.accounts.listenerKey)
                    Task { [weak self] in
                        _ = await self?.savedListSync.handleOptInChanged(likedSongs: false, savedPlaylists: true)
                    }
                }))

        // Automix measures nothing while it is off or a party is on (every device then moves
        // through the plain transition together), and at the CPU budget the listener chose.
        trackers.append(
            ChangeTracker.track(
                { [settings, player] in !settings.smartFadeEnabled || player.isInParty },
                apply: { [automixStopped] stopped in
                    automixStopped.value = stopped
                }))
        // Direct source stream stands aside during a party: every member starts where the host is.
        trackers.append(
            ChangeTracker.track(
                { [player] in player.isInParty },
                apply: { [qualityCeiling] inParty in
                    qualityCeiling.setInParty(inParty)
                }))
        trackers.append(
            ChangeTracker.track(
                { [settings] in settings.automixPerformanceMode },
                apply: { [automixBudget] mode in
                    automixBudget.value = AutomixAnalysisBudget(mode)
                }))
        listenTogether.start()
        // What Replay already knows about each artist, and whether it may ask Last.fm for genres.
        let facts = replayFacts
        Task.detached { facts.load() }
        trackers.append(
            ChangeTracker.track(
                { [settings] in ReplayText.genresAvailable(settings: settings) },
                apply: {
                    facts.genresEnabled = $0
                }))
        // Lyrics load when the track changes, whether or not the player is open.
        currentLyrics.follow(player: player, settings: settings)
        // And the lock screen's animated cover is resolved on the same trigger, for the
        // `MPMediaItemAnimatedArtwork` the engine publishes.
        currentCanvas.follow(app: self)
        // The playing cover and the neighbours a skip lands on are warmed while this track plays.
        trackers.append(
            ChangeTracker.track(
                { [player] in
                    PlayerArtworkWarmer.targets(in: player.queueState).map(\.videoId)
                },
                apply: { [player, artworkWarmer] _ in
                    artworkWarmer.schedule(PlayerArtworkWarmer.targets(in: player.queueState))
                }))

        let discordObserver = DiscordPresenceObserver(
            settings: settings,
            speed: { [weak self] in self?.player.speed ?? 1 },
            stats: { [weak self] song in
                // Only the figures measured on this row's own copy: after a track change the
                // engine still reports the outgoing one's until the sampler runs again.
                guard let player = self?.player, let stats = player.stats,
                    stats.itemID == player.sources.engineItemID(for: song)
                else { return nil }
                return stats
            }
        )
        self.discordObserver = discordObserver
        let observers: [PlaybackEventObserver] = [
            ScrobblingObserver(
                settings: settings,
                listener: { [weak self] in self?.confirmedListener },
                online: { [network] in network.status.isOnline }),
            discordObserver,
            ReplayObserver(recorder: replayRecorder, enrichment: replayEnrichment),
            YouTubeHistoryObserver(tracker: historyTracker),
            WidgetSnapshotObserver(player: player),
            OfflineBackupObserver(
                backup: offlineBackup,
                upcoming: { [weak self] in
                    Array((self?.player.queue.state.upcoming ?? []).prefix(AudioStreamCache.queueDepth))
                })
        ]
        observers.forEach(player.addObserver)
        self.observers = observers

        Task { [weak self] in
            guard let self else { return }
            await self.restoreListener()
            // Downloads re-attach to their background session soon after launch, off the first frame.
            try? await Task.sleep(for: .seconds(2))
            _ = self.downloads
        }
        Task.detached(priority: .utility) { [streamResolver] in
            await streamResolver.prewarm()
        }
    }

    /// The app went to the background: write the restart snapshot now.
    func didEnterBackground() {
        player.flushPersistence()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        isInForeground = phase == .active
        if phase == .active {
            // Activation diagnostics. One cheap line per activation so a user's pasted log can answer:
            // which build, which kind of in-app page was on top (for example the sign-in web view),
            // whether the app published anything to the system, and where the audio is
            // routed. It is kept in Release builds, so it carries no titles, ids or device names.
            let top =
                router.path(for: router.selectedTab).last.map { route in
                    // The case name only: describing the whole route would build its payload (ids, titles) just to
                    // cut it off.
                    Mirror(reflecting: route).children.first?.label ?? String(describing: route)
                } ?? "root"
            let nowPlayingSet = MPNowPlayingInfoCenter.default().nowPlayingInfo != nil
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.prefix(4).map(\.portType.rawValue)
            TrackLog.i(
                "Activation",
                "bundle=\(Bundle.main.bundleIdentifier ?? "?") top=\(top) np=\(nowPlayingSet) route=\(outputs)")
            // Reconcile Discord Rich Presence when returning to the foreground. iOS suspends the
            // gateway socket when backgrounded without active audio playback (and we do not keep
            // the app awake in the background for Rich Presence), so the socket may need waking.
            discordObserver?.reconcileForeground()
            if accounts.isSignedIn, settings.autoDownloadLikedSongs || settings.autoSyncSavedPlaylists {
                savedListSync.setProfileKey(accounts.listenerKey)
                Task { [weak self] in
                    _ = await self?.savedListSync.reconcileForegroundIfNeeded()
                }
            }
            if let active = activeDriveBackup {
                if active.settings.account != nil {
                    Task { [weak self] in
                        guard let self else { return }
                        await active.foregroundCatchUpIfNeeded(
                            isMetered: self.network.status.isMetered == true)
                    }
                }
            } else if launch.integratesWithSystem, !launch.isUITest,
                DriveBackupSession.hasStoredAccount()
            {
                Task { [weak self] in
                    guard let self else { return }
                    await self.driveBackup.foregroundCatchUpIfNeeded(
                        isMetered: self.network.status.isMetered == true)
                }
            }
        }
        if phase == .background {
            #if os(iOS)
                SavedListRefreshScheduler.scheduleIfNeeded(for: self)
                DriveBackupRefreshScheduler.scheduleIfNeeded(for: self)
            #endif
            // Held open until the list is on disk: the process may be suspended a moment from now.
            let token = UIApplication.shared.beginBackgroundTask(withName: "offline-backup")
            Task {
                await offlineBackup.flush()
                UIApplication.shared.endBackgroundTask(token)
            }
            didEnterBackground()
        }
    }

    // MARK: - Links

    /// A URL opened into the app (`onOpenURL`, a Universal Link, the Share Extension).
    func open(_ url: URL) {
        guard let link = DeepLink.parse(url) else { return }
        handle(link)
    }

    func handle(_ link: DeepLink) {
        if firstLaunch.deferIfNeeded(link) { return }
        deliver(link)
    }

    func deliver(_ link: DeepLink) {
        let repository = self.repository
        router.handle(link, player: player) { videoId in
            try? await repository.trackLinks(videoId: videoId)
        }
    }

    // MARK: - Files and shares behind rows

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

    /// One pooled SMB session per credentials set, as NetworkLibrary expects.
    func smbPool(for credentials: SmbCredentials) -> SmbConnectionPool {
        if let pool = smbPools[credentials] { return pool }
        let pool = SmbConnectionPool(credentials: credentials, factory: smbSessionFactory)
        smbPools[credentials] = pool
        return pool
    }

    // MARK: - Versions

    /// The music video for a song, or the song for a music video (InnerTube's resolveAudio /
    /// resolveVideo with Sources' track matcher).
    func otherVersion(of song: Song) async -> Song? {
        guard song.privateUploadOwner == nil else { return nil }
        if song.isVideo {
            let audio = await repository.resolveAudio(for: song, using: TrackMatcherVersions())
            return audio.videoId == song.videoId ? nil : audio
        }
        return await repository.resolveVideo(for: song, using: TrackMatcherVersions())
    }
}

/// A Bool readable from any thread.
final class AtomicFlag: @unchecked Sendable {
    let lock = NSLock()
    private var stored: Bool

    init(_ value: Bool) { stored = value }

    var value: Bool {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    /// Atomically sets `stored` to `next` and returns the previous value.
    func exchange(_ next: Bool) -> Bool {
        lock.withLock {
            let previous = stored
            stored = next
            return previous
        }
    }
}

/// A value readable and writable from any thread.
final class LockedValue<Value: Sendable>: @unchecked Sendable {
    let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// NetworkLibrary's SMB and WebDAV byte sources behind AudioCache's protocol ("the app adapts in
/// one line" — NetworkLibrary report): the module can't import AudioCache, so the shapes meet here.
struct NetworkShareAudioSource: AudioRangeDataSource {
    let contentInfoProvider: @Sendable () async throws -> RemoteContentInfo
    let reader: @Sendable (Range<Int64>) async throws -> Data

    init(
        contentInfo: @escaping @Sendable () async throws -> RemoteContentInfo,
        read: @escaping @Sendable (Range<Int64>) async throws -> Data
    ) {
        contentInfoProvider = contentInfo
        reader = read
    }

    func contentInfo() async throws -> AudioContentInfo {
        let info = try await contentInfoProvider()
        return AudioContentInfo(
            contentLength: info.contentLength,
            mimeType: info.mimeType ?? RemoteMimeTypes.mimeType(forExtension: info.fileExtension))
    }

    func read(_ range: Range<Int64>) async throws -> Data {
        try await reader(range)
    }
}

/// Sources' track matcher as InnerTube's version matcher (song ↔ music video).
struct TrackMatcherVersions: SongVersionMatching {
    func searchQueries(for song: Song) -> [String] {
        TrackMatcher.queries(TrackMatcher.targetOf(song))
    }

    func bestMatch(among candidates: [Song], for song: Song) -> Song? {
        TrackMatcher.best(candidates, TrackMatcher.targetOf(song))
    }

    func bestOfficialAudio(forVideo song: Song, among candidates: [Song]) -> Song? {
        TrackMatcher.bestOfficialAudioForVideo(candidates, TrackMatcher.targetOf(song))
    }
}
