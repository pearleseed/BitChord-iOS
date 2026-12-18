import BitChordCore
import CryptoKit
import InnerTube
import Intents
import PlaybackQueue
import UIKit
import XCTest

@testable import BitChord

/// Verifies Siri / Shortcuts voice playback delivery, query normalization, search-error outcomes,
/// and empty-vs-unmatched queue boundaries (Phase 20 T07).
@MainActor
final class VoiceDeliveryTests: XCTestCase {
    private func intent(
        mediaType: INMediaItemType = .music,
        mediaName: String? = nil,
        artistName: String? = nil,
        albumName: String? = nil
    ) -> INPlayMediaIntent {
        Self.buildIntent(mediaType: mediaType, mediaName: mediaName, artistName: artistName, albumName: albumName)
    }

    nonisolated private static func buildIntent(
        mediaType: INMediaItemType = .music,
        mediaName: String? = nil,
        artistName: String? = nil,
        albumName: String? = nil
    ) -> sending INPlayMediaIntent {
        INPlayMediaIntent(
            mediaSearch: INMediaSearch(
                mediaType: mediaType,
                mediaName: mediaName,
                artistName: artistName,
                albumName: albumName
            ))
    }

    func testEmptyVersusUnmatched() async throws {
        // 1. Empty queue + bare request (nil and "") -> .nothingToPlay (.failureNoUnplayedContent).
        let emptyHarness = PlayerHarness(test: self)
        let emptyRouter = AppRouter()
        var emptySearches = 0
        for bare in [nil, ""] as [String?] {
            let outcome = await VoicePlayback.play(
                request: bare, player: emptyHarness.player, router: emptyRouter
            ) { _ in
                emptySearches += 1
                return []
            }
            XCTAssertEqual(outcome, .nothingToPlay)
            XCTAssertEqual(PlayMediaIntentHandler.code(for: outcome), .failureNoUnplayedContent)
        }
        XCTAssertEqual(emptySearches, 0)
        XCTAssertNil(emptyRouter.pendingSearch)

        // 2. Cold start with saved queue persisted via LastPlayedStore + bare request -> restores saved track/position.
        let storeDirectory = makeTemporaryDirectory(self)
        let fileStore = JSONFileStore(directory: storeDirectory)
        let savedSongId = "coldSaved01"
        let nextSongId = "coldSaved02"
        do {
            let first = PlayerHarness(test: self, lastPlayed: LastPlayedStore(store: fileStore))
            let savedSong = try first.song(savedSongId, seconds: 8)
            let nextSong = try first.song(nextSongId, seconds: 8)
            first.player.play([savedSong, nextSong], startAt: 0)
            await waitUntil("initial session plays before persistence") { first.engine.isPlaying }
            first.player.seek(to: 3.5)
            await waitUntil("seek lands before persistence") { first.player.position >= 3.3 }
            first.player.flushPersistence()
            first.engine.shutdown()
        }

        let coldHarness = PlayerHarness(test: self, lastPlayed: LastPlayedStore(store: fileStore))
        let savedTone = try TestAudio.tone(seconds: 8, in: coldHarness.directory, name: savedSongId)
        let nextTone = try TestAudio.tone(seconds: 8, in: coldHarness.directory, name: nextSongId)
        coldHarness.resolver.serve(savedSongId, from: savedTone)
        coldHarness.resolver.serve(nextSongId, from: nextTone)
        XCTAssertNil(coldHarness.player.currentSong)
        XCTAssertFalse(coldHarness.player.playWhenReady)

        var coldSearches = 0
        let coldRouter = AppRouter()
        let coldOutcome = await VoicePlayback.play(
            request: nil, player: coldHarness.player, router: coldRouter
        ) { _ in
            coldSearches += 1
            return []
        }
        XCTAssertEqual(coldOutcome, .resumed)
        XCTAssertEqual(PlayMediaIntentHandler.code(for: coldOutcome), .success)
        XCTAssertEqual(coldSearches, 0)
        XCTAssertEqual(coldHarness.player.currentSong?.videoId, savedSongId)
        XCTAssertTrue(coldHarness.player.playWhenReady)
        await waitUntil("cold restored track plays") { coldHarness.engine.isPlaying }
        XCTAssertGreaterThanOrEqual(coldHarness.player.position, 3.0)

        // 3. Warm paused Track A + bare request -> resumes Track A from saved position with zero search calls.
        let warmHarness = PlayerHarness(test: self)
        let warmRouter = AppRouter()
        let trackA = try warmHarness.song("warmTrackA1", seconds: 8)
        warmHarness.player.play([trackA], startAt: 0)
        await waitUntil("warm Track A plays") { warmHarness.engine.isPlaying }
        warmHarness.player.seek(to: 3.0)
        await waitUntil("warm Track A seek lands") { warmHarness.player.position >= 2.8 }
        warmHarness.player.pause()
        await waitUntil("warm Track A pauses") { !warmHarness.engine.isPlaying }
        let pausedPosition = warmHarness.player.position
        XCTAssertFalse(warmHarness.player.playWhenReady)

        var warmBareSearches = 0
        let warmBareOutcome = await VoicePlayback.play(
            request: "", player: warmHarness.player, router: warmRouter
        ) { _ in
            warmBareSearches += 1
            return []
        }
        XCTAssertEqual(warmBareOutcome, .resumed)
        XCTAssertEqual(warmBareSearches, 0)
        XCTAssertTrue(warmHarness.player.playWhenReady)
        XCTAssertEqual(warmHarness.player.currentSong?.videoId, trackA.videoId)
        await waitUntil("warm Track A resumes") { warmHarness.engine.isPlaying }
        XCTAssertGreaterThanOrEqual(warmHarness.player.position, pausedPosition - 0.2)

        // 4. Warm paused Track A + non-empty unmatched query -> .showedSearch (.continueInApp), never resumes A.
        warmHarness.player.pause()
        await waitUntil("warm Track A pauses before unmatched query") { !warmHarness.engine.isPlaying }
        XCTAssertFalse(warmHarness.player.playWhenReady)

        var unmatchedQueries: [String] = []
        let unmatchedOutcome = await VoicePlayback.play(
            request: "unknown artist zzzz", player: warmHarness.player, router: warmRouter
        ) { query in
            unmatchedQueries.append(query)
            return []
        }
        XCTAssertEqual(unmatchedOutcome, .showedSearch)
        XCTAssertEqual(PlayMediaIntentHandler.code(for: unmatchedOutcome), .continueInApp)
        XCTAssertEqual(unmatchedQueries, ["unknown artist zzzz"])
        XCTAssertEqual(warmRouter.selectedTab, .search)
        XCTAssertEqual(warmRouter.pendingSearch, AppRouter.PendingSearch(query: "unknown artist zzzz", play: false))
        XCTAssertFalse(warmHarness.player.playWhenReady)
        XCTAssertFalse(warmHarness.engine.isPlaying)
        XCTAssertEqual(warmHarness.player.currentSong?.videoId, trackA.videoId)
    }

