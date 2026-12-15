import BitChordCore
import InnerTube
import Replay
import SwiftUI
import XCTest

@testable import BitChord

/// Verifies T33 ("Jump to the highlight"): reliable-only artwork shortcut, `show_best_part`
/// preference gating, clamped seeking to `[0, duration]`, stale-track rejection, and disk-cached
/// `ReplayHighlights` coordination.
@MainActor
final class HighlightJumpTests: XCTestCase {
    private static let segment: Int64 = 2_400

    private func makeHeatmapJSON(bumpRange: ClosedRange<Int>?) throws -> Data {
        let markers: [[String: Any]] = (0..<100).map { index in
            let base: Double = index == 0 ? 1.0 : 0.6 - 0.003 * Double(index)
            let bump: Double = bumpRange.map { $0.contains(index) ? 0.25 : 0.0 } ?? 0.0
            return [
                "startMillis": String(Int64(index) * Self.segment),
                "durationMillis": String(Self.segment),
                "intensityScoreNormalized": bumpRange == nil ? 0.4 : base + bump
            ]
        }
        let payload: [String: Any] = [
            "frameworkUpdates": [
                "entityBatchUpdate": [
                    "mutations": [
                        [
                            "payload": [
                                "macroMarkersListEntity": [
                                    "markersList": [
                                        "markerType": "MARKER_TYPE_HEATMAP",
                                        "markers": markers
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "bitchord-highlights-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeYouTubeSong(id: String = "5NV6Rdv1a3I", durationText: String = "4:00") -> Song {
        Song(videoId: id, title: "Highlight Track", artist: "Artist", durationText: durationText)
    }

    // MARK: - Model: visibility, clamped seek, stale-track rejection

    func testUnreliableOrDisabledPreferenceHidesHighlightAndRefusesSeek() async {
        let song = makeYouTubeSong()
        let model = NowPlayingModel()
        var sought: [TimeInterval] = []

        // Nil (unreliable / flat / fallback) hides shortcut.
        await model.loadHighlight(
            for: song, showBestPart: true, currentTrackID: { song.videoId }, lookup: { _ in nil })
        XCTAssertNil(model.highlightStartMs(for: song.videoId, showBestPart: true))
        XCTAssertNil(
            model.jumpToHighlight(for: song, duration: 240, showBestPart: true, seek: { sought.append($0) }))
        XCTAssertTrue(sought.isEmpty)

        // Reliable timestamp loads when enabled...
        await model.loadHighlight(
            for: song, showBestPart: true, currentTrackID: { song.videoId }, lookup: { _ in 95_000 })
        XCTAssertEqual(model.highlightStartMs(for: song.videoId, showBestPart: true), 95_000)

        // ...but turning showBestPart off hides it and refuses seeks.
        XCTAssertNil(model.highlightStartMs(for: song.videoId, showBestPart: false))
        XCTAssertNil(
            model.jumpToHighlight(for: song, duration: 240, showBestPart: false, seek: { sought.append($0) }))
        XCTAssertTrue(sought.isEmpty)

        // Loading while showBestPart is false clears any stored highlight without invoking lookup.
        var lookupCalled = false
        await model.loadHighlight(
            for: song, showBestPart: false, currentTrackID: { song.videoId },
            lookup: { _ in
                lookupCalled = true
                return 95_000
            })
        XCTAssertFalse(lookupCalled)
        XCTAssertNil(model.highlightMs)
    }

    func testJumpToHighlightSeeksClampedToZeroThroughDuration() async {
        let song = makeYouTubeSong()
        let model = NowPlayingModel()
        var sought: [TimeInterval] = []

        // Normal in-range seek.
        await model.loadHighlight(
            for: song, showBestPart: true, currentTrackID: { song.videoId }, lookup: { _ in 94_500 })
        let normal = model.jumpToHighlight(
            for: song, duration: 240, showBestPart: true, seek: { sought.append($0) })
        XCTAssertEqual(normal, 94.5)
        XCTAssertEqual(sought, [94.5])

        // Past track duration clamps to duration.
        await model.loadHighlight(
            for: song, showBestPart: true, currentTrackID: { song.videoId }, lookup: { _ in 300_000 })
        let clampedHigh = model.jumpToHighlight(
            for: song, duration: 180, showBestPart: true, seek: { sought.append($0) })
        XCTAssertEqual(clampedHigh, 180)
        XCTAssertEqual(sought.last, 180)

        // Negative value clamps to 0.
        await model.loadHighlight(
            for: song, showBestPart: true, currentTrackID: { song.videoId }, lookup: { _ in -5_000 })
        let clampedLow = model.jumpToHighlight(
            for: song, duration: 180, showBestPart: true, seek: { sought.append($0) })
        XCTAssertEqual(clampedLow, 0)
        XCTAssertEqual(sought.last, 0)

        // Unknown (zero) duration preserves the highlight timestamp instead of rewinding to 0;
        // negative highlight timestamps still clamp to 0.
        XCTAssertEqual(NowPlayingModel.clampedHighlightSeconds(ms: 45_000, duration: 0), 45)
        XCTAssertEqual(NowPlayingModel.clampedHighlightSeconds(ms: -5_000, duration: 0), 0)
    }

    func testZeroDurationTrackDoesNotRewindToZeroOnBestPartTap() async {
        let zeroDurationSong = Song(videoId: "5NV6Rdv1a3I", title: "Unknown Length", artist: "Artist")
        XCTAssertEqual(zeroDurationSong.durationMillis, 0)

        let model = NowPlayingModel()
        await model.loadHighlight(
            for: zeroDurationSong, showBestPart: true, currentTrackID: { zeroDurationSong.videoId },
            lookup: { _ in 62_500 })

        var sought: [TimeInterval] = []
        let target = model.jumpToHighlight(
            for: zeroDurationSong, duration: 0, showBestPart: true, seek: { sought.append($0) })
        XCTAssertEqual(target, 62.5)
        XCTAssertEqual(sought, [62.5])

        let harness = PlayerHarness(test: self)
        XCTAssertEqual(harness.player.duration, 0)
        let playerTarget = model.jumpToHighlight(
            for: zeroDurationSong, player: harness.player, showBestPart: true)
        XCTAssertEqual(playerTarget, 62.5)
    }

    func testLocalPathTrackSkipsYouTubeHeatmapFetch() async throws {
        let dir = try makeTempDirectory()
        let fileURL = dir.appending(path: "local-track.m4a")
        try Data("stub".utf8).write(to: fileURL)

        var localSong = makeYouTubeSong(id: "5NV6Rdv1a3I")
        localSong.localUri = nil
        localSong.localPath = fileURL.path(percentEncoded: false)

        let fetches = HighlightFetchCounter()
        let peakedData = try makeHeatmapJSON(bumpRange: 40...50)
        let service = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in
                fetches.increment()
                return peakedData
            },
            fetchSyncedCues: { _, _ in [] }
        )

        let reliable = await service.reliableStartMs(for: localSong)
        XCTAssertNil(reliable)
        XCTAssertEqual(fetches.value, 0, "localPath tracks must not query YouTube heatmaps")
    }

    func testLateLookupResultForPreviousTrackIsRejectedAndCannotSeekNextTrack() async {
        let trackA = makeYouTubeSong(id: "AAAAAAAAAAA")
        let trackB = makeYouTubeSong(id: "BBBBBBBBBBB")
        let model = NowPlayingModel()
        var activeTrackID: String? = trackA.videoId

        let gate = HighlightAsyncGate<Int64?>()
        let inFlight = Task {
            await model.loadHighlight(
                for: trackA,
                showBestPart: true,
                currentTrackID: { activeTrackID },
                lookup: { _ in await gate.wait() }
            )
        }

        // Wait until the lookup for track A has actually suspended.
        await gate.waitUntilParked()

        // Track switches to B before track A's lookup answers.
        activeTrackID = trackB.videoId
        model.trackDidChange(to: trackB.videoId)

        // Now track A's stale answer arrives.
        await gate.resume(with: 95_000)
        await inFlight.value

        XCTAssertNil(model.highlightMs)
        XCTAssertNil(model.highlightTrackID)
        XCTAssertNil(model.highlightStartMs(for: trackB.videoId, showBestPart: true))

        var sought = false
        let target = model.jumpToHighlight(
            for: trackB, duration: 240, showBestPart: true, seek: { _ in sought = true })
        XCTAssertNil(target)
        XCTAssertFalse(sought, "a late result for the previous track must never seek the next track")
    }

    // MARK: - Service: disk cache, TTL, failure handling, fallback exclusion

    func testReplayHighlightsRejectsFlatFallbackAndCachesReliableCurvesOnDisk() async throws {
        let dir = try makeTempDirectory()
        let song = makeYouTubeSong(id: "5NV6Rdv1a3I")
        let peakedData = try makeHeatmapJSON(bumpRange: 40...50)
        let flatData = try makeHeatmapJSON(bumpRange: nil)

        // Flat curve with no synced lyrics yields `.fallback` -> `reliableStartMs` returns nil.
        let flatService = ReplayHighlights(
            directory: dir,
            fetchWebNext: { _ in flatData },
            fetchSyncedCues: { _, _ in [] }
        )
        let flatStart = await flatService.start(for: song)
        XCTAssertEqual(flatStart.source, .fallback)
        let flatReliable = await flatService.reliableStartMs(for: song)
        XCTAssertNil(flatReliable, "unreliable fallback must never expose a Now Playing shortcut")

        // Peaked curve returns `.heatmap` and caches on disk across service restarts within 30 days.
        let dir2 = try makeTempDirectory()
        let clock = HighlightMutableClock(Date(timeIntervalSince1970: 1_700_000_000))
        let fetches = HighlightFetchCounter()
        let firstService = ReplayHighlights(
            directory: dir2,
            clock: { clock.now },
            fetchWebNext: { _ in
                fetches.increment()
                return peakedData
            },
            fetchSyncedCues: { _, _ in [] }
        )
        let resolved = await firstService.reliableStartMs(for: song)
        XCTAssertNotNil(resolved)
        XCTAssertEqual(fetches.value, 1)

        // Reopen from disk 10 days later: served from disk cache with zero network fetches.
        clock.advance(days: 10)
        let secondService = ReplayHighlights(
            directory: dir2,
            clock: { clock.now },
            fetchWebNext: { _ in
                fetches.increment()
                return peakedData
            },
            fetchSyncedCues: { _, _ in [] }
        )
        let fromDisk = await secondService.reliableStartMs(for: song)
        XCTAssertEqual(fromDisk, resolved)
        XCTAssertEqual(fetches.value, 1)

        // After 31 days, cache expires; if the refresh fails, stale disk curve still serves.
        clock.advance(days: 22)
        let offlineService = ReplayHighlights(
            directory: dir2,
            clock: { clock.now },
            fetchWebNext: { _ in
                fetches.increment()
                throw URLError(.notConnectedToInternet)
            },
            fetchSyncedCues: { _, _ in [] }
        )
        let staleFallback = await offlineService.reliableStartMs(for: song)
        XCTAssertEqual(staleFallback, resolved)
        XCTAssertEqual(fetches.value, 2)
    }

    func testReplayHighlightsDoesNotCacheFailedNetworkLookupAsMissing() async throws {
        let dir = try makeTempDirectory()
        let song = makeYouTubeSong(id: "dQw4w9WgXcQ")
        let peakedData = try makeHeatmapJSON(bumpRange: 40...50)
        let shouldFail = HighlightLockedBool(true)

        let service = ReplayHighlights(
            directory: dir,
            fetchWebNext: { _ in
                if shouldFail.value { throw URLError(.notConnectedToInternet) }
                return peakedData
            },
            fetchSyncedCues: { _, _ in [] }
        )

        // First attempt fails -> nil reliable start, NOT remembered in memory or disk.
        let offline = await service.reliableStartMs(for: song)
        XCTAssertNil(offline)

        // Network returns -> succeeds on next request without waiting 7 days.
        shouldFail.value = false
        let online = await service.reliableStartMs(for: song)
        XCTAssertNotNil(online)
    }

    func testCancelledHighlightLookupDoesNotInvokeSyncedCuesOrPoisonStartsCache() async throws {
        let peakedData = try makeHeatmapJSON(bumpRange: 40...50)

        // 1. Cancellation during heatmap lookup aborts before invoking fetchSyncedCues and leaves
        //    the in-memory starts cache clean.
        let heatGate = HighlightAsyncGate<Data>()
        let cuesCallsDuringHeatCancel = HighlightFetchCounter()
        let songA = makeYouTubeSong(id: "dQw4w9WgXcQ")
        let serviceA = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in await heatGate.wait() },
            fetchSyncedCues: { _, _ in
                cuesCallsDuringHeatCancel.increment()
                return []
            }
        )
        let heatTask = Task { await serviceA.reliableStartMs(for: songA) }
        await heatGate.waitUntilParked()
        heatTask.cancel()
        let cancelledDuringHeat = await heatTask.value
        await heatGate.resume(with: peakedData)

        XCTAssertNil(cancelledDuringHeat)
        XCTAssertEqual(cuesCallsDuringHeatCancel.value, 0, "cancelled heatmap lookup must not invoke fetchSyncedCues")
        let knownA = await serviceA.known(videoId: songA.videoId)
        XCTAssertNil(knownA, "cancelled heatmap lookup must not populate starts cache")

        // 2. Cancellation during syncedCues after heatmap succeeds must not cache an unsnapped
        //    heatmap result; a later uncancelled lookup still snaps to the lyric line start.
        let cuesGate = HighlightAsyncGate<[HighlightLyricCue]>()
        let blockCues = HighlightLockedBool(true)
        let songB = makeYouTubeSong(id: "5NV6Rdv1a3I")
        let heat = try XCTUnwrap(HighlightLocator.parseHeatmap(data: peakedData))
        let rawPeakMs = try XCTUnwrap(HighlightLocator.peakMs(heat: heat, durationMs: Int64(songB.durationMillis)))
        let lyricLineMs = rawPeakMs - 2_000
        let syncedCue = HighlightLyricCue(timeMs: lyricLineMs, text: "Here comes the chorus")

        let serviceB = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in peakedData },
            fetchSyncedCues: { _, _ in
                if blockCues.value {
                    return await cuesGate.wait()
                }
                return [syncedCue]
            }
        )
        let cuesTask = Task { await serviceB.reliableStartMs(for: songB) }
        await cuesGate.waitUntilParked()
        cuesTask.cancel()
        let cancelledDuringCues = await cuesTask.value
        await cuesGate.resume(with: [])

        XCTAssertNil(cancelledDuringCues)
        let knownB = await serviceB.known(videoId: songB.videoId)
        XCTAssertNil(knownB, "cancelled syncedCues lookup must not poison starts cache with unsnapped heatmap")

        blockCues.value = false
        let snapped = await serviceB.reliableStartMs(for: songB)
        XCTAssertEqual(snapped, lyricLineMs - 250, "subsequent uncancelled lookup should snap to the lyric line")
    }

    // MARK: - Rendered Now Playing view

    func testNowPlayingScreenKeepsBestPartButtonAcrossConsecutiveDuplicateQueueEntries() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        var first = try harness.playerSong("5NV6Rdv1a3I", seconds: 8)
        first.title = "First Spin"
        first.durationText = "4:00"
        first.queueEntryId = "dup-entry-1"
        var second = first
        second.title = "Second Spin"
        second.queueEntryId = "dup-entry-2"

        let peakedData = try makeHeatmapJSON(bumpRange: 40...50)
        let fetches = HighlightFetchCounter()
        let highlights = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in
                fetches.increment()
                return peakedData
            },
            fetchSyncedCues: { _, _ in [] }
        )
        let app = makeApp(settings: harness.settings, highlights: highlights)
        app.router.nowPlaying.open()
        AppSettings.shared.lastPlayerScreen = .main
        harness.settings.showBestPart = true
        harness.player.play([first, second])
        await waitUntil("first duplicate starts") { harness.player.currentSong?.videoId == first.videoId }
        let firstEntryID = try XCTUnwrap(harness.player.currentSong?.id)
        let secondEntryID = try XCTUnwrap(harness.player.songs.last?.id)
        XCTAssertNotEqual(firstEntryID, secondEntryID, "consecutive duplicates must have distinct Song.id")

