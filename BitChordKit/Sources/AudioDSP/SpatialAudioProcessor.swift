import Accelerate

/// Cheap stand-in for "spatial audio": widens the mid/side image and mixes in a
/// short, low-passed cross-feed between channels — the same trick most consumer
/// virtual-surround plugins use. O(1) per sample, no FFT or convolution, so it
/// costs nothing worth measuring on a phone CPU.
///
/// Stereo only: any other channel count passes through untouched.
///
/// SAFETY: Control/render hand-off uses `AtomicWord`; `render` and scratch buffers are owned
/// exclusively by the audio render thread.
public final class SpatialAudioProcessor: FloatAudioProcessor, @unchecked Sendable {

    /// How much wider the stereo image gets. 1.0 = untouched.
    public static let widthGain: Float = 2.5

    /// Make-up attenuation after widening, so the wider side energy doesn't clip.
    public static let outputGain: Float = 0.82

    /// How much of the delayed, low-passed opposite channel gets mixed back in.
    public static let crossfeedGain: Float = 0.2

    /// One-pole low-pass factor on the cross-fed signal — dulls it, like a far ear would.
    public static let lowpassCoefficient: Float = 0.3

    /// Cross-feed delay.
    public static let delayMilliseconds = 15

    private static let preallocatedDelayCapacity = 4_096
    private static let scratchCapacity = 4_096

    private struct RenderState {
        var sampleRate: Double = 0
        var channelCount = 0
        var delayLeft: UnsafeMutablePointer<Float>?
        var delayRight: UnsafeMutablePointer<Float>?
        var delayCapacity = 0
        var delaySize = 0
        var delayIndex = 0
        var lowpassLeft: Float = 0
        var lowpassRight: Float = 0
        var scratchInL: UnsafeMutablePointer<Float>
        var scratchInR: UnsafeMutablePointer<Float>
        var scratchMid: UnsafeMutablePointer<Float>
        var scratchSide: UnsafeMutablePointer<Float>
    }

    private let enabledFlag = AtomicWord(0)
    private let appliesFlag = AtomicWord(0)
    private let render: UnsafeMutablePointer<RenderState>

    public init() {
        render = .allocate(capacity: 1)
        let capacity = Self.preallocatedDelayCapacity
        let delayLeft = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        let delayRight = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        delayLeft.initialize(repeating: 0, count: capacity)
        delayRight.initialize(repeating: 0, count: capacity)
        let scratch = Self.scratchCapacity
        let initial = RenderState(
            delayLeft: delayLeft,
            delayRight: delayRight,
            delayCapacity: capacity,
            scratchInL: .allocate(capacity: scratch),
            scratchInR: .allocate(capacity: scratch),
            scratchMid: .allocate(capacity: scratch),
            scratchSide: .allocate(capacity: scratch)
        )
        initial.scratchInL.initialize(repeating: 0, count: scratch)
        initial.scratchInR.initialize(repeating: 0, count: scratch)
        initial.scratchMid.initialize(repeating: 0, count: scratch)
        initial.scratchSide.initialize(repeating: 0, count: scratch)
        render.initialize(to: initial)
    }

    deinit {
        releaseDelay()
        render.pointee.scratchInL.deallocate()
        render.pointee.scratchInR.deallocate()
        render.pointee.scratchMid.deallocate()
        render.pointee.scratchSide.deallocate()
        render.deallocate()
    }

    /// The listener's toggle. Takes effect at the next block; safe from any thread.
    public var isEnabled: Bool {
        get { enabledFlag.load() != 0 }
        set { enabledFlag.store(newValue ? 1 : 0) }
    }

    /// Whether the configured stream is one the widening applies to (stereo).
    public var appliesToConfiguredFormat: Bool {
        appliesFlag.load() != 0
    }

    public func configure(sampleRate: Double, channelCount: Int) {
        let renderState = render
        renderState.pointee.sampleRate = sampleRate
        renderState.pointee.channelCount = channelCount
        guard channelCount == 2, sampleRate > 0 else {
            renderState.pointee.delaySize = 0
            renderState.pointee.delayIndex = 0
            renderState.pointee.lowpassLeft = 0
            renderState.pointee.lowpassRight = 0
            appliesFlag.store(0)
            return
        }
        appliesFlag.store(1)
        // Android rounds `sampleRate * 15 / 1000f` with Math.round: 44.1 kHz gives 662.
        let delaySamples = max(Int(JavaRounding.round(Float(Int(sampleRate) * Self.delayMilliseconds) / 1000)), 1)
        if delaySamples > renderState.pointee.delayCapacity {
            releaseDelay()
            renderState.pointee.delayLeft = .allocate(capacity: delaySamples)
            renderState.pointee.delayRight = .allocate(capacity: delaySamples)
            renderState.pointee.delayLeft?.initialize(repeating: 0, count: delaySamples)
            renderState.pointee.delayRight?.initialize(repeating: 0, count: delaySamples)
            renderState.pointee.delayCapacity = delaySamples
        }
        renderState.pointee.delaySize = delaySamples
        flush()
    }

