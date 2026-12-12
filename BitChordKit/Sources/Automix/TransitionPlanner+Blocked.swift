// Ported from Orchard (https://github.com/SFG5453/Orchard), merging its
// TransitionPlanner.kt and WsolaPlanner.kt into one file.
//
// Copyright (C) 2026 SFG545 (original Orchard implementation)
// Copyright (C) 2026 Kushagra Singh (BitChord adaptation)
//
// Orchard's original source is licensed under the GNU Affero General Public
// License, version 3 or later. Per AGPLv3 section 13, this file is combined
// here into BitChord -- a work licensed under the GNU General Public
// License, version 3 or later -- and remains itself governed by the AGPLv3
// as part of that combination.
//
// This program is distributed in the hope that it will be useful, but
// WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero
// General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import BitChordCore
import Foundation

extension TransitionPlanner {

    // MARK: - Small helpers

    static func blocked(
        _ reason: String, transitionStart: Double = 0, transitionEnd: Double = 0
    ) -> TransitionPlan {
        TransitionPlan(blocked: true, reason: reason, transitionStart: transitionStart, transitionEnd: transitionEnd)
    }

    static func trackDurationSeconds(_ track: TransitionTrackInfo?) -> Double {
        guard let track, track.durationMs > 0 else { return 0 }
        return Double(track.durationMs) / 1000
    }

    static func itemText(_ track: TransitionTrackInfo?) -> String {
        guard let track else { return "" }
        return [track.title, track.artist, track.album]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: " ")
    }

    /// Gapless is for an album being played through, not for any two songs that happen to share
    /// an album. A playlist, a manual queue or a shuffle that lands two album siblings back to back
    /// is a mix, and gets mixed; the caller says which it is via `albumSequential`.
    static func sameAlbum(_ left: TransitionTrackInfo?, _ right: TransitionTrackInfo?) -> Bool {
        guard let left, let right else { return false }
        if !left.albumId.isBlank && left.albumId == right.albumId { return true }
        return !left.album.isBlank && left.album == right.album && left.artist == right.artist
    }

    /// Folds `nextBPM` into the same octave as `currentBPM` and returns the ratio between them.
    static func normalizedTempoRatio(_ currentBPM: Double, _ nextBPM: Double) -> Double {
        if currentBPM <= 0 || nextBPM <= 0 { return 1 }
        var ratio = nextBPM / currentBPM
        while ratio > 1.5 { ratio /= 2 }
        while ratio < 0.67 { ratio *= 2 }
        return ratio
    }

    private static func splitKey(_ key: String) -> (index: Int?, mode: String?) {
        let parts = key.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ", omittingEmptySubsequences: false)
            .map(String.init)
        return (parts.first.flatMap { keyIndex[$0] }, parts.count > 1 ? parts[1] : nil)
    }

    static func keyDistance(_ left: String, _ right: String) -> Int? {
        let (leftIndex, leftMode) = splitKey(left)
        let (rightIndex, rightMode) = splitKey(right)
        guard let leftIndex, let rightIndex else { return nil }
        let pitchDistance = min((leftIndex - rightIndex + 12) % 12, (rightIndex - leftIndex + 12) % 12)
        return pitchDistance + (leftMode != nil && rightMode != nil && leftMode != rightMode ? 1 : 0)
    }

    static func harmonicallyCompatible(_ left: String, _ right: String) -> Bool {
        let (leftIndex, leftMode) = splitKey(left)
        let (rightIndex, rightMode) = splitKey(right)
        guard let leftIndex, let rightIndex else { return false }
        let distance = min((leftIndex - rightIndex + 12) % 12, (rightIndex - leftIndex + 12) % 12)
        if let leftMode, let rightMode, leftMode != rightMode { return distance <= 1 }
        // A fifth is as close as a second here: it is the move every DJ makes.
        return distance <= 2 || distance == 5
    }

    /// A key the analyzer was not confident about is no key at all.
    static func trustedKey(_ analysis: TrackAnalysis) -> String {
        analysis.key.isBlank || analysis.keyConfidence < 0.25 ? "" : analysis.key
    }

    private static func nearestTimedValue(
        _ values: [Double],
        target: Double,
        tolerance: Double = .infinity,
        minimum: Double = 0
    ) -> Double? {
        values.filter { $0.isFinite && $0 >= minimum && abs($0 - target) <= tolerance }
            .min { abs($0 - target) < abs($1 - target) }
    }

    private static func timedValueNearOrBefore(
        _ values: [Double],
        target: Double,
        tolerance: Double = .infinity,
        minimum: Double = 0
    ) -> Double? {
        values.filter { $0.isFinite && $0 >= minimum && $0 <= target && target - $0 <= tolerance }.max()
    }

    static func beatInterval(of analysis: TrackAnalysis) -> Double {
        let interval = analysis.beatInterval.orZero
        if interval > 0 { return interval }
        return analysis.bpm.orZero > 0 ? 60 / analysis.bpm : 0
    }

    /// Snaps a transition start onto the outgoing track's grid: a phrase boundary if one is near,
    /// a downbeat otherwise, and the raw target when neither is.
    static func alignedTransitionStart(
        _ analysis: TrackAnalysis,
        target: Double,
        end: Double,
        preferEarlier: Bool,
        minimum: Double
    ) -> Double {
        let interval = beatInterval(of: analysis)
        let phraseTolerance = max(1, interval * 4)
        let downbeatTolerance = max(0.75, interval * 2)
        let phrase =
            preferEarlier
            ? timedValueNearOrBefore(
                analysis.phraseBoundaries, target: target, tolerance: phraseTolerance, minimum: minimum)
            : nearestTimedValue(analysis.phraseBoundaries, target: target, tolerance: phraseTolerance, minimum: minimum)
        let downbeat =
            preferEarlier
            ? timedValueNearOrBefore(analysis.downbeats, target: target, tolerance: downbeatTolerance, minimum: minimum)
            : nearestTimedValue(analysis.downbeats, target: target, tolerance: downbeatTolerance, minimum: minimum)
        return automixClamp(phrase ?? downbeat ?? target, minimum, end)
    }

    /// Where the incoming track's arrangement arrives: the point the outgoing track should be gone by.
    static func incomingCuePoint(_ analysis: TrackAnalysis) -> Double {
        if let best = TransitionPolicy.rankMixInCandidates(analysis).first { return best.time }

        let interval = beatInterval(of: analysis)
        let downbeats = analysis.downbeats

        let analyzedMixIn = analysis.mixInTime
        if analyzedMixIn.isFinite && analyzedMixIn > 0 {
            return nearestTimedValue(downbeats, target: analyzedMixIn, tolerance: max(0.5, interval * 2))
                ?? analyzedMixIn
        }

        let pickup = max(
            0,
            analysis.introEndTime.orZero.nonZero
                ?? (analysis.audibleStartTime ?? analysis.pickupTime).orZero.nonZero
                ?? analysis.firstBeat.orZero
        )
        let duration = analysis.duration.orZero.nonZero ?? 300
        if pickup > 0 && pickup < duration - 10, let downbeat = downbeats.first(where: { $0 >= pickup }) {
            return downbeat
        }
        let phrases = analysis.phraseBoundaries
        if phrases.count > 1 && phrases[1] > 4 { return phrases[1] }
        if downbeats.count >= 8 { return downbeats[min(8, downbeats.count - 1)].orZero }
        return pickup
    }

    /// Where the incoming track first makes sound, so the fade is not cued into its lead-in silence.
    static func incomingStartPoint(_ analysis: TrackAnalysis) -> Double {
        [analysis.audibleStartTime, analysis.pickupTime, analysis.firstBeat]
            .compactMap { $0 }
            .first { $0.isFinite && $0 >= 0 } ?? 0
    }
}

