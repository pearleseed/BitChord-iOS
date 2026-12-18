import Accelerate
import Foundation
import os

extension EqualizerProcessor {

    /// What the settings side last asked for.
    struct Tuning {
        var isEnabled: Bool
        var curve: EqualizerCurve
        var balance: Float

        static let off = Tuning(isEnabled: false, curve: .flat, balance: 0)
    }

    /// Everything the audio thread owns that isn't a per-slot array. Kept in
    /// manually allocated memory so the render path does no exclusivity checks
    /// and no retain/release on Swift containers.
    struct RenderState {
        var sampleRate: Float = 0
        var channelCount = 0
        var currentPreampDb: Float = 0
        var currentBalance: Float = 0
        /// Two integrator states per section, per channel.
        var filterState: UnsafeMutablePointer<Float>?
        var filterStateCapacity = 0
        var filterStateCount = 0
        /// Output trim per channel: make-up attenuation, and balance where stereo.
        var channelGain: UnsafeMutablePointer<Float>?
        var channelGainCapacity = 0
        var channelGainCount = 0
        var biquadSynced = false
        var biquadDirty = true
    }

    // ---- Settings side -----------------------------------------------------

    /// Aims the equaliser. Nothing here is read until the next sub-block boundary.
    ///
    /// `enabled = false` is a flat curve and a centred balance rather than a
    /// bypass flag, so switching the equaliser off glides down to nothing like
    /// every other change instead of cutting the current curve out from under a
    /// playing track. Once the glide lands the processor hands samples back
    /// untouched.
    public func setTuning(enabled: Bool, curve: EqualizerCurve, balance: Float) {
        let tuning =
            enabled
            ? Tuning(isEnabled: true, curve: curve, balance: EqualizerSettings.clampedBalance(balance))
            : Tuning.off
        let encoded = Self.encode(tuning)
        control.withLock { current in
            current = tuning
            targets.publish { slot in
                encoded.withUnsafeBufferPointer { slot.update(from: $0.baseAddress!, count: Self.targetLength) }
            }
        }
    }

    /// Renders [settings] into a curve and aims the equaliser at it.
    public func apply(_ settings: EqualizerSettings) {
        setTuning(enabled: settings.isEnabled, curve: settings.curve, balance: settings.balance)
    }

    /// Whether the equaliser is switched on (even to a flat curve) — the
    /// setting, not whether the glide has finished.
    public var isEnabled: Bool {
        control.withLock { $0.isEnabled }
    }

    /// The curve the equaliser is aiming at: `EqualizerCurve.flat` while off.
    public var targetCurve: EqualizerCurve {
        control.withLock { $0.curve }
    }

    /// The balance the equaliser is aiming at: 0 while off.
    public var targetBalance: Float {
        control.withLock { $0.balance }
    }

    static func encode(_ tuning: Tuning) -> [Float] {
        var values = [Float](repeating: 0, count: targetLength)
        for slot in 0..<EqualizerLayout.slotCount {
            values[targetGains + slot] = tuning.curve.gainsDb[slot]
            values[targetQs + slot] = tuning.curve.qualityFactors[slot]
        }
        values[targetPreamp] = tuning.curve.preampDb
        values[targetBalance] = tuning.balance
        return values
    }

    // ---- Audio side --------------------------------------------------------

    public func configure(sampleRate: Double, channelCount: Int) {
        let renderState = render
        renderState.pointee.sampleRate = Float(sampleRate)
        renderState.pointee.channelCount = max(channelCount, 0)
        let required = renderState.pointee.channelCount * EqualizerLayout.slotCount * 2
        if required > renderState.pointee.filterStateCapacity {
            renderState.pointee.filterState?.deallocate()
            renderState.pointee.filterState = required > 0 ? .allocate(capacity: required) : nil
            renderState.pointee.filterStateCapacity = required
        }
        renderState.pointee.filterStateCount = required
        renderState.pointee.filterState?.initialize(repeating: 0, count: required)
        if renderState.pointee.channelCount > renderState.pointee.channelGainCapacity {
            renderState.pointee.channelGain?.deallocate()
            renderState.pointee.channelGain =
                renderState.pointee.channelCount > 0 ? .allocate(capacity: renderState.pointee.channelCount) : nil
            renderState.pointee.channelGainCapacity = renderState.pointee.channelCount
        }
        renderState.pointee.channelGainCount = renderState.pointee.channelCount
        renderState.pointee.channelGain?.initialize(repeating: 1, count: renderState.pointee.channelGainCount)
        biquadDelay.update(repeating: 0, count: Self.preallocatedChannelCapacity * Self.biquadDelayPerChannel)
        renderState.pointee.biquadSynced = true
        renderState.pointee.biquadDirty = true
        running.update(repeating: false, count: EqualizerLayout.slotCount)
        snapToTarget()
    }

