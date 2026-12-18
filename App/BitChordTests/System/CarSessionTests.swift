import BitChordCore
import CarPlay
import InnerTube
import Intents
import PlaybackPolicy
import PlaybackQueue
import XCTest

@testable import BitChord

@MainActor
private final class SessionCarSource: CarLibrarySource {
    var signedIn = true
    var accountKey: String? = "account:a"
    var recentSongs: [Song] = []
    var quickPickSongs: [Song] = []
    var homeFeedSongs: [Song] = []
    var liked: [Song] = []
    var playlists: [ShelfItem] = []
    var pages: [String: [Song]] = [:]
    var results: [SearchResult] = []
    var downloads: [Song] = []
    var local: [Song] = []

    var holdRecents = false
    var holdPlaylists = false
    var holdPages = false
    var holdSearch = false

    private(set) var calls: [String] = []
    private(set) var pendingRecents: [CheckedContinuation<[Song], Never>] = []
    private(set) var pendingPlaylists: [CheckedContinuation<[ShelfItem], Never>] = []
    private(set) var pendingPages: [CheckedContinuation<[Song], Never>] = []
    private(set) var pendingSearch: [CheckedContinuation<[SearchResult], Never>] = []

    func isSignedIn() async -> Bool { signedIn }

    func recents() async throws -> [Song] {
        calls.append("recents")
        if holdRecents {
            return await withCheckedContinuation { pendingRecents.append($0) }
        }
        return recentSongs
    }

    func quickPicks(excluding: Set<String>) async throws -> [Song] {
        calls.append("quickPicks")
        return quickPickSongs.filter { !excluding.contains($0.videoId) }
    }

    func homeSongs() async -> [Song] {
        calls.append("home")
        return homeFeedSongs
    }

    func likedSongs() async throws -> [Song] {
        calls.append("liked")
        return liked
    }

    func libraryPlaylists() async throws -> [ShelfItem] {
        calls.append("playlists")
        if holdPlaylists {
            return await withCheckedContinuation { pendingPlaylists.append($0) }
        }
        return playlists
    }

    func songs(browseId: String) async throws -> [Song] {
        calls.append("page:\(browseId)")
        if holdPages {
            return await withCheckedContinuation { pendingPages.append($0) }
        }
        return pages[browseId] ?? []
    }

    func search(_ query: String) async throws -> [SearchResult] {
        calls.append("search:\(query)")
        if holdSearch {
            return await withCheckedContinuation { pendingSearch.append($0) }
        }
        return results
    }

    func downloadedSongs() -> [Song] { downloads }
    func localSongs() -> [Song] { local }

    func resumePendingRecents(with songs: [Song]) {
        let waiting = pendingRecents
        pendingRecents = []
        for continuation in waiting { continuation.resume(returning: songs) }
    }

    func resumePendingPlaylists(with items: [ShelfItem]) {
        let waiting = pendingPlaylists
        pendingPlaylists = []
        for continuation in waiting { continuation.resume(returning: items) }
    }

    func resumePendingPages(with songs: [Song]) {
        let waiting = pendingPages
        pendingPages = []
        for continuation in waiting { continuation.resume(returning: songs) }
    }

    func resumePendingSearch(with items: [SearchResult]) {
        let waiting = pendingSearch
        pendingSearch = []
        for continuation in waiting { continuation.resume(returning: items) }
    }

    func drainPending() {
        resumePendingRecents(with: [])
        resumePendingPlaylists(with: [])
        resumePendingPages(with: [])
        resumePendingSearch(with: [])
    }
}

private final class GatedBrowseStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var held: [(protocol: GatedBrowseStub, url: URL)] = []
    nonisolated(unsafe) private static var holdBrowse = false
    nonisolated(unsafe) private static var holdBrowseIds: Set<String>?
    nonisolated(unsafe) private static var immediateBrowseData = Data("{}".utf8)
    nonisolated(unsafe) private static var recordedBrowseIds: [String] = []

    static func reset(
        holdBrowse: Bool = false,
        holdBrowseIds: Set<String>? = nil,
        immediateBrowseData: Data = Data("{}".utf8)
    ) {
        lock.withLock {
            held = []
            Self.holdBrowse = holdBrowse
            Self.holdBrowseIds = holdBrowseIds
            Self.immediateBrowseData = immediateBrowseData
            Self.recordedBrowseIds = []
        }
    }

    static func setHoldBrowse(_ hold: Bool, browseIds: Set<String>? = nil) {
        lock.withLock {
            holdBrowse = hold
            holdBrowseIds = browseIds
        }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GatedBrowseStub.self]
        return URLSession(configuration: configuration)
    }

    static var heldCount: Int { lock.withLock { held.count } }
    static var seenBrowseIds: [String] { lock.withLock { recordedBrowseIds } }

    static func releaseAll(with data: Data, status: Int = 200) {
        let pending = lock.withLock {
            let items = held
            held = []
            return items
        }
        for entry in pending {
            deliver(entry.protocol, url: entry.url, data: data, status: status)
        }
    }

    private static func bodyData(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private static func deliver(_ instance: GatedBrowseStub, url: URL, data: Data, status: Int) {
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"])!
        instance.client?.urlProtocol(instance, didReceive: response, cacheStoragePolicy: .notAllowed)
        instance.client?.urlProtocol(instance, didLoad: data)
        instance.client?.urlProtocolDidFinishLoading(instance)
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(string: "https://music.youtube.com")!
        if url.path.hasSuffix("/youtubei/v1/browse") {
            let body = Self.bodyData(of: request)
            let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let browseId = json?["browseId"] as? String
            let immediate: Data? = Self.lock.withLock {
                if let browseId { Self.recordedBrowseIds.append(browseId) }
                let shouldHold =
                    Self.holdBrowse
                    && (Self.holdBrowseIds == nil || browseId.map { Self.holdBrowseIds?.contains($0) == true } ?? false)
                if shouldHold {
                    Self.held.append((self, url))
                    return nil
                }
                return Self.immediateBrowseData
            }
            if let immediate {
                Self.deliver(self, url: url, data: immediate, status: 200)
            }
            return
        }
        Self.deliver(self, url: url, data: Data("{}".utf8), status: 404)
    }

    override func stopLoading() {}
}