    /// Widens [channels] in place. Headroom is preserved: nothing is clamped to ±1.
    public func process(_ channels: DSPChannels) {
        let frameCount = channels.frameCount
        guard enabledFlag.load() != 0, frameCount > 0, channels.channelCount == 2 else { return }
        let renderState = render
        let delaySize = renderState.pointee.delaySize
        guard delaySize > 0, let delayLeft = renderState.pointee.delayLeft,
            let delayRight = renderState.pointee.delayRight
        else {
            return
        }

        let left = channels.base(of: 0)
        let right = channels.base(of: 1)
        let stride = channels.stride
        let widthGain = Self.widthGain
        let outputGain = Self.outputGain
        let crossfeedGain = Self.crossfeedGain
        let lowpass = Self.lowpassCoefficient

        var delayIndex = renderState.pointee.delayIndex
        var lowpassLeft = renderState.pointee.lowpassLeft
        var lowpassRight = renderState.pointee.lowpassRight

        let inL = renderState.pointee.scratchInL
        let inR = renderState.pointee.scratchInR
        let mid = renderState.pointee.scratchMid
        let side = renderState.pointee.scratchSide
        let vStride = vDSP_Stride(stride)
        var zero: Float = 0
        var half: Float = 0.5
        var sideScale: Float = 0.5 * widthGain
        var outScale = outputGain

        var offset = 0
        var remaining = frameCount
        while remaining > 0 {
            let chunk = min(remaining, Self.scratchCapacity)
            let lPtr = left + offset * stride
            let rPtr = right + offset * stride
            let count = vDSP_Length(chunk)
            if stride == 1 {
                inL.update(from: lPtr, count: chunk)
                inR.update(from: rPtr, count: chunk)
            } else {
                vDSP_vsadd(lPtr, vStride, &zero, inL, 1, count)
                vDSP_vsadd(rPtr, vStride, &zero, inR, 1, count)
            }

            vDSP_vadd(inL, 1, inR, 1, mid, 1, count)
            vDSP_vsmul(mid, 1, &half, mid, 1, count)
            vDSP_vsub(inR, 1, inL, 1, side, 1, count)
            vDSP_vsmul(side, 1, &sideScale, side, 1, count)
            var frame = 0
            while frame < chunk {
                let inLeft = inL[frame]
                let inRight = inR[frame]
                let widenedL = mid[frame] + side[frame]
                let widenedR = mid[frame] - side[frame]
                let delayedRight = delayRight[delayIndex]
                let delayedLeft = delayLeft[delayIndex]
                lowpassLeft += lowpass * (delayedRight - lowpassLeft)
                lowpassRight += lowpass * (delayedLeft - lowpassRight)
                mid[frame] = widenedL + lowpassLeft * crossfeedGain
                side[frame] = widenedR + lowpassRight * crossfeedGain
                delayLeft[delayIndex] = inLeft
                delayRight[delayIndex] = inRight
                delayIndex += 1
                if delayIndex == delaySize { delayIndex = 0 }
                frame += 1
            }

            vDSP_vsmul(mid, 1, &outScale, lPtr, vStride, count)
            vDSP_vsmul(side, 1, &outScale, rPtr, vStride, count)
            offset += chunk
            remaining -= chunk
        }

        renderState.pointee.delayIndex = delayIndex
        renderState.pointee.lowpassLeft = lowpassLeft
        renderState.pointee.lowpassRight = lowpassRight
    }

    public func flush() {
        let renderState = render
        let size = renderState.pointee.delaySize
        renderState.pointee.delayLeft?.update(repeating: 0, count: size)
        renderState.pointee.delayRight?.update(repeating: 0, count: size)
        renderState.pointee.delayIndex = 0
        renderState.pointee.lowpassLeft = 0
        renderState.pointee.lowpassRight = 0
    }

    public func reset() {
        appliesFlag.store(0)
        let renderState = render
        let size = renderState.pointee.delaySize
        if size > 0 {
            renderState.pointee.delayLeft?.update(repeating: 0, count: size)
            renderState.pointee.delayRight?.update(repeating: 0, count: size)
        }
        renderState.pointee.delaySize = 0
        renderState.pointee.delayIndex = 0
        renderState.pointee.lowpassLeft = 0
        renderState.pointee.lowpassRight = 0
        renderState.pointee.channelCount = 0
        renderState.pointee.sampleRate = 0
    }

    private func releaseDelay() {
        let renderState = render
        renderState.pointee.delayLeft?.deallocate()
        renderState.pointee.delayRight?.deallocate()
        renderState.pointee.delayLeft = nil
        renderState.pointee.delayRight = nil
        renderState.pointee.delayCapacity = 0
        renderState.pointee.delaySize = 0
    }
}
