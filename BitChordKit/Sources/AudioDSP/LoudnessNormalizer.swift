import Accelerate
import Foundation

/// What the audio pipeline readout shows for loudness normalization.
///
/// The two values Android publishes through `AudioOutputStatus.publishLoudness`:
/// both nil whenever the setting is off or the track's figure isn't known yet.
public struct LoudnessReadout: Equatable, Sendable {
    /// The gain being applied, in decibels (whole millibels / 100).
    public let gainDb: Float?

    /// YouTube's own loudness figure for the track, shown as "measured".
    public let loudnessDb: Float?

    public init(gainDb: Float?, loudnessDb: Float?) {
        self.gainDb = gainDb
        self.loudnessDb = loudnessDb
    }

    public static let inactive = LoudnessReadout(gainDb: nil, loudnessDb: nil)

    /// Whether normalization is altering samples.
    public var isActive: Bool { gainDb != nil }
}

/// Levels every track to the same loudness using YouTube's own normalization
/// figure for it (`playerConfig.audioConfig.loudnessDb`, resolved alongside the
/// stream).
///
/// SAFETY: Control/render hand-off uses C11 atomics (`AtomicWord`) and `preCounter`/`postCounter`
/// wait-free snapshot validation; `render` is owned exclusively by the audio render thread.
public final class LoudnessNormalizer: FloatAudioProcessor, @unchecked Sendable {

    /// Bounds on the target gain, in millibels (Android's `MIN/MAX_LOUDNESS_GAIN_MB`).
    public static let minGainMillibels = -1500
    public static let maxGainMillibels = 300

    /// How long to wait before looking a track's figure up once more, when it
    /// had not resolved yet at the start of the track (Android's `LOUDNESS_RETRY_MS`).
    public static let retryDelay: TimeInterval = 6

    /// The target gain for a track whose YouTube loudness figure is [loudnessDb],
    /// in millibels: `(-loudnessDb × 100)` rounded as Kotlin's `roundToInt`
    /// rounds (ties toward +∞), held to `minGainMillibels...maxGainMillibels`.
    ///
    /// nil for NaN or infinite input, which Android would have thrown on.
    public static func gainMillibels(forLoudnessDb loudnessDb: Double) -> Int? {
        guard loudnessDb.isFinite else { return nil }
        let scaled = min(max(-loudnessDb * 100.0, -1e9), 1e9)
        let rounded = JavaRounding.round(scaled)
        return Int(min(max(rounded, Int64(minGainMillibels)), Int64(maxGainMillibels)))
    }

    /// What the readout shows for this setting and figure — Android's
    /// `publishLoudness(gainDb = gainMb / 100f, lufs = loudnessDb)`.
    public static func readout(enabled: Bool, loudnessDb: Double?, adjustmentMillibels: Int = 0) -> LoudnessReadout {
        guard enabled, let loudnessDb, let baseGain = gainMillibels(forLoudnessDb: loudnessDb) else {
            return .inactive
        }
        let adjustment = min(max(adjustmentMillibels, -300), 300)
        let gain = min(max(baseGain + adjustment, minGainMillibels), maxGainMillibels)
        return LoudnessReadout(gainDb: Float(gain) / 100, loudnessDb: Float(loudnessDb))
    }

    // ---- Settings side (lock-free) -----------------------------------------

    /// Bit 0 = `isEnabled`, bits 1..32 = `Int32(adjustmentMillibels)`.
    private let modeWord = AtomicWord(LoudnessNormalizer.packMode(isEnabled: true, adjustmentMillibels: 0))
    /// `Double.bitPattern` as `Int64`; `.nan` means unknown/nil.
    private let trackLoudnessWord = AtomicWord(Int64(bitPattern: Double.nan.bitPattern))
    private let preCounter = AtomicWord(0)
    private let postCounter = AtomicWord(0)

    private static let scratchCapacity = 4_096