        let host = hostAndLayOut(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness))
        defer { host.view.window?.isHidden = true }

        var sawFirst = false
        for _ in 0..<25 {
            if host.view.renderedLabels.contains("First Spin"), host.view.renderedLabels.contains(L10n.bestPart) {
                sawFirst = true
                break
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        XCTAssertTrue(sawFirst, "expected 'First Spin' and '\(L10n.bestPart)' on first entry")

        // Advance to the back-to-back duplicate (same videoId, new queueEntryId): wait until
        // SwiftUI has flushed the new entry to the rendered tree and settled past onChange
        // (which calls clearHighlight) + .task(id: highlightKey) before checking the button.
        XCTAssertTrue(harness.player.next())
        await waitUntil("second duplicate starts") { harness.player.currentSong?.id == secondEntryID }

        var renderedSecond = false
        for _ in 0..<25 {
            if host.view.renderedLabels.contains("Second Spin") {
                renderedSecond = true
                break
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        XCTAssertTrue(renderedSecond, "expected SwiftUI to render 'Second Spin' after next()")

        // Settle past onChange(of: currentSong?.id) -> clearHighlight() and .task(id: highlightKey)
        // reload so a stale pre-update label cannot produce a false green.
        try? await Task.sleep(for: .milliseconds(400))
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()

        XCTAssertTrue(
            host.view.renderedLabels.contains(L10n.bestPart),
            "expected '\(L10n.bestPart)' to stay visible after settling on consecutive duplicate entry: \(host.view.renderedLabels)"
        )
        XCTAssertEqual(fetches.value, 1, "consecutive duplicate should hit ReplayHighlights in-memory cache")
    }

    func testNowPlayingScreenShowsBestPartButtonOnlyWhenEnabledAndReliable() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        var song = try harness.playerSong("5NV6Rdv1a3I", seconds: 8)
        song.durationText = "4:00"
        let peakedData = try makeHeatmapJSON(bumpRange: 40...50)

        let reliableHighlights = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in peakedData },
            fetchSyncedCues: { _, _ in [] }
        )
        let app = makeApp(settings: harness.settings, highlights: reliableHighlights)
        app.router.nowPlaying.open()
        AppSettings.shared.lastPlayerScreen = .main
        harness.settings.showBestPart = true
        harness.player.play([song])
        await waitUntil("song starts") { harness.player.currentSong?.videoId == song.videoId }

        let host = hostAndLayOut(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness))
        defer { host.view.window?.isHidden = true }

        // Wait for async highlight task to attach the Best Part button.
        var sawButton = false
        for _ in 0..<25 {
            if host.view.renderedLabels.contains(L10n.bestPart) {
                sawButton = true
                break
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        XCTAssertTrue(sawButton, "expected '\(L10n.bestPart)' in \(host.view.renderedLabels)")

        // Turning off showBestPart hides the button.
        harness.settings.showBestPart = false
        var hidButton = false
        for _ in 0..<20 {
            if !host.view.renderedLabels.contains(L10n.bestPart) {
                hidButton = true
                break
            }
            try? await Task.sleep(for: .milliseconds(80))
        }
        XCTAssertTrue(hidButton, "button must hide when showBestPart is false")
    }

    func testNowPlayingScreenHidesBestPartButtonOnFlatCurve() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        var song = try harness.playerSong("5NV6Rdv1a3I", seconds: 8)
        song.durationText = "4:00"
        let flatData = try makeHeatmapJSON(bumpRange: nil)

        let flatHighlights = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in flatData },
            fetchSyncedCues: { _, _ in [] }
        )
        let app = makeApp(settings: harness.settings, highlights: flatHighlights)
        app.router.nowPlaying.open()
        AppSettings.shared.lastPlayerScreen = .main
        harness.settings.showBestPart = true
        harness.player.play([song])
        await waitUntil("song starts") { harness.player.currentSong?.videoId == song.videoId }

        let host = hostAndLayOut(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness))
        defer { host.view.window?.isHidden = true }

        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(
            host.view.renderedLabels.contains(L10n.bestPart),
            "flat curve must never show Best Part button: \(host.view.renderedLabels)")
    }

    private func makeApp(settings: AppSettings, highlights: ReplayHighlights) -> AppModel {
        var launch = AppLaunchOptions()
        launch.restoresQueue = false
        launch.integratesWithSystem = false
        launch.isUITest = true
        let suite = "bitchord.highlights.history.\(UUID().uuidString)"
        return AppModel(
            settings: settings,
            likeState: LikeState(),
            searchHistory: SearchHistory(defaults: UserDefaults(suiteName: suite)!),
            network: NetworkMonitor(),
            innerTube: InnerTubeClient(),
            audioCache: nil,
            launch: launch,
            replayHighlights: highlights
        )
    }
}

// MARK: - Test helpers

private actor HighlightAsyncGate<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private var parkedContinuation: CheckedContinuation<Void, Never>?
    private var parked = false

    func wait() async -> Value {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.parked = true
            self.parkedContinuation?.resume()
            self.parkedContinuation = nil
        }
    }

    func waitUntilParked() async {
        if parked { return }
        await withCheckedContinuation { continuation in
            self.parkedContinuation = continuation
        }
    }

    func resume(with value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}

private final class HighlightFetchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private final class HighlightLockedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool
    init(_ initial: Bool) { storage = initial }
    var value: Bool {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

private final class HighlightMutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    var now: Date { lock.withLock { date } }
    func advance(days: Double) {
        lock.withLock { date = date.addingTimeInterval(days * 86_400) }
    }
}