private func makeSong(_ id: String, title: String? = nil) -> Song {
    Song(videoId: id, title: title ?? "Song \(id)", artist: "Artist \(id)")
}

@MainActor
private func itemTexts(in template: CPListTemplate) -> [String] {
    template.sections.flatMap(\.items).compactMap { ($0 as? CPListItem)?.text }
}

/// Phase 20 T06: CarPlay session lifecycle, constrained More overflow, account-switch invalidation,
/// detach cancellation, route continuity of Now Playing buttons, and in-car voice search reuse.
@MainActor
final class CarSessionTests: XCTestCase {
    func testAccountSwitchInMore() async throws {
        let harness = PlayerHarness(test: self)
        let source = SessionCarSource()
        addTeardownBlock { @MainActor in source.drainPending() }

        source.accountKey = "account:a"
        source.signedIn = true
        source.recentSongs = [makeSong("A_recent")]
        source.quickPickSongs = [makeSong("A_quick")]
        source.liked = [makeSong("A_liked")]
        source.playlists = [
            ShelfItem(title: "Account A Mix", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil, browseId: "VLPL_A")
        ]
        source.pages = ["VLPL_A": [makeSong("A_pl_song")]]
        source.downloads = [makeSong("offline_dl")]
        source.local = [makeSong("offline_local")]
        source.holdRecents = true

        let library = CarLibrary(source: source)
        let coordinator = CarPlayCoordinator(
            library: library, player: harness.player, isPinnedToOriginal: { _ in false })
        addTeardownBlock { @MainActor in coordinator.disconnect() }

        let root = coordinator.makeRootTemplate(maximumTabCount: 3)
        let tabs = root.templates.compactMap { $0 as? CPListTemplate }
        XCTAssertEqual(tabs.map(\.tabTitle), [tr(.autoQuickPicks), tr(.autoRecents), tr(.more)])

        let quickPicksTab = tabs[0]
        let recentsTab = tabs[1]
        let moreTab = tabs[2]

        await waitUntil("More lists overflow + offline folders") { moreTab.sections.first?.items.count == 4 }
        XCTAssertEqual(
            itemTexts(in: moreTab),
            [tr(.playlists), tr(.autoLiked), tr(.downloads), tr(.localMusic)])

        await waitUntil("Account A recents load suspended in flight") { !source.pendingRecents.isEmpty }
        XCTAssertTrue(itemTexts(in: recentsTab).isEmpty)

        let likedTemplate = coordinator.makeList(for: CarNodeID.liked, title: tr(.autoLiked))
        let playlistsTemplate = coordinator.makeList(for: CarNodeID.playlists, title: tr(.playlists))
        let nestedPlaylistTemplate = coordinator.makeList(for: "playlist:PL_A", title: "Account A Mix")
        let downloadsTemplate = coordinator.makeList(for: CarNodeID.downloads, title: tr(.downloads))
        let localTemplate = coordinator.makeList(for: CarNodeID.localMusic, title: tr(.localMusic))

        await waitUntil("Account A lists loaded") {
            itemTexts(in: likedTemplate) == ["Song A_liked"]
                && itemTexts(in: playlistsTemplate) == ["Account A Mix"]
                && itemTexts(in: nestedPlaylistTemplate) == ["Song A_pl_song"]
                && itemTexts(in: downloadsTemplate) == ["Song offline_dl"]
                && itemTexts(in: localTemplate) == ["Song offline_local"]
        }

        // Switch to Account B while Account A's recents request is still in flight.
        source.accountKey = "account:b"
        source.holdRecents = false
        source.recentSongs = [makeSong("B_recent")]
        source.quickPickSongs = [makeSong("B_quick")]
        source.liked = [makeSong("B_liked")]
        source.playlists = [
            ShelfItem(title: "Account B Mix", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil, browseId: "VLPL_B")
        ]
        coordinator.handleAccountChange()

        XCTAssertTrue(itemTexts(in: nestedPlaylistTemplate).isEmpty, "nested account list must clear on switch")

        // Late Account A response arrives after switch.
        source.resumePendingRecents(with: [makeSong("A_recent")])

        await waitUntil("Account B templates reload") {
            itemTexts(in: likedTemplate) == ["Song B_liked"]
                && itemTexts(in: playlistsTemplate) == ["Account B Mix"]
                && itemTexts(in: recentsTab) == ["Song B_recent"]
                && itemTexts(in: quickPicksTab) == ["Song B_quick"]
        }
        await settleAsyncTasks()

        let accountATitles = ["Song A_liked", "Song A_recent", "Song A_quick", "Song A_pl_song", "Account A Mix"]
        for template in [likedTemplate, playlistsTemplate, recentsTab, quickPicksTab, nestedPlaylistTemplate] {
            let texts = itemTexts(in: template)
            for forbidden in accountATitles {
                XCTAssertFalse(texts.contains(forbidden), "obsolete Account A row '\(forbidden)' in \(texts)")
            }
        }
        XCTAssertNil(library.song(for: "A_recent"))
        XCTAssertNil(library.song(for: "A_liked"))
        XCTAssertNil(library.song(for: "A_pl_song"))
        XCTAssertEqual(
            itemTexts(in: moreTab),
            [tr(.playlists), tr(.autoLiked), tr(.downloads), tr(.localMusic)])
        XCTAssertEqual(itemTexts(in: downloadsTemplate), ["Song offline_dl"])
        XCTAssertEqual(itemTexts(in: localTemplate), ["Song offline_local"])

        // Sign out: account folders show loginRequired; Downloads and Local remain browsable.
        source.signedIn = false
        source.accountKey = nil
        source.recentSongs = []
        source.quickPickSongs = []
        source.liked = []
        source.playlists = []
        coordinator.handleAccountChange()

        await waitUntil("signed-out prompts and offline browsing") {
            itemTexts(in: likedTemplate) == [tr(.autoLoginTitle)]
                && itemTexts(in: playlistsTemplate) == [tr(.autoLoginTitle)]
                && !itemTexts(in: recentsTab).contains("Song B_recent")
                && !itemTexts(in: quickPicksTab).contains("Song B_quick")
        }
        let likedPrompt = try XCTUnwrap(likedTemplate.sections.first?.items.first as? CPListItem)
        let playlistsPrompt = try XCTUnwrap(playlistsTemplate.sections.first?.items.first as? CPListItem)
        XCTAssertFalse(likedPrompt.isEnabled)
        XCTAssertFalse(playlistsPrompt.isEnabled)
        XCTAssertNil(library.song(for: "B_liked"))
        XCTAssertNil(library.song(for: "B_recent"))
        XCTAssertNil(library.song(for: "B_quick"))
        XCTAssertEqual(
            itemTexts(in: moreTab),
            [tr(.playlists), tr(.autoLiked), tr(.downloads), tr(.localMusic)])
        XCTAssertEqual(itemTexts(in: downloadsTemplate), ["Song offline_dl"])
        XCTAssertEqual(itemTexts(in: localTemplate), ["Song offline_local"])
        let signedOutDownloads = await library.children(of: CarNodeID.downloads)
        let signedOutLocal = await library.children(of: CarNodeID.localMusic)
        XCTAssertEqual(signedOutDownloads.map(\.id), ["offline_dl"])
        XCTAssertEqual(signedOutLocal.map(\.id), ["offline_local"])
    }

