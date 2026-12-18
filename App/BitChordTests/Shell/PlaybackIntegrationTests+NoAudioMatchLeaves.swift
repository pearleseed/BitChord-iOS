import AVFoundation
import AudioCache
import Automix
import BitChordCore
import Foundation
import ListenTogether
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Sources
import XCTest

@testable import BitChord

extension VersionSwitchWiringTests {

    func testNoAudioMatchLeavesTheVideoPlayingWithoutANotice() async throws {
        let harness = PlayerHarness(test: self)
        var video = try harness.song("musicNoMatchVid", seconds: 15)
        video.isVideo = true
        var looks = 0
        harness.player.versionFinder = { _ in
            looks += 1
            return nil
        }
        harness.settings.preferMusicOnly = true

        harness.player.play([video], startAt: 0)

        await waitUntil("the automatic look happens") { looks >= 1 }
        await waitUntil("the video keeps playing") {
            harness.player.currentSong?.videoId == video.videoId && harness.engine.isPlaying
        }
        XCTAssertNil(harness.player.notice, "a missed match is silent on the automatic path")
    }

    func testAVideoTheListenerSwitchedBackToIsNotConvertedAgainUntilTheSongChanges() async throws {
        let harness = PlayerHarness(test: self)
        var first = try harness.song("keptFirstVideo", seconds: 15)
        first.isVideo = true
        let firstAudio = try harness.song("keptFirstAudio", seconds: 15)
        var second = try harness.song("keptSecondVide", seconds: 15)
        second.isVideo = true
        let secondAudio = try harness.song("keptSecondAud", seconds: 15)
        let cuts = [
            first.videoId: firstAudio, firstAudio.videoId: first,
            second.videoId: secondAudio, secondAudio.videoId: second
        ]
        harness.player.versionFinder = { song in cuts[song.videoId] }
        harness.settings.preferMusicOnly = true

        harness.player.play([first], startAt: 0)
        await waitUntil("the first video converts") {
            harness.player.currentSong?.videoId == firstAudio.videoId && harness.engine.isPlaying
        }

        // Back to the video by hand (the menu's "Convert to video").
        await harness.player.switchVersion()
        await waitUntil("the video is back") {
            harness.player.currentSong?.videoId == first.videoId && harness.engine.isPlaying
        }
        await settleAsyncTasks(ticks: 16)
        XCTAssertEqual(
            harness.player.currentSong?.videoId, first.videoId,
            "a video the listener switched back to is not converted again")
        XCTAssertNil(harness.player.notice)

        // The song changes: the preference applies to the next video, and to the kept one once
        // it comes back.
        harness.player.play([second], startAt: 0)
        await waitUntil("the second video converts") {
            harness.player.currentSong?.videoId == secondAudio.videoId && harness.engine.isPlaying
        }
        harness.player.play([first], startAt: 0)
        await waitUntil("the first video converts again") {
            harness.player.currentSong?.videoId == firstAudio.videoId && harness.engine.isPlaying
        }
    }

