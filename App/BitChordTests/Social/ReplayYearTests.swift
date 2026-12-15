import AVFoundation
import BitChordCore
import ListenTogether
import PlaybackQueue
import Replay
import Sources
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

        // Top button hit guard covers full button bounds (y up to 80 pt).
        let frameSize = CGSize(width: 393, height: 700)
        XCTAssertTrue(ReplayYearStoryPlayer.isOnControl(CGPoint(x: 340, y: 70), in: frameSize))
        XCTAssertFalse(ReplayYearStoryPlayer.isOnControl(CGPoint(x: 340, y: 90), in: frameSize))

        // Load highlights via ReplayHighlights (offline fallback works deterministically).
        let locator = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in Data() },
            fetchSyncedCues: { _, _ in [] })
        await story.startLoadingHighlights(using: locator)
        XCTAssertFalse(story.building)
        if let firstSong = story.currentSong {
            XCTAssertNotNil(story.highlights[firstSong.videoId])
        }
        story.cancelHighlightLoading()
    }

    func testBuildingGatesOnlyOnFirstCardAndDoesNotBlockOnSlowLaterCards() async throws {
        // Use a rich 12-song year so card 1 (.opener) and later cards all have distinct clips.
        let songs = (1...12).map { idx in
            ReplayRankedSong(
                song: Song(
                    videoId: String(format: "ytClip%05d", idx),
                    title: "Track \(idx)",
                    artist: "Artist \(idx)",
                    durationText: "3:20"),
                ms: Int64(200_000 * (13 - idx)),
                plays: 13 - idx)
        }
        let summary = ReplaySummary(
            period: .thisYear,
            label: "2026",
            totalMs: songs.reduce(0) { $0 + $1.milliseconds },
            totalPlays: songs.reduce(0) { $0 + $1.plays },
            songs: songs,
            artists: songs.map { ReplayRankedEntry(title: $0.song.artist, ms: $0.milliseconds, plays: $0.plays) },
            albums: [],
            genres: [],
            hourOfDay: Array(repeating: 60_000, count: 24),
            busiestDay: "2026-07-04",
            busiestDayMs: 600_000,
            distinctSongs: songs.count,
            distinctArtists: songs.count,
            distinctAlbums: 0,
            since: "2026-01")
        let year = ReplayYear(
            year: 2026,
            summary: summary,
            dayMs: ["2026-07-04": 600_000],
            monthTops: [],
            busiestDaySong: songs[5].song)
        let firstVideoId = try XCTUnwrap(year.slides.first.flatMap { year.clips[$0]?.videoId })
        let otherVideoIds = Set(year.clips.values.map(\.videoId)).subtracting([firstVideoId])
        XCTAssertFalse(otherVideoIds.isEmpty)

        // Later cards block on `laterGate`; card 1 resolves immediately.
        let laterGate = AsyncClipGate()
        let locator = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in Data() },
            fetchSyncedCues: { song, _ in
                if song.videoId != firstVideoId {
                    await laterGate.wait()
                }
                return []
            })

        let story = ReplayYearStoryPlayer(year: year, defaults: nil)
        let startedAt = ContinuousClock.now
        await story.startLoadingHighlights(using: locator, buildTimeout: .seconds(5))
        let elapsed = startedAt.duration(to: .now)

        XCTAssertFalse(story.building)
        XCTAssertNotNil(story.highlights[firstVideoId])
        XCTAssertLessThan(elapsed, .seconds(2))

        // Releasing the gate lets remaining cards populate incrementally in the background.
        await laterGate.release()
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while story.highlights.count < otherVideoIds.count + 1 && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(Set(story.highlights.keys), Set(year.clips.values.map(\.videoId)))
        story.cancelHighlightLoading()

        // If card 1 itself is slow, buildTimeout still opens the story promptly.
        let firstGate = AsyncClipGate()
        let slowLocator = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in Data() },
            fetchSyncedCues: { _, _ in
                await firstGate.wait()
                return []
            })
        let timedStory = ReplayYearStoryPlayer(year: year, defaults: nil)
        let timeoutStart = ContinuousClock.now
        await timedStory.startLoadingHighlights(using: slowLocator, buildTimeout: .milliseconds(60))
        XCTAssertFalse(timedStory.building)
        XCTAssertLessThan(timeoutStart.duration(to: .now), .seconds(1))
        timedStory.cancelHighlightLoading()
        await firstGate.release()
    }

    func testCombinedHoldPauseSuspendedDoesNotResumeClipWhilePausedOrSuspended() async {
        let year = sampleFullYear()
        let story = ReplayYearStoryPlayer(year: year, defaults: nil)
        let clipPlayer = YearClipPlayer { _ in
            YearClipAsset(url: URL(fileURLWithPath: "/tmp/clip-combined.m4a"), durationMs: 30_000)
        }
        clipPlayer.beginStory(with: nil)

        // Start with suspended = true (e.g. VoiceOver active or scene inactive on open).
        story.suspended = true
        XCTAssertTrue(story.isClipHeld)
        clipPlayer.setHeld(story.isClipHeld)

        let load = clipPlayer.play(
            song: Song(videoId: "comb1", title: "Track", artist: "Artist", durationText: "0:30"),
            slide: .opener,
            highlightStartMs: 1_200)
        await load?.value
        XCTAssertFalse(clipPlayer.isClipPlaying)

        // Releasing touch hold while suspended or paused MUST NOT resume clip audio.
        story.held = true
        clipPlayer.setHeld(story.isClipHeld)
        story.held = false
        clipPlayer.setHeld(story.isClipHeld)
        XCTAssertTrue(story.isClipHeld)
        XCTAssertFalse(clipPlayer.isClipPlaying)

        story.paused = true
        story.suspended = false
        clipPlayer.setHeld(story.isClipHeld)
        XCTAssertTrue(story.isClipHeld)
        XCTAssertFalse(clipPlayer.isClipPlaying)

        // Only once all three clear does clip playback resume with full volume.
        story.paused = false
        clipPlayer.setHeld(story.isClipHeld)
        XCTAssertFalse(story.isClipHeld)
        XCTAssertTrue(clipPlayer.isClipPlaying)
        XCTAssertEqual(clipPlayer.activeDeckVolume, 1, accuracy: 0.001)

        clipPlayer.endStory(with: nil)
    }

    func testClipResolvedWhileHeldRestoresVolumeAndPreservesRemainingDurationOnRelease() async {
        let clipPlayer = YearClipPlayer { _ in
            YearClipAsset(url: URL(fileURLWithPath: "/tmp/clip-held.m4a"), durationMs: 9_600)
        }
        clipPlayer.beginStory(with: nil)
        clipPlayer.setHeld(true)

        // slide.opener revealAtMs = 1200 -> highlightStartMs 9950 yields startMs = 9000, remaining = 600 ms.
        let load = clipPlayer.play(
            song: Song(videoId: "held1", title: "Held Clip", artist: "Artist", durationText: "0:10"),
            slide: .opener,
            highlightStartMs: 9_950)
        await load?.value

        XCTAssertFalse(clipPlayer.isClipPlaying)
        XCTAssertEqual(clipPlayer.lastAppliedClipLengthMs, 600)
        XCTAssertEqual(clipPlayer.remainingClipDurationMs, 600)

        // Remaining time MUST NOT tick down while held.
        try? await Task.sleep(for: .milliseconds(250))
        XCTAssertFalse(clipPlayer.isClipPlaying)
        XCTAssertEqual(clipPlayer.remainingClipDurationMs, 600)

        // Releasing hold restores audible volume (1.0) and starts playback.
        clipPlayer.setHeld(false)
        XCTAssertTrue(clipPlayer.isClipPlaying)
        XCTAssertEqual(clipPlayer.activeDeckVolume, 1, accuracy: 0.001)

        // Holding mid-playback cancels fade/stop and resumes audibly on release.
        clipPlayer.setHeld(true)
        XCTAssertFalse(clipPlayer.isClipPlaying)
        XCTAssertGreaterThan(clipPlayer.remainingClipDurationMs, 0)
        clipPlayer.setHeld(false)
        XCTAssertTrue(clipPlayer.isClipPlaying)
        XCTAssertEqual(clipPlayer.activeDeckVolume, 1, accuracy: 0.001)

        clipPlayer.endStory(with: nil)
    }

    func testZeroDurationSongClampsClipLengthFromResolvedAVAssetDuration() async throws {
        let wavURL = try makeSilentWavFile(durationSeconds: 12)
        defer { try? FileManager.default.removeItem(at: wavURL) }

        // Song reconstructed from ReplayTrackEntry has durationMillis == 0.
        let zeroDurationSong = Song(videoId: "stats1", title: "From Stats", artist: "Artist")
        XCTAssertEqual(zeroDurationSong.durationMillis, 0)

        let clipPlayer = YearClipPlayer { _ in
            YearClipAsset(url: wavURL, durationMs: nil)
        }
        clipPlayer.beginStory(with: nil)

        // opener revealAtMs = 1200 -> highlightStartMs 9950 -> startMs = 9000; 12_000 - 9_000 = 3_000 ms.
        let load = clipPlayer.play(song: zeroDurationSong, slide: .opener, highlightStartMs: 9_950)
        await load?.value

        XCTAssertEqual(clipPlayer.lastAppliedStartMs, 9_000)
        XCTAssertEqual(clipPlayer.lastAppliedClipLengthMs, 3_000)
        clipPlayer.endStory(with: nil)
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

    func testPauseQueueEditsAndPartyCommandsSupersedeAnnualStoryRestoration() async {
        // 1. User pause() during the story must NOT be overridden by resuming on story close.
        do {
            let app = makeSocialApp()
            let q1 = Song(videoId: "p1", title: "One", artist: "A")
            let q2 = Song(videoId: "p2", title: "Two", artist: "B")
            app.player.play([q1, q2], startAt: 0)
            XCTAssertTrue(app.player.playWhenReady)

            let clipPlayer = YearClipPlayer { _ in nil }
            clipPlayer.beginStory(with: app.player)
            app.player.pause()
            XCTAssertTrue(clipPlayer.guardState.supersededByNewPlayback)

            clipPlayer.endStory(with: app.player)
            XCTAssertFalse(app.player.playWhenReady)
        }

        // 2. Queue edit (remove) during the story must NOT be undone by restoring the pre-story snapshot.
        do {
            let app = makeSocialApp()
            let q1 = Song(videoId: "e1", title: "One", artist: "A")
            let q2 = Song(videoId: "e2", title: "Two", artist: "B")
            let q3 = Song(videoId: "e3", title: "Three", artist: "C")
            app.player.play([q1, q2, q3], startAt: 0)

            let clipPlayer = YearClipPlayer { _ in nil }
            clipPlayer.beginStory(with: app.player)
            app.player.remove(at: 2)
            XCTAssertTrue(clipPlayer.guardState.supersededByNewPlayback)
            XCTAssertEqual(app.player.songs.map(\.videoId), ["e1", "e2"])

            clipPlayer.endStory(with: app.player)
            XCTAssertEqual(app.player.songs.map(\.videoId), ["e1", "e2"])
        }

        // 3. External Listen Together party command during the story must supersede restoration.
        do {
            let app = makeSocialApp()
            let q1 = Song(videoId: "lt1", title: "Old", artist: "A")
            app.player.play([q1], startAt: 0)

            let clipPlayer = YearClipPlayer { _ in nil }
            clipPlayer.beginStory(with: app.player)
            let bridge = PartyPlaybackBridge(player: app.player)
            let partyTrack = PartyTrack(videoId: "party99", title: "Party Song", artist: "Host")
            let loaded = await bridge.load(tracks: [partyTrack], index: 0, positionMs: 0, startPlaying: true)
            XCTAssertTrue(loaded)
            XCTAssertTrue(clipPlayer.guardState.supersededByNewPlayback)

            clipPlayer.endStory(with: app.player)
            XCTAssertEqual(app.player.songs.map(\.videoId), ["party99"])
            XCTAssertTrue(app.player.playWhenReady)
        }

        // 4. Restoring the stashed personal queue after leaving a party supersedes annual story restoration.
        do {
            let stash = PartyPersonalQueueStash(store: JSONFileStore(directory: makeTemporaryDirectory(self)))
            let harness = PlayerHarness(test: self, partyStash: stash)
            let personal = [
                Song(videoId: "pers1", title: "Personal One", artist: "Me"),
                Song(videoId: "pers2", title: "Personal Two", artist: "Me")
            ]
            harness.player.play(personal, startAt: 0)
            XCTAssertTrue(harness.queue.stashPersonalQueueForParty(positionMs: 0, isPlaying: true))
            harness.queue.setItems(
                [Song(videoId: "party1", title: "Party Track", artist: "Host")], startIndex: 0, playback: .play)

            let clipPlayer = YearClipPlayer { _ in nil }
            clipPlayer.beginStory(with: harness.player)
            XCTAssertFalse(clipPlayer.guardState.supersededByNewPlayback)

            let adapter = PartyQueueStashAdapter(queue: harness.queue, player: harness.player)
            await adapter.clearStash()
            XCTAssertTrue(clipPlayer.guardState.supersededByNewPlayback)
            XCTAssertEqual(harness.player.songs.map(\.videoId), ["pers1", "pers2"])

            clipPlayer.endStory(with: harness.player)
            XCTAssertEqual(harness.player.songs.map(\.videoId), ["pers1", "pers2"])
        }
    }

    func testAudioInterruptionSnapshotsRemainingClipDuration() async {
        let clipPlayer = YearClipPlayer { _ in
            YearClipAsset(url: URL(fileURLWithPath: "/tmp/clip-interrupt.m4a"), durationMs: 20_000)
        }
        clipPlayer.beginStory(with: nil)

        let load = clipPlayer.play(
            song: Song(videoId: "int1", title: "Interrupt Track", artist: "Artist", durationText: "0:20"),
            slide: .opener,
            highlightStartMs: 5_000)
        await load?.value
        XCTAssertTrue(clipPlayer.isClipPlaying)

        clipPlayer.handleAudioInterruption(began: true)
        XCTAssertFalse(clipPlayer.isClipPlaying)
        let remainingAfterInterrupt = clipPlayer.remainingClipDurationMs
        XCTAssertGreaterThan(remainingAfterInterrupt, 0)

        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(
            clipPlayer.remainingClipDurationMs, remainingAfterInterrupt,
            "remaining clip duration must stay frozen during audio interruption")

        clipPlayer.endStory(with: nil)
    }

    func testCancellingStartLoadingHighlightsDuringBuildDoesNotLeakBackgroundTask() async throws {
        let songs = (1...12).map { idx in
            ReplayRankedSong(
                song: Song(
                    videoId: String(format: "ytCan%06d", idx),
                    title: "Track \(idx)",
                    artist: "Artist \(idx)",
                    durationText: "3:20"),
                ms: Int64(200_000 * (13 - idx)),
                plays: 13 - idx)
        }
        let summary = ReplaySummary(
            period: .thisYear,
            label: "2026",
            totalMs: songs.reduce(0) { $0 + $1.milliseconds },
            totalPlays: songs.reduce(0) { $0 + $1.plays },
            songs: songs,
            artists: songs.map { ReplayRankedEntry(title: $0.song.artist, ms: $0.milliseconds, plays: $0.plays) },
            albums: [],
            genres: [],
            hourOfDay: Array(repeating: 60_000, count: 24),
            busiestDay: "2026-07-04",
            busiestDayMs: 600_000,
            distinctSongs: songs.count,
            distinctArtists: songs.count,
            distinctAlbums: 0,
            since: "2026-01")
        let year = ReplayYear(
            year: 2026,
            summary: summary,
            dayMs: ["2026-07-04": 600_000],
            monthTops: [],
            busiestDaySong: songs[5].song)
        _ = try XCTUnwrap(year.slides.first.flatMap { year.clips[$0] })

        let firstGate = AsyncClipGate()
        let locator = ReplayHighlights(
            directory: nil,
            fetchWebNext: { _ in Data() },
            fetchSyncedCues: { _, _ in
                await firstGate.wait()
                return []
            })

        let story = ReplayYearStoryPlayer(year: year, defaults: nil)
        let loadTask = Task {
            await story.startLoadingHighlights(using: locator, buildTimeout: .seconds(5))
        }
        await firstGate.waitUntilParked()
        XCTAssertTrue(story.building)

        loadTask.cancel()
        await loadTask.value
        XCTAssertFalse(story.building)

        await firstGate.release()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(
            story.highlights.isEmpty, "cancelled build must not leave an uncancelled background highlight task")
    }

    func testStreamAssetPreservesHeadersMimeAndCustomHlsLoader() {
        let directStream = ResolvedStream(
            url: URL(string: "https://example.com/audio")!,
            origin: .youtube,
            mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
            headers: ["User-Agent": "BitChordTest"])
        let directAsset = YearClipPlayer.streamAsset(for: directStream)
        XCTAssertEqual(directAsset.url, directStream.url)
        XCTAssertNil(directAsset.resourceLoader.delegate)

        let hlsStream = ResolvedStream(
            url: URL(string: "bitchord-hls://dash/track1.m3u8")!,
            origin: .addon,
            headers: ["Referer": "https://example.com"])
        let hlsAsset = YearClipPlayer.streamAsset(for: hlsStream)
        XCTAssertEqual(hlsAsset.url, hlsStream.url)
        XCTAssertTrue(hlsAsset.resourceLoader.delegate === SourcePlaylistLoader.shared)
    }

    func testLazyClipPlayerFactoryIsNotInvokedDuringViewInit() {
        var buildCount = 0
        let year = sampleSparseYear()
        _ = ReplayYearStories(
            year: year,
            makeClipPlayer: {
                buildCount += 1
                return YearClipPlayer { _ in nil }
            },
            onClose: {})
        XCTAssertEqual(buildCount, 0, "ReplayYearStories must defer YearClipPlayer allocation until presentation")
    }

    func testTwelveMonthYearPreservesAllTwelveMonthsAndHeatmapRespectsCalendarMonthLengths() async {
        let songs = (1...12).map { month in
            ReplayRankedSong(
                song: Song(
                    videoId: String(format: "month%06d", month),
                    title: "Month \(month) Track",
                    artist: "Artist \(month)",
                    durationText: "3:00"),
                ms: Int64(300_000 * (13 - month)),
                plays: 13 - month)
        }
        let monthTops = (1...12).map { month in
            ReplayMonthTop(month: ReplayMonth(year: 2026, month: month), song: songs[month - 1])
        }
        let summary = ReplaySummary(
            period: .thisYear,
            label: "2026",
            totalMs: songs.reduce(0) { $0 + $1.milliseconds },
            totalPlays: songs.reduce(0) { $0 + $1.plays },
            songs: songs,
            artists: songs.map { ReplayRankedEntry(title: $0.song.artist, ms: $0.milliseconds, plays: $0.plays) },
            albums: [],
            genres: [],
            hourOfDay: Array(repeating: 60_000, count: 24),
            busiestDay: "2026-07-04",
            busiestDayMs: 600_000,
            distinctSongs: 12,
            distinctArtists: 12,
            distinctAlbums: 0,
            since: "2026-01")
        let year = ReplayYear(
            year: 2026,
            summary: summary,
            dayMs: ["2026-07-04": 600_000],
            monthTops: monthTops,
            busiestDaySong: songs[6].song)

        let posterLines = ReplayYearPoster.slideBodyLines(year: year, slide: .months)
        XCTAssertEqual(posterLines.count, 12)
        XCTAssertTrue(posterLines[6].contains("Month 7 Track"))
        XCTAssertTrue(posterLines[11].contains("Month 12 Track"))

        let poster = await ReplayYearPoster.render(year: year, slide: .months, loader: { _ in nil })
        XCTAssertEqual(poster.size, CGSize(width: 1080, height: 1920))

        let app = makeSocialApp()
        assertSocialRendered(
            hostSocial(ReplayYearSlideView(year: year, slide: .months).socialEnvironment(app)))

        // Calendar month lengths: non-leap vs leap February, 30-day and 31-day months.
        XCTAssertEqual(YearHeatmapGrid.daysInMonth(2, year: 2025), 28)
        XCTAssertEqual(YearHeatmapGrid.daysInMonth(2, year: 2024), 29)
        XCTAssertEqual(YearHeatmapGrid.daysInMonth(4, year: 2026), 30)
        XCTAssertEqual(YearHeatmapGrid.daysInMonth(12, year: 2026), 31)
    }

    func testRepeatedBeginStoryRemovesPriorObservers() {
        let app1 = makeSocialApp()
        let app2 = makeSocialApp()
        let clipPlayer = YearClipPlayer { _ in nil }

        clipPlayer.beginStory(with: app1.player)
        clipPlayer.beginStory(with: app2.player)

        app1.player.noteUserPlaybackCommand()
        XCTAssertFalse(
            clipPlayer.guardState.supersededByNewPlayback,
            "observer from the first beginStory must be removed before registering the second")

        app2.player.noteUserPlaybackCommand()
        XCTAssertTrue(clipPlayer.guardState.supersededByNewPlayback)
        clipPlayer.endStory(with: app2.player)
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

    /// Writes a minimal valid 8 kHz 8-bit mono PCM WAV file of `durationSeconds` silence for AVAsset duration tests.
    private func makeSilentWavFile(durationSeconds: Int) throws -> URL {
        let sampleRate: UInt32 = 8_000
        let numSamples = sampleRate * UInt32(durationSeconds)
        let dataSize = numSamples
        let chunkSize = 36 + dataSize

        var wav = Data(capacity: Int(44 + dataSize))
        func appendLE(_ value: UInt32) {
            var le = value.littleEndian
            wav.append(Data(bytes: &le, count: 4))
        }
        func appendLE16(_ value: UInt16) {
            var le = value.littleEndian
            wav.append(Data(bytes: &le, count: 2))
        }
        wav.append(contentsOf: "RIFF".utf8)
        appendLE(chunkSize)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendLE(16) // PCM fmt chunk size
        appendLE16(1) // PCM format
        appendLE16(1) // mono
        appendLE(sampleRate)
        appendLE(sampleRate) // byte rate (8-bit mono)
        appendLE16(1) // block align
        appendLE16(8) // bits per sample
        wav.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        wav.append(Data(repeating: 128, count: Int(dataSize)))

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).wav")
        try wav.write(to: url)
        return url
    }
}

private actor AsyncClipGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var parkedWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
            let pending = parkedWaiters
            parkedWaiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
    }

    func waitUntilParked() async {
        if !waiters.isEmpty || released { return }
        await withCheckedContinuation { continuation in
            parkedWaiters.append(continuation)
        }
    }

    func release() {
        released = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
        let parked = parkedWaiters
        parkedWaiters.removeAll()
        for waiter in parked { waiter.resume() }
    }
}