    func testDisconnectCancelsStaleRequestsAndReconnectRebuildsCleanly() async throws {
        let harness = PlayerHarness(test: self)
        let source = SessionCarSource()
        addTeardownBlock { @MainActor in source.drainPending() }

        var clock = Date(timeIntervalSince1970: 1_000)
        let library = CarLibrary(source: source, now: { clock })
        let coordinator = CarPlayCoordinator(
            library: library, player: harness.player, isPinnedToOriginal: { _ in false })
        addTeardownBlock { @MainActor in coordinator.disconnect() }

        source.recentSongs = [makeSong("r_old")]
        let constrainedRoot = coordinator.makeRootTemplate(maximumTabCount: 3)
        let constrainedTabs = constrainedRoot.templates.compactMap { $0 as? CPListTemplate }
        let recentsTemplate = constrainedTabs[1]
        let constrainedMore = constrainedTabs[2]
        await waitUntil("initial constrained tabs loaded") {
            itemTexts(in: recentsTemplate) == ["Song r_old"]
                && constrainedMore.sections.first?.items.count == 4
        }

        // Advance past TTL to trigger refreshInBackground, and hold playlists + recents in flight.
        clock.addTimeInterval(CarLibrary.recentsTTL + 1)
        source.holdRecents = true
        source.holdPlaylists = true

        coordinator.refresh(recentsTemplate)
        let playlistsTemplate = coordinator.makeList(for: CarNodeID.playlists, title: tr(.playlists))

        await waitUntil("both delayed folder load and background refresh in flight") {
            source.pendingRecents.count == 1
                && source.pendingPlaylists.count == 1
                && !library.backgroundRefreshTasks.isEmpty
        }

        coordinator.disconnect()
        XCTAssertTrue(library.backgroundRefreshTasks.isEmpty)
        XCTAssertTrue(library.refreshing.isEmpty)

        // Finish stale continuations after disconnect.
        source.resumePendingRecents(with: [makeSong("r_late")])
        source.resumePendingPlaylists(with: [
            ShelfItem(title: "Late PL", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil, browseId: "VLPL_LATE")
        ])
        await settleAsyncTasks()

        XCTAssertTrue(itemTexts(in: playlistsTemplate).isEmpty, "detached folder template must remain untouched")
        XCTAssertEqual(itemTexts(in: recentsTemplate), ["Song r_old"], "detached recents must not refresh")
        XCTAssertNil(library.song(for: "r_late"))
        XCTAssertNil(library.playlistsCache)

        // Reconnect with full 5-tab capacity and fresh data across all 6 folders.
        source.holdRecents = false
        source.holdPlaylists = false
        source.recentSongs = [makeSong("r_fresh")]
        source.quickPickSongs = [makeSong("qp_fresh")]
        source.playlists = [
            ShelfItem(title: "Fresh PL", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil, browseId: "VLPL_FRESH")
        ]
        source.liked = [makeSong("liked_fresh")]
        source.downloads = [makeSong("dl_fresh")]
        source.local = [makeSong("local_fresh")]

        clock.addTimeInterval(CarLibrary.recentsTTL + 1)
        let reconnectedRoot = coordinator.makeRootTemplate(maximumTabCount: 5)
        let tabs = reconnectedRoot.templates.compactMap { $0 as? CPListTemplate }
        XCTAssertEqual(
            tabs.map(\.tabTitle),
            [tr(.autoQuickPicks), tr(.autoRecents), tr(.playlists), tr(.autoLiked), tr(.more)])

        await waitUntil("all reconnected tabs load cleanly") {
            itemTexts(in: tabs[0]) == ["Song qp_fresh"]
                && itemTexts(in: tabs[1]) == ["Song r_fresh"]
                && itemTexts(in: tabs[2]) == ["Fresh PL"]
                && itemTexts(in: tabs[3]) == ["Song liked_fresh"]
                && itemTexts(in: tabs[4]) == [tr(.downloads), tr(.localMusic)]
        }

        let downloadsTemplate = coordinator.makeList(for: CarNodeID.downloads, title: tr(.downloads))
        let localTemplate = coordinator.makeList(for: CarNodeID.localMusic, title: tr(.localMusic))
        await waitUntil("offline folders load on reconnect") {
            itemTexts(in: downloadsTemplate) == ["Song dl_fresh"]
                && itemTexts(in: localTemplate) == ["Song local_fresh"]
        }

        // Folder item handler must invoke completion even when interfaceController is nil.
        let moreFolderRow = try XCTUnwrap(tabs[4].sections.first?.items.first as? CPListItem)
        var handlerCompleted = false
        moreFolderRow.handler?(moreFolderRow) { handlerCompleted = true }
        await waitUntil("folder handler completes without interfaceController") { handlerCompleted }
    }