    /// A playlist of music videos with music-only on: the first converts from its top with nothing
    /// measured, and the next ones are already songs by the time they play, so the engine preloads
    /// the songs themselves and each advance is as quick as any other track's.
    func testTheNextVideosAreConvertedWhileTheCurrentTrackPlays() async throws {
        let harness = PlayerHarness(test: self)
        var first = try harness.song("aheadFirstVid", seconds: 15)
        first.isVideo = true
        let firstAudio = try harness.song("aheadFirstAud", seconds: 15)
        var second = try harness.song("aheadSecndVid", seconds: 15)
        second.isVideo = true
        let secondAudio = try harness.song("aheadSecndAud", seconds: 15)
        let cuts = [first.videoId: firstAudio, second.videoId: secondAudio]
        harness.player.versionFinder = { song in cuts[song.videoId] }
        var measured = 0
        harness.player.versionAligner = { _, _ in
            measured += 1
            return 4_000
        }
        harness.settings.smartVersionAlignment = true
        harness.settings.preferMusicOnly = true

        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first video converts") {
            harness.player.currentSong?.videoId == firstAudio.videoId && harness.engine.isPlaying
        }
        XCTAssertEqual(measured, 0, "converted at its start: the song plays from its top, nothing is measured")
        XCTAssertLessThan(harness.player.position, 3, "from the top, not 4 s in")
        await waitUntil("the next video is already its audio version") {
            harness.player.songs.last?.videoId == secondAudio.videoId
        }
        await waitUntil("the engine preloads the song itself") {
            harness.engine.upcomingItem?.song?.videoId == secondAudio.videoId
        }
    }

    /// A video that arrives by crossfade becomes the playing song at the hand-over, while the mix is
    /// still running and the swap is refused. It must be converted when the mix ends.
    func testAVideoThatArrivesByCrossfadeIsConvertedOnceTheMixIsOver() async throws {
        let harness = PlayerHarness(test: self)
        harness.settings.crossfadeSeconds = 2
        let first = try harness.song("mixFirstAudio", seconds: 8)
        var video = try harness.song("mixArrivesVid", seconds: 12)
        video.isVideo = true
        let audio = try harness.song("mixArrivesAud", seconds: 12)
        // The look-ahead found nothing in time (it answers only for the video once it is playing),
        // so the video really does reach the mix as a video.
        harness.player.versionFinder = { song in
            song.videoId == video.videoId && harness.player.currentSong?.videoId == video.videoId
                && !harness.engine.isTransitioning ? audio : nil
        }
        harness.settings.preferMusicOnly = true

        harness.player.play([first, video], startAt: 0)
        await waitUntil("the video arrives by crossfade", timeout: 20) {
            harness.player.currentSong?.videoId == video.videoId
        }

        await waitUntil("the mix ends and the audio version plays", timeout: 20) {
            harness.player.currentSong?.videoId == audio.videoId && harness.engine.isPlaying
                && !harness.engine.isTransitioning
        }
        XCTAssertNil(harness.player.notice)
    }

    func testADeadlineAnswersOnTimeEvenWhenTheWorkIgnoresCancellation() async {
        // The alignment's 30 s and the upgrade proof's 20 s are Kotlin's withTimeoutOrNull: they
        // must not wait for a decode or an AVFoundation load that doesn't check for cancellation.
        let started = ContinuousClock.now
        let late: Int? = await withDeadline(.milliseconds(200)) {
            blockThread(seconds: 2)
            return 1
        }
        XCTAssertNil(late)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))
        let quick: Int? = await withDeadline(.seconds(5)) { 7 }
        XCTAssertEqual(quick, 7)
    }

    func testTheAlignedPositionIsClampedToTheOtherCut() {
        XCTAssertEqual(PlayerController.alignedPosition(sourceMs: 2_000, offsetMs: -6_500), 0, "never before the start")
        XCTAssertEqual(
            PlayerController.alignedPosition(sourceMs: 200_000, offsetMs: 30_000, targetDurationMs: 210_000), 209_000,
            "never past the other cut's last second")
        XCTAssertEqual(
            PlayerController.alignedPosition(sourceMs: 60_000, offsetMs: 6_500, targetDurationMs: 210_000), 66_500)
    }

    func testTheRealAlignerMeasuresTheVideosIntroAndTheSwitchAppliesIt() async throws {
        // Two local cuts of the same "recording": the video carries 3 s of intro in front.
        let harness = PlayerHarness(test: self)
        harness.settings.smartVersionAlignment = true
        let songURL = try TestAudio.pattern(seconds: 50, in: harness.directory, name: "cutSong")
        let videoURL = try TestAudio.pattern(seconds: 50, leadingSilence: 3, in: harness.directory, name: "cutVideo")
        let song = Song(
            videoId: "alignSong01", title: "Cut", artist: "Band", durationText: "0:50", localUri: songURL.absoluteString
        )
        let video = Song(
            videoId: "alignVideo1", title: "Cut (Official Video)", artist: "Band", durationText: "0:53",
            isVideo: true, localUri: videoURL.absoluteString)
        let service = VersionAlignmentService(
            aligner: VersionAudioAligner(),
            cache: nil,
            renditions: nil,
            headSource: { _ in nil },
            remoteStream: { _ in nil }
        )
        service.publishStatus(to: harness.player)
        harness.player.versionFinder = { _ in video }
        harness.player.versionAligner = { source, target in await service.offset(from: source, to: target) }
        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }
        harness.player.seek(to: 5)
        await waitUntil("at 5 s") { harness.player.position >= 5 }
        // Paused, so the playhead stays put however long the measurement takes.
        harness.player.pause()
        await waitUntil("paused") { !harness.engine.isPlaying }
        let pausedAt = harness.player.position

        await harness.player.switchVersion()

        await waitUntil("the status reaches the player") { harness.player.versionAlignment?.phase == .aligned }
        let status = try XCTUnwrap(harness.player.versionAlignment)
        XCTAssertEqual(status.sourceId, song.videoId)
        XCTAssertEqual(status.targetId, video.videoId)
        XCTAssertEqual(Double(status.offsetMs ?? 0), 3_000, accuracy: 60, "the intro is measured, not assumed")
        XCTAssertTrue(status.concerns(video.videoId))
        await waitUntil("the video is loaded") {
            harness.engine.currentItem?.song?.videoId == video.videoId && !harness.engine.isBuffering
        }
        XCTAssertEqual(harness.player.position, pausedAt + 3, accuracy: 0.15, "5 s into the song is 8 s into the video")
        XCTAssertFalse(harness.engine.playWhenReady, "a paused switch stays paused")

        // Switching back recalls the reversed offset instead of measuring again.
        harness.player.versionFinder = { _ in song }
        await harness.player.switchVersion()
        await waitUntil("recalled") { harness.player.versionAlignment?.fromCache == true }
        XCTAssertEqual(Double(harness.player.versionAlignment?.offsetMs ?? 0), -3_000, accuracy: 60)
    }

    func testASecondSwitchToTheSameCounterpartDoesNotSilenceTheMeasurementsPhases() async throws {
        let harness = PlayerHarness(test: self)
        let songURL = try TestAudio.pattern(seconds: 50, in: harness.directory, name: "joinSong")
        let videoURL = try TestAudio.pattern(seconds: 50, leadingSilence: 3, in: harness.directory, name: "joinVideo")
        let song = Song(
            videoId: "joinSong001", title: "Join", artist: "Band", durationText: "0:50",
            localUri: songURL.absoluteString)
        let video = Song(
            videoId: "joinVideo01", title: "Join (Official Video)", artist: "Band", durationText: "0:53",
            isVideo: true, localUri: videoURL.absoluteString)
        let aligner = VersionAudioAligner()
        let service = VersionAlignmentService(
            aligner: aligner, cache: nil, renditions: nil, headSource: { _ in nil }, remoteStream: { _ in nil })
        let updates = aligner.statusUpdates()
        let phases = Task { () -> [VersionAudioAligner.CutPhase] in
            var seen: [VersionAudioAligner.CutPhase] = []
            for await status in updates {
                guard let phase = status?.phase else { continue }
                seen.append(phase)
                if phase == .aligned || phase == .failed { break }
            }
            return seen
        }

        async let first = service.offset(from: song, to: video)
        async let second = service.offset(from: song, to: video)
        _ = await (first, second)

        let seen = await phases.value
        XCTAssertTrue(seen.contains(.measuring), "the joiner must not cut off the measurement's own phases: \(seen)")
    }
}

