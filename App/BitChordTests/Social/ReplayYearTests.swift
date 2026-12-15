import AVFoundation
import BitChordCore
import PlaybackQueue
import Replay
import SwiftUI
import XCTest

@testable import BitChord

/// Annual Replay stories, isolated clip playback handoff, interruption/late-clip guards, and
/// annual card/poster sharing.
@MainActor
final class ReplayYearTests: XCTestCase {

    // MARK: - Stories, sparse year, navigation, hold, mute, silent fallback

    func testFullAndSparseAnnualStoriesRenderIncludingBusiestDayAndClockSlides() {
        let app = makeSocialApp()
        let full = sampleFullYear()
        XCTAssertTrue(full.slides.contains(.busiestDay))
        XCTAssertTrue(full.slides.contains(.clock))
        XCTAssertEqual(full.slides.last, .summary)

        for slide in [YearSlide.opener, .minutes, .busiestDay, .clock, .artistReveal, .songReveal, .months, .summary] {
            assertSocialRendered(
                hostSocial(ReplayYearSlideView(year: full, slide: slide).socialEnvironment(app)))
        }

        let sparse = sampleSparseYear()
        XCTAssertFalse(sparse.slides.contains(.busiestDay))
        XCTAssertFalse(sparse.slides.contains(.clock))
        XCTAssertFalse(sparse.slides.contains(.months))
        XCTAssertEqual(sparse.slides.last, .summary)

        let clipPlayer = YearClipPlayer { _ in nil }
        assertSocialRendered(
            hostSocial(
                ReplayYearStories(year: sparse, clipPlayer: clipPlayer, onClose: {}).socialEnvironment(app)))
    }