    func testQueryNormalizationWhitespaceAndDuplicateArtist() {
        XCTAssertEqual(
            PlayMediaIntentHandler.query(of: intent(mediaType: .artist, artistName: "Daft Punk")),
            "Daft Punk")
        XCTAssertEqual(
            PlayMediaIntentHandler.query(of: intent(mediaType: .song, mediaName: "Get Lucky", artistName: "Daft Punk")),
            "Get Lucky Daft Punk")
        XCTAssertEqual(
            PlayMediaIntentHandler.query(
                of: intent(mediaType: .song, mediaName: "  Get   Lucky \n", artistName: "  Daft\tPunk  ")),
            "Get Lucky Daft Punk")
        XCTAssertEqual(
            PlayMediaIntentHandler.query(
                of: intent(mediaType: .song, mediaName: "Get Lucky (feat. Daft Punk)", artistName: "  Daft Punk  ")),
            "Get Lucky (feat. Daft Punk)")
        XCTAssertEqual(
            PlayMediaIntentHandler.query(
                of: intent(mediaType: .song, mediaName: "Get Lucky (feat. daft punk)", artistName: "  Daft Punk  ")),
            "Get Lucky (feat. daft punk)")
        XCTAssertEqual(
            PlayMediaIntentHandler.query(
                of: intent(mediaType: .song, mediaName: "   ", artistName: "  Daft Punk  ")),
            "Daft Punk")
        XCTAssertEqual(
            PlayMediaIntentHandler.query(
                of: intent(
                    mediaType: .album, mediaName: "  \n ", artistName: "\t  ",
                    albumName: "  Random   Access\nMemories  ")),
            "Random Access Memories")
        XCTAssertNil(
            PlayMediaIntentHandler.query(
                of: intent(mediaName: " \t\n ", artistName: "   ", albumName: "\n ")))
        XCTAssertNil(PlayMediaIntentHandler.query(of: INPlayMediaIntent()))
    }

