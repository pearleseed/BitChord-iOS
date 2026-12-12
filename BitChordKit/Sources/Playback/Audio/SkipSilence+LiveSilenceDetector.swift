import AVFoundation
import Accelerate
import os

/// The tap's silence-detector hook: tracks the silent run the render thread is in right now, in the
/// item's own timeline.
///
/// This is what skip silence falls back on when a track can't be scanned ahead (a stream
/// `AVAssetReader` can't open). The tap renders only a few hundredths of a second ahead of what is
/// heard, so it can't say where a gap ends in time to seek there. Instead, once the run has lasted
/// the policy's minimum, the engine fast-forwards the deck through it (``beginSkipping()``) — the
/// iOS stand-in for Media3 dropping silent frames — and the detector mutes everything it passes
/// while skipping. The first sound it meets is recorded (``resumePoint``) and muted too; the engine
/// then drops back to normal speed and seeks to just before it, so the overshoot is never heard.
/// Written from the render thread, read by the engine's position tick.
final class LiveSilenceDetector: @unchecked Sendable {
    let threshold: Float
    private var lock = os_unfair_lock()
    var runStart: TimeInterval?
    private var runEnd: TimeInterval = 0
    private var lastSoundEnd: TimeInterval?
    private var skipping = false
    private var resumeAt: TimeInterval?

    init(threshold: Float) {
        self.threshold = threshold
    }

    /// The silent run the tap is currently inside, if any.
    var ongoingRun: SilentSpan? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        guard let start = runStart else { return nil }
        return SilentSpan(start: start, end: runEnd)
    }

    /// Where the tap last heard sound, if it has.
    var lastSound: TimeInterval? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return lastSoundEnd
    }

    func reset() {
        os_unfair_lock_lock(&lock)
        runStart = nil
        runEnd = 0
        os_unfair_lock_unlock(&lock)
    }

    /// Main actor. The deck is fast-forwarding through the run: mute from here on, and note where
    /// sound comes back.
    func beginSkipping() {
        os_unfair_lock_lock(&lock)
        skipping = true
        resumeAt = nil
        os_unfair_lock_unlock(&lock)
    }

    /// Main actor. Back to normal playback.
    func endSkipping() {
        os_unfair_lock_lock(&lock)
        skipping = false
        resumeAt = nil
        runStart = nil
        runEnd = 0
        os_unfair_lock_unlock(&lock)
    }

    var isSkipping: Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return skipping
    }

    /// Where sound came back while skipping, in item time; nil until it has.
    var resumePoint: TimeInterval? {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return resumeAt
    }

    /// `sourceEnd` defaults to the frames' length at 1×; the tap passes the buffer's real source
    /// span, which differs at other speeds.
    func feed(
        _ buffers: UnsafeMutableAudioBufferListPointer, frameCount: Int, format: AudioTapFormat,
        sourceStart: TimeInterval, sourceEnd: TimeInterval? = nil
    ) {
        let peak = Self.peak(buffers, frameCount: frameCount, format: format)
        let end = sourceEnd ?? sourceStart + Double(frameCount) / max(format.sampleRate, 1)
        os_unfair_lock_lock(&lock)
        if peak < threshold {
            // A seek to before the run, or well past it, restarts the run where the new audio
            // begins. Landing inside what was already heard as silent continues it: that is where
            // the engine's own jump lands (the time-pitch stage re-renders ~0.2 s of look-back
            // before the target), and restarting there would make every jump wait out the minimum
            // gap again.
            if let start = runStart, sourceStart >= start - 0.05, sourceStart <= runEnd + 0.25 {
                runEnd = max(runEnd, end)
            } else {
                runStart = sourceStart
                runEnd = end
            }
        } else {
            if skipping, resumeAt == nil {
                // At 8× one buffer spans most of a second of the track: place the onset inside it
                // rather than at its start, or the return lands well before the music.
                let fraction =
                    Double(Self.firstLoudFrame(buffers, frameCount: frameCount, format: format, threshold: threshold))
                    / Double(max(frameCount, 1))
                resumeAt = sourceStart + fraction * (end - sourceStart)
            }
            if !skipping {
                runStart = nil
                lastSoundEnd = end
            }
        }
        let mute = skipping
        os_unfair_lock_unlock(&lock)
        if mute { Self.silence(buffers, frameCount: frameCount, format: format) }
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
