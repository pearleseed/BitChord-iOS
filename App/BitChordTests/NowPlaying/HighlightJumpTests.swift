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

        // Zero duration clamps to 0 (never past duration).
        XCTAssertEqual(NowPlayingModel.clampedHighlightSeconds(ms: 45_000, duration: 0), 0)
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

    // MARK: - Rendered Now Playing view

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
