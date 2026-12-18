import AVFoundation
import AudioCache
import AudioDSP
import Automix
import BitChordCore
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
        AppSettings.shared.runLaunchMigrations()
        DiagnosticLog.shared.setEnabled(AppSettings.shared.keepDiagnosticLog, header: DiagnosticLog.launchHeader())
        VersionUpdateWipe.run(settings: .shared)
        AudioStreamCache.moveCache()
        let cache: AudioStreamCache?
        do {
            let opened = try AudioStreamCache(
                configuration: .standard(limitBytes: AppSettings.shared.audioCacheLimitBytes))
            cache = opened
            Task { await opened.dropPartialAddonEntries(keepingTracks: []) }
        } catch {
            DebugLog.e("App", "the audio cache could not be opened; streaming uncached", error: error)
            cache = nil
        }
        let searchHistory =
            launch.isOfflineCatalog
            ? SearchHistory(
                defaults: UserDefaults(suiteName: "bitchord.uitest.offline.\(UUID().uuidString)") ?? .standard)
            : SearchHistory.shared
        let model = AppModel(
            settings: .shared,
            likeState: .shared,
            searchHistory: searchHistory,
            network: NetworkMonitor(),
            innerTube: launch.catalogClient,
            audioCache: cache,
            launch: launch,
            playbackDirectory: playbackDirectory,
            existingInstall: existingInstallAtLaunch
        )
        current = model
        return model
    }

    nonisolated static func streamConfiguration(ceiling: PlaybackQualityCeiling) -> StreamResolver.Configuration {
        var configuration = StreamResolver.Configuration()
        configuration.catalog = streamCatalog
        configuration.playbackCeilingKbps = { ceiling.effectiveQuality.maxKbps ?? Int.max }
        configuration.language = { InnerTubeLocale.currentLanguage() }
        return configuration
    }

    nonisolated static var streamCatalog: [StreamClientProfile] {
        StreamClientProfile.defaultCatalog
    }

    // MARK: - Startup

    func start() {
        guard !started else { return }
        started = true
        bindSettingsTrackers()
        listenTogether.start()
        if ReplayFeature.isEnabled {
            let facts = replayFacts
            Task.detached(priority: .utility) { facts.load() }
        }
        currentLyrics.follow(player: player, settings: settings)
        currentCanvas.follow(app: self)

        let discord = DiscordPresenceObserver(
            settings: settings,
            speed: { [weak self] in self?.player.speed ?? 1 },
            stats: { [weak self] song in
                guard let player = self?.player, let stats = player.stats,
                    stats.itemID == player.sources.engineItemID(for: song)
                else { return nil }
                return stats
            }
        )
        self.discordObserver = discord
        var list: [PlaybackEventObserver] = [
            ScrobblingObserver(
                settings: settings,
                listener: { [weak self] in self?.confirmedListener },
                online: { [network] in network.status.isOnline }),
            discord,
            YouTubeHistoryObserver(tracker: historyTracker),
            WidgetSnapshotObserver(player: player),
            OfflineBackupObserver(
                backup: offlineBackup,
                upcoming: { [weak self] in
                    Array((self?.player.queue.state.upcoming ?? []).prefix(AudioStreamCache.queueDepth))
                })
        ]
        if ReplayFeature.isEnabled {
            list.append(ReplayObserver(recorder: replayRecorder, enrichment: replayEnrichment))
        }
        list.forEach(player.addObserver)
        self.observers = list

        Task { [weak self] in
            guard let self else { return }
            await self.restoreListener()
            try? await Task.sleep(for: .seconds(2))
            _ = self.downloads
        }
        Task(priority: .utility) { [streamResolver] in
            await streamResolver.prewarm()
        }
    }

    private func bindSettingsTrackers() {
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
        bindPlaybackSettingsTrackers()
    }

    private func bindPlaybackSettingsTrackers() {
        trackers.append(
            ChangeTracker.track(
                { [settings, player] in !settings.smartFadeEnabled || player.isInParty },
                apply: { [automixStopped] stopped in automixStopped.value = stopped }))
        trackers.append(
            ChangeTracker.track(
                { [player] in player.isInParty },
                apply: { [qualityCeiling] inParty in qualityCeiling.setInParty(inParty) }))
        trackers.append(
            ChangeTracker.track(
                { [settings] in settings.automixPerformanceMode },
                apply: { [automixBudget] mode in automixBudget.value = AutomixAnalysisBudget(mode) }))
        if ReplayFeature.isEnabled {
            let facts = replayFacts
            trackers.append(
                ChangeTracker.track(
                    { [settings] in ReplayText.genresAvailable(settings: settings) },
                    apply: { enabled in facts.genresEnabled = enabled }))
        }
        trackers.append(
            ChangeTracker.track(
                { [player] in PlayerArtworkWarmer.targets(in: player.queueState).map(\.videoId) },
                apply: { [player, artworkWarmer] _ in
                    artworkWarmer.schedule(PlayerArtworkWarmer.targets(in: player.queueState))
                }))
    }

    func didEnterBackground() {
        playbackCoordinator.didEnterBackground()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        isInForeground = phase == .active
        if phase == .active {
            let top = router.path(for: router.selectedTab).last?.logLabel ?? "root"
            let nowPlayingSet = MPNowPlayingInfoCenter.default().nowPlayingInfo != nil
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.prefix(4).map(\.portType.rawValue)
            TrackLog.i(
                "Activation",
                "bundle=\(Bundle.main.bundleIdentifier ?? "?") top=\(top) np=\(nowPlayingSet) route=\(outputs)")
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
                        await active.foregroundCatchUpIfNeeded(isMetered: self.network.status.isMetered == true)
                    }
                }
            } else if launch.integratesWithSystem, !launch.isUITest, DriveBackupSession.hasStoredAccount() {
                Task { [weak self] in
                    guard let self else { return }
                    await self.driveBackup.foregroundCatchUpIfNeeded(isMetered: self.network.status.isMetered == true)
                }
            }
        }
        if phase == .background {
            #if os(iOS)
                SavedListRefreshScheduler.scheduleIfNeeded(for: self)
                DriveBackupRefreshScheduler.scheduleIfNeeded(for: self)
            #endif
            syncCoordinator.flushOfflineBackupInBackground()
            didEnterBackground()
        }
    }

    // MARK: - Links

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

    // MARK: - Listener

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

    var confirmedListener: String? {
        guard playbackListener == currentListener else { return nil }
        return playbackListener
    }

    private var currentListener: String? {
        if accounts.isSignedIn { return accounts.listenerKey }
        return accounts.activeAccountId == nil ? "guest" : nil
    }

    func installListener() {
        let syncProfile = accounts.isSignedIn ? accounts.listenerKey : nil
        libraryCoordinator.storedSpotifyLibrary?.switchProfile(to: syncProfile)
        if let sync = activeSavedListSync {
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

    func setLanguage(_ code: String?) {
        LanguageBundle.override = code
        languageRevision += 1
        WidgetLanguageMirror.shared.sync()
    }

    nonisolated static let atmosSetting = AtomicFlag(true)
}
