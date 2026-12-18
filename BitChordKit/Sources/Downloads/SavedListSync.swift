import BitChordCore
import Foundation
import Observation

// Reconciles Liked Music ("VLLM") and downloaded playlists against YouTube Music without
// duplicating queued tracks across overlapping lists or emptying playlists on failed pages.

/// Pure diff helper for saved-list synchronization.
public enum SavedListSync {
    /// Returns remote track IDs in order, deduplicated and excluding tracks already saved or pending.
    public static func newIDs(remote: [String], saved: [String], pending: [String]) -> [String] {
        var excluded = Set(saved)
        excluded.formUnion(pending)
        var result: [String] = []
        for id in remote where excluded.insert(id).inserted {
            result.append(id)
        }
        return result
    }
}

/// One remote page of a playlist or Liked Music feed.
public struct SavedListPage: Hashable, Sendable {
    public var songs: [Song]
    public var continuation: String?
    /// YouTube playlist recommendations — always ignored during download sync.
    public var suggested: [Song]
    public var title: String?
    public var subtitle: String?
    public var thumbnailUrl: String?
    /// False when a response lacked a valid playlist/header shell (e.g. broken HTML or consent page).
    public var hasHeader: Bool

    public init(
        songs: [Song],
        continuation: String? = nil,
        suggested: [Song] = [],
        title: String? = nil,
        subtitle: String? = nil,
        thumbnailUrl: String? = nil,
        hasHeader: Bool = true
    ) {
        self.songs = songs
        self.continuation = continuation
        self.suggested = suggested
        self.title = title
        self.subtitle = subtitle
        self.thumbnailUrl = thumbnailUrl
        self.hasHeader = hasHeader
    }
}

/// Remote feed reader injected from the app (InnerTube `YTMusicRepository`) or faked in tests.
public protocol SavedListRemoteProviding: Sendable {
    func fetchFirstPage(browseId: String) async throws -> SavedListPage
    func fetchContinuation(token: String) async throws -> SavedListPage
}

/// Summary of one reconciliation pass, primarily for verification and UI status.
public struct SavedListSyncResult: Equatable, Sendable {
    public var enqueuedCount: Int
    public var fetchedPages: Int
    public var prunedCount: Int
    public var incompleteLists: Set<String>
    public var deferredForWiFi: Bool
    public var skippedCycle: Bool

    public init(
        enqueuedCount: Int = 0,
        fetchedPages: Int = 0,
        prunedCount: Int = 0,
        incompleteLists: Set<String> = [],
        deferredForWiFi: Bool = false,
        skippedCycle: Bool = false
    ) {
        self.enqueuedCount = enqueuedCount
        self.fetchedPages = fetchedPages
        self.prunedCount = prunedCount
        self.incompleteLists = incompleteLists
        self.deferredForWiFi = deferredForWiFi
        self.skippedCycle = skippedCycle
    }
}

/// Reconciles Liked Music (`VLLM`) and downloaded playlists per profile under Wi-Fi and add-on policy.
@MainActor
@Observable
public final class SavedListSyncCoordinator {
    /// Twice daily foreground/background refresh cadence (12 hours).
    public nonisolated static let minimumRefreshInterval: TimeInterval = 12 * 60 * 60
    /// Liked Music browse identifier.
    public nonisolated static let likedMusicBrowseId = "VLLM"
    static let stateFileName = "saved_list_sync.json"

    /// True while a reconciliation pass is actively running.
    public internal(set) var isSyncing = false

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let network: any NetworkStatusProviding
    @ObservationIgnored let manager: DownloadManager
    @ObservationIgnored let remote: any SavedListRemoteProviding
    @ObservationIgnored let now: @Sendable () -> Date
    @ObservationIgnored let canDownloadTrack: @MainActor (Song) -> Bool

    @ObservationIgnored var activeProfileKey: String?
    @ObservationIgnored var profileGeneration = 0
    @ObservationIgnored var syncState: PersistedSyncState
    @ObservationIgnored var activeTask: Task<SavedListSyncResult, Never>?
    @ObservationIgnored var pendingWiFiRetryLiked = false
    @ObservationIgnored var pendingWiFiRetryPlaylists = false
    @ObservationIgnored var pendingFollowUp = PendingFollowUp()
    @ObservationIgnored var networkMonitorTask: Task<Void, Never>?