    func testStoryNavigationHoldPauseMuteAndHapticBeats() async {
        let suiteName = "ReplayYearTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let year = sampleFullYear()
        let story = ReplayYearStoryPlayer(year: year, defaults: defaults)
        XCTAssertEqual(story.slide, .opener)
        XCTAssertFalse(story.muted)

        // Mute toggles and persists.
        story.toggleMuted()
        XCTAssertTrue(story.muted)
        XCTAssertTrue(defaults.bool(forKey: ReplayYearStoryPlayer.muteDefaultsKey))
        story.toggleMuted()
        XCTAssertFalse(story.muted)

        // Hold & pause freeze the 15 s clock.
        story.held = true
        XCTAssertTrue(story.tick(5).isEmpty)
        XCTAssertEqual(story.progress, 0)
        story.held = false

        story.paused = true
        XCTAssertTrue(story.tick(5).isEmpty)
        XCTAssertEqual(story.progress, 0)
        story.paused = false

        // Ticking across 1.2 s crosses opener's beats and advances progress.
        let beats = story.tick(1.5)
        XCTAssertEqual(beats, [.soft, .bump])
        XCTAssertEqual(story.progress, 1.5 / 15.0, accuracy: 0.001)

        // Tap right advances; tap left goes back; RTL mirrors.
        story.tap(atX: 300, width: 393)
        XCTAssertEqual(story.slide, .minutes)
        story.tap(atX: 50, width: 393)
        XCTAssertEqual(story.slide, .opener)
        story.tap(atX: 50, width: 393, layoutDirection: .rightToLeft)
        XCTAssertEqual(story.slide, .minutes)

        // Load highlights via ReplayHighlights (offline fallback works deterministically).
        let locator = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in Data() },
            fetchSyncedCues: { _, _ in [] })
        await story.loadHighlights(using: locator)
        XCTAssertFalse(story.building)
        XCTAssertEqual(story.highlights.count, Set(year.clips.values.map(\.videoId)).count)
    }

    func testMissingOrIneligibleClipFallsBackSilentlyWithoutTouchingMainQueue() async {
        let app = makeSocialApp()
        let mainQueueSongs = [
            Song(videoId: "main1", title: "Main One", artist: "Main Artist"),
            Song(videoId: "main2", title: "Main Two", artist: "Main Artist")
        ]
        app.player.play(mainQueueSongs, startAt: 0)
        let queueBefore = app.player.songs
        let indexBefore = app.player.currentIndex

        let clipPlayer = YearClipPlayer { _ in nil } // missing / ineligible clip
        clipPlayer.beginStory(with: app.player)

        let task = clipPlayer.play(
            song: Song(videoId: "missing", title: "Missing", artist: "Nobody", durationText: "0:12"),
            slide: .opener,
            highlightStartMs: 9_000)
        await task?.value

        XCTAssertNil(clipPlayer.activeVideoId)
        XCTAssertFalse(clipPlayer.isClipPlaying)
        XCTAssertEqual(clipPlayer.appliedClipCount, 0)
        XCTAssertEqual(app.player.songs, queueBefore)
        XCTAssertEqual(app.player.currentIndex, indexBefore)

        clipPlayer.endStory(with: app.player)
        XCTAssertEqual(app.player.songs, queueBefore)
        XCTAssertEqual(app.player.currentIndex, indexBefore)
    }

    // MARK: - Playback interruption, new playback takeover & late-clip guard

    func testCleanStoryExitRestoresPriorPlaybackWithoutMutatingQueue() async {
        let app = makeSocialApp()
        let q1 = Song(videoId: "q1", title: "First", artist: "Alpha")
        let q2 = Song(videoId: "q2", title: "Second", artist: "Beta")
        app.player.play([q1, q2], startAt: 1)
        XCTAssertTrue(app.player.playWhenReady)
        XCTAssertEqual(app.player.currentSong?.videoId, "q2")

        let clipPlayer = YearClipPlayer { _ in
            YearClipAsset(url: URL(fileURLWithPath: "/tmp/clip-short.m4a"), durationMs: 12_000)
        }
        clipPlayer.beginStory(with: app.player)
        // Main playback paused, queue untouched.
        XCTAssertFalse(app.player.playWhenReady)
        XCTAssertEqual(app.player.songs.map(\.videoId), ["q1", "q2"])
        XCTAssertEqual(app.player.currentIndex, 1)

        // Short clip clamped cleanly (start 9000, duration 12000 -> length 3000 ms).
        // slide.opener revealAtMs == 1200; highlightStartMs = 9950 -> startMs = max(0, 9950 + 250 - 1200) = 9000.
        let task = clipPlayer.play(
            song: Song(videoId: "clip1", title: "Short Clip", artist: "Clip Artist", durationText: "0:12"),
            slide: .opener,
            highlightStartMs: 9_950)
        await task?.value
        XCTAssertEqual(clipPlayer.lastAppliedStartMs, 9_000)
        XCTAssertEqual(clipPlayer.lastAppliedClipLengthMs, 3_000)
        XCTAssertEqual(clipPlayer.appliedClipCount, 1)

        // Clean exit restores playWhenReady and keeps exact prior queue.
        clipPlayer.endStory(with: app.player)
        XCTAssertEqual(app.player.songs.map(\.videoId), ["q1", "q2"])
        XCTAssertEqual(app.player.currentIndex, 1)
        XCTAssertTrue(app.player.playWhenReady)
    }

    func testLateClipAfterNewerPlaybackRequestIsDiscardedAndNeverRestoresOldQueue() async {
        let app = makeSocialApp()
        let oldSong = Song(videoId: "old1", title: "Old Queue Track", artist: "Past")
        let newSong = Song(videoId: "new1", title: "Fresh Choice", artist: "Now")
        app.player.play([oldSong], startAt: 0)
        XCTAssertEqual(app.player.currentSong?.videoId, "old1")

        // Gate the async clip resolution so a new user playback command lands mid-flight.
        let gate = AsyncClipGate()
        let clipPlayer = YearClipPlayer { _ in
            await gate.wait()
            return YearClipAsset(url: URL(fileURLWithPath: "/tmp/late-clip.m4a"), durationMs: 60_000)
        }
        clipPlayer.beginStory(with: app.player)
        XCTAssertFalse(app.player.playWhenReady)

        let inFlightClip = clipPlayer.play(
            song: Song(videoId: "clipLate", title: "Late Clip", artist: "Story"),
            slide: .minutes,
            highlightStartMs: 20_000)

        // Simulate audio interruption followed by a newer user playback command taking over!
        clipPlayer.handleAudioInterruption(began: true)
        app.player.play([newSong], startAt: 0)
        XCTAssertEqual(app.player.currentSong?.videoId, "new1")
        XCTAssertTrue(app.player.playWhenReady)

        // Now let the late clip load finish!
        await gate.release()
        await inFlightClip?.value

        // Late clip MUST be discarded and never start or override the newer playback.
        XCTAssertEqual(clipPlayer.appliedClipCount, 0)
        XCTAssertEqual(clipPlayer.discardedLateClipCount, 1)
        XCTAssertFalse(clipPlayer.isClipPlaying)
        XCTAssertNil(clipPlayer.activeVideoId)
        XCTAssertEqual(app.player.currentSong?.videoId, "new1")
        XCTAssertEqual(app.player.songs.map(\.videoId), ["new1"])

        // Closing the annual story MUST NOT restore the old queue over the new choice!
        clipPlayer.endStory(with: app.player)
        XCTAssertEqual(app.player.currentSong?.videoId, "new1")
        XCTAssertEqual(app.player.songs.map(\.videoId), ["new1"])
        XCTAssertTrue(app.player.playWhenReady)
    }

    // MARK: - Annual poster rendering & sharing (Photos granted/denied, share sheet)

    func testAnnualCardAndSummaryPostersRenderNineSixteenAndHandlePhotosGrantedAndDenied() async {
        let year = sampleFullYear()

        let summaryPoster = await ReplayYearPoster.render(year: year, slide: .summary, loader: { _ in nil })
        XCTAssertEqual(summaryPoster.size, CGSize(width: 1080, height: 1920))

        let busiestPoster = await ReplayYearPoster.render(year: year, slide: .busiestDay, loader: { _ in nil })
        XCTAssertEqual(busiestPoster.size, CGSize(width: 1080, height: 1920))

        let clockPoster = await ReplayYearPoster.render(year: year, slide: .clock, loader: { _ in nil })
        XCTAssertEqual(clockPoster.size, CGSize(width: 1080, height: 1920))

        // Photos access granted -> saves once, button locks to saved.
        var saveCalls = 0
        let granted = ReplayShareModel(
            draw: { summaryPoster },
            saver: { _ in
                await MainActor.run { saveCalls += 1 }
                return true
            })
        await granted.render()
        XCTAssertTrue(granted.ready)
        XCTAssertTrue(granted.canSave)
        await granted.save()
        XCTAssertTrue(granted.saved)
        XCTAssertFalse(granted.canSave)
        XCTAssertEqual(saveCalls, 1)

        // Photos access denied -> returns false, stays unsaved and retryable without crashing.
        let denied = ReplayShareModel(draw: { busiestPoster }, saver: { _ in false })
        await denied.render()
        await denied.save()
        XCTAssertFalse(denied.saved)
        XCTAssertTrue(denied.canSave)

        // Share sheet view renders cleanly for both card and summary.
        let app = makeSocialApp()
        assertSocialRendered(
            hostSocial(
                ReplayYearShareSheet(year: year, slide: .summary, saver: { _ in true }, loader: { _ in nil })
                    .socialEnvironment(app)))
        assertSocialRendered(
            hostSocial(
                ReplayYearShareSheet(year: year, slide: .busiestDay, saver: { _ in false }, loader: { _ in nil })
                    .socialEnvironment(app)))
    }

    func testDecemberHomeButtonRendersCleanly() {
        let app = makeSocialApp()
        assertSocialRendered(hostSocial(ReplayYearButton(year: 2026, action: {}).socialEnvironment(app)))
    }

    // MARK: - Fixtures

    private func sampleFullYear() -> ReplayYear {
        let summary = SocialSamples.summary(period: .thisYear)
        let monthTops = [
            ReplayMonthTop(month: ReplayMonth(year: 2026, month: 1), song: summary.songs[0]),
            ReplayMonthTop(month: ReplayMonth(year: 2026, month: 6), song: summary.songs[1]),
            ReplayMonthTop(month: ReplayMonth(year: 2026, month: 12), song: summary.songs[2])
        ]
        var dayMs: [String: Int64] = [:]
        if let day = summary.busiestDay {
            dayMs[day] = summary.busiestDayMs
        }
        return ReplayYear(
            year: 2026,
            summary: summary,
            dayMs: dayMs,
            monthTops: monthTops,
            busiestDaySong: summary.songs[1].song)
    }

    private func sampleSparseYear() -> ReplayYear {
        let only = Song(videoId: "only1", title: "Lonely Track", artist: "Soloist")
        let summary = ReplaySummary(
            period: .thisYear,
            label: "2026",
            totalMs: 180_000,
            totalPlays: 1,
            songs: [ReplayRankedSong(song: only, ms: 180_000, plays: 1)],
            artists: [ReplayRankedEntry(title: "Soloist", ms: 180_000, plays: 1)],
            albums: [],
            genres: [],
            hourOfDay: Array(repeating: 0, count: 24),
            busiestDay: nil,
            busiestDayMs: 0,
            distinctSongs: 1,
            distinctArtists: 1,
            distinctAlbums: 0,
            since: "2026-12")
        return ReplayYear(year: 2026, summary: summary, dayMs: [:], monthTops: [], busiestDaySong: nil)
    }
}

private actor AsyncClipGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}
