import BitChordCore
import XCTest

@testable import PlaybackPolicy

/// "With EQ on, the dialog shows the signal as altered" (PORTING.md, Audio pipeline dialog).
final class AudioSignalAlterationTests: XCTestCase {
    let flacCD = NerdStats.Snapshot(
        mimeType: "audio/flac", bitrateKbps: 1411, sampleRateHz: 44_100, channels: 2, bitDepth: 16,
        sourceName: "Unified Addon")

    private func outputAt(_ rate: Int) -> AudioOutputStatus.Snapshot {
        var snapshot = AudioOutputStatus.Snapshot()
        snapshot.hardwareSampleRateHz = rate
        return snapshot
    }

    func testNothingRunningAndMatchingRatesIsBitExact() {
        let pipeline = AudioPipeline.build(
            stats: flacCD, output: outputAt(44_100), dsp: .init(loudnessNormalization: false))
        XCTAssertFalse(pipeline.isSignalAltered)
        XCTAssertTrue(pipeline.alterations.isEmpty)
        XCTAssertEqual(pipeline.bitExactVerdict, "Yes (44.1 kHz end to end)")
        XCTAssertEqual(pipeline.stage(.dsp)?.value("Bit-exact"), pipeline.bitExactVerdict)
        XCTAssertEqual(pipeline.stage(.trackInfo)?.value("Source"), "Unified Addon")
        XCTAssertEqual(pipeline.stage(.trackInfo)?.value("Bit Depth"), "16-bit")
    }

    func testTheEqualizerAltersTheSignal() {
        let pipeline = AudioPipeline.build(
            stats: flacCD,
            output: outputAt(44_100),
            dsp: .init(equalizerEnabled: true, equalizerDescription: "Bass boost", loudnessNormalization: false)
        )
        XCTAssertTrue(pipeline.isSignalAltered)
        XCTAssertEqual(pipeline.alterations, [.equalizer])
        XCTAssertEqual(pipeline.bitExactVerdict, "No — equalizer")
        XCTAssertEqual(pipeline.stage(.dsp)?.value("EQ Preset"), "Bass boost")
    }

    /// Normalization only counts when it is applying a gain: switched on for a track YouTube offered
    /// no figure for, it does nothing to the samples.
    func testLoudnessNormalizationAltersOnlyWhenApplyingAGain() {
        var output = outputAt(44_100)
        let idle = AudioPipeline.build(stats: flacCD, output: output, dsp: .init(loudnessNormalization: true))
        XCTAssertFalse(idle.isSignalAltered)

        output.loudnessGainDb = -4.2
        output.loudnessLufs = 3.1
        let applying = AudioPipeline.build(
            stats: flacCD, output: output,
            dsp: .init(loudnessNormalization: true, loudnessModeDescription: "Quiet"))
        XCTAssertTrue(applying.isSignalAltered)
        XCTAssertEqual(applying.bitExactVerdict, "No — loudness normalization")
        XCTAssertEqual(applying.stage(.dsp)?.value("Gain"), "-4.2 dB")
        XCTAssertEqual(applying.stage(.dsp)?.value("Measured"), "+3.1 dB")
        XCTAssertEqual(applying.stage(.dsp)?.value("Normalization"), "Quiet")

        let switchedOff = AudioPipeline.build(stats: flacCD, output: output, dsp: .init(loudnessNormalization: false))
        XCTAssertFalse(switchedOff.isSignalAltered)
        XCTAssertEqual(switchedOff.stage(.dsp)?.value("Gain"), "Off")
    }

    func testSpatialAudioAltersTheSignal() {
        let pipeline = AudioPipeline.build(
            stats: flacCD, output: outputAt(44_100), dsp: .init(spatialAudio: true, loudnessNormalization: false))
        XCTAssertEqual(pipeline.bitExactVerdict, "No — spatial audio")
        XCTAssertEqual(pipeline.stage(.dsp)?.value("Stereo Expand"), "250%")
    }

    func testAPlaybackSpeedOtherThanOneAltersTheSignal() {
        let pipeline = AudioPipeline.build(
            stats: flacCD, output: outputAt(44_100), dsp: .init(loudnessNormalization: false, playbackSpeed: 1.25))
        XCTAssertTrue(pipeline.isSignalAltered)
        XCTAssertEqual(pipeline.alterations, [.playbackSpeed(1.25)])
        XCTAssertEqual(pipeline.bitExactVerdict, "No — playback speed 1.25×")
        XCTAssertEqual(pipeline.stage(.dsp)?.value("Speed"), "1.25× (time-stretched)")
    }

    /// The verdict names the first stage in the chain; all of them are listed.
    func testTheFirstAlterationInTheChainIsNamed() {
        var output = outputAt(48_000)
        output.loudnessGainDb = 2
        let pipeline = AudioPipeline.build(
            stats: flacCD,
            output: output,
            dsp: .init(equalizerEnabled: true, spatialAudio: true, loudnessNormalization: true, playbackSpeed: 0.5)
        )
        XCTAssertEqual(
            pipeline.alterations,
            [
                .loudnessNormalization(gainDb: 2), .equalizer, .spatialAudio, .playbackSpeed(0.5),
                .resampled(fromHz: 44_100, toHz: 48_000)
            ])
        XCTAssertEqual(pipeline.bitExactVerdict, "No — loudness normalization")
    }