    func testNowPlayingButtonsPreserveControlStateAcrossRouteChanges() async throws {
        addTeardownBlock { @MainActor in
            AudioOutputStatus.shared.reset()
        }
        try await OriginalVersion.$current.withValue(OriginalVersion(defaults: nil)) {
            let harness = PlayerHarness(test: self)
            let coordinator = CarPlayCoordinator(
                library: CarLibrary(source: SessionCarSource()), player: harness.player)
            addTeardownBlock { @MainActor in coordinator.disconnect() }
            coordinator.startObserving()

            // 1. Empty state.
            XCTAssertEqual(coordinator.nowPlayingButtons(), [.favorite(liked: false), .shuffle(enabled: false)])
            await waitUntil("empty Now Playing buttons applied") {
                CPNowPlayingTemplate.shared.nowPlayingButtons.count == 2
            }

            // 2. Unpinned YouTube track with CarPlay -> Bluetooth -> .outputDeviceUnavailable -> Speaker -> CarPlay.
            let ytSong = try harness.song("ytCarNowPlay1", seconds: 8)
            AudioOutputStatus.shared.publishRoute(
                ports: [AudioRouting.Port(type: .carAudio, name: "CarPlay", uid: "car-1")],
                hardwareSampleRateHz: 48_000, outputChannels: 2)

            harness.player.play([ytSong], startAt: 0)
            await waitUntil("YouTube track playing") {
                harness.engine.isPlaying && harness.player.currentSong?.videoId == ytSong.videoId
            }
            _ = harness.player.toggleLike()
            harness.player.toggleShuffle()

            let expectedUnpinned: [CarNowPlayingButton] = [
                .favorite(liked: true), .shuffle(enabled: true), .radio, .revert
            ]
            XCTAssertEqual(coordinator.nowPlayingButtons(), expectedUnpinned)
            await waitUntil("Now Playing shows 4 buttons") {
                CPNowPlayingTemplate.shared.nowPlayingButtons.count == 4
            }

            AudioOutputStatus.shared.publishRoute(
                ports: [AudioRouting.Port(type: .bluetoothA2DP, name: "Car BT", uid: "bt-1")],
                hardwareSampleRateHz: 44_100, outputChannels: 2)
            XCTAssertEqual(AudioOutputStatus.shared.current.routeKind, .bluetooth)
            XCTAssertEqual(coordinator.nowPlayingButtons(), expectedUnpinned)

            harness.engine.handleAudioSessionEvent(.outputDeviceUnavailable)
            AudioOutputStatus.shared.publishRoute(
                ports: [AudioRouting.Port(type: .builtInSpeaker, name: "Speaker", uid: "spk-1")],
                hardwareSampleRateHz: 48_000, outputChannels: 2)
            XCTAssertEqual(AudioOutputStatus.shared.current.routeKind, .phone)
            XCTAssertEqual(coordinator.nowPlayingButtons(), expectedUnpinned)

            AudioOutputStatus.shared.publishRoute(
                ports: [AudioRouting.Port(type: .carAudio, name: "CarPlay", uid: "car-2")],
                hardwareSampleRateHz: 48_000, outputChannels: 2)
            XCTAssertEqual(AudioOutputStatus.shared.current.routeKind, .car)
            XCTAssertEqual(coordinator.nowPlayingButtons(), expectedUnpinned)
            XCTAssertEqual(CPNowPlayingTemplate.shared.nowPlayingButtons.count, 4)

            // 3. Pinned YouTube track omits Revert across route switches.
            OriginalVersion.shared.pin(ytSong.videoId)
            let expectedPinned: [CarNowPlayingButton] = [.favorite(liked: true), .shuffle(enabled: true), .radio]
            XCTAssertEqual(coordinator.nowPlayingButtons(), expectedPinned)
            await waitUntil("pinned drops Revert button") {
                CPNowPlayingTemplate.shared.nowPlayingButtons.count == 3
            }
            AudioOutputStatus.shared.publishRoute(
                ports: [AudioRouting.Port(type: .builtInSpeaker, name: "Speaker", uid: "spk-2")],
                hardwareSampleRateHz: 48_000, outputChannels: 2)
            AudioOutputStatus.shared.publishRoute(
                ports: [AudioRouting.Port(type: .carAudio, name: "CarPlay", uid: "car-3")],
                hardwareSampleRateHz: 48_000, outputChannels: 2)
            XCTAssertEqual(coordinator.nowPlayingButtons(), expectedPinned)

            // 4. Local file omits Radio and Revert across route switches.
            let localURL = try TestAudio.tone(seconds: 8, in: harness.directory, name: "car-local")
            let localId = localURL.absoluteString
            let localSong = Song(videoId: localId, title: "Local", artist: "Artist", localUri: localId)
            harness.resolver.serve(localId, from: localURL)
            harness.player.play([localSong], startAt: 0)
            await waitUntil("local file playing") {
                harness.engine.isPlaying && harness.player.currentSong?.videoId == localId
            }
            let expectedLocal: [CarNowPlayingButton] = [.favorite(liked: false), .shuffle(enabled: true)]
            XCTAssertEqual(coordinator.nowPlayingButtons(), expectedLocal)
            await waitUntil("local file drops Radio and Revert") {
                CPNowPlayingTemplate.shared.nowPlayingButtons.count == 2
            }
            AudioOutputStatus.shared.publishRoute(
                ports: [AudioRouting.Port(type: .bluetoothA2DP, name: "Car BT", uid: "bt-2")],
                hardwareSampleRateHz: 44_100, outputChannels: 2)
            harness.engine.handleAudioSessionEvent(.outputDeviceUnavailable)
            AudioOutputStatus.shared.publishRoute(
                ports: [AudioRouting.Port(type: .builtInSpeaker, name: "Speaker", uid: "spk-3")],
                hardwareSampleRateHz: 48_000, outputChannels: 2)
            AudioOutputStatus.shared.publishRoute(
                ports: [AudioRouting.Port(type: .carAudio, name: "CarPlay", uid: "car-4")],
                hardwareSampleRateHz: 48_000, outputChannels: 2)
            XCTAssertEqual(coordinator.nowPlayingButtons(), expectedLocal)
            XCTAssertEqual(CPNowPlayingTemplate.shared.nowPlayingButtons.count, 2)
        }
    }

