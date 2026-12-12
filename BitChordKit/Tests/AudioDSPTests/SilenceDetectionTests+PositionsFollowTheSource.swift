import XCTest

@testable import AudioDSP

extension SilenceDetectionTests {

    func testPositionsFollowTheSourceTimeline() {
        let detector = makeDetector()
        Signal().loud(10).withChannels { detector.process($0, sourceFramePosition: 1_000) }
        Signal().silent(20_000).loud(10).withChannels { detector.process($0, sourceFramePosition: 1_010) }
        let span = detector.drainEvents().last?.span
        XCTAssertEqual(span?.startFrame, 1_010)
        XCTAssertEqual(span?.endFrame, 21_010)
    }

    func testADisabledDetectorReportsNothingAndSwitchingOffInterrupts() {
        let detector = makeDetector()
        detector.isEnabled = false
        Signal().silent(40_000).loud(10).withChannels { detector.process($0) }
        XCTAssertEqual(detector.drainEvents(), [])

        detector.isEnabled = true
        Signal().silent(10_000).withChannels { detector.process($0) }
        detector.isEnabled = false
        Signal().silent(10).withChannels { detector.process($0) }
        XCTAssertEqual(detector.drainEvents().map(\.kind), [.started, .interrupted])
        XCTAssertEqual(detector.phase, .sound)
    }

    func testTheAudioIsNeverModified() {
        let detector = makeDetector()
        var signal = Signal().loud(100).silent(20_000).loud(100)
        let before = signal.samples
        signal.withMutableChannels { detector.process($0) }
        XCTAssertEqual(signal.samples, before)
    }

    func testEventsBeyondTheRingsCapacityAreDroppedAndCounted() {
        let detector = SilenceDetector(configuration: .bitChord, eventCapacity: 2)
        detector.isEnabled = true
        detector.configure(sampleRate: sampleRate, channelCount: 2)
        Signal().silent(9_000).loud(1).silent(9_000).loud(1).silent(9_000).loud(1).withChannels { detector.process($0) }
        XCTAssertEqual(detector.drainEvents().count, 2)
        XCTAssertEqual(detector.droppedEventCount, 4)
    }

    func testFlushForgetsTheRunAndRestartsCounting() {
        let detector = makeDetector()
        Signal().silent(9_000).withChannels { detector.process($0) }
        detector.flush()
        XCTAssertEqual(detector.drainEvents().map(\.kind), [.started, .interrupted])
        Signal().loud(5).silent(20_000).loud(1).withChannels { detector.process($0) }
        XCTAssertEqual(detector.drainEvents().last?.span.startFrame, 5)
    }

    // ---- Harness ------------------------------------------------------------------

    func makeDetector(_ configuration: SilenceSkipConfiguration = .bitChord) -> SilenceDetector {
        let detector = SilenceDetector(configuration: configuration, eventCapacity: 256)
        detector.isEnabled = true
        detector.configure(sampleRate: sampleRate, channelCount: 2)
        return detector
    }

    func detect(
        _ signal: Signal, configuration: SilenceSkipConfiguration = .bitChord,
        chunkFrames: Int = 512
    ) -> (events: [SilenceEvent], detector: SilenceDetector) {
        let detector = makeDetector(configuration)
        var events: [SilenceEvent] = []
        var frame = 0
        while frame < signal.frames {
            let count = min(chunkFrames, signal.frames - frame)
            signal.withChannels(from: frame, count: count) { detector.process($0) }
            events += detector.drainEvents()
            frame += count
        }
        detector.finish()
        events += detector.drainEvents()
        return (events, detector)
    }

    func detect(
        _ signal: Signal, configuration: SilenceSkipConfiguration = .bitChord,
        chunking random: inout SplitMix64
    ) -> (events: [SilenceEvent], detector: SilenceDetector) {
        let detector = makeDetector(configuration)
        var events: [SilenceEvent] = []
        var frame = 0
        while frame < signal.frames {
            let count = min(Int(random.next() % 4_096) + 1, signal.frames - frame)
            signal.withChannels(from: frame, count: count) { detector.process($0) }
            events += detector.drainEvents()
            frame += count
        }
        detector.finish()
        events += detector.drainEvents()
        return (events, detector)
    }

