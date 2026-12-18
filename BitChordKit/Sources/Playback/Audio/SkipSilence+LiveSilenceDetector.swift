import AVFoundation
import Accelerate
import AudioDSP

/// The tap's silence-detector hook: tracks the silent run the render thread is in right now, in the
/// item's own timeline, using lock-free C11 atomics and a wait-free triple buffer.
///
/// Written from the render thread, read by the engine's position tick without any locks.
///
/// SAFETY: Cross-thread state uses `AtomicWord` and `ValueTripleBuffer`; `render` is accessed
/// exclusively on the serialized audio render thread inside `feed(...)`.
final class LiveSilenceDetector: @unchecked Sendable {
    struct RunSnapshot: Sendable {
        var start: Double
        var end: Double
        var runGen: Int64
    }

    private struct ControlState {
        var skipping: Bool
        var runGen: Int64
        var skipGen: Int64
    }

    private struct RenderState {
        var runStart: Double = .nan
        var runEnd: Double = 0
        var seenRunGen: Int64 = 0
        var seenSkipGen: Int64 = 0
        var resumeRecorded = false
    }

    let threshold: Float

    /// Bit 0 = skipping, bits 1..31 = runGen, bits 32..62 = skipGen.
    private let controlWord = AtomicWord(0)
    private let runBuffer = ValueTripleBuffer(initial: RunSnapshot(start: .nan, end: 0, runGen: 0))
    private let lastSoundWord = AtomicWord(Int64(bitPattern: Double.nan.bitPattern))
    private let resumeAtWord = AtomicWord(Int64(bitPattern: Double.nan.bitPattern))
    private let resumeSkipGenWord = AtomicWord(-1)
    private let render: UnsafeMutablePointer<RenderState>

    init(threshold: Float) {
        self.threshold = threshold
        self.render = .allocate(capacity: 1)
        self.render.initialize(to: RenderState())
    }

    deinit {
        render.deallocate()
    }

    private static let genMask: Int64 = 0x7FFF_FFFF

    @inline(__always)
    private static func unpackControl(_ word: Int64) -> ControlState {
        ControlState(
            skipping: (word & 1) != 0,
            runGen: (word >> 1) & genMask,
            skipGen: (word >> 32) & genMask)
    }

    @inline(__always)
    private static func packControl(_ control: ControlState) -> Int64 {
        (control.skipping ? 1 : 0) | ((control.runGen & genMask) << 1) | ((control.skipGen & genMask) << 32)
    }

    /// The silent run the tap is currently inside, if any.
    var ongoingRun: SilentSpan? {
        let control = Self.unpackControl(controlWord.load())
        let snapshot = runBuffer.acquire()
        guard snapshot.runGen == control.runGen, snapshot.start.isFinite else { return nil }
        return SilentSpan(start: snapshot.start, end: snapshot.end)
    }

    /// Where the tap last heard sound, if it has.
    var lastSound: TimeInterval? {
        let value = Double(bitPattern: UInt64(bitPattern: lastSoundWord.load()))
        return value.isFinite ? value : nil
    }

    func reset() {
        updateControl { control in
            ControlState(
                skipping: control.skipping, runGen: (control.runGen + 1) & Self.genMask, skipGen: control.skipGen)
        }
    }

    /// Main actor. The deck is fast-forwarding through the run: mute from here on, and note where
    /// sound comes back.
    func beginSkipping() {
        updateControl { control in
            ControlState(skipping: true, runGen: control.runGen, skipGen: (control.skipGen + 1) & Self.genMask)
        }
    }

    /// Main actor. Back to normal playback.
    func endSkipping() {
        updateControl { control in
            ControlState(
                skipping: false,
                runGen: (control.runGen + 1) & Self.genMask,
                skipGen: (control.skipGen + 1) & Self.genMask)
        }
    }

    var isSkipping: Bool {
        (controlWord.load() & 1) != 0
    }

    /// Where sound came back while skipping, in item time; nil until it has.
    var resumePoint: TimeInterval? {
        let control = Self.unpackControl(controlWord.load())
        guard control.skipping, resumeSkipGenWord.load() == control.skipGen else { return nil }
        let value = Double(bitPattern: UInt64(bitPattern: resumeAtWord.load()))
        return value.isFinite ? value : nil
    }

    private func updateControl(_ transform: (ControlState) -> ControlState) {
        while true {
            let current = controlWord.load()
            let desired = Self.packControl(transform(Self.unpackControl(current)))
            if controlWord.compareExchange(expected: current, desired: desired) { break }
        }
    }

