import AudioCache
import AudioDSP
import Automix
import BitChordCore
import Canvas
import Foundation
import InnerTube
import Lyrics
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Sources
import StreamResolution
import Theming

#if os(iOS)
    import UIKit
#endif

/// Owns the playback engine, queue, DSP processors, lyrics lookup, and Automix/upgrade pipelines.
@MainActor
@Observable
final class PlaybackCoordinator {
    let playbackDirectory: URL?
    var playbackListener: String?
    @ObservationIgnored let likeState: LikeState
    @ObservationIgnored let streamFacts: StreamFactsBook
    @ObservationIgnored let dspProcessors: [AudioDSPProcessor]
    @ObservationIgnored let palettes: ArtworkPaletteCache
    @ObservationIgnored let engine: AudioPlayerEngine
    @ObservationIgnored let queue: PlaybackQueueController
    @ObservationIgnored let sources: PlaybackSourceFactory
    @ObservationIgnored let player: PlayerController
    @ObservationIgnored let lyrics: LyricsRepository
    @ObservationIgnored let automixRenditions: AudioCacheRenditions?
    @ObservationIgnored let automix: AutomixTransitionPlanner
    @ObservationIgnored let versionAlignment: VersionAlignmentService
    @ObservationIgnored let qualityCeiling: PlaybackQualityCeiling
    @ObservationIgnored let qualityUpgrades: QualityUpgradeController
    @ObservationIgnored let automixStopped: AtomicFlag
    @ObservationIgnored let automixBudget: LockedValue<AutomixAnalysisBudget>
    @ObservationIgnored let premiumAudioSetting: AtomicFlag
    @ObservationIgnored let historyTracker: PlaybackHistoryTracker
    @ObservationIgnored let artworkWarmer = PlayerArtworkWarmer()
    @ObservationIgnored var observers: [PlaybackEventObserver] = []
    @ObservationIgnored var trackers: [ChangeTracker] = []

    @ObservationIgnored private var cachedCurrentLyrics: CurrentTrackLyrics?
    var currentLyrics: CurrentTrackLyrics {
        if let cachedCurrentLyrics { return cachedCurrentLyrics }
        let created = CurrentTrackLyrics(repository: lyrics)
        cachedCurrentLyrics = created
        return created
    }