    func endedSpans(_ signal: Signal, configuration: SilenceSkipConfiguration = .bitChord) -> [SilenceSpan] {
        detect(signal, configuration: configuration).events.filter { $0.kind == .ended && $0.span.skippedFrames > 0 }
            .map(\.span)
    }

    func endedSpans(
        _ signal: Signal, configuration: SilenceSkipConfiguration,
        chunking random: inout SplitMix64
    ) -> [SilenceSpan] {
        detect(signal, configuration: configuration, chunking: &random).events.filter { $0.kind == .ended }.map(\.span)
    }

    func scan(_ signal: Signal) -> [SilenceSpan] {
        signal.samples.withUnsafeBufferPointer {
            SilenceDetector.scan(interleaved: $0, channelCount: 2, sampleRate: sampleRate)
        }
    }
}

/// A stereo test signal built from runs of sound and silence, at 16-bit sample values.
struct Signal {
    var samples: [Float] = []
    var frames: Int { samples.count / 2 }

    func loud(_ count: Int, level: Int16 = 12_000) -> Signal {
        var copy = self
        copy.appendLoud(count, level: level)
        return copy
    }

    func silent(_ count: Int, level: Int16 = 300, rightLevel: Int16? = nil) -> Signal {
        var copy = self
        copy.appendSilent(count, level: level, rightLevel: rightLevel)
        return copy
    }

    mutating func appendLoud(_ count: Int, level: Int16 = 12_000) {
        samples.reserveCapacity(samples.count + count * 2)
        for frame in 0..<count {
            let value = Float(frame % 2 == 0 ? level : -level) / 32_768
            samples.append(value)
            samples.append(value)
        }
    }

    mutating func appendSilent(_ count: Int, level: Int16 = 300, rightLevel: Int16? = nil) {
        samples.reserveCapacity(samples.count + count * 2)
        let left = Float(level) / 32_768
        let right = Float(rightLevel ?? level) / 32_768
        for frame in 0..<count {
            let sign: Float = frame % 3 == 0 ? -1 : 1
            samples.append(sign * left)
            samples.append(sign * right)
        }
    }

    var int16Bytes: [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(samples.count * 2)
        for sample in samples {
            let value = UInt16(bitPattern: Int16((sample * 32_768).rounded()))
            bytes.append(UInt8(value & 0xFF))
            bytes.append(UInt8(value >> 8))
        }
        return bytes
    }

    static func random(using random: inout SplitMix64, segments: Int, rate: Int) -> Signal {
        var signal = Signal()
        for _ in 0..<segments {
            switch random.next() % 6 {
            case 0: signal.appendLoud(Int(random.next() % 600) + 1)
            case 1: signal.appendLoud(Int(random.next() % 40) + 1, level: 1_025)
            case 2: signal.appendSilent(Int(random.next() % UInt64(rate / 2)) + 1, level: Int16(random.next() % 1_025))
            case 3: signal.appendSilent(Int(random.next() % UInt64(rate * 6)) + 1, level: 1_024)
            case 4: signal.appendSilent(Int(random.next() % UInt64(rate * 3)) + 1, level: 10, rightLevel: -1_024)
            default: signal.appendSilent(Int(random.next() % UInt64(rate * 12)) + 1)
            }
        }
        return signal
    }

    /// Hands a detector a read-only window of the signal. The detector never writes.
    func withChannels(from frame: Int = 0, count: Int? = nil, _ body: (DSPChannels) -> Void) {
        let count = count ?? frames - frame
        samples.withUnsafeBufferPointer { buffer in
            body(
                DSPChannels(
                    interleaved: UnsafeMutablePointer(mutating: buffer.baseAddress! + frame * 2),
                    channelCount: 2, frameCount: count))
        }
    }

    mutating func withMutableChannels(_ body: (DSPChannels) -> Void) {
        let frames = self.frames
        samples.withUnsafeMutableBufferPointer { buffer in
            body(DSPChannels(interleaved: buffer.baseAddress!, channelCount: 2, frameCount: frames))
        }
    }
}

/// Deterministic pseudo-random numbers for reproducible randomised tests.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var depth = state
        depth = (depth ^ (depth >> 30)) &* 0xBF58_476D_1CE4_E5B9
        depth = (depth ^ (depth >> 27)) &* 0x94D0_49BB_1331_11EB
        return depth ^ (depth >> 31)
    }
}