    func testInCarVoiceSearchReusesT07VoicePathAndClearsSearchCacheOnAccountSwitch() async throws {
        addTeardownBlock { @MainActor in
            SystemIntentBridge.handlerOverride = nil
            SystemAppAccess.override = nil
        }

        try await OriginalVersion.$current.withValue(OriginalVersion(defaults: nil)) {
            let searchData = try BrowseFixtures.data("search_songs.json")
            let http = HTTPRecordingStub { request in
                if request.path == "/youtubei/v1/search" {
                    return StubbedHTTPResponse(
                        status: 200, headers: ["Content-Type": "application/json"], body: searchData)
                }
                return .status(404)
            }
            let client = InnerTubeClient(session: http.session, language: { "en" }, retryBaseDelay: .milliseconds(1))
            let app = makeAppModel(self, innerTube: client)
            let toneURL = try TestAudio.tone(seconds: 8, in: makeTemporaryDirectory(self), name: "car-voice-daft")
            app.player.sources.savedFile = { song in
                song.videoId == "khnokW3Mw24" ? SavedAudioFile(url: toneURL, isYouTubeOrigin: false) : nil
            }

            SystemIntentBridge.handlerOverride = nil
            SystemAppAccess.override = app

            let source = SessionCarSource()
            addTeardownBlock { @MainActor in source.drainPending() }
            source.recentSongs = [
                Song(videoId: "khnokW3Mw24", title: "Get Lucky", artist: "Daft Punk"),
                makeSong("otherCarTrack")
            ]
            let library = CarLibrary(source: source)
            let coordinator = CarPlayCoordinator(library: library, player: app.player)
            addTeardownBlock { @MainActor in coordinator.disconnect() }

            let recentsList = coordinator.makeList(for: CarNodeID.recents, title: tr(.autoRecents))
            await waitUntil("recents rows drawn before voice intent") { recentsList.sections.first?.items.count == 2 }
            coordinator.startObserving()

            let intent = INPlayMediaIntent(
                mediaSearch: INMediaSearch(mediaType: .song, mediaName: "Get Lucky", artistName: "Daft Punk"))
            let response = await PlayMediaIntentHandler().handle(intent: intent)
            XCTAssertEqual(response.code, .success)
            XCTAssertEqual(http.requests(toPath: "/youtubei/v1/search").count, 1)
            XCTAssertEqual(app.player.currentSong?.videoId, "khnokW3Mw24")
            XCTAssertEqual(app.player.playingFromSource?.type, .search)

            await waitUntil("voice track plays and coordinator updates markPlaying + Now Playing") {
                let items = recentsList.sections.first?.items as? [CPListItem]
                return app.engine.isPlaying
                    && items?.first?.isPlaying == true
                    && items?.last?.isPlaying == false
                    && CPNowPlayingTemplate.shared.nowPlayingButtons.count == 4
            }
            XCTAssertEqual(
                coordinator.nowPlayingButtons(),
                [.favorite(liked: false), .shuffle(enabled: false), .radio, .revert])

            // Search cache for Account A must be invalidated on account switch to Account B.
            source.accountKey = "account:a"
            source.results = [.track(makeSong("searchA1"))]
            let firstA = await library.search("daft punk")
            let cachedA = await library.search("daft punk")
            XCTAssertEqual(firstA.map(\.id), ["searchA1"])
            XCTAssertEqual(cachedA.map(\.id), ["searchA1"])
            XCTAssertEqual(source.calls.filter { $0 == "search:daft punk" }.count, 1)

            source.accountKey = "account:b"
            source.results = [.track(makeSong("searchB1"))]
            let freshB = await library.search("daft punk")
            XCTAssertEqual(freshB.map(\.id), ["searchB1"])
            XCTAssertEqual(source.calls.filter { $0 == "search:daft punk" }.count, 2)
            XCTAssertNil(library.song(for: "searchA1"))

            // In-flight search must drop late results after account switch.
            source.holdSearch = true
            let inFlightSearch = Task { await library.search("ambient") }
            await waitUntil("in-flight search suspended") { source.pendingSearch.count == 1 }
            source.accountKey = "account:c"
            coordinator.handleAccountChange()
            source.resumePendingSearch(with: [.track(makeSong("lateSearchB"))])
            let dropped = await inFlightSearch.value
            XCTAssertTrue(dropped.isEmpty)
            XCTAssertNil(library.song(for: "lateSearchB"))
        }
    }