    /// Filters [channels] in place. Headroom is preserved: nothing is clamped to ±1.
    ///
    /// A buffer whose channel count differs from the configured one is left
    /// untouched rather than mis-addressed.
    public func process(_ channels: DSPChannels) {
        let renderState = render
        let channelCount = renderState.pointee.channelCount
        let frameCount = channels.frameCount
        guard frameCount > 0, channelCount >= 1, renderState.pointee.sampleRate > 0,
            channels.channelCount == channelCount,
            let filterState = renderState.pointee.filterState,
            let channelGain = renderState.pointee.channelGain
        else { return }

        let (target, isNewTarget) = targets.acquire()
        if isNewTarget {
            renderState.pointee.biquadDirty = true
        }
        if isFlat(target) && isSettled(target) { return }

        let stride = channels.stride
        let slots = EqualizerLayout.slotCount

        if renderState.pointee.biquadSynced, isSettled(target),
            channelCount <= Self.preallocatedChannelCapacity,
            let setup = biquadSetup
        {
            if renderState.pointee.biquadDirty {
                _ = prepareSections()
                prepareChannelGains()
                syncBiquadCoefficients(setup: setup)
                renderState.pointee.biquadDirty = false
            }
            let vStride = vDSP_Stride(stride)
            var zero: Float = 0
            var channel = 0
            while channel < channelCount {
                let base = channels.base(of: channel)
                let delay = biquadDelay + channel * Self.biquadDelayPerChannel
                var gain = channelGain[channel]
                var offset = 0
                var remaining = frameCount
                while remaining > 0 {
                    let chunk = min(remaining, Self.biquadScratchCapacity)
                    let length = vDSP_Length(chunk)
                    let ptr = base + offset * stride
                    if stride == 1 {
                        biquadScratch.update(from: ptr, count: chunk)
                    } else {
                        vDSP_vsadd(ptr, vStride, &zero, biquadScratch, 1, length)
                    }
                    vDSP_biquad(setup, delay, biquadScratch, 1, biquadScratch, 1, length)
                    if gain != 1 {
                        vDSP_vsmul(biquadScratch, 1, &gain, ptr, vStride, length)
                    } else if stride == 1 {
                        ptr.update(from: biquadScratch, count: chunk)
                    } else {
                        vDSP_vsadd(biquadScratch, 1, &zero, ptr, vStride, length)
                    }
                    offset += chunk
                    remaining -= chunk
                }
                channel += 1
            }
            return
        }

        renderState.pointee.biquadSynced = false
        var remaining = frameCount
        var frameOffset = 0
        while remaining > 0 {
            let subBlock = min(remaining, Self.glideFrames)
            glide(towards: target)
            let active = prepareSections()
            prepareChannelGains()

            var channel = 0
            while channel < channelCount {
                let base = channels.base(of: channel)
                let gain = channelGain[channel]
                let state = filterState + channel * slots * 2
                var frame = 0
                while frame < subBlock {
                    let index = (frameOffset + frame) * stride
                    var sample = base[index]
                    var position = 0
                    while position < active {
                        let slot = activeSlots[position]
                        let integrators = state + slot * 2
                        let ic1 = integrators[0]
                        let ic2 = integrators[1]
                        let residual = sample - ic2
                        let bandpass = coeffA1[slot] * ic1 + coeffA2[slot] * residual
                        let lowpass = ic2 + coeffA2[slot] * ic1 + coeffA3[slot] * residual
                        integrators[0] = 2 * bandpass - ic1
                        integrators[1] = 2 * lowpass - ic2
                        sample = mixInput[slot] * sample + mixBand[slot] * bandpass + mixLow[slot] * lowpass
                        position += 1
                    }
                    base[index] = sample * gain
                    frame += 1
                }
                channel += 1
            }
            flushDenormals(active, filterState: filterState, channelCount: channelCount)
            frameOffset += subBlock
            remaining -= subBlock
        }
    }