// MARK: - Quality upgrade

/// Sources' upgrade search, canned: a better copy per title, and a count of the looks.
final class FakeUpgradeSearch: QualityUpgradeSearching, @unchecked Sendable {
    let lock = NSLock()
    var answers: [String: ResolvedStream] = [:]
    var log: [String] = []
    var delay: Duration = .zero
    var holding = false
    private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    /// Holds every answer until ``release()``, for a test that must act while the look is open.
    func hold() { lock.withLock { holding = true } }
    func release() {
        let pending: [CheckedContinuation<Void, any Error>] = lock.withLock {
            holding = false
            let list = Array(waiters.values)
            waiters.removeAll(keepingCapacity: true)
            return list
        }
        for waiter in pending { waiter.resume() }
    }

    func answer(_ title: String, with stream: ResolvedStream) { lock.withLock { answers[title] = stream } }
    func answer(for title: String) -> ResolvedStream? { lock.withLock { answers[title] } }
    var searchedTitles: [String] { lock.withLock { log } }
    /// Searches ("search") and drops of the completed answers ("clear"), in order.
    var trail: [String] { lock.withLock { steps } }
    private var steps: [String] = []

    var canSubstituteForYouTube: Bool { true }

    func clearCompletedAnswers() async {
        lock.withLock { steps.append("clear") }
    }