    func testSceneManifestDeclaresCarPlaySceneDelegate() throws {
        let info = try XCTUnwrap(Bundle(for: AppDelegate.self).infoDictionary)
        let manifest = try XCTUnwrap(info["UIApplicationSceneManifest"] as? [String: Any])
        let configs = try XCTUnwrap(manifest["UISceneConfigurations"] as? [String: Any])
        let carConfigs = try XCTUnwrap(configs["CPTemplateApplicationSceneSessionRoleApplication"] as? [[String: Any]])
        XCTAssertTrue(
            carConfigs.contains { config in
                (config["UISceneClassName"] as? String) == "CPTemplateApplicationScene"
                    && (config["UISceneConfigurationName"] as? String) == "CarPlay"
                    && (config["UISceneDelegateClassName"] as? String)?.hasSuffix(".CarPlaySceneDelegate") == true
            },
            "expected CarPlay scene manifest entry, found \(carConfigs)")
        XCTAssertTrue((CarPlaySceneDelegate.self as AnyObject.Type) is CPTemplateApplicationSceneDelegate.Type)
    }

    func testLiveCarLibrarySourceSkipsStaleLikeSeedingAndCoordinatorTracksObservableAccountKey() async throws {
        let likedJSON = Data(
            """
            {"responseContext":{},"contents":{"twoColumnBrowseResultsRenderer":{"secondaryContents":{"sectionListRenderer":{"contents":[{"musicPlaylistShelfRenderer":{"playlistId":"LM","contents":[{"musicResponsiveListItemRenderer":{"overlay":{"musicItemThumbnailOverlayRenderer":{"content":{"musicPlayButtonRenderer":{"playNavigationEndpoint":{"watchEndpoint":{"videoId":"H9gERrxL78U"}}}}}},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Daftendirekt","navigationEndpoint":{"watchEndpoint":{"videoId":"H9gERrxL78U"}}}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Daft Punk"}]}}}],"playlistItemData":{"videoId":"H9gERrxL78U"}}}]}}]}}}}}
            """.utf8)
        GatedBrowseStub.reset(holdBrowse: false, immediateBrowseData: likedJSON)
        addTeardownBlock { GatedBrowseStub.reset() }

        let store = YouTubeAuthStore(credentials: InMemoryCredentialStore())
        store.replaceSessions(makeAccountTestSessions())
        store.select(accountId: "acct-a", profileId: "p-personal")

        let client = InnerTubeClient(
            session: GatedBrowseStub.session(), language: { "en" }, retryBaseDelay: .milliseconds(1))
        var launch = AppLaunchOptions()
        launch.restoresQueue = false
        launch.integratesWithSystem = false
        launch.isUITest = true
        let app = AppModel(
            settings: makeTestSettings(),
            likeState: LikeState(),
            searchHistory: SearchHistory(defaults: UserDefaults(suiteName: "bitchord.car.live.\(UUID().uuidString)")!),
            network: NetworkMonitor(),
            innerTube: client,
            audioCache: nil,
            launch: launch,
            authStore: store
        )
        let engine = app.engine
        addTeardownBlock { @MainActor in engine.shutdown() }
        await app.restoreListener()
        XCTAssertEqual(app.accounts.listenerKey, "acct-a:p-personal")

        GatedBrowseStub.setHoldBrowse(true)
        let source = LiveCarLibrarySource(model: app)
        let likedTask = Task { try await source.likedSongs() }
        await waitUntil("VLLM request held in flight") { GatedBrowseStub.heldCount == 1 }

        // Switch profile while LiveCarLibrarySource.likedSongs() is waiting on network.
        await app.accounts.selectProfile(accountId: "acct-a", profileId: "p-brand")
        XCTAssertEqual(app.accounts.listenerKey, "acct-a:p-brand")

        GatedBrowseStub.setHoldBrowse(false)
        GatedBrowseStub.releaseAll(with: likedJSON)

        let returned = try await likedTask.value
        XCTAssertTrue(returned.isEmpty)
        XCTAssertNil(app.likeState.status(for: "H9gERrxL78U"))

        // Observable accountKey change must trigger coordinator.handleAccountChange() automatically.
        GatedBrowseStub.reset(holdBrowse: false, immediateBrowseData: likedJSON)
        let library = CarLibrary(source: source)
        let coordinator = CarPlayCoordinator(library: library, player: app.player, isPinnedToOriginal: { _ in false })
        addTeardownBlock { @MainActor in coordinator.disconnect() }
        coordinator.startObserving()

        let nestedPlaylist = coordinator.makeList(for: "playlist:PL_LIVE", title: "Live PL")
        await waitUntil("live nested playlist loaded") { itemTexts(in: nestedPlaylist) == ["Daftendirekt"] }

        await app.accounts.selectProfile(accountId: "acct-b", profileId: "p-work")
        await waitUntil("ChangeTracker cleared nested playlist on account switch") {
            itemTexts(in: nestedPlaylist).isEmpty
        }
    }

