import AVFoundation
import AudioDSP
import AudioDSPAtomics
import MediaToolbox

/// One deck's processor, shared by every tap on that deck, with lock-free bookkeeping that
/// serialises preparation onto the render thread.
///
/// AVFoundation prepares a queued item's tap while the current item is still rendering (that is how
/// the gapless advance is seamless), so a processor prepared from the tap's own prepare callback
/// would be re-initialised under the item still playing. Instead each tap claims the processor
/// lock-free on its first process call, when it is the one rendering.
///
/// SAFETY: Shared cross-thread state (`ownerID`, `ownerFormatWord`) uses C11 atomics via `AtomicWord`.
final class DeckProcessorBinding: @unchecked Sendable {
    let processor: PlaybackAudioProcessor?
    // MediaToolbox can tear down a tap on a different thread from the render
    // callback. Never wait on the render thread. A contended buffer passes through.
    private let busy = AtomicWord(0)
    private let ownerID = AtomicWord(-1) // -1 idle, 0 pending reset, positive tap ID
    private let ownerFormatWord = AtomicWord(0)

    init(processor: PlaybackAudioProcessor?) {
        self.processor = processor
    }

    /// Returns true when `context` has just taken the processor over (so it must prepare and begin).
    @inline(__always)
    func claim(by context: TapContext, formatWord: Int64) -> Bool {
        if ownerID.load() == context.tapID, ownerFormatWord.load() == formatWord {
            return false
        }
        ownerID.store(context.tapID)
        ownerFormatWord.store(formatWord)
        return true
    }

    func enter() -> Bool {
        busy.compareExchange(expected: 0, desired: 1)
    }

    func leave() {
        busy.store(0)
        if ownerID.load() == 0 { resetIfReleased() }
    }

    func release(by context: TapContext) {
        guard ownerID.compareExchange(expected: context.tapID, desired: 0) else { return }
        resetIfReleased()
    }

    private func resetIfReleased() {
        // A busy render checks for pending teardown after giving up the processor.
        // Never reset a successor that has already taken ownership.
        guard enter() else { return }
        defer { busy.store(0) }
        if ownerID.compareExchange(expected: 0, desired: -1) { processor?.reset() }
    }
}

/// Everything one item's tap needs, retained by the tap for its lifetime.
///
/// SAFETY: Shared mutable state uses `AtomicWord`. AudioTap publishes the initialized
/// context before MediaToolbox can invoke a callback on another thread.
final class TapContext: @unchecked Sendable {
    private static let nextTapID = AtomicWord(1)

    let tapID: Int64
    let item: PlayableItem
    let loudnessDb: Double?
    let binding: DeckProcessorBinding
    let silence: LiveSilenceDetector

    // Only the retiring item's tap fades. The queued item shares the processor, not this gain.
    private let targetGain = AtomicWord(Int64(Float(1).bitPattern))
    private let renderedGain = AtomicWord(Int64(Float(1).bitPattern))

    func setOutgoingGain(_ gain: Float) {
        targetGain.store(Int64(gain.bitPattern))
    }

    private let formatWord = AtomicWord(0)
    private let maxFramesWord = AtomicWord(0)
    private let framesProcessedWord = AtomicWord(0)
    private let preparedLoudnessWord = AtomicWord(Int64(bitPattern: Double.nan.bitPattern))
    private let nextStartWord = AtomicWord(Int64(bitPattern: Double.nan.bitPattern))

    init(item: PlayableItem, loudnessDb: Double?, binding: DeckProcessorBinding, silence: LiveSilenceDetector) {
        self.tapID = Self.nextTapID.fetchAdd(1)
        self.item = item
        self.loudnessDb = loudnessDb
        self.binding = binding
        self.silence = silence
    }

    /// Frames that have passed through this tap, for tests and diagnostics.
    var processedFrameCount: Int {
        Int(framesProcessedWord.load())
    }

    var currentFormat: AudioTapFormat? {
        Self.unpackFormat(formatWord.load())
    }

    func prepare(maxFrames: Int, asbd: AudioStreamBasicDescription) {
        let format = AudioTapFormat(asbd)
        formatWord.store(Self.packFormat(format))
        maxFramesWord.store(Int64(maxFrames))
        nextStartWord.store(Int64(bitPattern: Double.nan.bitPattern))
        let resolved = binding.processor?.resolveLoudness(for: item, loudnessDb: loudnessDb) ?? loudnessDb
        preparedLoudnessWord.store(Int64(bitPattern: (resolved ?? .nan).bitPattern))
    }

    func unprepare() {
        binding.release(by: self)
    }

    func process(
        _ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, range: CMTimeRange, endOfStream: Bool
    ) {
        guard frames > 0 else { return }
        let packedFormat = formatWord.load()
        let format = Self.unpackFormat(packedFormat)
        let maxFrames = Int(maxFramesWord.load())
        let start: Double
        let reported =
            range.start.isValid && range.start.isNumeric && range.start.seconds.isFinite && range.start.seconds > -1
        if reported {
            start = range.start.seconds
        } else {
            let previous = Double(bitPattern: UInt64(bitPattern: nextStartWord.load()))
            start = previous.isFinite ? previous : 0
        }
        let sampleRate = format?.sampleRate ?? 44_100
        let span: Double
        if reported, range.duration.isValid, range.duration.isNumeric, range.duration.seconds > 0 {
            span = range.duration.seconds
        } else {
            span = Double(frames) / sampleRate
        }
        nextStartWord.store(Int64(bitPattern: (start + span).bitPattern))
        framesProcessedWord.fetchAdd(Int64(frames))

        guard let format else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        if format.isFloat, let processor = binding.processor, binding.enter() {
            defer { binding.leave() }
            if binding.claim(by: self, formatWord: packedFormat) {
                processor.prepare(format: format, maximumFrames: max(maxFrames, frames))
                let rawLoudness = Double(bitPattern: UInt64(bitPattern: preparedLoudnessWord.load()))
                processor.beginItem(item, loudnessDb: rawLoudness.isFinite ? rawLoudness : nil)
            }
            let timing = AudioTapTiming(
                sourceFramePosition: reported ? Int64((start * format.sampleRate).rounded()) : nil,
                isEndOfStream: endOfStream
            )
            processor.process(buffers, frameCount: frames, format: format, timing: timing)
        }
        silence.feed(buffers, frameCount: frames, format: format, sourceStart: start, sourceEnd: start + span)
        if format.isFloat, format.bitsPerChannel == 32 {
            applyOutgoingGain(buffers, frames: frames)
        }
    }