    func findUpgrade(
        for target: QualityUpgrade.Target, playing: StreamFormat?, excluding servedBy: String?,
        isWorthSwapping: @escaping @Sendable (ResolvedStream) -> Bool
    ) async throws -> ResolvedStream? {
        let found: ResolvedStream? = lock.withLock {
            log.append(target.title)
            steps.append("search")
            return answers[target.title]
        }
        if delay > .zero { try await Task.sleep(for: delay) }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result: Result<Void, any Error>? = lock.withLock {
                    if !holding { return .success(()) }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    waiters[id] = continuation
                    return nil
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            let pending = lock.withLock { waiters.removeValue(forKey: id) }
            pending?.resume(throwing: CancellationError())
        }
        return found.flatMap { isWorthSwapping($0) ? $0 : nil }
    }
}

/// Counts the tracks the player reports as started, repeats included.
@MainActor
final class StartCounter: PlaybackEventObserver {
    var videoIds: [String] = []
    var count: Int { videoIds.count }

    func playback(
        didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool,
        previousPositionMs: Int64
    ) {
        videoIds.append(song.videoId)
    }
}

/// How many times the source factory was asked what to request.
final class RequestCounter: @unchecked Sendable {
    let lock = NSLock()
    var count = 0
    func bump() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

/// A connection a test flips, readable inside an observation like the real monitor's status.
@MainActor @Observable
final class FlippableConnection {
    var unmetered = true
}

/// Keeps what the player said about the track a start replaced.
@MainActor
final class PreviousPositionRecorder: PlaybackEventObserver {
    var previousPositionsMs: [Int64] = []

    func playback(
        didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool,
        previousPositionMs: Int64
    ) {
        previousPositionsMs.append(previousPositionMs)
    }
}

/// What the silent proof saw of the upgrade rendition's cache entry, recorded the moment it ran —
/// the one point that is after the warm-ups and before the swap — and where the playhead was.
@MainActor
final class UpgradeWarmSnapshot {
    var ranges: [Range<Int64>] = []
    var requested: [Range<Int64>] = []
    var position: TimeInterval = -1
}

/// What a test says the engine's crossfade is doing, and when the silent proof finished. Time since
/// the last blend ended keeps counting, as the engine's does.
@MainActor
final class CrossfadeStandIn {
    var isRunning = false
    var provedAt: ContinuousClock.Instant?
    private var endedAt: ContinuousClock.Instant?

    func endedSecondsAgo(_ seconds: Double) { endedAt = .now - .seconds(seconds) }

    var reading: QualityUpgradeController.CrossfadeReading {
        .init(isRunning: isRunning, sinceEnded: endedAt.map { (ContinuousClock.now - $0) / .seconds(1) })
    }
}