    private struct RenderState {
        var sampleRate: Float = 0
        var channelCount = 0
        var seenGen: Int64 = -1
        var isActive = false
        var inputAmplitude: Float = 1
        var targetAmplitude: Float = 1
        var gainStep: Float = 0
        var rampFrames = 0
        var peakLimit = LoudnessCompressor.fixedPointLimit
        var compressor = LoudnessCompressor()
        var scratchL: UnsafeMutablePointer<Float>
        var scratchR: UnsafeMutablePointer<Float>
        var scratchPeak: UnsafeMutablePointer<Float>
        var scratchGain: UnsafeMutablePointer<Float>

        mutating func nextInputAmplitude() -> Float {
            if rampFrames > 0 {
                rampFrames -= 1
                inputAmplitude = rampFrames == 0 ? targetAmplitude : inputAmplitude + gainStep
            }
            return inputAmplitude
        }
    }

    private let render: UnsafeMutablePointer<RenderState>

    /// Android turns normalization on by default.
    public init() {
        let cap = Self.scratchCapacity
        render = .allocate(capacity: 1)
        let state = RenderState(
            scratchL: .allocate(capacity: cap),
            scratchR: .allocate(capacity: cap),
            scratchPeak: .allocate(capacity: cap),
            scratchGain: .allocate(capacity: cap)
        )
        state.scratchL.initialize(repeating: 0, count: cap)
        state.scratchR.initialize(repeating: 0, count: cap)
        state.scratchPeak.initialize(repeating: 0, count: cap)
        state.scratchGain.initialize(repeating: 0, count: cap)
        render.initialize(to: state)
    }

    deinit {
        render.pointee.scratchL.deallocate()
        render.pointee.scratchR.deallocate()
        render.pointee.scratchPeak.deallocate()
        render.pointee.scratchGain.deallocate()
        render.deallocate()
    }

    @inline(__always)
    private static func packMode(isEnabled: Bool, adjustmentMillibels: Int) -> Int64 {
        let clamped = Int32(min(max(adjustmentMillibels, -300), 300))
        let adjBits = Int64(UInt32(bitPattern: clamped)) << 1
        return (isEnabled ? 1 : 0) | adjBits
    }

    @inline(__always)
    private static func unpackMode(_ word: Int64) -> (isEnabled: Bool, adjustmentMillibels: Int) {
        let enabled = (word & 1) == 1
        let adjustment = Int(Int32(truncatingIfNeeded: UInt64(bitPattern: word) >> 1))
        return (enabled, adjustment)
    }

    @inline(__always)
    private static func packLoudness(_ loudnessDb: Double?) -> Int64 {
        let value = loudnessDb ?? .nan
        return Int64(bitPattern: value.bitPattern)
    }

    @inline(__always)
    private static func unpackLoudness(_ word: Int64) -> Double? {
        let value = Double(bitPattern: UInt64(bitPattern: word))
        return value.isFinite ? value : nil
    }

    /// The loudness normalization setting. Returns the new readout.
    @discardableResult
    public func setEnabled(_ enabled: Bool) -> LoudnessReadout {
        preCounter.fetchAdd(1)
        while true {
            let current = modeWord.load()
            let (_, adjustment) = Self.unpackMode(current)
            let desired = Self.packMode(isEnabled: enabled, adjustmentMillibels: adjustment)
            if modeWord.compareExchange(expected: current, desired: desired) { break }
        }
        postCounter.fetchAdd(1)
        return readout
    }

    @discardableResult
    public func setMode(enabled: Bool, adjustmentMillibels: Int) -> LoudnessReadout {
        preCounter.fetchAdd(1)
        modeWord.store(Self.packMode(isEnabled: enabled, adjustmentMillibels: adjustmentMillibels))
        postCounter.fetchAdd(1)
        return readout
    }

    /// The current track's YouTube loudness figure, or nil while it is unknown.
    @discardableResult
    public func setTrackLoudness(_ loudnessDb: Double?) -> LoudnessReadout {
        preCounter.fetchAdd(1)
        trackLoudnessWord.store(Self.packLoudness(loudnessDb))
        postCounter.fetchAdd(1)
        return readout
    }

