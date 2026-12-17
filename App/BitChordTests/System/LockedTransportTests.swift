import AudioCache
import AudioDSP
import BitChordCore
import Foundation
import MediaPlayer
import Playback
import PlaybackPolicy
import PlaybackQueue
import XCTest

@testable import BitChord

@MainActor
private final class RecordingNowPlayingCenter: NowPlayingPublishing {
    private(set) var info: [String: Any]?
    private(set) var history: [[String: Any]?] = []
    private(set) var lastState: (isPlaying: Bool, hasItem: Bool)?

    func publish(_ info: [String: Any]?) {
        self.info = info
        history.append(info)
    }

    func publishPlaybackState(isPlaying: Bool, hasItem: Bool) {
        lastState = (isPlaying, hasItem)
    }

    func infos(titled title: String) -> [[String: Any]] {
        history.compactMap { $0 }.filter { ($0[MPMediaItemPropertyTitle] as? String) == title }
    }
}

@MainActor
private final class RecordingProgressObserver: PlaybackEventObserver {
    private(set) var updates: [(song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool)] = []

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        updates.append((song, positionMs, durationMs, isPlaying))
    }
}

@MainActor
private struct LockedTransportHarness {
    let player: PlayerController
    let engine: AudioPlayerEngine
    let queue: PlaybackQueueController
    let resolver: FakeStreamResolver
    let remote: FakeRemoteCommandCenter
    let nowPlaying: RecordingNowPlayingCenter
    let progress: RecordingProgressObserver
    let directory: URL

