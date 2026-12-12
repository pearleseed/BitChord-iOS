// Copyright (C) 2026 Kushagra Singh
//
// This program is free software: you can redistribute it and/or modify it
// under the terms of the GNU General Public License as published by the
// Free Software Foundation, either version 3 of the License, or (at your
// option) any later version.
//
// This program is distributed in the hope that it will be useful, but
// WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General
// Public License for more details.
//
// You should have received a copy of the GNU General Public License along
// with this program. If not, see <https://www.gnu.org/licenses/>.

import BitChordCore
import Foundation
import os

extension VersionAudioAligner {

    // MARK: - Signal

    /// RMS energy over sliding windows (40 ms every 10 ms).
    static func energyEnvelope(
        _ samples: [Float],
        sampleRate: Double,
        hopMs: Double = VersionAudioAligner.hopMs,
        windowMs: Double = VersionAudioAligner.windowMs
    ) -> [Float] {
        let hop = max(1, Int(sampleRate * (hopMs / 1000)))
        let window = max(hop, Int(sampleRate * (windowMs / 1000)))
        let frames = max(0, (samples.count - window) / hop)
        if frames <= 0 { return [] }
        var envelope = [Float](repeating: 0, count: frames)
        samples.withUnsafeBufferPointer { source in
            for frame in 0..<frames {
                let start = frame * hop
                let end = min(source.count, start + window)
                var sumSquares = 0.0
                for index in start..<end {
                    let value = Double(source[index])
                    sumSquares += value * value
                }
                envelope[frame] = Float((sumSquares / Double(end - start)).squareRoot())
            }
        }
        return envelope
    }

    /// Normalized cross-correlation between the source and target envelopes. Positive lag means
    /// the target's events happen later (target = source + lag).
    ///
    /// Per-lag means and variances come from prefix sums and the cross terms from one FFT pass, so
    /// the cost is two O(n log n) transforms and a linear scan rather than ~70M multiply-adds per
    /// pair of 45 s windows. The numbers are the brute-force loop's exactly (see the tests).
    public static func crossCorrelate(
        _ sourceEnvelope: [Float],
        _ targetEnvelope: [Float],
        hopMs: Double = VersionAudioAligner.hopMs,
        maxLagSeconds: Double = VersionAudioAligner.maxLagSeconds
    ) -> Correlation {
        if sourceEnvelope.isEmpty || targetEnvelope.isEmpty {
            return Correlation(lagFrames: 0, confidence: 0, floor: 0, ceiling: 0)
        }
        let maxLagFrames = Int(maxLagSeconds * 1000 / hopMs)
        let minOverlapFrames = Int(3.0 * 1000 / hopMs) // at least 3 seconds of overlap

        var bestLag = 0
        var bestCorrelation = -1.0

        // lag d means target[i + d] corresponds to source[i]
        let minLag = max(-maxLagFrames, -(sourceEnvelope.count - minOverlapFrames))
        let maxLag = min(maxLagFrames, targetEnvelope.count - minOverlapFrames)

        let crossTerms = crossTermsByLag(sourceEnvelope, targetEnvelope)

        var sourcePrefix = [Double](repeating: 0, count: sourceEnvelope.count + 1)
        var sourceSquarePrefix = [Double](repeating: 0, count: sourceEnvelope.count + 1)
        for index in sourceEnvelope.indices {
            let value = Double(sourceEnvelope[index])
            sourcePrefix[index + 1] = sourcePrefix[index] + value
            sourceSquarePrefix[index + 1] = sourceSquarePrefix[index] + value * value
        }
        var targetPrefix = [Double](repeating: 0, count: targetEnvelope.count + 1)
        var targetSquarePrefix = [Double](repeating: 0, count: targetEnvelope.count + 1)
        for index in targetEnvelope.indices {
            let value = Double(targetEnvelope[index])
            targetPrefix[index + 1] = targetPrefix[index] + value
            targetSquarePrefix[index + 1] = targetSquarePrefix[index] + value * value
        }

        if minLag <= maxLag {
            for lag in minLag...maxLag {
                let sourceStart = max(0, -lag)
                let targetStart = max(0, lag)
                let overlap = min(sourceEnvelope.count - sourceStart, targetEnvelope.count - targetStart)
                if overlap < minOverlapFrames { continue }
                let sampleCount = Double(overlap)

                let sumSource = sourcePrefix[sourceStart + overlap] - sourcePrefix[sourceStart]
                let sumTarget = targetPrefix[targetStart + overlap] - targetPrefix[targetStart]
                let sumSourceSquares = sourceSquarePrefix[sourceStart + overlap] - sourceSquarePrefix[sourceStart]
                let sumTargetSquares = targetSquarePrefix[targetStart + overlap] - targetSquarePrefix[targetStart]

                // The FFT hands back the raw Σx·y; the centred numerator the variances expect is
                // Σ(x−x̄)(y−ȳ) = Σxy − (Σx)(Σy)/n. Without this the confidence is uncentred and
                // can exceed 1 — a meaningless threshold.
                let numerator = crossTerms[lag + sourceEnvelope.count - 1] - sumSource * sumTarget / sampleCount
                let sourceVariance = sumSourceSquares - sumSource * sumSource / sampleCount
                let targetVariance = sumTargetSquares - sumTarget * sumTarget / sampleCount

                let denominator = (sourceVariance * targetVariance).squareRoot()
                if denominator > 1e-6 {
                    let red = numerator / denominator
                    if red > bestCorrelation {
                        bestCorrelation = red
                        bestLag = lag
                    }
                }
            }
        }
        return Correlation(lagFrames: bestLag, confidence: bestCorrelation, floor: minLag, ceiling: maxLag)
    }