    /// Both at once.
    @discardableResult
    public func apply(enabled: Bool, loudnessDb: Double?) -> LoudnessReadout {
        preCounter.fetchAdd(1)
        while true {
            let current = modeWord.load()
            let (_, adjustment) = Self.unpackMode(current)
            let desired = Self.packMode(isEnabled: enabled, adjustmentMillibels: adjustment)
            if modeWord.compareExchange(expected: current, desired: desired) { break }
        }
        trackLoudnessWord.store(Self.packLoudness(loudnessDb))
        postCounter.fetchAdd(1)
        return readout
    }

    /// What the readout should show right now.
    public var readout: LoudnessReadout {
        while true {
            let post = postCounter.load()
            let mode = modeWord.load()
            let rawLoudness = trackLoudnessWord.load()
            if preCounter.load() == post {
                let (enabled, adjustment) = Self.unpackMode(mode)
                return Self.readout(
                    enabled: enabled,
                    loudnessDb: Self.unpackLoudness(rawLoudness),
                    adjustmentMillibels: adjustment)
            }
        }
    }

    /// Whether normalization is altering samples: switched on, with a figure known.
    public var isActive: Bool {
        readout.isActive
    }

    // ---- Audio side --------------------------------------------------------

    public func configure(sampleRate: Double, channelCount: Int) {
        render.pointee.sampleRate = Float(sampleRate)
        render.pointee.channelCount = channelCount
        syncFromControl(ramp: false)
    }

    public func process(_ channels: DSPChannels) {
        let renderState = render
        let post = postCounter.load()
        if post != renderState.pointee.seenGen {
            syncFromControl(ramp: true)
        }
        let frameCount = channels.frameCount
        let channelCount = channels.channelCount
        guard renderState.pointee.isActive, frameCount > 0, renderState.pointee.sampleRate > 0,
            channelCount == renderState.pointee.channelCount
        else { return }

        let stride = channels.stride
        let inverseScale = LoudnessCompressor.inverseScale
        let peakLimit = renderState.pointee.peakLimit
        var compressor = renderState.pointee.compressor
        if channelCount == 2 {
            let left = channels.base(of: 0)
            let right = channels.base(of: 1)
            if renderState.pointee.rampFrames == 0 {
                let scratchL = renderState.pointee.scratchL
                let scratchR = renderState.pointee.scratchR
                let scratchPeak = renderState.pointee.scratchPeak
                let scratchGain = renderState.pointee.scratchGain
                let vStride = vDSP_Stride(stride)
                var amp = renderState.pointee.inputAmplitude
                var negLimit = -peakLimit
                var posLimit = peakLimit
                var invScale = inverseScale
                var offset = 0
                var remaining = frameCount
                while remaining > 0 {
                    let chunk = min(remaining, Self.scratchCapacity)
                    let count = vDSP_Length(chunk)
                    let lPtr = left + offset * stride
                    let rPtr = right + offset * stride

                    vDSP_vsmul(lPtr, vStride, &amp, scratchL, 1, count)
                    vDSP_vsmul(rPtr, vStride, &amp, scratchR, 1, count)
                    vDSP_vabs(scratchL, 1, scratchPeak, 1, count)
                    vDSP_vabs(scratchR, 1, scratchGain, 1, count)
                    vDSP_vmax(scratchPeak, 1, scratchGain, 1, scratchPeak, 1, count)

                    var frame = 0
                    while frame < chunk {
                        scratchGain[frame] = compressor.gain(forPeak: scratchPeak[frame])
                        frame += 1
                    }

                    vDSP_vmul(scratchL, 1, scratchGain, 1, scratchL, 1, count)
                    vDSP_vmul(scratchR, 1, scratchGain, 1, scratchR, 1, count)
                    vDSP_vclip(scratchL, 1, &negLimit, &posLimit, scratchL, 1, count)
                    vDSP_vclip(scratchR, 1, &negLimit, &posLimit, scratchR, 1, count)
                    vDSP_vsmul(scratchL, 1, &invScale, lPtr, vStride, count)
                    vDSP_vsmul(scratchR, 1, &invScale, rPtr, vStride, count)

                    offset += chunk
                    remaining -= chunk
                }
            } else {
                var frame = 0
                while frame < frameCount {
                    let index = frame * stride
                    let inputAmplitude = renderState.pointee.nextInputAmplitude()
                    let gain = compressor.gain(
                        forPeak: max(
                            abs(left[index] * inputAmplitude),
                            abs(right[index] * inputAmplitude)))
                    left[index] =
                        LoudnessCompressor.limit(left[index] * inputAmplitude * gain, to: peakLimit) * inverseScale
                    right[index] =
                        LoudnessCompressor.limit(right[index] * inputAmplitude * gain, to: peakLimit) * inverseScale
                    frame += 1
                }
            }
        } else {
            var frame = 0
            while frame < frameCount {
                let index = frame * stride
                let inputAmplitude = renderState.pointee.nextInputAmplitude()
                var peak: Float = 0
                var channel = 0
                while channel < channelCount {
                    peak = max(peak, abs(channels.base(of: channel)[index] * inputAmplitude))
                    channel += 1
                }
                let gain = compressor.gain(forPeak: peak)
                channel = 0
                while channel < channelCount {
                    let base = channels.base(of: channel)
                    base[index] =
                        LoudnessCompressor.limit(base[index] * inputAmplitude * gain, to: peakLimit) * inverseScale
                    channel += 1
                }
                frame += 1
            }
        }
        renderState.pointee.compressor = compressor
    }