    init(
        settings: AppSettings,
        likeState: LikeState,
        network: any NetworkStatusProviding,
        innerTube: InnerTubeClient,
        repository: YTMusicRepository,
        streamResolver: StreamResolver,
        youTubeStreams: YouTubeStreamResolving,
        sourceRegistry: SourceRegistry,
        sourceResolver: SourceResolver,
        audioCache: AudioStreamCache?,
        launch: AppLaunchOptions,
        playbackDirectory: URL?,
        qualityCeiling: PlaybackQualityCeiling,
        premiumAudioSetting: AtomicFlag,
        atmosAllowed: @escaping @Sendable () -> Bool
    ) {
        self.playbackDirectory = playbackDirectory
        self.likeState = likeState
        self.qualityCeiling = qualityCeiling
        self.premiumAudioSetting = premiumAudioSetting
        self.palettes = .shared

        self.lyrics = LyricsRepository(
            session: BitChordHTTP.session,
            innerTube: InnerTubeLyricsClient(client: innerTube),
            store: launch.integratesWithSystem && !launch.isUITest ? .standard : nil,
            spicyLyricsEndpoint: launch.integratesWithSystem && !launch.isUITest
                ? Bundle.main.object(forInfoDictionaryKey: "SPICY_LYRICS_ENDPOINT") as? String : nil
        )

        let facts = StreamFactsBook(defaults: launch.integratesWithSystem ? .standard : nil)
        self.streamFacts = facts
        let processors = PlaybackDeckID.allCases.map { _ in AudioDSPProcessor(facts: facts) }
        self.dspProcessors = processors
        self.engine = AudioPlayerEngine(
            configuration: AudioPlayerEngine.Configuration(
                audioProcessorFactory: { deck in processors[deck == .deckA ? 0 : 1] },
                integratesWithSystem: launch.integratesWithSystem,
                remoteCommandCenter: launch.integratesWithSystem
                    ? SystemRemoteCommandCenter(showsSkipIntervals: false, showsFeedbackCommands: true) : nil,
                artworkSession: BitChordHTTP.session
            ))
        self.queue = PlaybackQueueController(
            settings: settings,
            radioSource: InnerTubeRadioSource(repository: repository),
            sleepTimer: SleepTimer()
        )
        self.queue.continuationLoader = { [repository] token in
            let page = try await repository.moreSongs(token: token)
            return QueueContinuation.Page(songs: page.songs, continuation: page.continuation)
        }

        let ceiling = qualityCeiling
        let sources = PlaybackSourceFactory(
            resolver: sourceResolver,
            youTube: youTubeStreams,
            cache: audioCache,
            facts: facts,
            request: { ceiling.currentRequest },
            atmosAllowed: atmosAllowed,
            onRefused: { url, status in
                Task { await streamResolver.onPlaybackRefused(url: url, statusCode: status) }
            }
        )
        sources.isOffline = { [network] in !network.status.isOnline }
        sources.premiumEnabled = { [premiumAudioSetting] in premiumAudioSetting.value }
        sources.segmented = SegmentedSources(session: BitChordHTTP.session) {
            SourceManifestFiles.standard.playlistText(for: $0)
        }
        sources.isUnmetered = { [network] in network.status.isOnline && network.status.isMetered != true }

        let controller = PlayerController(
            engine: engine, queue: queue, settings: settings, sources: sources, likeState: likeState,
            processors: processors)
        self.sources = sources
        self.player = controller
        sources.isPlaying = { [weak controller] videoId in controller?.currentSong?.videoId == videoId }
        sources.isSounding = { [weak controller] in controller.map { $0.isPlaying && $0.position >= 2 } ?? true }
        sources.quickCopy = { song, request in
            try await sourceResolver.prefetchSubstitute(TrackMatcher.targetOf(song), request: request)
        }

        let headSource: @Sendable (String) -> (any AudioRangeDataSource)? = { videoId in
            HTTPAudioSource(
                onRefused: { url, status in
                    Task { await streamResolver.onPlaybackRefused(url: url, statusCode: status) }
                },
                resolve: {
                    try await youTubeStreams.resolveStream(
                        for: Song(videoId: videoId, title: "", artist: ""), request: ceiling.currentRequest)
                })
        }
        let playingKeys = sources.playingKeys
        let renditions = audioCache.map { cache in
            AudioCacheRenditions(cache: cache, headSource: headSource, playingKey: { playingKeys.key(for: $0) })
        }
        self.automixRenditions = renditions
        let stopped = AtomicFlag(false)
        let budget = LockedValue(AutomixAnalysisBudget.balanced)
        self.automixStopped = stopped
        self.automixBudget = budget
        let search = InnerTubeSongSearch(repository: repository)
        self.automix = AutomixTransitionPlanner(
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

        self.versionAlignment = VersionAlignmentService(
            aligner: VersionAlignmentService.makeAligner(renditions: renditions, session: BitChordHTTP.session),
            cache: audioCache,
            renditions: renditions,
            headSource: headSource,
            remoteStream: { videoId in
                try? await youTubeStreams.resolveStream(
                    for: Song(videoId: videoId, title: "", artist: ""), request: ceiling.currentRequest)
            }
        )

        let upgradeSearch = SourceUpgradeSearch(
            resolver: sourceResolver, registry: sourceRegistry, request: { ceiling.currentRequest })
        self.qualityUpgrades = QualityUpgradeController(
            upgrade: QualityUpgrade(search: upgradeSearch, requestForNow: { ceiling.currentRequest }),
            search: upgradeSearch,
            settings: settings
        )

        self.historyTracker = PlaybackHistoryTracker(
            session: BitChordHTTP.session,
            auth: InnerTubeStreamAuth(client: innerTube),
            signatureTimestamp: { await streamResolver.signatureTimestamp() },
            isNetworkAvailable: { network.status.isOnline },
            language: { InnerTubeLocale.currentLanguage() }
        )

        engine.transitionPlanner = automix
        controller.automix = automix
        controller.qualityUpgrades = qualityUpgrades
        qualityUpgrades.follow(ceiling)
        let alignment = versionAlignment
        controller.versionAligner = { source, target in await alignment.offset(from: source, to: target) }
        alignment.publishStatus(to: controller)
    }

    func didEnterBackground() {
        #if os(iOS)
            let tokenBox = LockedValue<UIBackgroundTaskIdentifier>(.invalid)
            let endBackgroundTask: @MainActor @Sendable () -> Void = {
                let taskId = tokenBox.value
                tokenBox.value = .invalid
                if taskId != .invalid {
                    UIApplication.shared.endBackgroundTask(taskId)
                }
            }
            let token = UIApplication.shared.beginBackgroundTask(withName: "playback-persistence") {
                Task { @MainActor in endBackgroundTask() }
            }
            tokenBox.value = token
            let positionMs = Int64(engine.position * 1_000)
            let playing = engine.isPlaying
            Task { @MainActor [queue] in
                await queue.flushPersistenceAsync(positionMs: positionMs, isPlaying: playing)
                endBackgroundTask()
            }
        #else
            player.flushPersistence()
        #endif
    }
}
