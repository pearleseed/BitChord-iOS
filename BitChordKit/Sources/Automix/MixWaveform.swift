import Foundation

/// Three-band waveform envelope for Automix transition previews.
///
/// Mirrors Android `MixWaveform.kt`: splits mono PCM through cascaded one-pole filters at 200 Hz
/// and 2500 Hz into low/mid/high peak bins normalized against the 97th percentile, and also
/// provides a fast preview builder directly from cached ``TrackAnalysis`` energy curves.
public enum MixWaveform {
    public struct Bands: Hashable, Sendable {
        public var low: [Float]
        public var mid: [Float]
        public var high: [Float]

        public static let empty = Bands(low: [], mid: [], high: [])

        public init(low: [Float], mid: [Float], high: [Float]) {
            self.low = low
            self.mid = mid
            self.high = high
        }

        public var isEmpty: Bool { low.isEmpty && mid.isEmpty && high.isEmpty }

        public var count: Int { min(low.count, min(mid.count, high.count)) }

        /// Single normalized `0...1` envelope per bin for compact bar previews.
        public var combined: [Float] {
            let binCount = count
            guard binCount > 0 else { return [] }
            var out = [Float]()
            out.reserveCapacity(binCount)
            for idx in 0..<binCount {
                let peak = max(low[idx], max(mid[idx], high[idx]))
                out.append(min(max(peak, 0), 1))
            }
            return out
        }
    }

    public static let defaultBins = 64
    private static let lowHz = 200.0
    private static let highHz = 2_500.0
    private static let lowCeiling: Float = 1.0
    private static let midCeiling: Float = 0.82
    private static let highCeiling: Float = 0.50

    /// Splits mono PCM into `bins` three-band peak columns normalized against the 97th percentile.
    public static func build(samples: [Float], sampleRate: Int, bins: Int = defaultBins) -> Bands {
        guard bins > 0, sampleRate > 0, !samples.isEmpty else { return .empty }

        let alphaLow = Float(1.0 - exp(-2.0 * Double.pi * lowHz / Double(sampleRate)))
        let alphaHigh = Float(1.0 - exp(-2.0 * Double.pi * highHz / Double(sampleRate)))

        var low1: Float = 0
        var low2: Float = 0
        var high1: Float = 0
        var high2: Float = 0

        var low = [Float](repeating: 0, count: bins)
        var mid = [Float](repeating: 0, count: bins)
        var high = [Float](repeating: 0, count: bins)

        let total = samples.count
        for idx in 0..<total {
            let sample = samples[idx]
            low1 += alphaLow * (sample - low1)
            low2 += alphaLow * (low1 - low2)
            high1 += alphaHigh * (sample - high1)
            high2 += alphaHigh * (high1 - high2)

            let lAbs = abs(low2)
            let mAbs = abs(high2 - low2)
            let hAbs = abs(sample - high2)

            let bin = min((idx * bins) / total, bins - 1)
            if lAbs > low[bin] { low[bin] = lAbs }
            if mAbs > mid[bin] { mid[bin] = mAbs }
            if hAbs > high[bin] { high[bin] = hAbs }
        }

        normalize(&low, ceiling: lowCeiling)
        normalize(&mid, ceiling: midCeiling)
        normalize(&high, ceiling: highCeiling)
        return Bands(low: low, mid: mid, high: high)
    }

    /// Builds a three-band preview from cached ``TrackAnalysis`` energy curves over a window.
    public static func previewBands(
        from analysis: TrackAnalysis,
        startTime: TimeInterval,
        duration: TimeInterval,
        bins: Int = 32
    ) -> Bands {
        guard bins > 0 else { return .empty }
        let full = resample(
            curve: analysis.energyCurve,
            startTime: startTime,
            duration: duration,
            bins: bins
        )
        let bass = resample(
            curve: analysis.lowEnergyCurve,
            startTime: startTime,
            duration: duration,
            bins: bins
        )
        guard !full.isEmpty || !bass.isEmpty else { return .empty }

        let energy = full.isEmpty ? bass : full
        let lowSource = bass.isEmpty ? energy : bass

        var low = [Float](repeating: 0, count: bins)
        var mid = [Float](repeating: 0, count: bins)
        var high = [Float](repeating: 0, count: bins)
        for idx in 0..<bins {
            let total = max(energy[idx], 0)
            let lowVal = min(max(lowSource[idx], 0), total > 0 ? total : lowSource[idx])
            let residual = max(total - lowVal, 0)
            low[idx] = lowVal
            mid[idx] = residual * 0.72 + total * 0.18
            high[idx] = residual * 0.45
        }

        normalize(&low, ceiling: lowCeiling)
        normalize(&mid, ceiling: midCeiling)
        normalize(&high, ceiling: highCeiling)
        return Bands(low: low, mid: mid, high: high)
    }