    public init(
        settings: AppSettings,
        network: any NetworkStatusProviding,
        manager: DownloadManager,
        remote: any SavedListRemoteProviding,
        now: @escaping @Sendable () -> Date = { Date() },
        canDownloadTrack: @escaping @MainActor (Song) -> Bool = { _ in true }
    ) {
        self.settings = settings
        self.network = network
        self.manager = manager
        self.remote = remote
        self.now = now
        self.canDownloadTrack = canDownloadTrack
        self.syncState =
            (try? manager.library.store.records.load(PersistedSyncState.self, from: Self.stateFileName))
            ?? PersistedSyncState()

        manager.onManualDownload = { [weak self] ids in
            self?.markManualTracks(ids)
        }
        observeEnvironment()
    }

    // MARK: - Profile & manual ownership

    /// Switches the active profile scope and cancels any in-flight sync from the previous profile.
    public func setProfileKey(_ profileKey: String?) {
        let normalized = profileKey?.isEmpty == true ? nil : profileKey
        guard normalized != activeProfileKey else { return }
        activeProfileKey = normalized
        profileGeneration += 1
        activeTask?.cancel()
        activeTask = nil
        pendingWiFiRetryLiked = false
        pendingWiFiRetryPlaylists = false
        pendingFollowUp = PendingFollowUp()
        isSyncing = false
    }

    /// Marks tracks as manually saved so list reconciliation never deletes their files on disk.
    public func markManualTracks(_ videoIds: [String]) {
        if Self.applyManualTracks(videoIds, to: &syncState) { persistState() }
    }

    /// Persists manually saved track ids off `@MainActor` when the coordinator has not started yet.
    @MainActor
    public static func recordManualTracks(_ videoIds: [String], in library: DownloadLibrary) {
        guard !videoIds.isEmpty else { return }
        let store = library.store.records
        Task {
            await DownloadsPersistenceActor.shared.flush()
            var state = (try? store.load(PersistedSyncState.self, from: stateFileName)) ?? PersistedSyncState()
            guard applyManualTracks(videoIds, to: &state) else { return }
            DownloadsPersistenceActor.shared.scheduleSave(
                state,
                to: store,
                fileName: stateFileName,
                label: "saved-list sync state"
            )
        }
    }

    static func applyManualTracks(_ videoIds: [String], to state: inout PersistedSyncState) -> Bool {
        guard !videoIds.isEmpty else { return false }
        var changed = false
        for id in videoIds where !id.isEmpty {
            if state.manualVideoIds.insert(id).inserted { changed = true }
            for key in state.profiles.keys {
                if state.profiles[key]?.likedOwnedVideoIds.remove(id) != nil { changed = true }
                if state.profiles[key]?.playlistOwnedVideoIds.remove(id) != nil { changed = true }
            }
        }
        return changed
    }

    // MARK: - Triggers

    /// Manual refresh from the Downloads screen / service. Bypasses the 12-hour cooldown.
    @discardableResult
    public func reconcileManual() async -> SavedListSyncResult {
        await reconcile(liked: settings.autoDownloadLikedSongs, playlists: settings.autoSyncSavedPlaylists, force: true)
    }

    /// Foreground activation refresh, throttled independently per mode to once every 12 hours per profile.
    @discardableResult
    public func reconcileForegroundIfNeeded() async -> SavedListSyncResult {
        await reconcile(
            liked: settings.autoDownloadLikedSongs, playlists: settings.autoSyncSavedPlaylists, force: false)
    }

    /// Background app refresh entry point. Returns true unless a requested list failed or was cancelled.
    @discardableResult
    public func reconcileBackground() async -> Bool {
        let result = await reconcile(
            liked: settings.autoDownloadLikedSongs, playlists: settings.autoSyncSavedPlaylists, force: false)
        if Task.isCancelled { return false }
        return result.incompleteLists.isEmpty
    }

    /// Immediate refresh after a like rating change when liked-songs auto-download is enabled.
    @discardableResult
    public func reconcileAfterLike(status: LikeStatus? = nil) async -> SavedListSyncResult {
        guard settings.autoDownloadLikedSongs else { return SavedListSyncResult() }
        return await reconcile(liked: true, playlists: false, force: true)
    }

    /// Initial sync when an opt-in switch turns on.
    @discardableResult
    public func handleOptInChanged(likedSongs: Bool, savedPlaylists: Bool) async -> SavedListSyncResult {
        await reconcile(liked: likedSongs, playlists: savedPlaylists, force: true)
    }

    /// Awaits any pending background persistence writes for sync state.
    public func flushPersistence() async {
        await DownloadsPersistenceActor.shared.flush()
    }

    /// Stops internal observers (for tests tearing down coordinators).
    public func stop() {
        networkMonitorTask?.cancel()
        networkMonitorTask = nil
        activeTask?.cancel()
        activeTask = nil
        pendingFollowUp = PendingFollowUp()
        isSyncing = false
    }
}