    /// Σ source[i]·target[i+lag] for every lag, indexed as `result[lag + source.count - 1]`:
    /// `IFFT(conj(FFT(source)) · FFT(target))`, zero-padded past source + target samples so the
    /// circular wrap stays out of the linear range.
    private static func crossTermsByLag(_ source: [Float], _ target: [Float]) -> [Double] {
        let sampleCount = source.count
        let windowSize = target.count
        var length = 1
        while length < sampleCount + windowSize { length <<= 1 }

        var sourceReal = [Double](repeating: 0, count: length)
        var sourceImaginary = [Double](repeating: 0, count: length)
        for index in 0..<sampleCount { sourceReal[index] = Double(source[index]) }
        var targetReal = [Double](repeating: 0, count: length)
        var targetImaginary = [Double](repeating: 0, count: length)
        for index in 0..<windowSize { targetReal[index] = Double(target[index]) }

        fft(&sourceReal, &sourceImaginary)
        fft(&targetReal, &targetImaginary)

        // conj(X) · Y — the transform of the cross-correlation rather than the convolution: the
        // conjugate is what keeps the lag sign as written.
        for index in 0..<length {
            let first = sourceReal[index]
            let second = -sourceImaginary[index]
            let component = targetReal[index]
            let decimal = targetImaginary[index]
            sourceReal[index] = first * component - second * decimal
            sourceImaginary[index] = first * decimal + second * component
        }
        fft(&sourceReal, &sourceImaginary, inverse: true)

        var result = [Double](repeating: 0, count: sampleCount + windowSize - 1)
        for lag in -(sampleCount - 1)..<windowSize {
            let bin = ((lag % length) + length) % length
            result[lag + sampleCount - 1] = sourceReal[bin]
        }
        return result
    }

    /// In-place iterative radix-2 FFT over a power-of-two length; `inverse` divides by the length.
    private static func fft(_ real: inout [Double], _ imaginary: inout [Double], inverse: Bool = false) {
        let sampleCount = real.count
        var innerIndex = 0
        if sampleCount > 1 {
            for index in 1..<sampleCount {
                var bit = sampleCount >> 1
                while innerIndex & bit != 0 {
                    innerIndex ^= bit
                    bit >>= 1
                }
                innerIndex |= bit
                if index < innerIndex {
                    real.swapAt(index, innerIndex)
                    imaginary.swapAt(index, innerIndex)
                }
            }
        }

        var length = 2
        while length <= sampleCount {
            let angle = 2 * Double.pi / Double(length) * (inverse ? 1 : -1)
            let stepReal = cos(angle)
            let stepImaginary = sin(angle)
            var start = 0
            while start < sampleCount {
                var twiddleReal = 1.0
                var twiddleImaginary = 0.0
                for key in 0..<(length / 2) {
                    let even = start + key
                    let odd = even + length / 2
                    let evenReal = real[even]
                    let evenImaginary = imaginary[even]
                    let oddReal = real[odd] * twiddleReal - imaginary[odd] * twiddleImaginary
                    let oddImaginary = real[odd] * twiddleImaginary + imaginary[odd] * twiddleReal
                    real[even] = evenReal + oddReal
                    imaginary[even] = evenImaginary + oddImaginary
                    real[odd] = evenReal - oddReal
                    imaginary[odd] = evenImaginary - oddImaginary
                    let nextReal = twiddleReal * stepReal - twiddleImaginary * stepImaginary
                    twiddleImaginary = twiddleReal * stepImaginary + twiddleImaginary * stepReal
                    twiddleReal = nextReal
                }
                start += length
            }
            length <<= 1
        }

        if inverse {
            let scale = Double(sampleCount)
            for index in 0..<sampleCount {
                real[index] /= scale
                imaginary[index] /= scale
            }
        }
    }
}