    func testPoppedNestedListPrunedOnTemplateDidDisappearAndByActiveTemplates() async throws {
        let harness = PlayerHarness(test: self)
        let source = SessionCarSource()
        addTeardownBlock { @MainActor in source.drainPending() }

        source.recentSongs = [makeSong("r_tab")]
        source.pages = [
            "VLPL_KEEP": [makeSong("keep_song")],
            "ALBUM_POP": [makeSong("pop_album_song")]
        ]

        let library = CarLibrary(source: source)
        let coordinator = CarPlayCoordinator(
            library: library, player: harness.player, isPinnedToOriginal: { _ in false })
        addTeardownBlock { @MainActor in coordinator.disconnect() }

        let root = coordinator.makeRootTemplate(maximumTabCount: 5)
        let tabs = root.templates.compactMap { $0 as? CPListTemplate }
        await waitUntil("root recents loaded") { itemTexts(in: tabs[1]) == ["Song r_tab"] }

        // 1. templateDidDisappear cancels in-flight task, prunes popped template, and blocks late/refresh writes.
        source.holdPages = true
        let poppedInFlight = coordinator.makeList(for: "playlist:PL_POP", title: "Popped In Flight")
        await waitUntil("popped nested load in flight") { source.pendingPages.count == 1 }

        coordinator.templateDidDisappear(poppedInFlight, animated: true)
        source.resumePendingPages(with: [makeSong("late_pop_song")])
        await settleAsyncTasks()
        XCTAssertTrue(itemTexts(in: poppedInFlight).isEmpty)

        source.holdPages = false
        source.pages["VLPL_POP"] = [makeSong("refreshed_pop_song")]
        let callsBeforeRefresh = source.calls.count
        coordinator.refresh(poppedInFlight)
        await settleAsyncTasks()
        XCTAssertEqual(source.calls.count, callsBeforeRefresh, "pruned template must not refresh")
        XCTAssertTrue(itemTexts(in: poppedInFlight).isEmpty)

        // 2. Active-template pruning removes popped nested lists while preserving active stack + tab lists.
        let keptNested = coordinator.makeList(for: "playlist:PL_KEEP", title: "Keep PL")
        let poppedLoaded = coordinator.makeList(for: "browse:ALBUM_POP", title: "Popped Album")
        await waitUntil("both nested lists loaded") {
            itemTexts(in: keptNested) == ["Song keep_song"]
                && itemTexts(in: poppedLoaded) == ["Song pop_album_song"]
        }

        let active = Set(tabs.map(ObjectIdentifier.init) + [ObjectIdentifier(keptNested)])
        coordinator.pruneOpenLists(activeTemplates: active)

        source.accountKey = "account:b"
        source.recentSongs = [makeSong("r_tab_b")]
        coordinator.handleAccountChange()

        XCTAssertTrue(itemTexts(in: keptNested).isEmpty, "active nested list must clear on account switch")
        XCTAssertEqual(
            itemTexts(in: poppedLoaded), ["Song pop_album_song"],
            "already-pruned popped list must not be tracked or cleared on later account switch")
        await waitUntil("active root tab reloads") { itemTexts(in: tabs[1]) == ["Song r_tab_b"] }
    }