    init(test: XCTestCase, sampleInterval: TimeInterval = 0.25) {
        let settings = makeTestSettings()
        let facts = StreamFactsBook()
        let processors = [AudioDSPProcessor(facts: facts), AudioDSPProcessor(facts: facts)]
        let remote = FakeRemoteCommandCenter()
        let nowPlaying = RecordingNowPlayingCenter()
        let engine = AudioPlayerEngine(
            configuration: AudioPlayerEngine.Configuration(
                audioProcessorFactory: { deck in processors[deck == .deckA ? 0 : 1] },
                integratesWithSystem: false,
                nowPlayingPublisher: nowPlaying,
                remoteCommandCenter: remote,
                scansAheadForSilence: false,
                positionUpdateInterval: 0.05,
                sampleInterval: sampleInterval
            ))
        let queue = PlaybackQueueController(settings: settings, sleepTimer: SleepTimer())
        let resolver = FakeStreamResolver()
        let factory = PlaybackSourceFactory(
            resolver: resolver, youTube: nil, cache: nil, facts: facts, request: { .playback(.lossless) },
            atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        factory.streamChoice = StreamChoice()
        let player = PlayerController(
            engine: engine, queue: queue, settings: settings, sources: factory, likeState: LikeState(),
            processors: processors)
        let progress = RecordingProgressObserver()
        player.addObserver(progress)

        self.player = player
        self.engine = engine
        self.queue = queue
        self.resolver = resolver
        self.remote = remote
        self.nowPlaying = nowPlaying
        self.progress = progress
        self.directory = makeTemporaryDirectory(test)

        test.addTeardownBlock { @MainActor in engine.shutdown() }
    }

    func song(_ id: String, seconds: Double = 8) throws -> Song {
        let url = try TestAudio.tone(seconds: seconds, format: .m4a, in: directory, name: id)
        resolver.serve(id, from: url, format: StreamFormat(codec: "aac", kbps: 128), origin: .addon)
        return Song(
            videoId: id, title: "Title \(id)", artist: "Artist \(id)",
            durationText: DurationText.format(seconds: Int(seconds)))
    }
}

/// T01: lock-screen remote commands, Now Playing publishing and audio-session interruptions across
/// `PlayerController` and `AudioPlayerEngine`.
@MainActor
final class LockedTransportTests: XCTestCase {
    func testOneAdvancePerCommand() async throws {
        let harness = LockedTransportHarness(test: self, sampleInterval: 0.25)
        let a = try harness.song("lockedTrackA")
        let b = try harness.song("lockedTrackB")
        let c = try harness.song("lockedTrackC")

        harness.player.play([a, b, c], startAt: 0)
        await waitUntil("track A is playing") {
            harness.engine.isPlaying && harness.player.currentSong?.videoId == a.videoId
        }

        XCTAssertEqual(harness.remote.fire(.nextTrack), .success)
        await waitUntil("track B is playing") {
            harness.engine.isPlaying && harness.engine.currentItem?.song?.videoId == b.videoId
        }

        await waitUntil("two Now Playing refreshes and checkpoints for B") {
            let bInfos = harness.nowPlaying.infos(titled: b.title)
            let bCheckpoints = harness.progress.updates.filter { $0.song.videoId == b.videoId && $0.isPlaying }
            let firstElapsed = bInfos.first?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? -1
            let lastElapsed = bInfos.last?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? -1
            return bInfos.count >= 2 && bCheckpoints.count >= 2 && lastElapsed > firstElapsed + 0.25
        }

        XCTAssertEqual(harness.player.currentIndex, 1)
        XCTAssertEqual(harness.player.currentSong?.videoId, b.videoId)
        XCTAssertEqual(harness.engine.currentItem?.song?.videoId, b.videoId)
        let info = try XCTUnwrap(harness.nowPlaying.info)
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, b.title)
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, b.artist)
        let elapsed = try XCTUnwrap(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double)
        XCTAssertGreaterThan(elapsed, 0.2)
        XCTAssertEqual(elapsed, harness.engine.position, accuracy: 0.6)
    }

    func testInterruptionResumeNoResumeAndManualPauseDuringInterruption() async throws {
        let harness = LockedTransportHarness(test: self)
        let a = try harness.song("interruptTrackA")
        let b = try harness.song("interruptTrackB")

        harness.player.play([a, b], startAt: 0)
        await waitUntil("track A is playing") { harness.engine.isPlaying }

        // (a) Interruption ending with shouldResume: true resumes playback.
        harness.engine.handleAudioSessionEvent(.interruptionBegan)
        XCTAssertFalse(harness.engine.playWhenReady)
        await waitUntil("paused on interruption") { !harness.engine.isPlaying }
        harness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertTrue(harness.engine.playWhenReady)
        await waitUntil("resumed after interruption") { harness.engine.isPlaying }

        // (b) Duplicate .interruptionBegan must preserve resume intent when shouldResume: true.
        harness.engine.handleAudioSessionEvent(.interruptionBegan)
        harness.engine.handleAudioSessionEvent(.interruptionBegan)
        XCTAssertFalse(harness.engine.playWhenReady)
        await waitUntil("paused on duplicate interruption") { !harness.engine.isPlaying }
        harness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertTrue(harness.engine.playWhenReady, "duplicate interruptionBegan must preserve resume intent")
        await waitUntil("resumed after duplicate interruption") { harness.engine.isPlaying }

        // (c) Interruption ending with shouldResume: false stays paused; already-paused stays paused.
        harness.engine.handleAudioSessionEvent(.interruptionBegan)
        await waitUntil("paused before shouldResume false") { !harness.engine.isPlaying }
        harness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: false))
        XCTAssertFalse(harness.engine.playWhenReady)
        XCTAssertFalse(harness.engine.isPlaying)

        harness.engine.handleAudioSessionEvent(.interruptionBegan)
        harness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertFalse(harness.engine.playWhenReady, "already paused before interruption must stay paused")

        // (d) Manual pause() and remote .pause during interruption prevent shouldResume: true from resuming.
        harness.player.play()
        await waitUntil("playing before manual pause during interruption") { harness.engine.isPlaying }
        harness.engine.handleAudioSessionEvent(.interruptionBegan)
        await waitUntil("paused on interruption before manual pause") { !harness.engine.isPlaying }
        harness.player.pause()
        harness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertFalse(harness.engine.playWhenReady)
        XCTAssertFalse(harness.engine.isPlaying)

        harness.player.play()
        await waitUntil("playing before remote pause during interruption") { harness.engine.isPlaying }
        harness.engine.handleAudioSessionEvent(.interruptionBegan)
        await waitUntil("paused on interruption before remote pause") { !harness.engine.isPlaying }
        XCTAssertEqual(harness.remote.fire(.pause), .success)
        harness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertFalse(harness.engine.playWhenReady)
        XCTAssertFalse(harness.engine.isPlaying)

        // (e) .outputDeviceUnavailable pauses and stays paused even after .interruptionEnded(shouldResume: true).
        harness.player.play()
        await waitUntil("playing before output device disconnect") { harness.engine.isPlaying }
        harness.engine.handleAudioSessionEvent(.outputDeviceUnavailable)
        XCTAssertFalse(harness.engine.playWhenReady)
        await waitUntil("paused on output device disconnect") { !harness.engine.isPlaying }
        harness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertFalse(harness.engine.playWhenReady)
        XCTAssertFalse(harness.engine.isPlaying)

        // (f) stop() clears obsolete Now Playing metadata and clears resumeAfterInterruption.
        harness.player.play()
        await waitUntil("playing before stop during interruption") { harness.engine.isPlaying }
        XCTAssertNotNil(harness.nowPlaying.info)
        XCTAssertEqual(harness.nowPlaying.lastState?.hasItem, true)

        harness.engine.handleAudioSessionEvent(.interruptionBegan)
        await waitUntil("paused on interruption before stop") { !harness.engine.isPlaying }
        harness.engine.stop()
        XCTAssertNil(harness.nowPlaying.info)
        XCTAssertEqual(harness.nowPlaying.lastState?.hasItem, false)
        XCTAssertEqual(harness.nowPlaying.lastState?.isPlaying, false)

        harness.queue.setItems([b], startIndex: 0, playback: .pause)
        await waitUntil("track B loaded paused") { harness.engine.currentItem?.song?.videoId == b.videoId }
        XCTAssertFalse(harness.engine.playWhenReady)
        harness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertFalse(harness.engine.playWhenReady, "stop() during interruption must clear resumeAfterInterruption")
        XCTAssertFalse(harness.engine.isPlaying)
    }
}
