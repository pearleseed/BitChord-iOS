import AVFoundation
import XCTest

@testable import Playback

/// A raw FLAC plays from the top as opened, which is exact and quick. Anything landing mid-song
/// opens it precisely timed, or its clock stays off from the sound.
@MainActor
final class PreciseTimingTests: EngineTestCase {
    private func flac(_ seconds: Double, name: String) throws -> PlayableItem {
        let url = directory.appendingPathComponent("\(name).flac")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 2,
            AVEncoderBitDepthHintKey: 16
        ]
        // In a scope: the file is finished when it closes.
        do {
            let file = try AVAudioFile(
                forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let frames = AVAudioFrameCount(seconds * 44_100)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            buffer.frameLength = frames
            for channel in 0..<2 {
                for index in 0..<Int(frames) {
                    buffer.floatChannelData![channel][index] = 0.3 * Float(sin(Double(index) * 0.06))
                }
            }
            try file.write(from: buffer)
        }
        return .file(url, id: name)
    }

    func testAPlayFromTheTopOpensItPlainly() async throws {
        let song = try flac(8, name: "precise-top")
        let testHarness = harness(queue: [song])
        testHarness.engine.load(song, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { testHarness.engine.isPlaying }
        let entry = try XCTUnwrap(testHarness.engine.active.current)
        XCTAssertFalse(entry.isPreciselyTimed)

        // The top is exact as it stands: no reopening for it.
        testHarness.engine.seek(to: 0)
        XCTAssertTrue(testHarness.engine.active.current === entry)
    }

    func testAMidSongSeekReopensItOnce() async throws {
        let song = try flac(12, name: "precise-seek")
        let testHarness = harness(queue: [song])
        testHarness.engine.load(song, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { testHarness.engine.isPlaying }
        let plain = try XCTUnwrap(testHarness.engine.active.current)

        testHarness.engine.seek(to: 6)
        XCTAssertEqual(testHarness.engine.position, 6, "where the listener asked, through the reopening")
        await waitUntil("reopened and playing", timeout: 10) {
            testHarness.engine.active.current !== plain && testHarness.engine.active.current?.isPreciselyTimed == true
                && testHarness.engine.isPlaying
        }
        XCTAssertEqual(testHarness.engine.position, 6, accuracy: 1)
        XCTAssertEqual(testHarness.delegate.changes.map(\.reason), [.requested], "the same song, not a new one")

        let precise = try XCTUnwrap(testHarness.engine.active.current)
        testHarness.engine.seek(to: 2)
        XCTAssertTrue(testHarness.engine.active.current === precise, "the next seek just seeks")
    }

    func testASeekInAFileThatKnowsItsTimingDoesNotReopen() async throws {
        let song = try tone(8, name: "precise-caf")
        let testHarness = harness(queue: [song])
        testHarness.engine.load(song, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { testHarness.engine.isPlaying }
        let entry = try XCTUnwrap(testHarness.engine.active.current)
        testHarness.engine.seek(to: 4)
        XCTAssertTrue(testHarness.engine.active.current === entry)
    }

    func testASwapOpensItsCopyPreciselyTimed() async throws {
        let current = try tone(20, name: "precise-swap-current")
        let better = try flac(20, name: "precise-swap-better")
        let testHarness = harness(queue: [current])
        testHarness.engine.load(current, playWhenReady: true)
        await waitUntil("playing", timeout: 10) { testHarness.engine.isPlaying && testHarness.engine.position > 0.5 }

        testHarness.engine.replaceCurrent(with: better)

        await waitUntil("the copy is swapped in", timeout: 20) { testHarness.engine.currentItem?.id == better.id }
        XCTAssertEqual(testHarness.engine.active.current?.item.id, better.id)
        XCTAssertEqual(testHarness.engine.active.current?.isPreciselyTimed, true)
    }
}
