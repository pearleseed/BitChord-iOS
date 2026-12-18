import AudioCache
import BitChordCore
import Foundation
import InnerTube
import Lyrics
import Observation
import Replay
import UIKit

/// Owns Google Drive backup, offline backup, Replay statistics, and background sync tasks.
@MainActor
@Observable
final class SyncCoordinator {
    @ObservationIgnored let offlineBackup: OfflineBackup
    @ObservationIgnored var storedDriveBackup: DriveBackupSession?
    @ObservationIgnored var storedReplayHighlights: ReplayHighlights?

    @ObservationIgnored private var storedReplayFacts: ReplayArtistFacts?
    @ObservationIgnored private var storedReplayPeers: PeerListeningStore?
    @ObservationIgnored private var storedReplayStats: ReplayListeningStats?
    @ObservationIgnored private var storedReplayRecorder: ReplayListeningRecorder?
    @ObservationIgnored private var storedReplayEnrichment: ReplayEnrichment?

    private let settings: AppSettings
    private let innerTube: InnerTubeClient
    private let repository: YTMusicRepository
    private let lyrics: LyricsRepository
    private let searchHistory: SearchHistory
    private let launch: AppLaunchOptions
    private let clock: @Sendable () -> Date

    init(
        settings: AppSettings,
        innerTube: InnerTubeClient,
        repository: YTMusicRepository,
        lyrics: LyricsRepository,
        searchHistory: SearchHistory,
        audioCache: AudioStreamCache?,
        launch: AppLaunchOptions,
        clock: @escaping @Sendable () -> Date,
        driveBackup: DriveBackupSession?,
        replayHighlights: ReplayHighlights?
    ) {
        self.settings = settings
        self.innerTube = innerTube
        self.repository = repository
        self.lyrics = lyrics
        self.searchHistory = searchHistory
        self.launch = launch
        self.clock = clock
        self.storedDriveBackup = driveBackup
        self.storedReplayHighlights = replayHighlights
        self.offlineBackup = OfflineBackup(
            cache: audioCache,
            file: launch.integratesWithSystem && !launch.isUITest ? OfflineBackup.defaultFile : nil)
    }

    var replayFacts: ReplayArtistFacts {
        if let existing = storedReplayFacts { return existing }
        let facts = ReplayArtistFacts.standard(genresEnabled: ReplayText.genresAvailable(settings: settings))
        storedReplayFacts = facts
        return facts
    }

    var replayPeers: PeerListeningStore {
        if let existing = storedReplayPeers { return existing }
        let store: PeerListeningStore
        if launch.integratesWithSystem && !launch.isUITest {
            store = PeerListeningStore.standard()
        } else {
            store = PeerListeningStore(
                directory: FileManager.default.temporaryDirectory
                    .appending(path: "bitchord-replay-peers-\(UUID().uuidString)", directoryHint: .isDirectory)
            )
        }
        storedReplayPeers = store
        return store
    }

    var replayStats: ReplayListeningStats {
        if let existing = storedReplayStats { return existing }
        let stats = ReplayListeningStats.standard(facts: replayFacts, peers: replayPeers)
        storedReplayStats = stats
        return stats
    }

    var replayRecorder: ReplayListeningRecorder {
        if let existing = storedReplayRecorder { return existing }
        let recorder = ReplayListeningRecorder(sink: replayStats)
        storedReplayRecorder = recorder
        return recorder
    }

    var replayEnrichment: ReplayEnrichment {
        if let existing = storedReplayEnrichment { return existing }
        let repository = self.repository
        let lastFMKey = (Bundle.main.object(forInfoDictionaryKey: "LASTFM_API_KEY") as? String) ?? ""
        let enrichment = ReplayEnrichment(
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
        storedReplayEnrichment = enrichment
        return enrichment
    }

    var replayHighlights: ReplayHighlights {
        if let existing = storedReplayHighlights { return existing }
        let service = ReplayHighlights.live(
            innerTube: innerTube,
            lyrics: lyrics,
            settings: settings,
            persistsToDisk: launch.integratesWithSystem && !launch.isUITest,
            clock: clock
        )
        storedReplayHighlights = service
        return service
    }

    func driveBackup(onStateChanged: @escaping @MainActor () -> Void) -> DriveBackupSession {
        if let existing = storedDriveBackup { return existing }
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
        session.coordinator.onStateChanged = onStateChanged
        storedDriveBackup = session
        return session
    }

    func flushOfflineBackupInBackground() {
        let finished = AtomicFlag(false)
        let tokenBox = LockedValue<UIBackgroundTaskIdentifier>(.invalid)
        let endBackgroundTask = {
            guard !finished.exchange(true) else { return }
            let taskId = tokenBox.value
            if taskId != .invalid {
                UIApplication.shared.endBackgroundTask(taskId)
            }
        }
        let token = UIApplication.shared.beginBackgroundTask(withName: "offline-backup") {
            endBackgroundTask()
        }
        tokenBox.value = token
        Task { @MainActor in
            await offlineBackup.flush()
            endBackgroundTask()
        }
    }
}