    func testLiveCarLibrarySourceSkipsBrowseSongsAfterLibraryPlaylistsWhenAccountChanges() async throws {
        let playlistsCardJSON = Data(
            """
            {"responseContext":{},"contents":{"singleColumnBrowseResultsRenderer":{"tabs":[{"tabRenderer":{"content":{"sectionListRenderer":{"contents":[{"gridRenderer":{"items":[{"musicTwoRowItemRenderer":{"title":{"runs":[{"text":"Liked Music"}]},"navigationEndpoint":{"browseEndpoint":{"browseId":"VLLM_FALLBACK"}}}}]}}]}}}}]}}}
            """.utf8)
        GatedBrowseStub.reset(
            holdBrowse: true,
            holdBrowseIds: ["FEmusic_liked_playlists"],
            immediateBrowseData: Data("{}".utf8)
        )
        addTeardownBlock { GatedBrowseStub.reset() }

        let store = YouTubeAuthStore(credentials: InMemoryCredentialStore())
        store.replaceSessions(makeAccountTestSessions())
        store.select(accountId: "acct-a", profileId: "p-personal")

        let client = InnerTubeClient(
            session: GatedBrowseStub.session(), language: { "en" }, retryBaseDelay: .milliseconds(1))
        var launch = AppLaunchOptions()
        launch.restoresQueue = false
        launch.integratesWithSystem = false
        launch.isUITest = true
        let searchSuite = "bitchord.car.likedfallback.\(UUID().uuidString)"
        let searchDefaults = try XCTUnwrap(UserDefaults(suiteName: searchSuite))
        addTeardownBlock { searchDefaults.removePersistentDomain(forName: searchSuite) }
        let app = AppModel(
            settings: makeTestSettings(),
            likeState: LikeState(),
            searchHistory: SearchHistory(defaults: searchDefaults),
            network: NetworkMonitor(),
            innerTube: client,
            audioCache: nil,
            launch: launch,
            authStore: store
        )
        let engine = app.engine
        addTeardownBlock { @MainActor in engine.shutdown() }
        await app.restoreListener()

        let source = LiveCarLibrarySource(model: app)
        let likedTask = Task { try await source.likedSongs() }
        await waitUntil("libraryPlaylists fallback held in flight") { GatedBrowseStub.heldCount == 1 }

        await app.accounts.selectProfile(accountId: "acct-a", profileId: "p-brand")
        GatedBrowseStub.setHoldBrowse(false)
        GatedBrowseStub.releaseAll(with: playlistsCardJSON)

        let songs = try await likedTask.value
        XCTAssertTrue(songs.isEmpty)
        XCTAssertEqual(GatedBrowseStub.seenBrowseIds, ["VLLM", "LM", "FEmusic_liked_playlists"])
    }
}
