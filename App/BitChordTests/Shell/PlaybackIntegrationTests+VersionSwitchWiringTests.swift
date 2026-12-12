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

// MARK: - Song ↔ music video

@MainActor
final class VersionSwitchWiringTests: XCTestCase {

}

extension VersionSwitchWiringTests {
    func testSwitchingVersionsLandsAtTheAlignedPosition() async throws {
        let harness = PlayerHarness(test: self)
        harness.settings.smartVersionAlignment = true
        let song = try harness.song("versionSong", seconds: 20)
        let video = try harness.song("versionVid1", seconds: 26)
        harness.player.versionFinder = { _ in video }
        var asked: [(String, String)] = []
        harness.player.versionAligner = { source, target in
            asked.append((source.videoId, target.videoId))
            try? await Task.sleep(for: .milliseconds(300))
            return 4_000
        }
        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }
        harness.player.seek(to: 3)
        await waitUntil("at 3 s") { harness.player.position >= 3 }

        await harness.player.switchVersion()

        XCTAssertEqual(asked.first?.0, song.videoId)
        XCTAssertEqual(asked.first?.1, video.videoId)
        XCTAssertEqual(harness.player.currentSong?.videoId, video.videoId, "the queue slot now holds the video")
        await waitUntil("the video plays") {
            harness.engine.currentItem?.song?.videoId == video.videoId && harness.engine.isPlaying
        }
        // 3 s in plus the 300 ms the measurement took, plus the 4 s offset.
        XCTAssertGreaterThanOrEqual(harness.player.position, 7.0, "the offset was applied to where the song had got to")
        XCTAssertLessThan(harness.player.position, 9.5)
        XCTAssertFalse(harness.engine.transitionsSuspended, "transitions are back once the swap has landed")
    }

    func testNoVersionSwitchInAListenTogetherParty() async throws {
        // Android refuses the swap in a party: every member plays the same cut.
        let harness = PlayerHarness(test: self)
        let song = try harness.song("partySong01", seconds: 10)
        let video = try harness.song("partyVideo1", seconds: 10)
        var looked = 0
        harness.player.versionFinder = { _ in
            looked += 1
            return video
        }
        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }
        harness.player.isInParty = true

        await harness.player.switchVersion()

        XCTAssertEqual(looked, 0, "nothing is even looked up")
        XCTAssertEqual(harness.player.currentSong?.videoId, song.videoId)
        XCTAssertNil(harness.player.notice, "no \"couldn't find\" for a refusal")
    }

    func testNoCouldntFindWhenTheQueueMovedOnDuringTheLookup() async throws {
        // The lookup is a network round trip; a skip during it is not a failed lookup.
        let harness = PlayerHarness(test: self)
        let first = try harness.song("lookupSong1", seconds: 10)
        let second = try harness.song("lookupSong2", seconds: 10)
        harness.player.versionFinder = { [player = harness.player] _ in
            player.next()
            try? await Task.sleep(for: .milliseconds(200))
            return nil
        }
        harness.player.play([first, second], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }

        await harness.player.switchVersion()

        XCTAssertEqual(harness.player.currentSong?.videoId, second.videoId)
        XCTAssertNil(harness.player.notice, "no \"couldn't find\" about a track that is no longer playing")
    }

    func testTheMusicOnlyPreferenceConvertsAVideoThatStartsPlaying() async throws {
        // The setting is on, so a music video that starts playing becomes its catalogue audio
        // version (MainActivity's LaunchedEffect keyed on the song and the preference).
        let harness = PlayerHarness(test: self)
        var video = try harness.song("musicOnlyVid1", seconds: 20)
        video.isVideo = true
        let audio = try harness.song("musicOnlyAud1", seconds: 20)
        harness.player.versionFinder = { song in song.videoId == video.videoId ? audio : nil }
        harness.settings.preferMusicOnly = true

        harness.player.play([video], startAt: 0)

        await waitUntil("the audio version plays") {
            harness.player.currentSong?.videoId == audio.videoId && harness.engine.isPlaying
        }
        XCTAssertNil(harness.player.notice, "no \"couldn't find\" for an automatic conversion")
        XCTAssertEqual(harness.player.songs.count, 1, "the queue slot now holds the audio version")
    }

    func testAVideoKeepsPlayingWhileTheMusicOnlyPreferenceIsOff() async throws {
        let harness = PlayerHarness(test: self)
        var video = try harness.song("musicOffVideo", seconds: 12)
        video.isVideo = true
        let audio = try harness.song("musicOffAudio", seconds: 12)
        var looks = 0
        harness.player.versionFinder = { _ in
            looks += 1
            return audio
        }

        harness.player.play([video], startAt: 0)
        await waitUntil("the video plays") { harness.engine.isPlaying }
        try await Task.sleep(for: .milliseconds(300))

        XCTAssertEqual(harness.player.currentSong?.videoId, video.videoId)
        XCTAssertEqual(looks, 0, "nothing is even looked up")
        XCTAssertNil(harness.player.notice)
    }

    func testTurningOnTheMusicOnlyPreferenceHoldsTheVideoUntilTheAudioVersionResolves() async throws {
        // Android pauses for the automatic lookup (pauseWhileResolving) and resumes whatever the
        // lookup leaves playing; turning the setting on mid-play must convert the video too.
        let harness = PlayerHarness(test: self)
        var video = try harness.song("musicHoldVideo", seconds: 20)
        video.isVideo = true
        let audio = try harness.song("musicHoldAudio", seconds: 20)
        var looking = false
        var released = false
        harness.player.versionFinder = { _ in
            looking = true
            var waited = 0
            while !released, waited < 400 {
                try? await Task.sleep(for: .milliseconds(20))
                waited += 1
            }
            return audio
        }
        harness.player.play([video], startAt: 0)
        await waitUntil("the video plays") { harness.engine.isPlaying }

        harness.settings.preferMusicOnly = true

        await waitUntil("the audio version is being looked up") { looking }
        XCTAssertFalse(harness.player.playWhenReady, "the video is held while the other cut resolves")
        released = true
        await waitUntil("the audio version plays") {
            harness.player.currentSong?.videoId == audio.videoId && harness.engine.isPlaying
        }
        XCTAssertNil(harness.player.notice, "no \"couldn't find\" for an automatic conversion")
    }

    /// The automatic lookup pauses the video; a skip during it is the listener moving on while
    /// playing, so the next track plays rather than loading into the lookup's pause.
    func testASkipDuringTheMusicOnlyLookupPlaysTheNextTrack() async throws {
        let harness = PlayerHarness(test: self)
        var video = try harness.song("skipHoldVideo", seconds: 20)
        video.isVideo = true
        let audio = try harness.song("skipHoldAudio", seconds: 20)
        let next = try harness.song("skipHoldNext1", seconds: 20)
        var looking = false
        var released = false
        harness.player.versionFinder = { song in
            guard song.videoId == video.videoId else { return nil }
            looking = true
            var waited = 0
            while !released, waited < 400 {
                try? await Task.sleep(for: .milliseconds(20))
                waited += 1
            }
            return audio
        }
        harness.settings.preferMusicOnly = true
        harness.player.play([video, next], startAt: 0)
        await waitUntil("the audio version is being looked up") { looking }
        XCTAssertFalse(harness.player.playWhenReady, "the video is held while the other cut resolves")

        harness.player.next()
        released = true

        await waitUntil("the next track plays") {
            harness.player.currentSong?.videoId == next.videoId && harness.engine.isPlaying
        }
    }

    /// A skip onto a second music video while the first one's lookup still runs: the second is
    /// converted once that lookup ends, rather than refused for good.
    func testASkipOntoAnotherVideoDuringTheMusicOnlyLookupConvertsItToo() async throws {
        let harness = PlayerHarness(test: self)
        var first = try harness.song("twoVideosVid1", seconds: 20)
        first.isVideo = true
        var second = try harness.song("twoVideosVid2", seconds: 20)
        second.isVideo = true
        let firstAudio = try harness.song("twoVideosAud1", seconds: 20)
        let secondAudio = try harness.song("twoVideosAud2", seconds: 20)
        var looking = false
        var released = false
        var reached = false
        harness.player.versionFinder = { song in
            if song.videoId == second.videoId {
                // Nothing ahead of time, so the skip lands on the video itself.
                return reached ? secondAudio : nil
            }
            guard song.videoId == first.videoId else { return nil }
            looking = true
            var waited = 0
            while !released, waited < 400 {
                try? await Task.sleep(for: .milliseconds(20))
                waited += 1
            }
            return firstAudio
        }
        harness.settings.preferMusicOnly = true
        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first video's audio version is being looked up") { looking }

        reached = true
        harness.player.next()
        await waitUntil("on the second video") { harness.player.currentSong?.videoId == second.videoId }
        // Long enough for the second video's own conversion to be asked for, and refused.
        try await Task.sleep(for: .milliseconds(300))
        released = true

        await waitUntil("the second video's audio version plays") {
            harness.player.currentSong?.videoId == secondAudio.videoId && harness.engine.isPlaying
        }
    }

    /// A pause pressed during the automatic lookup is the listener's: the audio version replaces
    /// the video, paused, instead of resuming over them.
    func testAPauseDuringTheMusicOnlyLookupIsKept() async throws {
        let harness = PlayerHarness(test: self)
        var video = try harness.song("pauseHoldVid1", seconds: 20)
        video.isVideo = true
        let audio = try harness.song("pauseHoldAud1", seconds: 20)
        var looking = false
        var released = false
        harness.player.versionFinder = { song in
            guard song.videoId == video.videoId else { return nil }
            looking = true
            var waited = 0
            while !released, waited < 400 {
                try? await Task.sleep(for: .milliseconds(20))
                waited += 1
            }
            return audio
        }
        harness.settings.preferMusicOnly = true
        harness.player.play([video], startAt: 0)
        await waitUntil("the audio version is being looked up") { looking }

        harness.player.pause()
        released = true

        await waitUntil("the audio version replaces the video") { harness.player.currentSong?.videoId == audio.videoId }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(harness.player.playWhenReady, "the listener's pause is kept")
        XCTAssertFalse(harness.engine.isPlaying)
    }

    func testTurningOnTheMusicOnlyPreferenceWithNothingQueuedIsHarmless() async throws {
        let harness = PlayerHarness(test: self)
        XCTAssertTrue(harness.player.songs.isEmpty)

        harness.settings.preferMusicOnly = true
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertNil(harness.player.currentSong)
    }
}
