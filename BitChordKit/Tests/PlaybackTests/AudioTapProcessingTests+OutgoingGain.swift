import AVFoundation
import XCTest

@testable import Playback

extension AudioTapProcessingTests {
    func testOutgoingGainRampsBothChannelsAndLeavesFollowingTapAtUnity() throws {
        let binding = DeckProcessorBinding(processor: nil)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let channels = try XCTUnwrap(buffer.floatChannelData)
        let range = CMTimeRange(start: .zero, duration: CMTime(value: 4, timescale: 48_000))
        for outgoing in [true, false] {
            let tap = TapContext(
                item: FakeCrossfadeHost.item(outgoing ? "old" : "new"), loudnessDb: nil,
                binding: binding, silence: LiveSilenceDetector(threshold: 0.01))
            tap.prepare(maxFrames: 4, asbd: format.streamDescription.pointee)
            if outgoing { tap.setOutgoingGain(0) }
            for channel in 0..<2 { channels[channel].update(repeating: 1, count: 4) }
            tap.process(buffer.mutableAudioBufferList, frames: 4, range: range, endOfStream: false)
            for channel in 0..<2 {
                let samples = Array(UnsafeBufferPointer(start: channels[channel], count: 4))
                XCTAssertEqual(samples, outgoing ? [0.75, 0.5, 0.25, 0] : [1, 1, 1, 1])
            }
        }
    }
}
