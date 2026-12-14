import AVFoundation
import Lyrics
import XCTest

@testable import BitChord

extension LyricsShareTests {
    private func movieRequest() throws -> LyricsShareRequest {
        let picker = LyricsShareController()
        picker.configure(
            song: song, trackKey: song.videoId, lines: lines(["one", "two", "three"]),
            subLines: nil, artworkUrl: nil, source: .biniLyrics)
        picker.pick(0)
        picker.toggle(2)
        picker.share()
        return try XCTUnwrap(picker.request)
    }

    func testSilentMovieWithoutCoverAndCleanup() async throws {
        var request = try movieRequest()
        request.song.videoId = "local:import:test"
        request.song.localUri = "file:///missing.wav"
        let movie = try await LyricsMovie.make(request, story: true, logo: false, audio: true)
        defer { movie.remove() }
        let asset = AVURLAsset(url: movie.url)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 5, accuracy: 0.01)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(video.count, 1)
        XCTAssertTrue(audio.isEmpty)
        movie.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: movie.url.deletingLastPathComponent().path))
    }

    func testOnlyImportedAudioCanBeMixed() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100 * 9))
            buffer.frameLength = buffer.frameCapacity
            let samples = try XCTUnwrap(buffer.floatChannelData)[0]
            for frame in 0..<Int(buffer.frameLength) {
                samples[frame] = 0.1 * sin(Float(frame) * 0.06)
            }
            try file.write(from: buffer)
        }
        var request = try movieRequest()
        request.song.localUri = url.absoluteString
        XCTAssertNil(request.importedAudio)
        request.song.videoId = "local:import:test"
        let movie = try await LyricsMovie.make(request, story: false, logo: true, audio: true)
        defer { movie.remove() }
        let asset = AVURLAsset(url: movie.url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(tracks.count, 1)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 5, accuracy: 0.06)
    }

    func testRestrictedAndCancelledMoviesLeaveNoFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var denied = try movieRequest()
        denied.source = .spicyLyrics
        do {
            _ = try await LyricsMovie.make(denied, story: false, logo: true, audio: false, root: root)
            XCTFail("Restricted movie")
        } catch LyricsMovie.Failure.unavailable {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        let request = try movieRequest()
        let job = Task {
            try await LyricsMovie.make(request, story: false, logo: true, audio: false, root: root)
        }
        for _ in 0..<1000 {
            if try !FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        job.cancel()
        do {
            _ = try await job.value
            XCTFail("Cancelled movie")
        } catch is CancellationError {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }
}