    func testSearchFailureMapsToExplicitOutcome() async throws {
        let harness = PlayerHarness(test: self)
        let trackA = try harness.song("pausedFailA", seconds: 8)
        harness.player.play([trackA], startAt: 0)
        await waitUntil("Track A plays before pause") { harness.engine.isPlaying }
        harness.player.pause()
        await waitUntil("Track A pauses") { !harness.engine.isPlaying }

        let router = AppRouter()
        let thrownOutcome = await VoicePlayback.play(
            request: "Daft Punk", player: harness.player, router: router
        ) { _ in
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertEqual(thrownOutcome, .searchFailed)
        XCTAssertEqual(PlayMediaIntentHandler.code(for: thrownOutcome), .failure)
        XCTAssertNil(router.pendingSearch)
        XCTAssertEqual(router.selectedTab, .home)
        XCTAssertFalse(harness.player.playWhenReady)
        XCTAssertFalse(harness.engine.isPlaying)
        XCTAssertEqual(harness.player.currentSong?.videoId, trackA.videoId)

        let http500 = HTTPRecordingStub { _ in .status(500) }
        let client500 = InnerTubeClient(session: http500.session, language: { "en" }, retryBaseDelay: .milliseconds(1))
        let signedIn = await client500.isSignedIn
        XCTAssertFalse(signedIn)
        let repository500 = YTMusicRepository(client: client500, likeState: LikeState())

        let repoOutcome = await VoicePlayback.play(
            request: "Daft Punk", player: harness.player, router: router,
            search: VoicePlayback.searchSongs(repository500))
        XCTAssertEqual(repoOutcome, .searchFailed)
        XCTAssertEqual(http500.requests(toPath: "/youtubei/v1/search").count, 1)
        XCTAssertNil(router.pendingSearch)
        XCTAssertFalse(harness.player.playWhenReady)
        XCTAssertFalse(harness.engine.isPlaying)
        XCTAssertEqual(harness.player.currentSong?.videoId, trackA.videoId)

        addTeardownBlock { @MainActor in
            SystemIntentBridge.handlerOverride = nil
            RecordingIntentHandler.outcome = .playing
            RecordingIntentHandler.requests = []
        }
        SystemIntentBridge.handlerOverride = RecordingIntentHandler.self
        RecordingIntentHandler.outcome = .searchFailed

        let intentResponse = await PlayMediaIntentHandler().handle(
            intent: Self.buildIntent(mediaType: .artist, artistName: "Daft Punk"))
        XCTAssertEqual(intentResponse.code, .failure)

        do {
            _ = try await PlayMusicIntent(query: "Daft Punk").perform()
            XCTFail("PlayMusicIntent should throw on .searchFailed")
        } catch {
            XCTAssertTrue(error is NothingPlayedError, "unexpected error: \(error)")
        }

        let searchIntent = PlaySearchIntent()
        searchIntent.query = "Daft Punk"
        do {
            _ = try await searchIntent.perform()
            XCTFail("PlaySearchIntent should throw on .searchFailed")
        } catch {
            XCTAssertTrue(error is NothingPlayedError, "unexpected error: \(error)")
        }
    }

    func testAppDelegateDeliveryUnavailableBridgeAndContinuedSearchDistinction() async throws {
        addTeardownBlock { @MainActor in
            SystemIntentBridge.handlerOverride = nil
            SystemAppAccess.override = nil
            RecordingIntentHandler.outcome = .playing
            RecordingIntentHandler.requests = []
        }

        // 1. AppDelegate intent delivery registration.
        let delegate = AppDelegate()
        let mediaHandler = delegate.application(UIApplication.shared, handlerFor: INPlayMediaIntent())
        XCTAssertTrue(mediaHandler is PlayMediaIntentHandler)
        XCTAssertNil(delegate.application(UIApplication.shared, handlerFor: INIntent()))

        // 2. Info.plist declarations.
        let info = Bundle(for: AppDelegate.self).infoDictionary
        let intentsSupported = info?["INIntentsSupported"] as? [String]
        let activityTypes = info?["NSUserActivityTypes"] as? [String]
        let mediaCategories = info?["INSupportedMediaCategories"] as? [String]
        XCTAssertTrue(intentsSupported?.contains("INPlayMediaIntent") == true)
        XCTAssertTrue(activityTypes?.contains("INPlayMediaIntent") == true)
        XCTAssertTrue(mediaCategories?.contains("INMediaCategoryMusic") == true)

        // 3. Unavailable bridge (SystemAppAccess.override = nil, no handlerOverride).
        SystemIntentBridge.handlerOverride = nil
        SystemAppAccess.override = nil
        XCTAssertNil(AppModel.current)
        let unavailableResponse = await PlayMediaIntentHandler().handle(
            intent: Self.buildIntent(mediaType: .artist, artistName: "Daft Punk"))
        XCTAssertEqual(unavailableResponse.code, .failure)
        let directUnavailable = await SystemIntentHandler.play(request: "Daft Punk")
        XCTAssertEqual(directUnavailable, .unavailable)

        // 4. Continued search (.showedSearch) distinct from playback success and NothingPlayedError.
        SystemIntentBridge.handlerOverride = RecordingIntentHandler.self
        RecordingIntentHandler.outcome = .showedSearch
        let continuedResponse = await PlayMediaIntentHandler().handle(
            intent: Self.buildIntent(mediaType: .artist, artistName: "zzzz"))
        XCTAssertEqual(continuedResponse.code, .continueInApp)
        XCTAssertNotEqual(continuedResponse.code, .success)

        do {
            try await PlayIntentRunner.run("zzzz", intent: PlayMusicIntent(query: "zzzz"))
            XCTFail("PlayIntentRunner.run should throw continuation error on .showedSearch")
        } catch {
            XCTAssertFalse(error is NothingPlayedError, "continuation must remain distinct from NothingPlayedError")
        }
        SystemIntentBridge.handlerOverride = nil

        // 5. Signed-out SystemIntentHandler.play(request: "Daft Punk") via SystemAppAccess.override.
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
        XCTAssertFalse(app.accounts.isSignedIn)
        let toneURL = try TestAudio.tone(seconds: 8, in: makeTemporaryDirectory(self), name: "daft-top")
        app.player.sources.savedFile = { song in
            song.videoId == "khnokW3Mw24" ? SavedAudioFile(url: toneURL, isYouTubeOrigin: false) : nil
        }

        SystemAppAccess.override = app
        let playOutcome = await SystemIntentHandler.play(request: "Daft Punk")
        XCTAssertEqual(playOutcome, .playing)
        let searchRequests = http.requests(toPath: "/youtubei/v1/search")
        XCTAssertEqual(searchRequests.count, 1)
        XCTAssertNil(searchRequests.first?.headers["cookie"])
        XCTAssertEqual(searchRequests.first?.json["query"] as? String, "Daft Punk")
        XCTAssertEqual(app.player.songs.map(\.videoId), ["khnokW3Mw24"])
        XCTAssertEqual(app.player.currentSong?.videoId, "khnokW3Mw24")
        XCTAssertEqual(app.player.playingFromSource?.type, .search)
        await waitUntil("top match plays") { app.engine.isPlaying }
    }

    func testColdStartVoiceIntentsRestoreSavedQueueAndPreserveNamedPlayback() async throws {
        addTeardownBlock { @MainActor in
            SystemIntentBridge.handlerOverride = nil
            SystemAppAccess.override = nil
        }
        SystemIntentBridge.handlerOverride = nil

        let playbackDirectory = makeTemporaryDirectory(self)
        let guestFolder = SHA256.hash(data: Data("guest".utf8)).map { String(format: "%02x", $0) }.joined()
        let guestStore = LastPlayedStore(
            store: JSONFileStore(directory: playbackDirectory.appending(path: guestFolder)))
        let savedSong = Song(videoId: "coldVoiceSaved1", title: "Saved Track", artist: "Saved Artist")
        let nextSong = Song(videoId: "coldVoiceSaved2", title: "Next Track", artist: "Next Artist")
        guestStore.saveQueueImmediately([savedSong, nextSong], index: 0, positionMs: 3_500)

        let toneDir = makeTemporaryDirectory(self)
        let savedTone = try TestAudio.tone(seconds: 8, in: toneDir, name: savedSong.videoId)
        let nextTone = try TestAudio.tone(seconds: 8, in: toneDir, name: nextSong.videoId)
        let searchTone = try TestAudio.tone(seconds: 8, in: toneDir, name: "khnokW3Mw24")
        let localFiles = [
            savedSong.videoId: savedTone,
            nextSong.videoId: nextTone,
            "khnokW3Mw24": searchTone
        ]

        // 1. Cold bare SystemIntentHandler.play(request: nil) waits for listener restore and resumes saved queue.
        do {
            var launch = AppLaunchOptions()
            launch.restoresQueue = true
            launch.integratesWithSystem = false
            launch.isUITest = true
            let bareSuite = "bitchord.voice.coldbare.\(UUID().uuidString)"
            let bareDefaults = try XCTUnwrap(UserDefaults(suiteName: bareSuite))
            bareDefaults.removePersistentDomain(forName: bareSuite)
            addTeardownBlock { bareDefaults.removePersistentDomain(forName: bareSuite) }

            let offlineHTTP = HTTPRecordingStub { _ in .status(404) }
            let offlineClient = InnerTubeClient(
                session: offlineHTTP.session, language: { "en" }, retryBaseDelay: .milliseconds(1))
            let bareApp = AppModel(
                settings: makeTestSettings(),
                likeState: LikeState(),
                searchHistory: SearchHistory(defaults: bareDefaults),
                network: NetworkMonitor(),
                innerTube: offlineClient,
                audioCache: nil,
                launch: launch,
                authStore: YouTubeAuthStore(credentials: InMemoryCredentialStore()),
                playbackDirectory: playbackDirectory
            )
            defer {
                for tracker in bareApp.trackers { tracker.cancel() }
                bareApp.trackers = []
                bareApp.currentLyrics.stopFollowing()
                bareApp.engine.shutdown()
                SystemAppAccess.override = nil
            }
            bareApp.player.sources.savedFile = { song in
                localFiles[song.videoId].map { SavedAudioFile(url: $0, isYouTubeOrigin: false) }
            }

            SystemAppAccess.override = bareApp
            bareApp.start()
            XCTAssertNil(bareApp.player.currentSong)
            XCTAssertFalse(bareApp.listenerRestored)

            let bareOutcome = await SystemIntentHandler.play(request: nil)
            XCTAssertEqual(bareOutcome, .resumed)
            XCTAssertTrue(bareApp.listenerRestored)
            XCTAssertEqual(bareApp.player.currentSong?.videoId, savedSong.videoId)
            XCTAssertTrue(bareApp.player.playWhenReady)
            await waitUntil("cold bare intent plays restored track") { bareApp.engine.isPlaying }
            XCTAssertGreaterThanOrEqual(bareApp.player.position, 3.0)
            XCTAssertTrue(offlineHTTP.requests(toPath: "/youtubei/v1/search").isEmpty)
        }

        // 2. Cold named SystemIntentHandler.play(request: "Daft Punk") is not overwritten when restoreListener finishes.
        guestStore.saveQueueImmediately([savedSong, nextSong], index: 0, positionMs: 3_500)
        do {
            let searchData = try BrowseFixtures.data("search_songs.json")
            let http = HTTPRecordingStub { request in
                if request.path == "/youtubei/v1/search" {
                    return StubbedHTTPResponse(
                        status: 200, headers: ["Content-Type": "application/json"], body: searchData)
                }
                return .status(404)
            }
            let client = InnerTubeClient(session: http.session, language: { "en" }, retryBaseDelay: .milliseconds(1))

            var launch = AppLaunchOptions()
            launch.restoresQueue = true
            launch.integratesWithSystem = false
            launch.isUITest = true
            let namedSuite = "bitchord.voice.coldnamed.\(UUID().uuidString)"
            let namedDefaults = try XCTUnwrap(UserDefaults(suiteName: namedSuite))
            namedDefaults.removePersistentDomain(forName: namedSuite)
            addTeardownBlock { namedDefaults.removePersistentDomain(forName: namedSuite) }

            let namedApp = AppModel(
                settings: makeTestSettings(),
                likeState: LikeState(),
                searchHistory: SearchHistory(defaults: namedDefaults),
                network: NetworkMonitor(),
                innerTube: client,
                audioCache: nil,
                launch: launch,
                authStore: YouTubeAuthStore(credentials: InMemoryCredentialStore()),
                playbackDirectory: playbackDirectory
            )
            defer {
                for tracker in namedApp.trackers { tracker.cancel() }
                namedApp.trackers = []
                namedApp.currentLyrics.stopFollowing()
                namedApp.engine.shutdown()
                SystemAppAccess.override = nil
            }
            namedApp.player.sources.savedFile = { song in
                localFiles[song.videoId].map { SavedAudioFile(url: $0, isYouTubeOrigin: false) }
            }

            SystemAppAccess.override = namedApp
            namedApp.start()
            await Task.yield()

            let namedOutcome = await SystemIntentHandler.play(request: "Daft Punk")
            XCTAssertEqual(namedOutcome, .playing)
            XCTAssertTrue(namedApp.listenerRestored)
            XCTAssertEqual(namedApp.player.currentSong?.videoId, "khnokW3Mw24")
            XCTAssertEqual(namedApp.player.playingFromSource?.type, .search)

            await waitUntil("cold named playback runs and restoreListener finishes") {
                namedApp.engine.isPlaying && namedApp.listenerRestored && namedApp.restoreTask == nil
            }
            await settleAsyncTasks(ticks: 16)
            XCTAssertEqual(namedApp.player.currentSong?.videoId, "khnokW3Mw24")
            XCTAssertTrue(namedApp.engine.isPlaying)
        }
    }
}