    /// The session effect Android uses is not flushed on a seek, so neither is this.
    public func flush() {}

    public func reset() {
        render.pointee.sampleRate = 0
        render.pointee.channelCount = 0
        render.pointee.isActive = false
        render.pointee.seenGen = -1
    }

    private func syncFromControl(ramp: Bool) {
        let post = postCounter.load()
        let mode = modeWord.load()
        let rawLoudness = trackLoudnessWord.load()
        guard preCounter.load() == post else {
            // A concurrent writer is mid-update; wait for the next block when `!ramp` isn't needed,
            // or read once cleanly during non-RT configure.
            if !ramp {
                while true {
                    let retryPost = postCounter.load()
                    let retryMode = modeWord.load()
                    let retryLoudness = trackLoudnessWord.load()
                    if preCounter.load() == retryPost {
                        adopt(mode: retryMode, rawLoudness: retryLoudness, gen: retryPost, ramp: false)
                        return
                    }
                }
            }
            return
        }
        adopt(mode: mode, rawLoudness: rawLoudness, gen: post, ramp: ramp)
    }

    private func adopt(mode: Int64, rawLoudness: Int64, gen: Int64, ramp: Bool) {
        let renderState = render
        let (enabled, adjustment) = Self.unpackMode(mode)
        let currentReadout = Self.readout(
            enabled: enabled,
            loudnessDb: Self.unpackLoudness(rawLoudness),
            adjustmentMillibels: adjustment)
        let millibels = Int32(((currentReadout.gainDb ?? 0) * 100).rounded())
        let wasActive = renderState.pointee.isActive
        renderState.pointee.seenGen = gen
        renderState.pointee.isActive = currentReadout.isActive
        // `pow(10, mB / 2000.0f)`: millibels to a linear amplitude.
        let targetAmplitude = Float(pow(10.0, Double(Float(millibels) / 2000)))
        renderState.pointee.targetAmplitude = targetAmplitude * LoudnessCompressor.scale
        renderState.pointee.peakLimit =
            adjustment > 0 ? 0.8912509 * LoudnessCompressor.scale : LoudnessCompressor.fixedPointLimit
        if ramp, wasActive, renderState.pointee.isActive, renderState.pointee.sampleRate > 0 {
            renderState.pointee.rampFrames = max(1, Int(renderState.pointee.sampleRate * 0.01))
            renderState.pointee.gainStep =
                (renderState.pointee.targetAmplitude - renderState.pointee.inputAmplitude)
                / Float(renderState.pointee.rampFrames)
        } else {
            renderState.pointee.rampFrames = 0
            renderState.pointee.inputAmplitude = renderState.pointee.targetAmplitude
        }
        renderState.pointee.compressor.initialize(
            targetGain: targetAmplitude, sampleRate: renderState.pointee.sampleRate)
    }
}

