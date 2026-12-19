import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Downloads

@MainActor
final class SavedListSyncTests: XCTestCase {

    // MARK: - Required RED/GREEN boundary checks

    func testNoDuplicateJob() {
        XCTAssertEqual(SavedListSync.newIDs(remote: ["a", "b", "b", "c"], saved: ["a"], pending: ["b"]), ["c"])
    }

    func testBrokenPageCannotEmptyPlaylist() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_000))
        let target = DownloadTarget(id: "VLPLbroken", title: "Broken Playlist", playlist: true)
        harness.manager.download([song("t1"), song("t2")], as: target)
        await harness.manager.waitUntilIdle()

        harness.settings.autoSyncSavedPlaylists = true
        let remote = StubSavedListRemote()
        remote.firstPage["VLPLbroken"] = { _ in
            throw DownloadError("Upstream 502")
        }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-1")
        let result = await coordinator.reconcileManual()

        XCTAssertEqual(result.incompleteLists, ["VLPLbroken"])
        XCTAssertEqual(harness.library.collections["VLPLbroken"]?.videoIds, ["t1", "t2"])
        XCTAssertNotNil(harness.library.savedFileURL(for: "t1"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "t2"))
    }

    // MARK: - Broken/partial pages, token cycles, and suggestions

    func testEmptyBrokenFirstPageWithoutHeaderCannotEmptyPlaylist() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_000))
        harness.manager.download(
            [song("t1"), song("t2")],
            as: DownloadTarget(id: "VLPLempty", title: "My List", playlist: true))
        await harness.manager.waitUntilIdle()

        harness.settings.autoSyncSavedPlaylists = true
        let remote = StubSavedListRemote()
        remote.firstPage["VLPLempty"] = { _ in
            SavedListPage(songs: [], continuation: nil, hasHeader: false)
        }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-1")
        let result = await coordinator.reconcileManual()

        XCTAssertEqual(result.incompleteLists, ["VLPLempty"])
        XCTAssertEqual(harness.library.collections["VLPLempty"]?.videoIds, ["t1", "t2"])
        XCTAssertNotNil(harness.library.savedFileURL(for: "t1"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "t2"))
    }

    func testPartialContinuationFailureNeverPrunesOrDeletes() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_000))
        harness.manager.download(
            [song("p1"), song("p2")],
            as: DownloadTarget(id: "VLPLpartial", title: "Long List", playlist: true))
        await harness.manager.waitUntilIdle()

        harness.settings.autoSyncSavedPlaylists = true
        let remote = StubSavedListRemote()
        remote.firstPage["VLPLpartial"] = { _ in
            SavedListPage(songs: [song("p1"), song("p3")], continuation: "page-2")
        }
        remote.continuations["page-2"] = { _ in
            throw DownloadError("Timeout on page 2")
        }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-1")
        let result = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(result.incompleteLists, ["VLPLpartial"])
        let ids = Set(harness.library.collections["VLPLpartial"]?.videoIds ?? [])
        XCTAssertTrue(ids.contains("p1"))
        XCTAssertTrue(ids.contains("p2"), "track on failed page 2 must never be pruned")
        XCTAssertTrue(ids.contains("p3"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "p2"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "p3"))
    }

    func testFirstSyncFetchesAllContinuationPagesPastTenPages() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(400))
        harness.settings.autoDownloadLikedSongs = true

        let pageCount = 12
        let perPage = 3
        let remote = StubSavedListRemote()
        remote.firstPage["VLLM"] = { _ in
            SavedListPage(
                songs: (0..<perPage).map { song("v\($0)") },
                continuation: "tok-1",
                title: "Liked Music")
        }
        for page in 1..<pageCount {
            let offset = page * perPage
            let nextToken = page == pageCount - 1 ? nil : "tok-\(page + 1)"
            remote.continuations["tok-\(page)"] = { _ in
                SavedListPage(
                    songs: (0..<perPage).map { song("v\(offset + $0)") },
                    continuation: nextToken)
            }
        }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-1")
        let result = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(result.fetchedPages, pageCount)
        XCTAssertEqual(result.enqueuedCount, pageCount * perPage)
        XCTAssertTrue(result.incompleteLists.isEmpty)
        XCTAssertEqual(harness.library.songs().count, pageCount * perPage)
        XCTAssertNotNil(harness.library.savedFileURL(for: "v\(pageCount * perPage - 1)"))
    }

    func testContinuationTokenCycleStopsCleanlyAndExcludesSuggestedSongs() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(500))
        harness.manager.download(
            [song("keep-me")],
            as: DownloadTarget(id: "VLPLcycle", title: "Cycle List", playlist: true))
        await harness.manager.waitUntilIdle()

        harness.settings.autoSyncSavedPlaylists = true
        let remote = StubSavedListRemote()
        remote.firstPage["VLPLcycle"] = { _ in
            SavedListPage(
                songs: [song("keep-me"), song("new-1")],
                continuation: "t0",
                suggested: [song("sug-1")])
        }
        remote.continuations["t0"] = { _ in
            SavedListPage(songs: [song("new-2")], continuation: "t1", suggested: [song("sug-2")])
        }
        remote.continuations["t1"] = { _ in
            // Points back to already-seen t0
            SavedListPage(songs: [song("new-3")], continuation: "t0", suggested: [song("sug-3")])
        }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-1")
        let result = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()

        XCTAssertTrue(result.skippedCycle)
        XCTAssertEqual(remote.continuationRequests, ["t0", "t1"])
        XCTAssertNotNil(harness.library.savedFileURL(for: "new-1"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "new-2"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "new-3"))
        XCTAssertNil(harness.library.savedFileURL(for: "sug-1"), "suggested songs must never be downloaded")
        XCTAssertNil(harness.library.savedFileURL(for: "sug-2"))
        XCTAssertNil(harness.library.savedFileURL(for: "sug-3"))
        XCTAssertFalse(harness.library.collections["VLPLcycle"]?.videoIds.contains("sug-1") ?? true)
    }

    // MARK: - Independent opt-ins and overlapping playlists

    func testIndependentOptInsControlLikedAndPlaylistsSeparately() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(500))
        harness.manager.download(
            [song("pl-old")],
            as: DownloadTarget(id: "VLPL1", title: "Saved PL", playlist: true))
        await harness.manager.waitUntilIdle()

        let remote = StubSavedListRemote()
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: [song("liked-1")]) }
        remote.firstPage["VLPL1"] = { _ in SavedListPage(songs: [song("pl-old"), song("pl-new")]) }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-1")

        // Both off -> 0 requests
        _ = await coordinator.reconcileManual()
        XCTAssertTrue(remote.requestedBrowseIds.isEmpty)

        // Only liked songs enabled
        harness.settings.autoDownloadLikedSongs = true
        _ = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(remote.requestedBrowseIds, ["VLLM"])
        XCTAssertNotNil(harness.library.savedFileURL(for: "liked-1"))
        XCTAssertNil(harness.library.savedFileURL(for: "pl-new"))

        // Switch to only saved playlists enabled
        harness.settings.autoDownloadLikedSongs = false
        harness.settings.autoSyncSavedPlaylists = true
        remote.requestedBrowseIds.removeAll()
        _ = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(remote.requestedBrowseIds, ["VLPL1"])
        XCTAssertNotNil(harness.library.savedFileURL(for: "pl-new"))
    }

    func testOverlappingPlaylistsReconciledTwiceEnqueueEachNewTrackOnce() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(600))
        harness.manager.download(
            [song("base-1")],
            as: DownloadTarget(id: "VLPL1", title: "Mix One", playlist: true))
        harness.manager.download(
            [song("base-2")],
            as: DownloadTarget(id: "VLPL2", title: "Mix Two", playlist: true))
        await harness.manager.waitUntilIdle()

        let initialResolves = harness.resolver.requests.count
        harness.settings.autoSyncSavedPlaylists = true

        let remote = StubSavedListRemote()
        remote.firstPage["VLPL1"] = { _ in
            SavedListPage(songs: [song("base-1"), song("shared-x"), song("only-1")])
        }
        remote.firstPage["VLPL2"] = { _ in
            SavedListPage(songs: [song("base-2"), song("shared-x"), song("only-2")])
        }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-1")

        let first = await coordinator.reconcileManual()
        XCTAssertEqual(first.enqueuedCount, 3, "shared-x, only-1, only-2 queued once across both playlists")
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(harness.resolver.requests.count - initialResolves, 3)

        let second = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(second.enqueuedCount, 0, "second reconcile queues zero duplicates")
        XCTAssertEqual(harness.resolver.requests.count - initialResolves, 3)
        XCTAssertEqual(harness.library.collectionSongs("VLPL1").map(\.videoId), ["base-1", "shared-x", "only-1"])
        XCTAssertEqual(harness.library.collectionSongs("VLPL2").map(\.videoId), ["base-2", "shared-x", "only-2"])
    }

    func testManualAndImportedFilesArePreservedWhileRemovedSyncTracksCleanUp() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(500))
        // Manually downloaded track that also happens to be liked later
        harness.manager.download([song("manual-1")])
        await harness.manager.waitUntilIdle()

        harness.settings.autoDownloadLikedSongs = true
        let remote = StubSavedListRemote()
        let likedIdsBox = LockedSongsBox([song("manual-1"), song("sync-1"), song("sync-2")])
        remote.firstPage["VLLM"] = { _ in
            SavedListPage(songs: likedIdsBox.songs)
        }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-1")
        _ = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()

        XCTAssertNotNil(harness.library.savedFileURL(for: "manual-1"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "sync-1"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "sync-2"))

        // User unlikes both manual-1 and sync-2
        likedIdsBox.replace(with: [song("sync-1")])
        let result = await coordinator.reconcileManual()
        XCTAssertEqual(result.prunedCount, 1)
        XCTAssertNotNil(harness.library.savedFileURL(for: "manual-1"), "manually saved file must be preserved")
        XCTAssertNotNil(harness.library.savedFileURL(for: "sync-1"))
        XCTAssertNil(harness.library.savedFileURL(for: "sync-2"), "unliked sync-owned track is cleaned up")
    }

    func testRecordManualTracksBeforeCoordinatorInitPreservesReclaimedSyncTrack() async throws {
        let root = try makeTemporaryDirectory()
        let harness = DownloadHarness(root: root)
        harness.serveYouTube(pattern(500))
        harness.settings.autoDownloadLikedSongs = true
        let remote = StubSavedListRemote()
        let likedBox = LockedSongsBox([song("reclaimed")])
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: likedBox.songs) }

        let first = SavedListSyncCoordinator(
            settings: harness.settings, network: harness.network, manager: harness.manager, remote: remote)
        first.setProfileKey("acct-a:p-1")
        _ = await first.reconcileManual()
        await harness.manager.waitUntilIdle()
        first.stop()
        XCTAssertNotNil(harness.library.savedFileURL(for: "reclaimed"))

        // Before coordinator is created on a later launch, a manual action marks the track as user-owned.
        SavedListSyncCoordinator.recordManualTracks(["reclaimed"], in: harness.library)
        await DownloadsPersistenceActor.shared.flush()

        let reopened = SavedListSyncCoordinator(
            settings: harness.settings, network: harness.network, manager: harness.manager, remote: remote)
        reopened.setProfileKey("acct-a:p-1")
        likedBox.replace(with: [])
        let res = await reopened.reconcileManual()
        XCTAssertEqual(res.prunedCount, 0)
        XCTAssertNotNil(harness.library.savedFileURL(for: "reclaimed"))
    }

    // MARK: - Profile isolation, Wi-Fi policy, add-on exclusions, and throttling

    func testProfileSwitchIsolatesSyncScopeAndDiscardsStaleFetch() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(500))
        harness.settings.autoDownloadLikedSongs = true
        harness.settings.autoSyncSavedPlaylists = true

        // Profile A owns playlist PL_A
        harness.manager.download(
            [song("pa-base")],
            as: DownloadTarget(id: "PL_A", title: "A List", playlist: true, profileKey: "acct-a:p-a"))
        await harness.manager.waitUntilIdle()

        let remote = StubSavedListRemote()
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: [song("a-liked")]) }
        remote.firstPage["PL_A"] = { _ in SavedListPage(songs: [song("pa-base"), song("a-pl")]) }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-a")
        _ = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()

        XCTAssertNotNil(harness.library.savedFileURL(for: "a-liked"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "a-pl"))

        // Switch to Profile B with completely different likes and no PL_A ownership
        coordinator.setProfileKey("acct-b:p-b")
        remote.requestedBrowseIds.removeAll()
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: [song("b-liked")]) }
        _ = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(remote.requestedBrowseIds, ["VLLM"], "Profile B must not reconcile Profile A's PL_A")
        XCTAssertNotNil(harness.library.savedFileURL(for: "b-liked"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "a-liked"), "Profile B must never delete Profile A's files")
        XCTAssertNotNil(harness.library.savedFileURL(for: "a-pl"))

        // Verify an in-flight Profile B fetch is discarded on switch back to A
        let gate = AsyncGate()
        remote.firstPage["VLLM"] = { _ in
            await gate.wait()
            return SavedListPage(songs: [song("stale-from-b")])
        }
        let staleTask = Task { await coordinator.reconcileManual() }
        await gate.waitUntilEntered()
        coordinator.setProfileKey("acct-a:p-a")
        await gate.open()
        _ = await staleTask.value
        await harness.manager.waitUntilIdle()
        XCTAssertNil(harness.library.savedFileURL(for: "stale-from-b"))
    }

    func testWiFiOnlyDefersSyncOnCellularAndResumesOnWiFi() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), network: .cellular)
        harness.serveYouTube(pattern(500))
        harness.settings.wifiOnlyDownloads = true
        harness.settings.autoDownloadLikedSongs = true

        let remote = StubSavedListRemote()
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: [song("wifi-track")]) }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-1")

        let deferred = await coordinator.reconcileManual()
        XCTAssertTrue(deferred.deferredForWiFi)
        XCTAssertTrue(remote.requestedBrowseIds.isEmpty, "must make zero network calls over cellular")
        XCTAssertTrue(harness.stub.requests.isEmpty)

        harness.network.send(.wifi)
        await waitUntil("wifi-track downloaded after Wi-Fi returns") {
            harness.library.savedFileURL(for: "wifi-track") != nil
        }
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(remote.requestedBrowseIds, ["VLLM"])
        coordinator.stop()
    }

    func testAddonDownloadExclusionPreventsBytesFromDeniedAddon() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.resolver.allowsDownload = { $0.origin != .addon }
        harness.resolver.answer { song, _ in
            ResolvedStream(
                url: URL(string: "https://denied-addon.test/\(song.videoId).flac")!,
                origin: .addon,
                sourceConfigId: "addon-1")
        }
        let addonRequests = LockedCounter()
        harness.stub.register(host: "denied-addon.test") { _ in
            _ = addonRequests.next()
            return .data(Data([1, 2, 3]))
        }

        harness.settings.autoDownloadLikedSongs = true
        let remote = StubSavedListRemote()
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: [song("blocked-track")]) }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote
        )
        coordinator.setProfileKey("acct-a:p-1")
        _ = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(addonRequests.value, 0)
        XCTAssertNil(harness.library.savedFileURL(for: "blocked-track"))
        if case .failed = harness.manager.active["blocked-track"] {
            // Expected refusal from DownloadManager
        } else {
            let active = String(describing: harness.manager.active["blocked-track"])
            XCTFail("Expected failed state for disallowed add-on download, got \(active)")
        }
    }

    func testForegroundThrottleTwiceDailyAndPostLikeBypass() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(400))
        harness.settings.autoDownloadLikedSongs = true

        let clock = MutableClock(Date(timeIntervalSince1970: 1_700_000_000))
        let remote = StubSavedListRemote()
        let songsBox = LockedSongsBox([song("l1")])
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: songsBox.songs) }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings,
            network: harness.network,
            manager: harness.manager,
            remote: remote,
            now: { clock.now }
        )
        coordinator.setProfileKey("acct-a:p-1")

        // Initial foreground sync runs
        let first = await coordinator.reconcileForegroundIfNeeded()
        XCTAssertEqual(first.enqueuedCount, 1)
        await harness.manager.waitUntilIdle()

        // 6 hours later (< 12h): throttled
        clock.advance(by: 6 * 3_600)
        songsBox.append(song("l2"))
        remote.requestedBrowseIds.removeAll()
        let throttled = await coordinator.reconcileForegroundIfNeeded()
        XCTAssertEqual(throttled.enqueuedCount, 0)
        XCTAssertTrue(remote.requestedBrowseIds.isEmpty)

        // Like action bypasses 12h cooldown
        let liked = await coordinator.reconcileAfterLike(status: .like)
        XCTAssertEqual(liked.enqueuedCount, 1)
        await harness.manager.waitUntilIdle()
        XCTAssertNotNil(harness.library.savedFileURL(for: "l2"))

        // Switching to Profile B allows immediate foreground sync (not blocked by A's timestamp)
        coordinator.setProfileKey("acct-b:p-2")
        remote.requestedBrowseIds.removeAll()
        let profileB = await coordinator.reconcileForegroundIfNeeded()
        XCTAssertEqual(profileB.fetchedPages, 1)

        // Switching back to A: 12h after A's last like refresh runs again
        coordinator.setProfileKey("acct-a:p-1")
        clock.advance(by: 12 * 3_600)
        songsBox.append(song("l3"))
        let after12h = await coordinator.reconcileForegroundIfNeeded()
        XCTAssertEqual(after12h.enqueuedCount, 1)
        await harness.manager.waitUntilIdle()
        XCTAssertNotNil(harness.library.savedFileURL(for: "l3"))
        coordinator.stop()
    }

    func testCoalescingNonForcedForegroundDuringActiveSingleScopeReconcilesDuePlaylists() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(500))
        harness.settings.autoDownloadLikedSongs = true
        harness.settings.autoSyncSavedPlaylists = true
        harness.manager.download(
            [song("pl-old")],
            as: DownloadTarget(id: "PL_1", title: "Saved PL", playlist: true, profileKey: "acct-a:p-1"))
        await harness.manager.waitUntilIdle()

        let gate = AsyncGate()
        let remote = StubSavedListRemote()
        remote.firstPage["VLLM"] = { _ in
            await gate.wait()
            return SavedListPage(songs: [song("liked-1")])
        }
        remote.firstPage["PL_1"] = { _ in
            SavedListPage(songs: [song("pl-old"), song("pl-new")])
        }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings, network: harness.network, manager: harness.manager, remote: remote)
        coordinator.setProfileKey("acct-a:p-1")

        let likeTask = Task { await coordinator.reconcileAfterLike(status: .like) }
        await gate.waitUntilEntered()

        let foregroundTask = Task { await coordinator.reconcileForegroundIfNeeded() }
        await Task.yield()
        await Task.yield()
        await gate.open()

        _ = await likeTask.value
        let fgResult = await foregroundTask.value
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(remote.requestedBrowseIds, ["VLLM", "PL_1"])
        XCTAssertEqual(fgResult.enqueuedCount, 1)
        XCTAssertTrue(fgResult.incompleteLists.isEmpty)
        XCTAssertNotNil(harness.library.savedFileURL(for: "liked-1"))
        XCTAssertNotNil(harness.library.savedFileURL(for: "pl-new"))
        coordinator.stop()
    }

    func testCoalescingNonForcedForegroundDuringPlaylistOnlySyncReconcilesDueLikes() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(500))
        harness.settings.autoDownloadLikedSongs = true
        harness.settings.autoSyncSavedPlaylists = true
        harness.manager.download(
            [song("pl-old")],
            as: DownloadTarget(id: "PL_1", title: "Saved PL", playlist: true, profileKey: "acct-a:p-1"))
        await harness.manager.waitUntilIdle()

        let gate = AsyncGate()
        let remote = StubSavedListRemote()
        remote.firstPage["PL_1"] = { _ in
            await gate.wait()
            return SavedListPage(songs: [song("pl-old"), song("pl-new")])
        }
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: [song("liked-1"), song("liked-2")]) }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings, network: harness.network, manager: harness.manager, remote: remote)
        coordinator.setProfileKey("acct-a:p-1")

        let playlistOnly = Task {
            await coordinator.handleOptInChanged(likedSongs: false, savedPlaylists: true)
        }
        await gate.waitUntilEntered()

        let fgTask = Task { await coordinator.reconcileForegroundIfNeeded() }
        await Task.yield()
        await Task.yield()
        await gate.open()

        _ = await playlistOnly.value
        let fgResult = await fgTask.value
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(remote.requestedBrowseIds, ["PL_1", "VLLM"])
        XCTAssertEqual(fgResult.enqueuedCount, 2)
        XCTAssertNotNil(harness.library.savedFileURL(for: "liked-2"))
        coordinator.stop()
    }

    func testCoalescedBackgroundReportsFailureWhenDueFollowUpPlaylistFails() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(500))
        harness.settings.autoDownloadLikedSongs = true
        harness.settings.autoSyncSavedPlaylists = true
        harness.manager.download(
            [song("pl-old")],
            as: DownloadTarget(id: "PL_FAIL", title: "Failing PL", playlist: true, profileKey: "acct-a:p-1"))
        await harness.manager.waitUntilIdle()

        let gate = AsyncGate()
        let remote = StubSavedListRemote()
        remote.firstPage["VLLM"] = { _ in
            await gate.wait()
            return SavedListPage(songs: [song("liked-bg")])
        }
        remote.firstPage["PL_FAIL"] = { _ in
            throw DownloadError("playlist offline")
        }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings, network: harness.network, manager: harness.manager, remote: remote)
        coordinator.setProfileKey("acct-a:p-1")

        let likedOptIn = Task { await coordinator.handleOptInChanged(likedSongs: true, savedPlaylists: false) }
        await gate.waitUntilEntered()

        let backgroundTask = Task { await coordinator.reconcileBackground() }
        await Task.yield()
        await Task.yield()
        await gate.open()

        _ = await likedOptIn.value
        let bgSuccess = await backgroundTask.value

        XCTAssertEqual(remote.requestedBrowseIds, ["VLLM", "PL_FAIL"])
        XCTAssertFalse(bgSuccess, "background refresh must run due playlists and report failure")
        coordinator.stop()
    }

    func testEmptyLikedSongsOnSecondProfileCompletesCleanlyWhenFirstProfileHasLikedSongs() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(500))
        harness.settings.autoDownloadLikedSongs = true

        // Profile A downloaded VLLM explicitly, populating library.collections["VLLM"] for acct-a:p-a.
        harness.manager.download(
            [song("a-liked")],
            as: DownloadTarget(id: "VLLM", title: "Liked Music", playlist: true, profileKey: "acct-a:p-a"))
        await harness.manager.waitUntilIdle()

        let remote = StubSavedListRemote()
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: [song("a-liked")]) }

        let coordinator = SavedListSyncCoordinator(
            settings: harness.settings, network: harness.network, manager: harness.manager, remote: remote)
        coordinator.setProfileKey("acct-a:p-a")

        let profileA = await coordinator.reconcileManual()
        await harness.manager.waitUntilIdle()
        XCTAssertTrue(profileA.incompleteLists.isEmpty)
        XCTAssertEqual(harness.library.collections["VLLM"]?.profileKey, "acct-a:p-a")
        XCTAssertEqual(harness.library.collections["VLLM"]?.videoIds, ["a-liked"])

        // Switch to Profile B which has 0 liked songs on remote: empty VLLM must complete cleanly.
        coordinator.setProfileKey("acct-b:p-b")
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: []) }

        let profileB = await coordinator.reconcileManual()
        XCTAssertTrue(
            profileB.incompleteLists.isEmpty,
            "second profile with 0 liked songs must treat empty VLLM as complete"
        )
        let bgSuccess = await coordinator.reconcileBackground()
        XCTAssertTrue(bgSuccess)
        XCTAssertEqual(harness.library.collections["VLLM"]?.videoIds, ["a-liked"])
        XCTAssertNotNil(harness.library.savedFileURL(for: "a-liked"))
        coordinator.stop()
    }
}