    /// Single normalized `0...1` preview bar array from ``TrackAnalysis`` over `[startTime, startTime + duration]`.
    public static func previewBars(
        from analysis: TrackAnalysis,
        startTime: TimeInterval,
        duration: TimeInterval,
        bins: Int = 32
    ) -> [Float] {
        previewBands(from: analysis, startTime: startTime, duration: duration, bins: bins).combined
    }

    private static func resample(
        curve: [EnergySample],
        startTime: TimeInterval,
        duration: TimeInterval,
        bins: Int
    ) -> [Float] {
        guard !curve.isEmpty, bins > 0 else { return [] }
        let sorted = isMonotonic(curve) ? curve : curve.sorted { $0.time < $1.time }
        let windowStart = max(startTime, 0)
        let span = max(duration, 0.1)
        let windowEnd = windowStart + span
        var out = [Float](repeating: 0, count: bins)
        var anyInWindow = false
        for sample in sorted where sample.energy.isFinite && sample.energy > 0 {
            guard sample.time >= windowStart, sample.time <= windowEnd else { continue }
            let fraction = (sample.time - windowStart) / span
            let bin = min(max(Int(fraction * Double(bins)), 0), bins - 1)
            let value = Float(sample.energy)
            if value > out[bin] { out[bin] = value }
            anyInWindow = true
        }
        // Fill empty bins by nearest sample in the window (or overall curve if sparse).
        if !anyInWindow {
            for bin in 0..<bins {
                let target = windowStart + ((Double(bin) + 0.5) / Double(bins)) * span
                out[bin] = nearestEnergy(in: sorted, at: target)
            }
        } else {
            for bin in 0..<bins where out[bin] == 0 {
                let target = windowStart + ((Double(bin) + 0.5) / Double(bins)) * span
                out[bin] = nearestEnergy(in: sorted, at: target)
            }
        }
        return out
    }

    private static func isMonotonic(_ curve: [EnergySample]) -> Bool {
        guard curve.count > 1 else { return true }
        for idx in 1..<curve.count where curve[idx].time < curve[idx - 1].time {
            return false
        }
        return true
    }

    private static func nearestEnergy(in sorted: [EnergySample], at time: Double) -> Float {
        guard let first = sorted.first else { return 0 }
        if time <= first.time { return first.energy.isFinite ? Float(max(first.energy, 0)) : 0 }
        if let last = sorted.last, time >= last.time {
            return last.energy.isFinite ? Float(max(last.energy, 0)) : 0
        }
        var lo = 0
        var hi = sorted.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            if sorted[mid].time <= time { lo = mid } else { hi = mid }
        }
        let left = sorted[lo]
        let right = sorted[hi]
        let span = right.time - left.time
        guard span > 0 else { return Float(max(left.energy, 0)) }
        let fraction = min(max((time - left.time) / span, 0), 1)
        let value = left.energy + (right.energy - left.energy) * fraction
        return value.isFinite ? Float(max(value, 0)) : 0
    }

    private static func normalize(_ band: inout [Float], ceiling: Float) {
        let nonZero = band.filter { $0 > 0.0001 }.sorted()
        guard !nonZero.isEmpty else {
            for idx in band.indices { band[idx] = 0 }
            return
        }
        let refIndex = min(Int(Double(nonZero.count) * 0.97), nonZero.count - 1)
        let ref = max(nonZero[refIndex], 0.0001)
        let cap = ceiling * 1.08
        for idx in band.indices {
            band[idx] = min(max((band[idx] / ref) * ceiling, 0), cap)
        }
    }
}