/// AOSP's `le_fx::AdaptiveDynamicRangeCompression`, which is what Android's
/// `LoudnessEnhancer` runs its gained signal through. Works in 16-bit sample
/// units (full scale 32768) like the original, whose float build scales in and
/// out around it.
struct LoudnessCompressor {
    static let scale: Float = 32768
    static let inverseScale: Float = 1 / 32768
    static let minLogAbsValue: Float = 0.032767
    static let fixedPointLimit: Float = 32767
    static let compressionRatio: Float = 7
    static let tauAttack: Float = 0.001
    static let tauRelease: Float = 0.015

    var state: Float = 0
    var compressorGain: Float = 1
    var alphaAttack: Float = 0
    var alphaRelease: Float = 0
    var slope: Float = 1 / 7 - 1
    var kneeThreshold: Float = 0

    mutating func initialize(targetGain: Float, sampleRate: Float) {
        kneeThreshold = Self.kneeThreshold(decibels: Self.kneeDecibels(forTargetGain: targetGain))
        state = 0
        compressorGain = 1
        alphaAttack = sampleRate > 0 ? exp(-1 / (Self.tauAttack * sampleRate)) : 0
        alphaRelease = sampleRate > 0 ? exp(-1 / (Self.tauRelease * sampleRate)) : 0
        slope = 1 / Self.compressionRatio - 1
    }

    /// Advances the envelope by one frame whose loudest channel is [peak]
    /// (already gained, in 16-bit units) and returns the gain to apply to it.
    @inline(__always)
    mutating func gain(forPeak peak: Float) -> Float {
        let peakLog = Self.fastLog(max(peak, Self.minLogAbsValue))
        let overshoot = peakLog - kneeThreshold
        let controlVoltage = max(overshoot, 0) * slope
        let previous = state
        if controlVoltage <= state {
            state = alphaAttack * state + (1 - alphaAttack) * controlVoltage
        } else {
            state = alphaRelease * state + (1 - alphaRelease) * controlVoltage
        }
        compressorGain *= exp(state - previous)
        return compressorGain
    }

    @inline(__always)
    static func limit(_ value: Float, to peak: Float = fixedPointLimit) -> Float {
        min(max(value, -peak), peak)
    }

    /// Knee in dBFS, interpolated from the target gain the way
    /// `set_knee_threshold_via_target_gain` does, clamped at the table's ends.
    static func kneeDecibels(forTargetGain gain: Float) -> Float {
        let gains: (Float, Float, Float, Float, Float) = (1, 2, 3, 4, 5)
        let knees: (Float, Float, Float, Float, Float) = (-8, -8, -8.5, -9, -10)
        if gain <= gains.0 { return knees.0 }
        if gain <= gains.1 { return knees.0 + (knees.1 - knees.0) * (gain - gains.0) / (gains.1 - gains.0) }
        if gain <= gains.2 { return knees.1 + (knees.2 - knees.1) * (gain - gains.1) / (gains.2 - gains.1) }
        if gain <= gains.3 { return knees.2 + (knees.3 - knees.2) * (gain - gains.2) / (gains.3 - gains.2) }
        if gain <= gains.4 { return knees.3 + (knees.4 - knees.3) * (gain - gains.3) / (gains.4 - gains.3) }
        return knees.4
    }

    /// The knee in natural-log units of a 16-bit amplitude: ln(10)/20 × dB + ln(32767).
    static func kneeThreshold(decibels: Float) -> Float {
        0.1151292546497023 * decibels + 10.397177190355384
    }

    /// `le_fx::math::fast_log`: a bit-twiddled log2 with a quadratic mantissa fit, times ln 2.
    @inline(__always)
    static func fastLog(_ value: Float) -> Float {
        fastLog2(value) * 0.6931471805599453
    }

    @inline(__always)
    static func fastLog2(_ value: Float) -> Float {
        var bits = Int32(bitPattern: value.bitPattern)
        let log2 = Int32((bits >> 23) & 255) - 128
        bits &= ~(255 << 23)
        bits += 127 << 23
        let mantissa = Float(bitPattern: UInt32(bitPattern: bits))
        let fitted = ((-1.0 / 3) * mantissa + 2) * mantissa - 2.0 / 3
        return fitted + Float(log2)
    }
}