private final class StubSavedListRemote: SavedListRemoteProviding, @unchecked Sendable {
    private let lock = NSLock()
    var firstPage: [String: @Sendable (String) async throws -> SavedListPage] = [:]
    var continuations: [String: @Sendable (String) async throws -> SavedListPage] = [:]
    var requestedBrowseIds: [String] {
        get { lock.withLock { _requestedBrowseIds } }
        set { lock.withLock { _requestedBrowseIds = newValue } }
    }
    var continuationRequests: [String] {
        lock.withLock { _continuationRequests }
    }
    private var _requestedBrowseIds: [String] = []
    private var _continuationRequests: [String] = []

    func fetchFirstPage(browseId: String) async throws -> SavedListPage {
        let handler = lock.withLock {
            _requestedBrowseIds.append(browseId)
            return firstPage[browseId]
        }
        guard let handler else { throw DownloadError("Missing stub for \(browseId)") }
        return try await handler(browseId)
    }

    func fetchContinuation(token: String) async throws -> SavedListPage {
        let handler = lock.withLock {
            _continuationRequests.append(token)
            return continuations[token]
        }
        guard let handler else { throw DownloadError("Missing stub continuation \(token)") }
        return try await handler(token)
    }
}

private final class LockedSongsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Song]
    init(_ initial: [Song]) { items = initial }
    var songs: [Song] { lock.withLock { items } }
    func append(_ song: Song) { lock.withLock { items.append(song) } }
    func replace(with newItems: [Song]) { lock.withLock { items = newItems } }
}

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ initial: Date) { value = initial }

    var now: Date { lock.withLock { value } }

    func advance(by seconds: TimeInterval) {
        lock.withLock { value = value.addingTimeInterval(seconds) }
    }
}