extension TransitionPlanner {

    // MARK: - Bass swap

    private static func averageLowEnergy(_ curve: [EnergySample], from: Double, until: Double) -> Double? {
        if until <= from { return nil }
        // Lower bound on time, as Kotlin's binarySearchBy lands on for a curve of distinct times.
        var low = 0
        var high = curve.count
        while low < high {
            let mid = (low + high) / 2
            if curve[mid].time < from { low = mid + 1 } else { high = mid }
        }
        var index = low
        var sum = 0.0
        var count = 0
        while index < curve.count && curve[index].time < until {
            let point = curve[index]
            index += 1
            if point.time.isFinite && point.energy.isFinite && point.energy >= 0 {
                sum += point.energy
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : nil
    }

    private static func lowEnergyReference(_ curve: [EnergySample]) -> Double? {
        let energies = curve.map(\.energy).filter { $0.isFinite && $0 >= 0 }.sorted()
        guard let last = energies.last else { return nil }
        let upperDecile = energies[Int(Double(energies.count - 1) * 0.9)]
        let reference = max(upperDecile, last * 0.25)
        return reference > 1e-9 ? reference : nil
    }

    private static func lowEnergyResolution(_ curve: [EnergySample]) -> Double {
        guard curve.count > 1 else { return 0 }
        let gaps = zip(curve, curve.dropFirst())
            .map { $1.time - $0.time }
            .filter { $0.isFinite && $0 > 0 }
            .sorted()
        return gaps.isEmpty ? 0 : gaps[gaps.count / 2]
    }

    /// Change in low-band energy across one beat either side of `at`, normalized per track.
    private static func lowEnergyChange(
        _ curve: [EnergySample],
        reference: Double?,
        at timestamp: Double,
        windowSeconds: Double
    ) -> Double? {
        guard !curve.isEmpty, let reference, windowSeconds > 0 else { return nil }
        guard let before = averageLowEnergy(curve, from: timestamp - windowSeconds, until: timestamp),
            let after = averageLowEnergy(curve, from: timestamp, until: timestamp + windowSeconds)
        else { return nil }
        return (after / reference).coerced(0, 1.5) - (before / reference).coerced(0, 1.5)
    }

    /// Chooses one shared-grid beat for the low-end handoff.
    static func bassSwapFraction(
        _ analysis: TrackAnalysis,
        _ nextAnalysis: TrackAnalysis,
        transitionStart: Double,
        incomingCueTime: Double,
        outgoingBeatSeconds: Double,
        incomingBeatSeconds: Double,
        overlapSeconds: Double,
        overlapBeats: Int
    ) -> Double {
        if overlapSeconds <= 0 { return defaultBassSwapFraction }

        let latestFraction = min(maxBassSwapFraction, bassSwapMaxSeconds / overlapSeconds).coerced(0, 1)
        let prior = min(defaultBassSwapFraction, latestFraction)
        if overlapBeats < 2 { return prior }

        let beats = Double(overlapBeats)
        let earliestFraction = min(TransitionPlan.defaultHandoffFraction, latestFraction)
        let earliestBeat = Int((earliestFraction * beats - 1e-9).rounded(.up)).clamped(1, overlapBeats - 1)
        let latestBeat = Int((latestFraction * beats + 1e-9).rounded(.down)).clamped(earliestBeat, overlapBeats - 1)
        let candidates = Array(earliestBeat...latestBeat)
        let fallbackBeat = candidates.min { left, right in
            let leftDistance = abs(Double(left) / beats - prior)
            let rightDistance = abs(Double(right) / beats - prior)
            if leftDistance != rightDistance { return leftDistance < rightDistance }
            return (left % 4 == 0 ? 0 : 1) < (right % 4 == 0 ? 0 : 1)
        }
        guard let fallbackBeat else { return prior }

        let outgoingReference = lowEnergyReference(analysis.lowEnergyCurve)
        let incomingReference = lowEnergyReference(nextAnalysis.lowEnergyCurve)
        let outgoingWindow = max(outgoingBeatSeconds, lowEnergyResolution(analysis.lowEnergyCurve) * 1.1)
        let incomingWindow = max(incomingBeatSeconds, lowEnergyResolution(nextAnalysis.lowEnergyCurve) * 1.1)

        let scored: [(beat: Int, score: Double)] = candidates.compactMap { beat in
            let outgoingAt = transitionStart + Double(beat) * outgoingBeatSeconds
            let incomingAt = incomingCueTime + Double(beat) * incomingBeatSeconds
            let incomingChange = lowEnergyChange(
                nextAnalysis.lowEnergyCurve, reference: incomingReference, at: incomingAt, windowSeconds: incomingWindow
            )
            let outgoingChange = lowEnergyChange(
                analysis.lowEnergyCurve, reference: outgoingReference, at: outgoingAt, windowSeconds: outgoingWindow)
            if incomingChange == nil && outgoingChange == nil { return nil }
            return (beat, (incomingChange ?? 0) - (outgoingChange ?? 0))
        }
        // Kotlin's maxWithOrNull keeps the first of equal maxima; so does Swift's max(by:).
        let strongest = scored.max { left, right in
            if left.score != right.score { return left.score < right.score }
            let leftBar = left.beat % 4 == 0 ? 1 : 0
            let rightBar = right.beat % 4 == 0 ? 1 : 0
            if leftBar != rightBar { return leftBar < rightBar }
            return -abs(Double(left.beat) / beats - prior) < -abs(Double(right.beat) / beats - prior)
        }

        let chosenBeat = strongest.flatMap { $0.score >= minBassStructureScore ? $0.beat : nil } ?? fallbackBeat
        return Double(chosenBeat) / beats
    }

    /// How vocal the planned overlap is on both sides at once, measured over the windows the plan
    /// actually blends. The incoming window is scaled by the playback rate rather than copied from
    /// the outgoing one, because a stretched track covers more of its own timeline per second.
    /// Answers zero for a degenerate span and for any track without a mask.
    static func plannedVocalOverlap(
        _ analysis: TrackAnalysis,
        _ nextAnalysis: TrackAnalysis,
        transitionStart: Double,
        transitionEnd: Double,
        incomingCueTime: Double,
        incomingPlaybackRate: Double
    ) -> Double {
        let outgoingSpan = transitionEnd - transitionStart
        if outgoingSpan <= 0 || !outgoingSpan.isFinite { return 0 }
        let rate = incomingPlaybackRate.isFinite && incomingPlaybackRate > 0 ? incomingPlaybackRate : 1
        return TransitionPolicy.simultaneousVocalFraction(
            outgoing: analysis,
            incoming: nextAnalysis,
            outStart: transitionStart,
            outEnd: transitionEnd,
            inStart: incomingCueTime,
            rate: rate
        ) ?? 0
    }

    static func nearestAtOrBefore(_ values: [Double], target: Double) -> Double? {
        values.filter { $0.isFinite && $0 >= 0 && $0 <= target }.max()
    }
}