    public func flush() {
        if let filterState = render.pointee.filterState {
            filterState.update(repeating: 0, count: render.pointee.filterStateCount)
        }
        biquadDelay.update(repeating: 0, count: Self.preallocatedChannelCapacity * Self.biquadDelayPerChannel)
        render.pointee.biquadSynced = true
        render.pointee.biquadDirty = true
        running.update(repeating: false, count: EqualizerLayout.slotCount)
        snapToTarget()
    }

    public func reset() {
        let renderState = render
        if renderState.pointee.filterStateCount > 0 {
            renderState.pointee.filterState?.update(repeating: 0, count: renderState.pointee.filterStateCount)
        }
        biquadDelay.update(repeating: 0, count: Self.preallocatedChannelCapacity * Self.biquadDelayPerChannel)
        renderState.pointee.biquadSynced = false
        renderState.pointee.biquadDirty = true
        renderState.pointee.filterStateCount = 0
        renderState.pointee.channelGainCount = 0
        renderState.pointee.channelCount = 0
        renderState.pointee.sampleRate = 0
        running.update(repeating: false, count: EqualizerLayout.slotCount)
    }

    // ---- Gliding -----------------------------------------------------------

    private func snapToTarget() {
        let target = targets.acquire().values
        currentGainDb.update(from: target + Self.targetGains, count: EqualizerLayout.slotCount)
        currentQ.update(from: target + Self.targetQs, count: EqualizerLayout.slotCount)
        render.pointee.currentPreampDb = target[Self.targetPreamp]
        render.pointee.currentBalance = target[Self.targetBalance]
    }

    func glide(towards target: UnsafePointer<Float>) {
        var slot = 0
        while slot < EqualizerLayout.slotCount {
            currentGainDb[slot] = Self.linearGlide(currentGainDb[slot], target[Self.targetGains + slot])
            currentQ[slot] = Self.geometricGlide(currentQ[slot], target[Self.targetQs + slot])
            slot += 1
        }
        render.pointee.currentPreampDb = Self.linearGlide(render.pointee.currentPreampDb, target[Self.targetPreamp])
        render.pointee.currentBalance = Self.linearGlide(render.pointee.currentBalance, target[Self.targetBalance])
    }

    @inline(__always)
    private static func linearGlide(_ current: Float, _ target: Float) -> Float {
        current + (target - current) * glideRate
    }

    @inline(__always)
    private static func geometricGlide(_ current: Float, _ target: Float) -> Float {
        let from = log(max(current, minQ))
        let destination = log(max(target, minQ))
        return exp(from + (destination - from) * glideRate)
    }

    private func isFlat(_ target: UnsafePointer<Float>) -> Bool {
        guard abs(target[Self.targetBalance]) < Self.settledBalance,
            abs(target[Self.targetPreamp]) < Self.settledDb
        else { return false }
        var slot = 0
        while slot < EqualizerLayout.slotCount {
            if abs(target[Self.targetGains + slot]) >= Self.settledDb { return false }
            slot += 1
        }
        return true
    }

    private func isSettled(_ target: UnsafePointer<Float>) -> Bool {
        if abs(render.pointee.currentBalance - target[Self.targetBalance]) >= Self.settledBalance { return false }
        if abs(render.pointee.currentPreampDb - target[Self.targetPreamp]) >= Self.settledDb { return false }
        var slot = 0
        while slot < EqualizerLayout.slotCount {
            if abs(currentGainDb[slot] - target[Self.targetGains + slot]) >= Self.settledDb { return false }
            slot += 1
        }
        return true
    }

    // ---- Coefficients ------------------------------------------------------

    private func prepareSections() -> Int {
        var active = 0
        var slot = 0
        while slot < EqualizerLayout.slotCount {
            if abs(currentGainDb[slot]) >= Self.settledDb {
                updateCoefficients(slot)
                activeSlots[active] = slot
                active += 1
                running[slot] = true
            } else if running[slot] {
                clearState(slot)
                running[slot] = false
            }
            slot += 1
        }
        return active
    }
}

extension EqualizerProcessor {

