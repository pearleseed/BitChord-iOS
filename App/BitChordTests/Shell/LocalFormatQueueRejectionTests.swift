import BitChordCore
import Downloads
import Playback
import PlaybackQueue
import XCTest

@testable import BitChord

/// Verifies unsupported local formats (DSF, DFF, WebM/Opus) and truncated local audio files are
/// rejected by PlaybackSourceFactory and PlayerController before entering the playback queue.
@MainActor
final class LocalFormatQueueRejectionTests: XCTestCase {
    private func localSong(id: String, title: String, url: URL) -> Song {
        Song(
            videoId: id,
            title: title,
            artist: "Local Artist",
            localUri: url.absoluteString,
            localPath: url.path(percentEncoded: false)
        )
    }

    func testUnsupportedLocalFormatsAreRejectedBeforeEnteringPlaybackQueue() throws {
        let harness = PlayerHarness(test: self)
        let dsfURL = harness.directory.appending(path: "track.dsf")
        let dffURL = harness.directory.appending(path: "track.dff")
        let webmURL = harness.directory.appending(path: "track.webm")
        try Data("DSD ".utf8 + Data(count: 64)).write(to: dsfURL)
        try Data("FRM8".utf8 + Data(count: 8) + Data("DSD ".utf8) + Data(count: 48)).write(to: dffURL)
        try Data([0x1A, 0x45, 0xDF, 0xA3] + [UInt8](repeating: 0, count: 64)).write(to: webmURL)

        let dsf = localSong(id: LocalMusicImporter.idPrefix + "dsf1", title: "DSF Track", url: dsfURL)
        let dff = localSong(id: LocalMusicImporter.idPrefix + "dff1", title: "DFF Track", url: dffURL)
        let webm = localSong(id: LocalMusicImporter.idPrefix + "webm1", title: "WebM Track", url: webmURL)

        for song in [dsf, dff, webm] {
            XCTAssertFalse(harness.factory.isQueueable(song), "\(song.title) must not be queueable")
            XCTAssertNotNil(harness.factory.localPlaybackRejection(for: song))
        }

        XCTAssertEqual(harness.player.play([dsf, dff, webm], startAt: 0), .ignored)
        XCTAssertTrue(harness.player.songs.isEmpty, "unsupported files must never enter the queue")
        XCTAssertNil(harness.engine.currentItem)
        XCTAssertEqual(harness.player.notice?.message, DownloadsText.localFileUnplayable)

        let source = QueueSource(title: "Local Music", type: .browse)
        XCTAssertEqual(harness.player.playSong(dff, source: source), .ignored)
        XCTAssertEqual(harness.player.playNext([webm]), .ignored)
        XCTAssertEqual(harness.player.addToQueue([dsf]), .ignored)
        XCTAssertEqual(harness.player.queueFromSwipe(webm), .ignored)
        XCTAssertTrue(harness.player.songs.isEmpty)
        XCTAssertNil(harness.engine.currentItem)
    }