private actor AsyncGate {
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var entered = false
    private var openContinuation: CheckedContinuation<Void, Never>?
    private var isOpen = false

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredContinuation = $0 }
    }

    func wait() async {
        entered = true
        enteredContinuation?.resume()
        enteredContinuation = nil
        if isOpen { return }
        await withCheckedContinuation { openContinuation = $0 }
    }

    func open() {
        isOpen = true
        openContinuation?.resume()
        openContinuation = nil
    }
}

extension SavedListSyncTests {
    func testManualAliasProtectsFileWhenLikeRemoved() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(500))
        harness.settings.autoDownloadLikedSongs = true
        let remote = StubSavedListRemote()
        let liked = LockedSongsBox([song("shared"), song("keep")])
        remote.firstPage["VLLM"] = { _ in SavedListPage(songs: liked.songs) }
        let sync = SavedListSyncCoordinator(
            settings: harness.settings, network: harness.network, manager: harness.manager, remote: remote)
        sync.setProfileKey("profile")
        _ = await sync.reconcileManual()
        await harness.manager.waitUntilIdle()
        let file = try XCTUnwrap(harness.library.savedFileURL(for: "shared"))
        harness.library.remember(asked: song("alias"), fetched: song("shared"), file: file)
        sync.markManualTracks(["alias"])
        liked.replace(with: [song("keep")])
        let result = await sync.reconcileManual()
        XCTAssertEqual(result.prunedCount, 0)
        XCTAssertEqual(harness.library.savedFileURL(for: "alias"), file)
    }
}
