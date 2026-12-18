import Accelerate
import Foundation
import os

/// Ten-section parametric equaliser (seven manual bands, the tone pad's three),
/// automatic make-up gain and left/right balance.
///
/// ## The layout
///
/// `EqualizerLayout` fixes the sections. The manual tab's ends are shelves
/// (cornered at 60 Hz and 14 kHz) with bells between them; the tone pad owns a
/// 250 Hz low shelf, a 1 kHz bell and a 4 kHz high shelf. Balance is an output
/// trim rather than an extra section, and is ignored for anything but stereo.
///
/// ## State-variable filters
///
/// Two-integrator state-variable sections using the bilinear transform with
/// frequency pre-warping (the standard trapezoidal SVF). Chosen because SVFs
/// decouple frequency from Q — changing gain or bandwidth does not shift the
/// centre — and because their internal states stay bounded under parameter
/// modulation, which lets the user drag a band smoothly without transients.
///
/// ## Gliding
///
/// Every slider change is a target, not a step. The processor updates its
/// coefficients once per `glideFrames` frames, chasing the target curve. That
/// turns an abrupt preset switch into a short, inaudible glide instead of a
/// transient that would clip or click.
///
/// ## Threading
///
/// `setTuning` and `apply` may be called from any thread; the target curve is
/// handed to the audio thread through a lock-free triple buffer. See
/// `FloatAudioProcessor` for which calls belong to the audio thread. The render
/// path loops with `while` rather than `for … in` a range: unoptimised builds
/// heap-allocate a range iterator per step, and a Debug build of the app still
/// runs this code on the audio thread.
///
/// SAFETY: Control/render hand-off uses `FloatTripleBuffer`; raw render buffers are touched only by the audio thread.
public final class EqualizerProcessor: FloatAudioProcessor, @unchecked Sendable {

    // Target layout inside a triple-buffer slot.
    static let targetGains = 0
    static let targetQs = EqualizerLayout.slotCount
    static let targetPreamp = 2 * EqualizerLayout.slotCount
    static let targetBalance = targetPreamp + 1
    static let targetLength = targetBalance + 1

    let targets: FloatTripleBuffer
    let control = OSAllocatedUnfairLock(initialState: Tuning.off)

    let render: UnsafeMutablePointer<RenderState>
    private let slotBank: UnsafeMutablePointer<Float>
    let slotFrequency: UnsafeMutablePointer<Float>
    let slotKind: UnsafeMutablePointer<EqualizerFilterKind>
    let currentGainDb: UnsafeMutablePointer<Float>
    let currentQ: UnsafeMutablePointer<Float>
    let coeffA1: UnsafeMutablePointer<Float>
    let coeffA2: UnsafeMutablePointer<Float>
    let coeffA3: UnsafeMutablePointer<Float>
    let mixInput: UnsafeMutablePointer<Float>
    let mixBand: UnsafeMutablePointer<Float>
    let mixLow: UnsafeMutablePointer<Float>
    /// Which sections are worth running this sub-block, and whether each ran last time.
    let activeSlots: UnsafeMutablePointer<Int>
    let running: UnsafeMutablePointer<Bool>
    let biquadSetup: vDSP_biquad_Setup?
    let biquadCoeffs: UnsafeMutablePointer<Float>
    let biquadDelay: UnsafeMutablePointer<Float>
    let biquadScratch: UnsafeMutablePointer<Float>
    static let biquadDelayPerChannel = EqualizerLayout.slotCount * 2 + 2
    static let biquadScratchCapacity = 4_096

    static let preallocatedChannelCapacity = 8

    public init() {
        let slots = EqualizerLayout.slotCount
        targets = FloatTripleBuffer(initial: Self.encode(.off))
        render = .allocate(capacity: 1)
        var initial = RenderState()
        let filterCap = Self.preallocatedChannelCapacity * slots * 2
        initial.filterState = .allocate(capacity: filterCap)
        initial.filterState?.initialize(repeating: 0, count: filterCap)
        initial.filterStateCapacity = filterCap
        initial.channelGain = .allocate(capacity: Self.preallocatedChannelCapacity)
        initial.channelGain?.initialize(repeating: 1, count: Self.preallocatedChannelCapacity)
        initial.channelGainCapacity = Self.preallocatedChannelCapacity
        render.initialize(to: initial)
        var initialDoubleCoeffs = [Double](repeating: 0, count: slots * 5)
        for slot in 0..<slots {
            initialDoubleCoeffs[slot * 5] = 1
        }
        biquadSetup = vDSP_biquad_CreateSetup(initialDoubleCoeffs, vDSP_Length(slots))
        biquadCoeffs = .allocate(capacity: slots * 5)
        biquadCoeffs.initialize(repeating: 0, count: slots * 5)
        for slot in 0..<slots {
            biquadCoeffs[slot * 5] = 1
        }
        let delayTotal = Self.preallocatedChannelCapacity * Self.biquadDelayPerChannel
        biquadDelay = .allocate(capacity: delayTotal)
        biquadDelay.initialize(repeating: 0, count: delayTotal)
        biquadScratch = .allocate(capacity: Self.biquadScratchCapacity)
        biquadScratch.initialize(repeating: 0, count: Self.biquadScratchCapacity)
        slotBank = .allocate(capacity: slots * 9)
        slotBank.initialize(repeating: 0, count: slots * 9)
        slotFrequency = slotBank
        currentGainDb = slotBank + slots
        currentQ = slotBank + slots * 2
        coeffA1 = slotBank + slots * 3
        coeffA2 = slotBank + slots * 4
        coeffA3 = slotBank + slots * 5
        mixInput = slotBank + slots * 6
        mixBand = slotBank + slots * 7
        mixLow = slotBank + slots * 8
        currentQ.update(repeating: EqualizerLayout.restingQ, count: slots)
        slotKind = .allocate(capacity: slots)
        activeSlots = .allocate(capacity: slots)
        activeSlots.initialize(repeating: 0, count: slots)
        running = .allocate(capacity: slots)
        running.initialize(repeating: false, count: slots)
        for (index, slot) in EqualizerLayout.slots.enumerated() {
            slotFrequency[index] = slot.frequencyHz
            (slotKind + index).initialize(to: slot.kind)
        }
    }

    deinit {
        if let biquadSetup { vDSP_biquad_DestroySetup(biquadSetup) }
        biquadCoeffs.deallocate()
        biquadDelay.deallocate()
        biquadScratch.deallocate()
        render.pointee.filterState?.deallocate()
        render.pointee.channelGain?.deallocate()
        render.deallocate()
        slotBank.deallocate()
        slotKind.deallocate()
        activeSlots.deallocate()
        running.deallocate()
    }

    // ---- Constants ---------------------------------------------------------

    /// Frames between coefficient updates. About 1.5 ms at 44.1 kHz.
    static let glideFrames = 64

    /// Per-sub-block glide fraction. About an 18 ms time constant — a fast drag still tracks.
    static let glideRate: Float = 0.08

    /// Below this a band is doing nothing anyone can hear, so it counts as flat.
    static let settledDb: Float = 0.01

    /// Same idea for the balance trim, where the scale is -1 to 1.
    static let settledBalance: Float = 0.0005

    static let minQ: Float = 0.05
    static let minHz: Float = 10

    /// Keeps `tan` away from its pole at Nyquist.
    static let maxFrequencyFraction: Float = 0.45

    /// Integrator states below this are flushed to zero, so a decaying filter
    /// never lands in denormal arithmetic.
    static let denormalFloor: Float = 1e-12

}