    func testTruncatedLocalFilesAreFilteredOutBeforeQueueingWhileValidTrackPlays() async throws {
        let harness = PlayerHarness(test: self)
        let validURL = try TestAudio.tone(seconds: 3, format: .m4a, in: harness.directory, name: "valid")
        let truncatedM4aURL = harness.directory.appending(path: "truncated.m4a")
        try Data(try Data(contentsOf: validURL).prefix(64)).write(to: truncatedM4aURL)

        let validWavURL = try TestAudio.tone(seconds: 2, format: .wav, in: harness.directory, name: "validWav")
        let truncatedWavURL = harness.directory.appending(path: "truncated.wav")
        try Data(try Data(contentsOf: validWavURL).prefix(128)).write(to: truncatedWavURL)

        let validSong = localSong(id: LocalMusicImporter.idPrefix + "valid1", title: "Valid", url: validURL)
        let truncatedM4a = localSong(
            id: LocalMusicImporter.idPrefix + "truncM4a", title: "Truncated M4A", url: truncatedM4aURL)
        let truncatedWav = localSong(
            id: LocalMusicImporter.idPrefix + "truncWav", title: "Truncated WAV", url: truncatedWavURL)

        XCTAssertTrue(harness.factory.isQueueable(validSong))
        XCTAssertFalse(harness.factory.isQueueable(truncatedM4a))
        XCTAssertFalse(harness.factory.isQueueable(truncatedWav))

        // Playing a mixed list at the valid track strips the truncated tracks before queueing
        // without flashing a misleading error toast.
        let playResult = harness.player.play([truncatedM4a, validSong, truncatedWav], startAt: 1)
        XCTAssertEqual(playResult, .done)
        XCTAssertNil(harness.player.notice, "valid mixed-list play must not post an error notice")
        XCTAssertEqual(harness.player.songs.map(\.videoId), [validSong.videoId])
        XCTAssertEqual(harness.player.currentSong?.videoId, validSong.videoId)
        await waitUntil("valid local track plays") { harness.engine.isPlaying }

        // Explicitly tapping the truncated track is refused with a localized error notice and does
        // not overwrite the active queue.
        XCTAssertEqual(harness.player.play([validSong, truncatedM4a], startAt: 1), .ignored)
        XCTAssertEqual(harness.player.notice?.message, DownloadsText.localFileUnplayable)
        XCTAssertEqual(harness.player.songs.map(\.videoId), [validSong.videoId])

        // An empty local file posts the localized empty-file notice when tapped or all-invalid.
        let emptyURL = harness.directory.appending(path: "empty.m4a")
        try Data().write(to: emptyURL)
        let emptySong = localSong(id: LocalMusicImporter.idPrefix + "empty1", title: "Empty", url: emptyURL)
        harness.player.notice = nil
        XCTAssertEqual(harness.player.play([validSong, emptySong], startAt: 1), .ignored)
        XCTAssertEqual(harness.player.notice?.message, DownloadsText.localFileEmpty)
        harness.player.notice = nil
        XCTAssertEqual(harness.player.play([emptySong], startAt: 0), .ignored)
        XCTAssertEqual(harness.player.notice?.message, DownloadsText.localFileEmpty)
    }

    func testPlaybackSourceFactoryRejectsUnsupportedAndTruncatedSavedFilesDirectly() async throws {
        let harness = PlayerHarness(test: self)
        let validURL = try TestAudio.tone(seconds: 2, format: .m4a, in: harness.directory, name: "savedValid")
        let truncatedURL = harness.directory.appending(path: "savedTruncated.m4a")
        try Data(try Data(contentsOf: validURL).prefix(48)).write(to: truncatedURL)

        let song = Song(videoId: "savedTrack01", title: "Saved", artist: "Artist")
        harness.factory.savedFile = { _ in SavedAudioFile(url: truncatedURL, isYouTubeOrigin: false) }

        XCTAssertFalse(harness.factory.isQueueable(song))
        let source = harness.factory.source(for: song)
        switch source {
        case .asset(let factory):
            do {
                _ = try await factory()
                XCTFail("Expected truncated saved file source to throw PlaybackSourceError.unsupportedLocalFile")
            } catch let error as PlaybackSourceError {
                if case .unsupportedLocalFile(let url, _) = error {
                    XCTAssertEqual(url.standardizedFileURL, truncatedURL.standardizedFileURL)
                } else {
                    XCTFail("Expected .unsupportedLocalFile, got \(error)")
                }
            }
        default:
            XCTFail("Expected rejecting .asset factory for truncated saved file, got \(source)")
        }

        harness.factory.savedFile = { _ in SavedAudioFile(url: validURL, isYouTubeOrigin: false) }
        XCTAssertTrue(harness.factory.isQueueable(song))
        if case .file(let url) = harness.factory.source(for: song) {
            XCTAssertEqual(url.standardizedFileURL, validURL.standardizedFileURL)
        } else {
            XCTFail("Expected .file source for valid saved file")
        }
    }