    private func updateCoefficients(_ slot: Int) {
        let sampleRate = render.pointee.sampleRate
        guard sampleRate > 0 else { return }
        let amplitude = pow(Float(10), currentGainDb[slot] / 40)
        let qualityFactor = max(currentQ[slot], Self.minQ)
        let usable = min(max(slotFrequency[slot], Self.minHz), sampleRate * Self.maxFrequencyFraction)
        let base = Float(tan(Double.pi * Double(usable) / Double(sampleRate)))
        let gain: Float
        let key: Float
        switch slotKind[slot] {
        case .bell:
            gain = base
            key = 1 / (qualityFactor * amplitude)
            mixInput[slot] = 1
            mixBand[slot] = key * (amplitude * amplitude - 1)
            mixLow[slot] = 0
        case .lowShelf:
            gain = base / amplitude.squareRoot()
            key = 1 / qualityFactor
            mixInput[slot] = 1
            mixBand[slot] = key * (amplitude - 1)
            mixLow[slot] = amplitude * amplitude - 1
        case .highShelf:
            gain = base * amplitude.squareRoot()
            key = 1 / qualityFactor
            mixInput[slot] = amplitude * amplitude
            mixBand[slot] = key * (1 - amplitude) * amplitude
            mixLow[slot] = 1 - amplitude * amplitude
        }
        let decimal = 1 / (1 + gain * (gain + key))
        coeffA1[slot] = decimal
        coeffA2[slot] = gain * decimal
        coeffA3[slot] = gain * (gain * decimal)
    }

    private func syncBiquadCoefficients(setup: vDSP_biquad_Setup) {
        let slots = EqualizerLayout.slotCount
        var slot = 0
        while slot < slots {
            let offset = slot * 5
            if running[slot] {
                let a1 = coeffA1[slot]
                let a2 = coeffA2[slot]
                let a3 = coeffA3[slot]
                let m0 = mixInput[slot]
                let m1 = mixBand[slot]
                let m2 = mixLow[slot]
                let denA1 = 2 * (a3 - a1)
                let denA2 = 2 * (a1 + a3) - 1
                biquadCoeffs[offset] = m0 + m1 * a2 + m2 * a3
                biquadCoeffs[offset + 1] = m0 * denA1 + 2 * m2 * a3
                biquadCoeffs[offset + 2] = m0 * denA2 - m1 * a2 + m2 * a3
                biquadCoeffs[offset + 3] = denA1
                biquadCoeffs[offset + 4] = denA2
            } else {
                biquadCoeffs[offset] = 1
                biquadCoeffs[offset + 1] = 0
                biquadCoeffs[offset + 2] = 0
                biquadCoeffs[offset + 3] = 0
                biquadCoeffs[offset + 4] = 0
            }
            slot += 1
        }
        vDSP_biquad_SetCoefficientsSingle(setup, biquadCoeffs, 0, vDSP_Length(slots))
    }

    private func prepareChannelGains() {
        let renderState = render
        guard let channelGain = renderState.pointee.channelGain else { return }
        let preamp = pow(Float(10), renderState.pointee.currentPreampDb / 20)
        let count = renderState.pointee.channelGainCount
        if count == 2 {
            let balance = renderState.pointee.currentBalance
            channelGain[0] = preamp * min(1, 1 - balance)
            channelGain[1] = preamp * min(1, 1 + balance)
        } else {
            channelGain.update(repeating: preamp, count: count)
        }
    }

    // ---- Filter state ------------------------------------------------------

    private func clearState(_ slot: Int) {
        guard let filterState = render.pointee.filterState else { return }
        var channel = 0
        while channel < render.pointee.channelCount {
            let index = (channel * EqualizerLayout.slotCount + slot) * 2
            filterState[index] = 0
            filterState[index + 1] = 0
            channel += 1
        }
    }

    private func flushDenormals(_ active: Int, filterState: UnsafeMutablePointer<Float>, channelCount: Int) {
        var position = 0
        while position < active {
            let slot = activeSlots[position]
            var channel = 0
            while channel < channelCount {
                let index = (channel * EqualizerLayout.slotCount + slot) * 2
                if abs(filterState[index]) < Self.denormalFloor { filterState[index] = 0 }
                if abs(filterState[index + 1]) < Self.denormalFloor { filterState[index + 1] = 0 }
                channel += 1
            }
            position += 1
        }
    }
}
