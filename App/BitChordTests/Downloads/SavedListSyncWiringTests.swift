import BitChordCore
import Downloads
import Foundation
import InnerTube
import SwiftUI
import UIKit
import XCTest

@testable import BitChord

@MainActor
final class SavedListSyncWiringTests: XCTestCase {
    private let likeAnswer =
        #"{"responseContext":{},"actions":[]}"#

    func testAppDelegateLaunchAndSchedulerRespectUnitTestHost() {
        let dir = makeTempDir()
        let app = makeSyncModel(directory: dir, remote: StubWiringSyncRemote())
        XCTAssertTrue(RootView.isUnitTestHost)
        XCTAssertEqual(SavedListRefreshScheduler.taskIdentifier, "com.music.bitchord.saved-list-sync")
        XCTAssertTrue(SavedListRefreshScheduler.isPermittedInBundle)
        XCTAssertTrue(AppDelegate().application(UIApplication.shared, didFinishLaunchingWithOptions: nil))
        SavedListRefreshScheduler.registerIfNeeded()
        app.settings.autoDownloadLikedSongs = true
        SavedListRefreshScheduler.scheduleIfNeeded(for: app)
        app.scenePhaseChanged(.background)
    }

    func testForegroundActivationThrottlePostLikeBypassAndProfileIsolation() async throws {
        let dir = makeTempDir()
        let answer = likeAnswer
        let http = HTTPRecordingStub { request in
            request.path.hasPrefix("/youtubei/v1/like/")
                ? .json(answer)
                : .json("{}")
        }
        let clock = WiringClock(Date(timeIntervalSince1970: 1_700_000_000))
        let remote = StubWiringSyncRemote()
        let store = YouTubeAuthStore(credentials: InMemoryCredentialStore())
        let sessions = makeAccountTestSessions()
        store.replaceSessions(sessions)
        store.select(accountId: sessions[0].accountId, profileId: sessions[0].activeProfileId)

        let settings = makeAccountTestSettings()
        settings.autoDownloadLikedSongs = true
        let client = InnerTubeClient(session: http.session, retryBaseDelay: .milliseconds(1))
        let app = makeSyncModel(
            directory: dir,
            settings: settings,
            innerTube: client,
            authStore: store,
            now: { clock.now },
            remote: remote
        )
        await app.ensureListenerRestored()

        app.scenePhaseChanged(.active)
        await waitUntil("initial foreground sync runs") { remote.browseIds.count == 1 }
        XCTAssertEqual(remote.browseIds, ["VLLM"])

        app.scenePhaseChanged(.active)
        let secondForeground = await app.savedListSync.reconcileForegroundIfNeeded()
        XCTAssertEqual(secondForeground.fetchedPages, 0)
        XCTAssertEqual(remote.browseIds.count, 1)

        try await app.player.rate?("likedSong01", .like)
        XCTAssertEqual(remote.browseIds.count, 2)

        clock.now = clock.now.addingTimeInterval(12 * 3_600 + 1)
        app.scenePhaseChanged(.active)
        await waitUntil("12h-elapsed foreground sync runs") { remote.browseIds.count == 3 }

        let secondProfile = try XCTUnwrap(sessions[1].activeProfileId)
        await app.accounts.selectProfile(accountId: sessions[1].accountId, profileId: secondProfile)
        app.scenePhaseChanged(.active)
        await waitUntil("switched profile syncs without inheriting previous profile timestamp") {
            remote.browseIds.count == 4
        }
    }

    func testDownloadsServiceRefreshSavedListsForcesSync() async {
        let dir = makeTempDir()
        let clock = WiringClock(Date(timeIntervalSince1970: 1_700_000_000))
        let remote = StubWiringSyncRemote()
        let store = YouTubeAuthStore(credentials: InMemoryCredentialStore())
        let sessions = makeAccountTestSessions()
        store.replaceSessions(sessions)
        store.select(accountId: sessions[0].accountId, profileId: sessions[0].activeProfileId)

        let settings = makeAccountTestSettings()
        settings.autoDownloadLikedSongs = true
        let app = makeSyncModel(
            directory: dir,
            settings: settings,
            innerTube: InnerTubeClient(session: makeAccountOfflineSession()),
            authStore: store,
            now: { clock.now },
            remote: remote
        )
        await app.ensureListenerRestored()

        _ = await app.savedListSync.reconcileForegroundIfNeeded()
        XCTAssertEqual(remote.browseIds, ["VLLM"])

        let service = LiveDownloadsService(model: app)
        await service.refreshSavedLists()
        XCTAssertFalse(service.isSyncingLists)
        XCTAssertEqual(remote.browseIds, ["VLLM", "VLLM"])
    }

    private func makeSyncModel(
        directory: URL,
        settings: AppSettings? = nil,
        innerTube: InnerTubeClient? = nil,
        authStore: YouTubeAuthStore = YouTubeAuthStore(credentials: InMemoryCredentialStore()),
        now: @escaping @Sendable () -> Date = { Date() },
        remote: StubWiringSyncRemote
    ) -> AppModel {
        var launch = AppLaunchOptions()
        launch.restoresQueue = false
        launch.integratesWithSystem = false
        launch.isUITest = true
        let downloadDir = directory.appendingPathComponent("downloads", isDirectory: true)
        let model = AppModel(
            settings: settings ?? makeAccountTestSettings(),
            likeState: LikeState(),
            searchHistory: SearchHistory(
                defaults: UserDefaults(suiteName: "bitchord.sync.wiring.\(UUID().uuidString)")!),
            network: FakeNetworkStatusProvider(.wifi),
            innerTube: innerTube ?? InnerTubeClient(session: makeAccountOfflineSession()),
            audioCache: nil,
            launch: launch,
            authStore: authStore,
            playbackDirectory: directory,
            downloadLibrary: DownloadLibrary(store: DownloadStore(root: downloadDir)),
            now: now,
            syncRemote: remote
        )
        let engine = model.engine
        addTeardownBlock { @MainActor in
            engine.shutdown()
            model.downloads.cancelAll()
        }
        return model
    }

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitchord-sync-wiring-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }
}

private final class StubWiringSyncRemote: SavedListRemoteProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var requested: [String] = []

    var browseIds: [String] { lock.withLock { requested } }

    func fetchFirstPage(browseId: String) async throws -> SavedListPage {
        lock.withLock { requested.append(browseId) }
        return SavedListPage(songs: [])
    }

    func fetchContinuation(token: String) async throws -> SavedListPage {
        SavedListPage(songs: [])
    }
}

private final class WiringClock: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Date

    init(_ date: Date) { stored = date }

    var now: Date {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
