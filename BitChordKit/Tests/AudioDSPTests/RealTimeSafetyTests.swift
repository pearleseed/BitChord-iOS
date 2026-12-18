import CoreAudio
import XCTest

@testable import AudioDSP

/// The render path's promise: no heap allocation while processing, even with
/// every stage busy, settings changing between blocks and events being raised.
/// Allocations are counted through libmalloc's logger hook on this thread.
final class RealTimeSafetyTests: XCTestCase {

    private let sampleRate = 48_000.0

    func testProcessingAllocatesNothing() throws {
        let chain = DSPChain()
        chain.apply(
            AudioDSPSettings(
                equalizer: EqualizerSettings(
                    isEnabled: true, mode: .manual,
                    bandsDb: EqualizerPreset.rock.bandsDb),
                spatialAudio: true, loudnessNormalization: true))
        chain.loudness.setTrackLoudness(-2)
        chain.transition.setCutoffs(lowPassHz: 5_000, highPassHz: 60)
        chain.configure(sampleRate: sampleRate, channelCount: 2)

        let frames = 512
        let tone = (0..<frames).map { Float(0.5 * sin(Double($0) * 0.07)) }
        var left = tone
        var right = tone
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }

        let settings: [EqualizerSettings] = EqualizerPreset.selectable.map {
            EqualizerSettings(isEnabled: true, mode: .manual, bandsDb: $0.bandsDb)
        }
        var allocations = 0
        left.withUnsafeMutableBufferPointer { leftBuffer in
            right.withUnsafeMutableBufferPointer { rightBuffer in
                list[0] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(frames * 4),
                    mData: UnsafeMutableRawPointer(leftBuffer.baseAddress!))
                list[1] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(frames * 4),
                    mData: UnsafeMutableRawPointer(rightBuffer.baseAddress!))
                let pointer = list.unsafeMutablePointer
                // Warm up once so lazily initialised statics are in place, as they
                // would be after the first render callback.
                chain.process(bufferList: pointer, frameCount: frames, sourceFramePosition: 0)
                for block in 1..<400 {
                    // Settings and input change on the control side, outside the counted region.
                    chain.equalizer.apply(settings[block % settings.count])
                    chain.transition.setCutoffs(lowPassHz: Float(2_000 + block * 10), highPassHz: 40)
                    // Stretches of sound and of silence long enough for the detector to report.
                    let loud = (block / 150) % 2 == 0
                    for frame in 0..<frames {
                        leftBuffer[frame] = loud ? tone[frame] : 0
                        rightBuffer[frame] = loud ? tone[frame] : 0
                    }
                    let counted = AllocationCounter.allocations {
                        chain.process(
                            bufferList: pointer, frameCount: frames, sourceFramePosition: Int64(block * frames))
                        if block % 97 == 0 { chain.flush() }
                    }
                    guard let counted else { return }
                    allocations += counted
                }
            }
        }
        guard AllocationCounter.allocations(during: {}) != nil else {
            throw XCTSkip("libmalloc's logger hook is not available")
        }
        XCTAssertEqual(allocations, 0, "the render path must not allocate")
    }

    func testReconfigureAfterResetAllocatesNothing() throws {
        guard AllocationCounter.allocations(during: {}) != nil else {
            throw XCTSkip("libmalloc's logger hook is not available")
        }
        let chain = DSPChain()
        chain.apply(
            AudioDSPSettings(
                equalizer: EqualizerSettings(isEnabled: true, mode: .manual, bandsDb: EqualizerPreset.rock.bandsDb),
                spatialAudio: true, loudnessNormalization: true))
        // Warm up once at init/first configure, then reset and reconfigure across formats.
        chain.configure(sampleRate: sampleRate, channelCount: 2)
        chain.reset()

        let frames = 256
        var samples = DSPTestSignals.stereoSine(hz: 440, amplitude: 0.5, frames: frames, sampleRate: sampleRate)
        var allocations = 0
        try samples.withUnsafeMutableBufferPointer { buffer in
            let base = try XCTUnwrap(buffer.baseAddress)
            let counted = AllocationCounter.allocations {
                chain.configure(sampleRate: 44_100, channelCount: 2)
                chain.loudness.setTrackLoudness(-3.0)
                chain.process(interleaved: base, frameCount: frames, channelCount: 2)
                chain.reset()
                chain.configure(sampleRate: 48_000, channelCount: 2)
                chain.process(interleaved: base, frameCount: frames, channelCount: 2)
            }
            allocations = counted ?? 0
        }
        XCTAssertEqual(allocations, 0, "configure/reset/setTrackLoudness on audio path must not allocate")
    }

    func testRender10MinutesStereoBenchmark() throws {
        let chain = DSPChain()
        chain.apply(
            AudioDSPSettings(
                equalizer: EqualizerSettings(
                    isEnabled: true, mode: .manual, bandsDb: EqualizerPreset.rock.bandsDb),
                spatialAudio: true, loudnessNormalization: true))
        chain.loudness.setTrackLoudness(-4.0)
        chain.configure(sampleRate: sampleRate, channelCount: 2)

        let frames = 512
        #if DEBUG
            let blocks = 512
        #else
            let blocks = 56_250 // 10 minutes at 48 kHz
        #endif
        let tone = (0..<frames).map { Float(0.35 * sin(Double($0) * 0.07)) }
        var left = tone
        var right = tone
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }

        let clock = ContinuousClock()
        let elapsed = try left.withUnsafeMutableBufferPointer { leftBuf in
            try right.withUnsafeMutableBufferPointer { rightBuf in
                let leftBase = try XCTUnwrap(leftBuf.baseAddress)
                let rightBase = try XCTUnwrap(rightBuf.baseAddress)
                list[0] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(frames * 4),
                    mData: UnsafeMutableRawPointer(leftBase))
                list[1] = AudioBuffer(
                    mNumberChannels: 1, mDataByteSize: UInt32(frames * 4),
                    mData: UnsafeMutableRawPointer(rightBase))
                let pointer = list.unsafeMutablePointer
                chain.process(bufferList: pointer, frameCount: frames, sourceFramePosition: 0)
                return clock.measure {
                    for block in 1..<blocks {
                        memcpy(leftBase, tone, frames * 4)
                        memcpy(rightBase, tone, frames * 4)
                        chain.process(
                            bufferList: pointer, frameCount: frames, sourceFramePosition: Int64(block * frames))
                    }
                }
            }
        }
        print("BENCHMARK_10MIN_48KHZ_STEREO: \(elapsed)")
        XCTAssertTrue(left.allSatisfy(\.isFinite))
    }

    func testDecodingAndEncodingAllocateNothing() throws {
        let block = AudioBlock(channelCount: 2, capacityFrames: 1_024)
        var bytes = [UInt8](repeating: 0x40, count: 1_024 * 4)
        var output = [UInt8](repeating: 0, count: 1_024 * 6)
        var total = 0
        bytes.withUnsafeMutableBytes { input in
            output.withUnsafeMutableBytes { out in
                // The loop over encodings stays outside the counted region: iterating
                // an array is itself an allocation in an unoptimised build.
                for encoding in PCMEncoding.allCases {
                    // Match the render test above. Exercise each format once before
                    // counting so Swift runtime initialization does not depend on suite order.
                    let source = UnsafeRawBufferPointer(input)
                    PCMBoundary.decode(source, encoding: encoding, into: block)
                    PCMBoundary.encode(block, encoding: encoding, into: out)
                    // Keep even the range iterator outside the hook in Debug.
                    for _ in 0..<8 {
                        let counted = AllocationCounter.allocations {
                            PCMBoundary.decode(source, encoding: encoding, into: block)
                            PCMBoundary.encode(block, encoding: encoding, into: out)
                        }
                        guard let counted else {
                            total = -1
                            return
                        }
                        total += counted
                    }
                }
            }
        }
        if total < 0 { throw XCTSkip("libmalloc's logger hook is not available") }
        XCTAssertEqual(total, 0)
    }

    /// Settings published from another thread while the audio thread renders:
    /// no crash, no torn curve (every output sample stays finite and bounded).
    func testSettingsChangesFromAnotherThreadAreSafe() {
        let chain = DSPChain()
        chain.configure(sampleRate: sampleRate, channelCount: 2)
        let done = expectation(description: "writer finished")
        let presets = EqualizerPreset.selectable
        DispatchQueue.global().async {
            for index in 0..<2_000 {
                chain.apply(
                    AudioDSPSettings(
                        equalizer: EqualizerSettings(
                            isEnabled: index % 3 != 0, mode: .manual,
                            balance: Float(index % 5) / 5 - 0.4,
                            bandsDb: presets[index % presets.count].bandsDb),
                        spatialAudio: index % 2 == 0))
                chain.loudness.setTrackLoudness(Double(index % 12) - 6)
                chain.transition.setCutoffs(lowPassHz: Float(500 + index), highPassHz: Float(index % 300))
            }
            done.fulfill()
        }
        var samples = DSPTestSignals.stereoSine(hz: 440, amplitude: 0.8, frames: 256, sampleRate: sampleRate)
        for _ in 0..<2_000 {
            samples.withUnsafeMutableBufferPointer { buffer in
                chain.process(interleaved: buffer.baseAddress!, frameCount: 256, channelCount: 2)
            }
            XCTAssertTrue(samples.allSatisfy { $0.isFinite && abs($0) < 8 })
            samples = DSPTestSignals.stereoSine(hz: 440, amplitude: 0.8, frames: 256, sampleRate: sampleRate)
        }
        wait(for: [done], timeout: 30)
    }
}