    // Smooth control ticks over each render buffer without allocation or locking.
    private func applyOutgoingGain(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        let target = Float(bitPattern: UInt32(truncatingIfNeeded: targetGain.load()))
        let previous = Float(bitPattern: UInt32(truncatingIfNeeded: renderedGain.load()))
        guard target != 1 || previous != 1 else { return }
        for buffer in buffers {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData else { continue }
            let count = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride / channels)
            guard count > 0 else { continue }
            let samples = data.assumingMemoryBound(to: Float.self)
            let step = (target - previous) / Float(count)
            for frame in 0..<count {
                let gain = previous + Float(frame + 1) * step
                for channel in 0..<channels {
                    samples[frame * channels + channel] *= gain
                }
            }
        }
        renderedGain.store(Int64(target.bitPattern))
    }

    private static func packFormat(_ format: AudioTapFormat) -> Int64 {
        let rateBits = UInt64(Float(format.sampleRate).bitPattern)
        let channels = UInt64(UInt16(clamping: max(format.channelCount, 0))) << 32
        let bits = UInt64(UInt8(clamping: max(format.bitsPerChannel, 0))) << 48
        let floatBit: UInt64 = format.isFloat ? (1 << 56) : 0
        let nonInterleavedBit: UInt64 = format.isNonInterleaved ? (1 << 57) : 0
        let validBit: UInt64 = 1 << 58
        return Int64(bitPattern: rateBits | channels | bits | floatBit | nonInterleavedBit | validBit)
    }

    private static func unpackFormat(_ word: Int64) -> AudioTapFormat? {
        let raw = UInt64(bitPattern: word)
        guard (raw & (1 << 58)) != 0 else { return nil }
        let sampleRate = Double(Float(bitPattern: UInt32(truncatingIfNeeded: raw)))
        let channelCount = Int((raw >> 32) & 0xFFFF)
        let bitsPerChannel = Int((raw >> 48) & 0xFF)
        let isFloat = (raw & (1 << 56)) != 0
        let isNonInterleaved = (raw & (1 << 57)) != 0
        return AudioTapFormat(
            sampleRate: sampleRate,
            channelCount: channelCount,
            isFloat: isFloat,
            isNonInterleaved: isNonInterleaved,
            bitsPerChannel: bitsPerChannel
        )
    }
}

enum AudioTap {
    static func make(context: TapContext) -> MTAudioProcessingTap? {
        let retained = Unmanaged.passRetained(context)
        guard let storage = bitchord_context_publish(retained.toOpaque()) else {
            retained.release()
            return nil
        }
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: storage,
            init: tapInit,
            finalize: tapFinalize,
            prepare: tapPrepare,
            unprepare: tapUnprepare,
            process: tapProcess
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            bitchord_context_destroy(storage)
            retained.release()
            return nil
        }
        return tap
    }

    static func audioMix(for track: AVAssetTrack, context: TapContext) -> AVAudioMix? {
        guard let tap = make(context: context) else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }
}

private func context(of tap: MTAudioProcessingTap) -> TapContext {
    retainedContext(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

private func retainedContext(_ storage: UnsafeMutableRawPointer) -> Unmanaged<TapContext> {
    // The slot is immutable after publication and lives until the final callback.
    guard let pointer = bitchord_context_acquire(storage) else {
        preconditionFailure("Missing audio tap context")
    }
    return Unmanaged<TapContext>.fromOpaque(pointer)
}

private let tapInit: MTAudioProcessingTapInitCallback = { _, clientInfo, storageOut in
    storageOut.pointee = clientInfo
}

private let tapFinalize: MTAudioProcessingTapFinalizeCallback = { tap in
    let storage = MTAudioProcessingTapGetStorage(tap)
    retainedContext(storage).release()
    bitchord_context_destroy(storage)
}

private let tapPrepare: MTAudioProcessingTapPrepareCallback = { tap, maxFrames, format in
    context(of: tap).prepare(maxFrames: Int(maxFrames), asbd: format.pointee)
}

private let tapUnprepare: MTAudioProcessingTapUnprepareCallback = { tap in
    context(of: tap).unprepare()
}

private let tapProcess: MTAudioProcessingTapProcessCallback = { tap, numberFrames, _, bufferList, framesOut, flagsOut in
    var range = CMTimeRange.invalid
    let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferList, flagsOut, &range, framesOut)
    guard status == noErr else {
        framesOut.pointee = 0
        return
    }
    let endOfStream = flagsOut.pointee & kMTAudioProcessingTapFlag_EndOfStream != 0
    context(of: tap).process(bufferList, frames: Int(framesOut.pointee), range: range, endOfStream: endOfStream)
}
