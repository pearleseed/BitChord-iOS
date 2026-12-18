import BitChordCore
import InnerTube
import Replay
import SwiftUI
import XCTest

@testable import BitChord

// MARK: - Rendered Now Playing & SongActionsSheet views

extension HighlightJumpTests {
    func testNowPlayingScreenKeepsBestPartAcrossConsecutiveDuplicateQueueEntries() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        var first = try harness.playerSong("5NV6Rdv1a3I", seconds: 30)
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
        harness.settings.lastPlayerScreen = .main
        harness.settings.showBestPart = true
        harness.player.play([first, second])
        await waitUntil("first duplicate starts") { harness.player.currentSong?.videoId == first.videoId }
        let secondEntryID = try XCTUnwrap(harness.player.songs.last?.id)
        XCTAssertNotEqual(harness.player.currentSong?.id, secondEntryID)

        let host = hostInScene(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness), test: self)
        await assertArtworkHasNoBestPart(in: host, waitingForLabel: "First Spin")

        let firstSheet = try await openSongMenu(from: host, expectingIdentifier: "songActions.bestPart")
        XCTAssertTrue(firstSheet.view.renderedLabels.contains { $0.hasPrefix(tr(.bestPart)) })
        host.dismiss(animated: false)
        await waitUntil("song actions sheet dismisses") { host.presentedViewController == nil }

        // Advance to the back-to-back duplicate (same videoId, new queueEntryId): wait until
        // SwiftUI has flushed the new entry and settled past clearHighlight() + .task reload.
        XCTAssertTrue(harness.player.next())
        await waitUntil("second duplicate starts") { harness.player.currentSong?.id == secondEntryID }
        await assertArtworkHasNoBestPart(in: host, waitingForLabel: "Second Spin")

        _ = try await openSongMenu(from: host, expectingIdentifier: "songActions.bestPart")
        XCTAssertEqual(fetches.value, 1, "consecutive duplicate should hit ReplayHighlights in-memory cache")
    }

    func testNowPlayingScreenShowsBestPartInSongMenuOnlyWhenEnabledAndReliable() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        var song = try harness.playerSong("5NV6Rdv1a3I", seconds: 200)
        song.durationText = "4:00"
        let peakedData = try makeHeatmapJSON(bumpRange: 40...50)

        let reliableHighlights = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in peakedData },
            fetchSyncedCues: { _, _ in [] }
        )
        let app = makeApp(settings: harness.settings, highlights: reliableHighlights)
        app.router.nowPlaying.open()
        harness.settings.lastPlayerScreen = .main
        harness.settings.showBestPart = true
        harness.player.play([song])
        await waitUntil("song starts") { harness.player.currentSong?.videoId == song.videoId }

        let landscapeHost = hostInScene(
            NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness),
            test: self,
            size: CGSize(width: 844, height: 390)
        )
        await assertArtworkHasNoBestPart(in: landscapeHost, waitingForLabel: song.title)
        landscapeHost.view.window?.isHidden = true

        let host = hostInScene(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness), test: self)
        await assertArtworkHasNoBestPart(in: host, waitingForLabel: song.title)

        let presented = try await openSongMenu(from: host, expectingIdentifier: "songActions.bestPart")

        harness.settings.showBestPart = false
        await waitUntil("Best Part hides when showBestPart is false") {
            !presented.view.renderedIdentifiers.contains("songActions.bestPart")
        }

        harness.settings.showBestPart = true
        await waitUntil("Best Part reappears when showBestPart is true") {
            presented.view.renderedIdentifiers.contains("songActions.bestPart")
        }
        let foundBestPart = await presented.view.control(identifier: "songActions.bestPart", label: tr(.bestPart))
        let bestPartControl = try XCTUnwrap(
            foundBestPart,
            "missing Best Part control in sheet: \(presented.view.renderedLabels)"
        )
        XCTAssertTrue(bestPartControl.accessibilityActivate())
        await waitUntil("song actions sheet dismisses after tapping Best Part") {
            host.presentedViewController == nil
        }
        await waitUntil("player seeks to highlight") { harness.player.position >= 80 }
    }

    func testNowPlayingScreenHidesBestPartInSongMenuOnFlatCurve() async throws {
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
        harness.settings.lastPlayerScreen = .main
        harness.settings.showBestPart = true
        harness.player.play([song])
        await waitUntil("song starts") { harness.player.currentSong?.videoId == song.videoId }

        let host = hostInScene(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness), test: self)
        await assertArtworkHasNoBestPart(in: host, waitingForLabel: song.title)

        let presented = try await openSongMenu(from: host, expectingIdentifier: "songActions.playNext")
        XCTAssertFalse(
            presented.view.renderedIdentifiers.contains("songActions.bestPart"),
            "flat curve must never show Best Part in song menu")
        XCTAssertFalse(
            presented.view.renderedLabels.contains { $0.hasPrefix(tr(.bestPart)) },
            "flat curve must never show Best Part label: \(presented.view.renderedLabels)")
    }

    func testSongActionsSheetHidesBestPartWhenOpenedFromList() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        let song = try harness.playerSong("5NV6Rdv1a3I", seconds: 200)
        let app = makeNowPlayingApp(settings: harness.settings)
        harness.settings.showBestPart = true
        harness.player.play([song])
        await waitUntil("song is current") { harness.player.currentSong?.videoId == song.videoId }

        let nowPlaying = NowPlayingModel()
        await nowPlaying.loadHighlight(
            for: song, showBestPart: true, currentTrackID: { song.videoId }, lookup: { _ in 95_000 })
        XCTAssertEqual(nowPlaying.highlightStartMs(for: song.videoId, showBestPart: true), 95_000)

        app.router.nowPlaying.close()
        let host = hostInScene(
            SongActionsSheet(song: song, nowPlaying: nowPlaying).nowPlayingEnvironment(app: app, harness: harness),
            test: self
        )
        await waitUntil("song menu renders from list") {
            host.view.renderedIdentifiers.contains("songActions.playNext")
        }
        XCTAssertFalse(
            host.view.renderedIdentifiers.contains("songActions.bestPart"),
            "Best Part must only appear when SongActionsSheet is opened from Now Playing")
    }

    private func assertArtworkHasNoBestPart<V: View>(
        in host: UIHostingController<V>,
        waitingForLabel label: String
    ) async {
        await waitUntil("player renders \(label)") {
            host.view.renderedLabels.contains(label)
        }
        await settleAsyncTasks(ticks: 16)
        XCTAssertFalse(host.view.renderedIdentifiers.contains("nowPlaying.bestPart"))
        XCTAssertFalse(host.view.renderedLabels.contains(tr(.bestPart)))
    }

    private func openSongMenu<V: View>(
        from host: UIHostingController<V>,
        expectingIdentifier identifier: String
    ) async throws -> UIViewController {
        let foundMore = await host.view.control(identifier: "nowPlaying.more", label: tr(.more))
        let moreButton = try XCTUnwrap(
            foundMore,
            "missing more button: \(host.view.renderedLabels)"
        )
        XCTAssertTrue(moreButton.accessibilityActivate())
        await waitUntil("song actions sheet presents \(identifier)") {
            guard let presented = host.presentedViewController, !presented.isBeingPresented else { return false }
            return presented.view.renderedIdentifiers.contains(identifier)
        }
        return try XCTUnwrap(host.presentedViewController)
    }
}

// MARK: - Test helpers

actor HighlightAsyncGate<Value: Sendable> {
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

final class HighlightFetchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

final class HighlightLockedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool
    init(_ initial: Bool) { storage = initial }
    var value: Bool {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }
}

final class HighlightMutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    var now: Date { lock.withLock { date } }
    func advance(days: Double) {
        lock.withLock { date = date.addingTimeInterval(days * 86_400) }
    }
}