    /// A tap-less item never runs the app's DSP chain, so the equalizer, spatial audio and
    /// normalization stages stay off however the settings read, and the verdict does not name a
    /// stage that never saw a sample. (Playback speed is AVFoundation's `audioTimePitchAlgorithm`,
    /// not the chain, so it stays ungated — see `testAPlaybackSpeedOtherThanOneAltersTheSignal`.)
    func testATapLessItemIgnoresTheDSPChainSettings() {
        var output = outputAt(44_100)
        output.loudnessGainDb = -3
        let pipeline = AudioPipeline.build(
            stats: flacCD,
            output: output,
            dsp: .init(
                equalizerEnabled: true,
                equalizerDescription: "Bass boost",
                spatialAudio: true,
                loudnessNormalization: true,
                tapped: false
            )
        )
        XCTAssertFalse(pipeline.isSignalAltered)
        XCTAssertTrue(pipeline.alterations.isEmpty)
        XCTAssertEqual(pipeline.bitExactVerdict, "Yes (44.1 kHz end to end)")
        XCTAssertEqual(pipeline.stage(.dsp)?.value("PCM Format"), "Bypassed")
        XCTAssertEqual(pipeline.stage(.dsp)?.value("Gain"), "Off")
        XCTAssertEqual(pipeline.stage(.dsp)?.value("EQ Preset"), "Flat")
        XCTAssertEqual(pipeline.stage(.dsp)?.value("Stereo Expand"), "100%")
    }

    /// No DSP, but a 44.1 kHz source on a 48 kHz route is still converted — by iOS, not the app.
    func testResamplingAloneAltersTheSignal() {
        let pipeline = AudioPipeline.build(
            stats: flacCD, output: outputAt(48_000), dsp: .init(loudnessNormalization: false))
        XCTAssertTrue(pipeline.isSignalAltered)
        XCTAssertEqual(pipeline.bitExactVerdict, "No — converted by iOS 44.1 → 48 kHz")
    }

    func testTheOutputStageDescribesTheRoute() {
        var output = outputAt(48_000)
        output.deviceName = "AirPods Pro"
        output.routeKind = .bluetooth
        output.bluetoothProfile = "A2DP"
        output.outputChannels = 2
        output.outputLatency = 0.1604
        output.systemSpatialAudioEnabled = true
        output.bufferFrames = 480
        output.bufferOrigin = .sessionIO
        let pipeline = AudioPipeline.build(stats: flacCD, output: output, dsp: .init())
        let stage = pipeline.stage(.outputDevice)
        XCTAssertEqual(stage?.value("Device Name"), "AirPods Pro")
        XCTAssertEqual(stage?.value("Route"), "BLUETOOTH")
        XCTAssertEqual(stage?.value("Sample Rate"), "48000 Hz")
        XCTAssertEqual(stage?.value("Latency"), "160 ms")
        XCTAssertEqual(stage?.value("Bluetooth"), "A2DP")
        XCTAssertEqual(stage?.value("Codec"), "System Managed")
        XCTAssertEqual(stage?.value("Spatial Audio"), "On (system)")
        XCTAssertEqual(pipeline.stage(.dsp)?.value("Buffers"), "10 ms, 480 frames (I/O)")
        XCTAssertEqual(pipeline.stage(.dsp)?.value("Output API"), "AVPlayer")
    }

    /// Frames are derived at the hardware route rate, so the milliseconds must be too: a 44.1 kHz
    /// track on a 48 kHz route must not turn a 10 ms / 480-frame I/O buffer into 11 ms.
    func testBuffersMillisecondsComeFromTheRateTheFramesWereDerivedAt() {
        var output = AudioOutputStatus.Snapshot()
        output.hardwareSampleRateHz = 48_000
        output.renderSampleRateHz = 44_100
        output.bufferFrames = 480
        output.bufferOrigin = .sessionIO
        output.ioBufferDuration = 0.01
        let pipeline = AudioPipeline.build(stats: flacCD, output: output, dsp: .init())
        XCTAssertEqual(pipeline.stage(.dsp)?.value("Buffers"), "10 ms, 480 frames (I/O)")
    }

    /// A render buffer a caller publishes carries the render rate with it, so the row still converts
    /// at the rate the frames were counted at even when the route runs at a different rate — and it
    /// is not labelled as the session's I/O buffer.
    func testARenderBufferUsesTheRenderRateItWasPublishedAt() {
        let status = AudioOutputStatus()
        // The session's I/O buffer is derived at the route rate first…
        status.publishRoute(ports: [], hardwareSampleRateHz: 44_100, outputChannels: 2, ioBufferDuration: 0.011)
        // …then a render buffer at 48 kHz replaces it.
        status.publishRender(sampleRateHz: 48_000, bufferFrames: 480)
        XCTAssertEqual(status.current.bufferSampleRateHz, 48_000)
        XCTAssertEqual(status.current.bufferOrigin, .render)
        let pipeline = AudioPipeline.build(stats: flacCD, output: status.current, dsp: .init())
        XCTAssertEqual(pipeline.stage(.dsp)?.value("Buffers"), "10 ms, 480 frames")

        // Frames published without a usable rate clear the previous buffer rather than describe it
        // with the new count at an unrelated rate.
        status.publishRender(sampleRateHz: 0, bufferFrames: 480)
        XCTAssertNil(status.current.bufferFrames)
        XCTAssertNil(status.current.bufferSampleRateHz)
        XCTAssertNil(status.current.bufferOrigin)
    }
}