    /// `sourceEnd` defaults to the frames' length at 1×; the tap passes the buffer's real source
    /// span, which differs at other speeds.
    func feed(
        _ buffers: UnsafeMutableAudioBufferListPointer, frameCount: Int, format: AudioTapFormat,
        sourceStart: TimeInterval, sourceEnd: TimeInterval? = nil
    ) {
        let peak = Self.peak(buffers, frameCount: frameCount, format: format)
        let end = sourceEnd ?? sourceStart + Double(frameCount) / max(format.sampleRate, 1)

        let control = Self.unpackControl(controlWord.load())
        let state = render
        if state.pointee.seenRunGen != control.runGen {
            state.pointee.seenRunGen = control.runGen
            state.pointee.runStart = .nan
            state.pointee.runEnd = 0
        }
        if state.pointee.seenSkipGen != control.skipGen {
            state.pointee.seenSkipGen = control.skipGen
            state.pointee.resumeRecorded = false
        }

        let runChanged: Bool
        if peak < threshold {
            runChanged = recordSilence(sourceStart: sourceStart, end: end)
        } else {
            runChanged = recordSound(
                buffers: buffers, frameCount: frameCount, format: format,
                span: (start: sourceStart, end: end), control: control)
        }
        if runChanged {
            runBuffer.publish(
                RunSnapshot(start: state.pointee.runStart, end: state.pointee.runEnd, runGen: control.runGen))
        }
        if control.skipping { Self.silence(buffers, frameCount: frameCount, format: format) }
    }

    private func recordSilence(sourceStart: TimeInterval, end: TimeInterval) -> Bool {
        let state = render
        let start = state.pointee.runStart
        if start.isFinite, sourceStart >= start - 0.05, sourceStart <= state.pointee.runEnd + 0.25 {
            let nextEnd = max(state.pointee.runEnd, end)
            guard nextEnd != state.pointee.runEnd else { return false }
            state.pointee.runEnd = nextEnd
            return true
        }
        state.pointee.runStart = sourceStart
        state.pointee.runEnd = end
        return true
    }

    private func recordSound(
        buffers: UnsafeMutableAudioBufferListPointer, frameCount: Int, format: AudioTapFormat,
        span: (start: TimeInterval, end: TimeInterval), control: ControlState
    ) -> Bool {
        let state = render
        if control.skipping, !state.pointee.resumeRecorded {
            let fraction =
                Double(Self.firstLoudFrame(buffers, frameCount: frameCount, format: format, threshold: threshold))
                / Double(max(frameCount, 1))
            let onset = span.start + fraction * (span.end - span.start)
            state.pointee.resumeRecorded = true
            resumeAtWord.store(Int64(bitPattern: onset.bitPattern))
            resumeSkipGenWord.store(control.skipGen)
        }
        guard !control.skipping else { return false }
        var clearedRun = false
        if state.pointee.runStart.isFinite {
            state.pointee.runStart = .nan
            state.pointee.runEnd = 0
            clearedRun = true
        }
        lastSoundWord.store(Int64(bitPattern: span.end.bitPattern))
        return clearedRun
    }

    /// The first frame at or above `threshold` in any channel; 0 when the format isn't readable.
    private static func firstLoudFrame(
        _ buffers: UnsafeMutableAudioBufferListPointer, frameCount: Int, format: AudioTapFormat, threshold: Float
    ) -> Int {
        guard format.isFloat, format.bitsPerChannel == 32 else { return 0 }
        var first = frameCount
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let stride = Int(max(buffer.mNumberChannels, 1))
            let count = min(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size, frameCount * stride)
            let samples = data.assumingMemoryBound(to: Float.self)
            var index = 0
            while index < min(count, first * stride) {
                if abs(samples[index]) >= threshold {
                    first = min(first, index / stride)
                    break
                }
                index += 1
            }
        }
        return first == frameCount ? 0 : first
    }

    /// Zeroes what the tap hands on, while fast-forwarding.
    static func silence(_ buffers: UnsafeMutableAudioBufferListPointer, frameCount: Int, format: AudioTapFormat) {
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            memset(data, 0, Int(buffer.mDataByteSize))
        }
    }

    static func peak(_ buffers: UnsafeMutableAudioBufferListPointer, frameCount: Int, format: AudioTapFormat) -> Float {
        var peak: Float = 0
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let samplesPerFrame = Int(max(buffer.mNumberChannels, 1))
            if format.isFloat, format.bitsPerChannel == 32 {
                let count = min(Int(buffer.mDataByteSize) / MemoryLayout<Float>.size, frameCount * samplesPerFrame)
                guard count > 0 else { continue }
                var bufferPeak: Float = 0
                vDSP_maxmgv(data.assumingMemoryBound(to: Float.self), 1, &bufferPeak, vDSP_Length(count))
                peak = max(peak, bufferPeak)
            } else if !format.isFloat, format.bitsPerChannel == 16 {
                let count = min(Int(buffer.mDataByteSize) / MemoryLayout<Int16>.size, frameCount * samplesPerFrame)
                let samples = data.assumingMemoryBound(to: Int16.self)
                for index in 0..<count {
                    let value = abs(Float(samples[index]) / 32_768)
                    if value > peak { peak = value }
                }
            } else {
                // A format nothing here reads: report it as sound, so nothing is ever skipped for it.
                return 1
            }
        }
        return peak
    }
}
