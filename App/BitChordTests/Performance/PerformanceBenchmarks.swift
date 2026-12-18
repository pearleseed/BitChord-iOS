import AudioDSP
import Automix
import BitChordCore
import Downloads
import Replay
import Theming
import XCTest

@testable import BitChord

final class PerformanceBenchmarks: XCTestCase {
    private var fastMeasureOptions: XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        return options
    }

    func testAudioDSPChainRenderPerformance() {
        let chain = DSPChain()
        chain.configure(sampleRate: 48_000, channelCount: 2)
        var eq = EqualizerSettings()
        eq.isEnabled = true
        eq.mode = .manual
        eq.bandsDb = [3.0, 2.0, 1.0, 0.0, 1.5, 2.5, 3.0]
        chain.apply(
            AudioDSPSettings(
                equalizer: eq,
                spatialAudio: true,
                loudnessNormalization: true,
                loudnessAdjustmentMillibels: 300
            )
        )

        let frameCount = 4_096
        let channelCount = 2
        var samples = [Float](repeating: 0.25, count: frameCount * channelCount)

        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()], options: fastMeasureOptions) {
            samples.withUnsafeMutableBufferPointer { buffer in
                guard let baseAddress = buffer.baseAddress else { return }
                let channels = DSPChannels(
                    interleaved: baseAddress,
                    channelCount: channelCount,
                    frameCount: frameCount
                )
                for block in 0..<200 {
                    chain.process(channels, sourceFramePosition: Int64(block * frameCount))
                }
            }
        }
    }

    func testArtworkPixelsBoxBlurPerformance() {
        var raw = [UInt32]()
        raw.reserveCapacity(128 * 128)
        for index in 0..<(128 * 128) {
            let color: UInt32 = (index % 2 == 0) ? 0xFFE6_3946 : 0xFF1D_3557
            raw.append(color)
        }
        let pixels = ArtworkPixels(width: 128, height: 128, argb: raw)

        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()], options: fastMeasureOptions) {
            for _ in 0..<20 {
                let blurred = pixels.boxBlurred(passes: 3)
                XCTAssertEqual(blurred.width, 128)
            }
        }
    }

    func testMp4TaggerStreamingPerformance() throws {
        let dir = makeTemporaryDirectory(self)
        let sourceURL = try TestAudio.tone(seconds: 3.0, format: .m4a, in: dir, name: "bench-source")
        let destinationURL = dir.appending(path: "bench-tagged.m4a")

        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()], options: fastMeasureOptions) {
            try? FileManager.default.removeItem(at: destinationURL)
            let ok = Mp4Tagger.tagStreaming(
                from: sourceURL,
                to: destinationURL,
                title: "Benchmark Track",
                artist: "BitChord",
                album: "Benchmarks",
                lyrics: "[00:01.00]Benchmark lyric",
                cover: nil,
                coverIsPng: false
            )
            XCTAssertTrue(ok)
        }
    }

    func testReplayListeningStatsSQLiteFlushPerformance() {
        let dir = makeTemporaryDirectory(self)
        let store = JSONFileStore(directory: dir)
        let fixedDate = Date(timeIntervalSince1970: 1_774_000_000)

        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()], options: fastMeasureOptions) {
            let stats = ReplayListeningStats(store: store, now: { fixedDate })
            for index in 0..<100 {
                let song = Song(
                    videoId: "bench-\(index)",
                    title: "Track \(index)",
                    artist: "Artist \(index % 10)"
                )
                stats.replayRecord(song, playedMs: 30_000, countsAsPlay: true, at: fixedDate)
            }
            stats.replayFlush()
            let summary = stats.summary(for: .allTime, today: fixedDate)
            XCTAssertGreaterThan(summary.totalMs, 0)
        }
    }

    func testAutomixAnalysisStoreSQLiteRoundTripPerformance() {
        let dir = makeTemporaryDirectory(self)
        let store = AutomixAnalysisStore(directory: dir)

        measure(metrics: [XCTClockMetric(), XCTMemoryMetric()], options: fastMeasureOptions) {
            for index in 0..<20 {
                let trackID = "bench-track-\(index)"
                let analysis = TrackAnalysis(
                    status: TrackAnalysis.statusReady,
                    trackId: trackID,
                    duration: 210,
                    bpm: 124,
                    beatInterval: 60.0 / 124.0,
                    beatConfidence: 0.9,
                    mixInTime: 12,
                    mixOutTime: 190
                )
                store.save(trackID, analysis)
                XCTAssertNotNil(store.load(trackID))
            }
        }
    }
}
