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
    public private(set) var isSyncing = false

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let network: any NetworkStatusProviding
    @ObservationIgnored private let manager: DownloadManager
    @ObservationIgnored private let remote: any SavedListRemoteProviding
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let canDownloadTrack: @MainActor (Song) -> Bool

    @ObservationIgnored private var activeProfileKey: String?
    @ObservationIgnored private var profileGeneration = 0
    @ObservationIgnored private var syncState: PersistedSyncState
    @ObservationIgnored private var activeTask: Task<SavedListSyncResult, Never>?
    @ObservationIgnored private var pendingWiFiRetryLiked = false
    @ObservationIgnored private var pendingWiFiRetryPlaylists = false
    @ObservationIgnored private var pendingFollowUp = PendingFollowUp()
    @ObservationIgnored private var networkMonitorTask: Task<Void, Never>?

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

    /// Persists manually saved track ids directly when the coordinator has not started yet.
    @MainActor
    public static func recordManualTracks(_ videoIds: [String], in library: DownloadLibrary) {
        guard !videoIds.isEmpty else { return }
        var state =
            (try? library.store.records.load(PersistedSyncState.self, from: stateFileName))
            ?? PersistedSyncState()
        guard applyManualTracks(videoIds, to: &state) else { return }
        try? library.store.records.save(state, to: stateFileName)
    }

    private static func applyManualTracks(_ videoIds: [String], to state: inout PersistedSyncState) -> Bool {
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

extension SavedListSyncCoordinator {

    private struct PersistedSyncState: Codable, Sendable {
        var profiles: [String: ProfileSyncState] = [:]
        var manualVideoIds: Set<String> = []
    }

    private struct ProfileSyncState: Codable, Sendable {
        var likedVideoIds: [String] = []
        var likedOwnedVideoIds: Set<String> = []
        var playlistOwnedVideoIds: Set<String> = []
        var syncedPlaylistIds: Set<String> = []
        var lastLikedSyncAt: Date?
        var lastPlaylistsSyncAt: Date?
    }

    private struct FetchOutcome {
        var songs: [Song] = []
        var isComplete = false
        var hitCycle = false
        var pagesFetched = 0
        var title: String?
        var subtitle: String?
        var thumbnailUrl: String?
    }

    private struct PendingFollowUp {
        var liked = false
        var likedForce = false
        var playlists = false
        var playlistsForce = false

        var isEmpty: Bool { !liked && !playlists }
    }

    private func reconcile(liked: Bool, playlists: Bool, force: Bool) async -> SavedListSyncResult {
        guard let profileKey = activeProfileKey else { return SavedListSyncResult() }
        let (runLiked, runPlaylists) = dueScopes(
            profileKey: profileKey,
            liked: liked,
            likedForce: force,
            playlists: playlists,
            playlistsForce: force
        )
        guard runLiked || runPlaylists else { return SavedListSyncResult() }

        if let existing = activeTask {
            if runLiked {
                pendingFollowUp.liked = true
                if force { pendingFollowUp.likedForce = true }
            }
            if runPlaylists {
                pendingFollowUp.playlists = true
                if force { pendingFollowUp.playlistsForce = true }
            }
            let previousResult = await existing.value
            guard activeProfileKey == profileKey else { return SavedListSyncResult() }
            let pending = pendingFollowUp
            pendingFollowUp = PendingFollowUp()
            if !pending.isEmpty {
                let (nextLiked, nextPlaylists) = dueScopes(
                    profileKey: profileKey,
                    liked: pending.liked,
                    likedForce: pending.likedForce,
                    playlists: pending.playlists,
                    playlistsForce: pending.playlistsForce
                )
                if nextLiked || nextPlaylists {
                    return await startTask(
                        profileKey: profileKey,
                        runLiked: nextLiked,
                        runPlaylists: nextPlaylists
                    )
                }
            }
            if let followUpTask = activeTask {
                return await followUpTask.value
            }
            return previousResult
        }

        return await startTask(profileKey: profileKey, runLiked: runLiked, runPlaylists: runPlaylists)
    }

    private func dueScopes(
        profileKey: String,
        liked: Bool,
        likedForce: Bool,
        playlists: Bool,
        playlistsForce: Bool
    ) -> (runLiked: Bool, runPlaylists: Bool) {
        let wantLiked = liked && settings.autoDownloadLikedSongs
        let wantPlaylists = playlists && settings.autoSyncSavedPlaylists
        guard wantLiked || wantPlaylists else { return (false, false) }
        let currentDate = now()
        let snapshot = syncState.profiles[profileKey] ?? ProfileSyncState()
        let runLiked = wantLiked && (likedForce || isDue(snapshot.lastLikedSyncAt, at: currentDate))
        let runPlaylists = wantPlaylists && (playlistsForce || isDue(snapshot.lastPlaylistsSyncAt, at: currentDate))
        return (runLiked, runPlaylists)
    }

    private func startTask(profileKey: String, runLiked: Bool, runPlaylists: Bool) async -> SavedListSyncResult {
        guard settings.downloadsAllowed(on: network.status) else {
            if runLiked { pendingWiFiRetryLiked = true }
            if runPlaylists { pendingWiFiRetryPlaylists = true }
            return SavedListSyncResult(deferredForWiFi: true)
        }
        guard network.status.isOnline else { return SavedListSyncResult() }

        let expectedGeneration = profileGeneration
        let task = Task { [weak self] () -> SavedListSyncResult in
            guard let self else { return SavedListSyncResult() }
            let outcome = await self.performReconcile(
                profileKey: profileKey,
                generation: expectedGeneration,
                runLiked: runLiked,
                runPlaylists: runPlaylists
            )
            if self.profileGeneration == expectedGeneration {
                self.activeTask = nil
                self.isSyncing = false
            }
            return outcome
        }
        activeTask = task
        isSyncing = true
        return await task.value
    }

    private func performReconcile(
        profileKey: String,
        generation: Int,
        runLiked: Bool,
        runPlaylists: Bool
    ) async -> SavedListSyncResult {
        func stillValid() -> Bool {
            !Task.isCancelled
                && activeProfileKey == profileKey
                && profileGeneration == generation
                && settings.downloadsAllowed(on: network.status)
                && network.status.isOnline
        }

        var result = SavedListSyncResult()
        var queuedThisPass = Set<String>()
        var likedCompletedCleanly = false
        var playlistsCompletedCleanly = false

        if runLiked {
            let existingLiked = manager.library.collections[Self.likedMusicBrowseId]
            let existingOwnedByProfile =
                existingLiked.map { $0.profileKey == nil || $0.profileKey == profileKey } ?? false
            let hadPriorLiked =
                !(syncState.profiles[profileKey]?.likedVideoIds.isEmpty ?? true)
                || (existingOwnedByProfile && existingLiked?.videoIds.isEmpty == false)
            let fetched = await fetchAllPages(
                browseId: Self.likedMusicBrowseId,
                disallowEmptyAsComplete: hadPriorLiked,
                stillValid: stillValid
            )
            guard stillValid() else { return result }
            result.fetchedPages += fetched.pagesFetched
            if fetched.hitCycle { result.skippedCycle = true }

            let enqueued = enqueueNewTracks(
                from: fetched.songs,
                queuedThisPass: &queuedThisPass,
                fromTitle: fetched.title ?? "Liked Music",
                target: nil
            )
            for id in enqueued {
                syncState.profiles[profileKey, default: ProfileSyncState()].likedOwnedVideoIds.insert(id)
            }
            result.enqueuedCount += enqueued.count

            if fetched.isComplete {
                let remoteIDs = fetched.songs.map(\.videoId)
                syncState.profiles[profileKey, default: ProfileSyncState()].likedVideoIds = remoteIDs
                syncState.profiles[profileKey, default: ProfileSyncState()].lastLikedSyncAt = now()
                if let existing = manager.library.collections[Self.likedMusicBrowseId],
                    existing.profileKey == nil || existing.profileKey == profileKey
                {
                    manager.library.reconcileCollection(
                        id: Self.likedMusicBrowseId,
                        videoIds: remoteIDs,
                        title: fetched.title,
                        subtitle: fetched.subtitle,
                        thumbnailUrl: fetched.thumbnailUrl,
                        profileKey: profileKey)
                }
                likedCompletedCleanly = true
            } else {
                result.incompleteLists.insert(Self.likedMusicBrowseId)
            }
            persistState()
        }

        if runPlaylists {
            let playlists = eligiblePlaylists(for: profileKey)
            var allPlaylistsComplete = true
            for playlist in playlists {
                guard stillValid() else { return result }
                syncState.profiles[profileKey, default: ProfileSyncState()].syncedPlaylistIds.insert(playlist.id)
                let fetched = await fetchAllPages(
                    browseId: playlist.id,
                    disallowEmptyAsComplete: !playlist.videoIds.isEmpty,
                    stillValid: stillValid
                )
                guard stillValid() else { return result }
                result.fetchedPages += fetched.pagesFetched
                if fetched.hitCycle { result.skippedCycle = true }

                let target = DownloadTarget(
                    id: playlist.id,
                    title: nonEmpty(fetched.title) ?? playlist.title,
                    subtitle: nonEmpty(fetched.subtitle) ?? playlist.subtitle,
                    thumbnailUrl: nonEmpty(fetched.thumbnailUrl) ?? playlist.thumbnailUrl,
                    playlist: true,
                    profileKey: profileKey
                )
                let enqueued = enqueueNewTracks(
                    from: fetched.songs,
                    queuedThisPass: &queuedThisPass,
                    fromTitle: target.title,
                    target: target
                )
                for id in enqueued {
                    syncState.profiles[profileKey, default: ProfileSyncState()].playlistOwnedVideoIds.insert(id)
                }
                result.enqueuedCount += enqueued.count

                if fetched.isComplete {
                    manager.library.reconcileCollection(
                        id: playlist.id,
                        videoIds: fetched.songs.map(\.videoId),
                        title: fetched.title,
                        subtitle: fetched.subtitle,
                        thumbnailUrl: fetched.thumbnailUrl,
                        profileKey: profileKey)
                } else {
                    allPlaylistsComplete = false
                    result.incompleteLists.insert(playlist.id)
                }
            }
            if allPlaylistsComplete {
                syncState.profiles[profileKey, default: ProfileSyncState()].lastPlaylistsSyncAt = now()
                playlistsCompletedCleanly = true
            }
            persistState()
        }

        if result.incompleteLists.isEmpty, likedCompletedCleanly || playlistsCompletedCleanly {
            result.prunedCount = pruneRemovedSyncOwnedTracks(
                for: profileKey,
                pruneLiked: likedCompletedCleanly,
                prunePlaylists: playlistsCompletedCleanly)
        }

        if runLiked, likedCompletedCleanly { pendingWiFiRetryLiked = false }
        if runPlaylists, playlistsCompletedCleanly { pendingWiFiRetryPlaylists = false }
        return result
    }

    private func fetchAllPages(
        browseId: String,
        disallowEmptyAsComplete: Bool,
        stillValid: () -> Bool
    ) async -> FetchOutcome {
        let first: SavedListPage
        do {
            first = try await remote.fetchFirstPage(browseId: browseId)
        } catch {
            return FetchOutcome()
        }
        guard stillValid() else { return FetchOutcome() }

        var outcome = FetchOutcome(
            isComplete: first.hasHeader && !(disallowEmptyAsComplete && first.songs.isEmpty),
            pagesFetched: 1,
            title: first.title,
            subtitle: first.subtitle,
            thumbnailUrl: first.thumbnailUrl
        )
        var seenVideoIds = Set<String>()
        func appendSongs(_ songs: [Song]) {
            for song in songs where !song.videoId.isEmpty && seenVideoIds.insert(song.videoId).inserted {
                outcome.songs.append(song)
            }
        }
        appendSongs(first.songs)

        var seenTokens = Set<String>()
        var nextToken = first.continuation
        while let token = nextToken, !token.isEmpty {
            guard stillValid() else {
                outcome.isComplete = false
                return outcome
            }
            guard seenTokens.insert(token).inserted else {
                // Broken cyclic pagination: stop without spinning forever and never prune.
                outcome.hitCycle = true
                outcome.isComplete = false
                break
            }
            let page: SavedListPage
            do {
                page = try await remote.fetchContinuation(token: token)
            } catch {
                outcome.isComplete = false
                break
            }
            guard stillValid() else {
                outcome.isComplete = false
                return outcome
            }
            outcome.pagesFetched += 1
            appendSongs(page.songs)
            nextToken = page.continuation
        }
        return outcome
    }

    private func enqueueNewTracks(
        from remoteSongs: [Song],
        queuedThisPass: inout Set<String>,
        fromTitle: String,
        target: DownloadTarget?
    ) -> [String] {
        let library = manager.library
        let savedIDs = Array(library.saved.keys).filter { library.savedFileURL(for: $0) != nil }
        let pendingIDs = Array(manager.pendingOrRunningVideoIds.union(queuedThisPass))
        let newIDs = SavedListSync.newIDs(
            remote: remoteSongs.map(\.videoId),
            saved: savedIDs,
            pending: pendingIDs
        )
        guard !newIDs.isEmpty else { return [] }
        let wanted = Set(newIDs)
        var byId: [String: Song] = [:]
        for song in remoteSongs where wanted.contains(song.videoId) && byId[song.videoId] == nil {
            byId[song.videoId] = song
        }
        let orderedSongs = newIDs.compactMap { byId[$0] }.filter { canDownloadTrack($0) }
        guard !orderedSongs.isEmpty else { return [] }
        _ = manager.enqueueSynced(orderedSongs, from: fromTitle, target: target)
        let enqueued = orderedSongs.map(\.videoId)
        queuedThisPass.formUnion(enqueued)
        return enqueued
    }

    private func pruneRemovedSyncOwnedTracks(
        for profileKey: String,
        pruneLiked: Bool,
        prunePlaylists: Bool
    ) -> Int {
        guard var profileState = syncState.profiles[profileKey] else { return 0 }
        let library = manager.library
        let likedActive = Set(profileState.likedVideoIds)
        let collectionTracks = Set(library.collections.values.flatMap(\.videoIds))
        var otherProfileTracks = Set<String>()
        for (otherKey, otherState) in syncState.profiles where otherKey != profileKey {
            otherProfileTracks.formUnion(otherState.likedOwnedVideoIds)
            otherProfileTracks.formUnion(otherState.playlistOwnedVideoIds)
            otherProfileTracks.formUnion(otherState.likedVideoIds)
        }

        var candidates = Set<String>()
        if pruneLiked {
            for id in profileState.likedOwnedVideoIds where !likedActive.contains(id) {
                if !profileState.playlistOwnedVideoIds.contains(id) { candidates.insert(id) }
            }
        }
        if prunePlaylists {
            for id in profileState.playlistOwnedVideoIds where !collectionTracks.contains(id) {
                if !(settings.autoDownloadLikedSongs && likedActive.contains(id))
                    && !profileState.likedOwnedVideoIds.contains(id)
                {
                    candidates.insert(id)
                }
            }
        }

        var toDelete: [String] = []
        for id in candidates {
            if syncState.manualVideoIds.contains(id) { continue }
            if library.records[id]?.origin == .imported { continue }
            if collectionTracks.contains(id) { continue }
            if otherProfileTracks.contains(id) { continue }
            toDelete.append(id)
        }
        guard !toDelete.isEmpty else { return 0 }
        let deleted = library.delete(toDelete).deletedFiles
        for id in toDelete {
            profileState.likedOwnedVideoIds.remove(id)
            profileState.playlistOwnedVideoIds.remove(id)
        }
        syncState.profiles[profileKey] = profileState
        persistState()
        return deleted
    }

    private func eligiblePlaylists(for profileKey: String) -> [SavedCollection] {
        manager.library.collections.values
            .filter { collection in
                guard collection.playlist, collection.id != Self.likedMusicBrowseId else { return false }
                if let owner = collection.profileKey { return owner == profileKey }
                return !isPlaylistClaimedByOtherProfile(collection.id, except: profileKey)
            }
            .sorted { $0.id < $1.id }
    }

    private func isPlaylistClaimedByOtherProfile(_ collectionId: String, except profileKey: String) -> Bool {
        syncState.profiles.contains { key, state in
            key != profileKey && state.syncedPlaylistIds.contains(collectionId)
        }
    }

    private func isDue(_ lastSync: Date?, at current: Date) -> Bool {
        guard let lastSync else { return true }
        return current.timeIntervalSince(lastSync) >= Self.minimumRefreshInterval
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isBlank else { return nil }
        return value
    }

    private func persistState() {
        do {
            try manager.library.store.records.save(syncState, to: Self.stateFileName)
        } catch {
            DebugLog.e("Downloads", "could not save saved-list sync state", error: error)
        }
    }

    private func observeEnvironment() {
        networkMonitorTask = Task { [weak self, network] in
            for await status in network.statusUpdates() {
                guard let self else { return }
                await self.retryPendingIfAllowed(status: status)
            }
        }
        observeWiFiSetting()
    }

    private func observeWiFiSetting() {
        withObservationTracking {
            _ = settings.wifiOnlyDownloads
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.retryPendingIfAllowed(status: self.network.status)
                self.observeWiFiSetting()
            }
        }
    }

    private func retryPendingIfAllowed(status: NetworkStatus) async {
        guard pendingWiFiRetryLiked || pendingWiFiRetryPlaylists else { return }
        guard status.isOnline, settings.downloadsAllowed(on: status) else { return }
        let retryLiked = pendingWiFiRetryLiked
        let retryPlaylists = pendingWiFiRetryPlaylists
        pendingWiFiRetryLiked = false
        pendingWiFiRetryPlaylists = false
        _ = await reconcile(liked: retryLiked, playlists: retryPlaylists, force: true)
    }
}