    func testShufflePlayFiltersUnsupportedFilesWithoutDoubleScanning() throws {
        let harness = PlayerHarness(test: self)
        let valid1URL = try TestAudio.tone(seconds: 2, format: .m4a, in: harness.directory, name: "shufValid1")
        let valid2URL = try TestAudio.tone(seconds: 2, format: .m4a, in: harness.directory, name: "shufValid2")
        let valid3URL = try TestAudio.tone(seconds: 2, format: .m4a, in: harness.directory, name: "shufValid3")
        let dsfURL = harness.directory.appending(path: "shufBad.dsf")
        let webmURL = harness.directory.appending(path: "shufBad.webm")
        try Data("DSD ".utf8 + Data(count: 64)).write(to: dsfURL)
        try Data([0x1A, 0x45, 0xDF, 0xA3] + [UInt8](repeating: 0, count: 64)).write(to: webmURL)

        let filesByID: [String: URL] = [
            "shuf-v1": valid1URL,
            "shuf-v2": valid2URL,
            "shuf-v3": valid3URL,
            "shuf-dsf": dsfURL,
            "shuf-webm": webmURL
        ]
        var lookupCounts: [String: Int] = [:]
        harness.factory.savedFile = { song in
            lookupCounts[song.videoId, default: 0] += 1
            return filesByID[song.videoId].map { SavedAudioFile(url: $0, isYouTubeOrigin: false) }
        }

        let validSongs = [
            Song(videoId: "shuf-v1", title: "Valid 1", artist: "Artist"),
            Song(videoId: "shuf-v2", title: "Valid 2", artist: "Artist"),
            Song(videoId: "shuf-v3", title: "Valid 3", artist: "Artist")
        ]
        let unsupportedSongs = [
            Song(videoId: "shuf-dsf", title: "Bad DSF", artist: "Artist"),
            Song(videoId: "shuf-webm", title: "Bad WebM", artist: "Artist")
        ]

        // All-unsupported shuffle is refused cleanly with a localized error notice.
        XCTAssertEqual(harness.player.shufflePlay(unsupportedSongs), .ignored)
        XCTAssertEqual(harness.player.notice?.message, DownloadsText.localFileUnplayable)
        XCTAssertTrue(harness.player.songs.isEmpty)
        XCTAssertEqual(lookupCounts["shuf-dsf"], 1)
        XCTAssertEqual(lookupCounts["shuf-webm"], 1)

        lookupCounts.removeAll()
        harness.player.notice = nil

        // Mixed shuffle strips unsupported files, posts no error notice, and scans each non-playing track only once.
        let mixed = [unsupportedSongs[0], validSongs[0], validSongs[1], unsupportedSongs[1], validSongs[2]]
        XCTAssertEqual(harness.player.shufflePlay(mixed), .done)
        XCTAssertNil(harness.player.notice, "mixed shuffle with playable tracks must not post an error notice")
        XCTAssertEqual(Set(harness.player.songs.map(\.videoId)), Set(validSongs.map(\.videoId)))
        XCTAssertFalse(harness.player.songs.contains { $0.videoId == "shuf-dsf" || $0.videoId == "shuf-webm" })
        XCTAssertEqual(lookupCounts["shuf-dsf"], 1, "shufflePlay must not scan rejected items twice")
        XCTAssertEqual(lookupCounts["shuf-webm"], 1, "shufflePlay must not scan rejected items twice")

        let currentID = try XCTUnwrap(harness.player.currentSong?.videoId)
        let upcomingID = harness.engine.upcomingItem?.song?.videoId
        let nextIndex = harness.player.currentIndex + 1
        let nextQueuedID =
            harness.player.songs.indices.contains(nextIndex) ? harness.player.songs[nextIndex].videoId : nil
        let unpreloaded = validSongs.filter {
            $0.videoId != currentID && $0.videoId != upcomingID && $0.videoId != nextQueuedID
        }
        XCTAssertFalse(unpreloaded.isEmpty, "expected at least one queued track beyond current and preloaded next")
        for song in unpreloaded {
            XCTAssertEqual(
                lookupCounts[song.videoId], 1,
                "shufflePlay must run preflight once per queued track, not twice")
        }
    }
}
