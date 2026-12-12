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

    // MARK: - WSOLA-style beat-matched phrase switch

    /// Where the incoming track takes over: the best-ranked mix-in candidate, snapped to a downbeat.
    public static func incomingMixInPoint(_ analysis: TrackAnalysis) -> Double? {
        let beatSeconds = beatInterval(of: analysis)
        let tolerance = max(0.5, beatSeconds * 2)
        let target = [TransitionPolicy.rankMixInCandidates(analysis).first?.time, analysis.mixInTime]
            .compactMap { $0 }
            .first { $0.isFinite && $0 > 0 }
        guard let target else { return nil }
        return TransitionPolicy.nearestValue(analysis.downbeats, target: target, tolerance: tolerance) ?? target
    }

    /// Plans one beat-matched transition between `analysis` and `nextAnalysis`.
    public static func planWsolaTransition(
        _ analysis: TrackAnalysis,
        _ nextAnalysis: TrackAnalysis,
        duration: Double = 0,
        nextDuration: Double = 0
    ) -> WsolaPlanResult {
        let policy = TransitionPolicy.assessTier(analysis, nextAnalysis)
        if policy.tier != .beatmatched {
            return .refused(policy.reasons.first ?? "policy")
        }

        let outgoingBPM = analysis.bpm.orZero
        let incomingBPM = TransitionPolicy.alignTempoOctave(
            outgoingBPM: outgoingBPM, incomingBPM: nextAnalysis.bpm.orZero)
        let stretchRatio = outgoingBPM / incomingBPM

        let outgoingLength = max(duration.orZero, analysis.duration.orZero)
        let incomingLength = max(nextDuration.orZero, nextAnalysis.duration.orZero)
        if outgoingLength <= 0 || incomingLength <= 0 { return .refused("missing-duration") }

        let incomingBeatSeconds = 60 / incomingBPM
        let outgoingBeatSeconds = 60 / outgoingBPM

        guard let incomingDropTime = incomingMixInPoint(nextAnalysis),
            incomingDropTime.isFinite, incomingDropTime >= 0
        else {
            return .refused("incoming-mix-in")
        }

        let contentEnd = analysis.contentEndTime.orZero.nonZero ?? outgoingLength
        let mixOutAnchor = TransitionPolicy.resolveMixOutAnchor(
            analysis, contentEnd: contentEnd, duration: outgoingLength)
        let unshiftedOverlapEnd = min(outgoingLength, mixOutAnchor.time)
        let outgoingArrangementOverlap =
            mixOutAnchor.type == "content_end"
            ? min(Double(arrangementOverlapBeats) * outgoingBeatSeconds, TransitionPolicy.maxDiscardedMusicSeconds)
            : 0
        let overlapEndTarget = max(minClearanceSeconds, unshiftedOverlapEnd - outgoingArrangementOverlap)

        let audibleStart = TransitionPolicy.audibleStart(of: nextAnalysis)
        let availableFadeBeats = max(0, incomingDropTime - audibleStart) / incomingBeatSeconds
        let cappedByOverlap = Int(((maxOverlapSeconds / incomingBeatSeconds).rounded(.down) / 4).rounded(.down)) * 4
        if cappedByOverlap < minFadeBeats { return .refused("overlap-too-long") }
        var fadeBeats = min(maxFadeBeats, cappedByOverlap, Int((availableFadeBeats / 4).rounded(.down)) * 4)
        if fadeBeats < minFadeBeats { fadeBeats = minFadeBeats }

        func clashOver(_ beats: Int) -> Bool {
            let outStart = overlapEndTarget - Double(beats) * outgoingBeatSeconds
            let inStart = max(audibleStart, incomingDropTime - Double(beats) * incomingBeatSeconds)
            let outVocal = TransitionPolicy.vocalActivity(analysis, from: outStart, to: overlapEndTarget)
            let inVocal = TransitionPolicy.vocalActivity(nextAnalysis, from: inStart, to: incomingDropTime)

            // Instant-by-instant first, because it is the question actually being asked. The
            // mean-based test below only fires when *both* windows average vocal across their
            // whole length, which a real clash routinely does not.
            let simultaneous = TransitionPolicy.simultaneousVocalFraction(
                outgoing: analysis,
                incoming: nextAnalysis,
                outStart: outStart,
                outEnd: overlapEndTarget,
                inStart: inStart,
                rate: outgoingBeatSeconds > 0 ? incomingBeatSeconds / outgoingBeatSeconds : 1
            )
            if let simultaneous, simultaneous > TransitionPolicy.vocalClashTolerance { return true }

            if TransitionPolicy.isVocalClash(outVocal, inVocal) { return true }

            if beats > 8, let outVocal, outVocal >= TransitionPolicy.vocalActiveThreshold {
                let deepVocal = TransitionPolicy.vocalActivity(
                    analysis,
                    from: outStart,
                    to: overlapEndTarget - 8 * outgoingBeatSeconds
                )
                if let deepVocal, deepVocal >= TransitionPolicy.vocalActiveThreshold { return true }
            }
            return false
        }
        var fadeVocalClash = clashOver(fadeBeats)
        while fadeVocalClash && fadeBeats > minFadeBeats {
            fadeBeats -= 4
            fadeVocalClash = clashOver(fadeBeats)
        }

        let coverableBeats = Int((max(0, incomingDropTime - audibleStart) / incomingBeatSeconds).rounded(.down))
        let overlapBeats = min(fadeBeats, coverableBeats)
        if overlapBeats < 1 { return .refused("incoming-no-intro") }

        let outgoingOverlapSeconds = Double(overlapBeats) * outgoingBeatSeconds
        let overlapSeconds = Double(overlapBeats) * incomingBeatSeconds

        let requestedIncomingHandoff = incomingDropTime + Double(arrangementOverlapBeats) * incomingBeatSeconds
        let maxIncomingHandoff = incomingLength - minClearanceSeconds
        if maxIncomingHandoff < incomingDropTime { return .refused("incoming-too-short") }
        let incomingHandoffTime = min(requestedIncomingHandoff, maxIncomingHandoff)
        let incomingCueTime = incomingHandoffTime - overlapSeconds
        if incomingCueTime < audibleStart - 0.05 { return .refused("incoming-no-runway") }

        let startTarget = overlapEndTarget - outgoingOverlapSeconds
        // Snapped to a downbeat only within a bar of the target. Android snaps to the latest
        // downbeat before it however far back that is, and downbeats exist only where the beat
        // model ran — the head and tail windows. A track whose tail window yielded no grid then
        // had its phrase switch moved back to the end of the *head* window: measured on a real
        // 6:12 song, a blend at 0:29 that cut five and a half minutes off it, which is exactly
        // what the discarded-music budget exists to forbid. Past a bar, the raw target stands,
        // as it already does when there is no downbeat at all.
        let transitionStart =
            nearestAtOrBefore(analysis.downbeats, target: startTarget)
            .flatMap { startTarget - $0 <= 4 * outgoingBeatSeconds ? $0 : nil }
            ?? startTarget
        if transitionStart < minClearanceSeconds { return .refused("outgoing-too-short") }
        let transitionEnd = transitionStart + outgoingOverlapSeconds
        if transitionEnd > outgoingLength + 0.05 { return .refused("outgoing-overlap-overruns") }

        let incomingResumeTime = incomingCueTime + overlapSeconds
        if incomingResumeTime + minClearanceSeconds > incomingLength { return .refused("incoming-too-short") }

        return .planned(
            WsolaPlan(
                tier: policy.tier,
                beatConfidence: policy.beatConfidence,
                mixOutType: mixOutAnchor.type,
                vocalClash: fadeVocalClash,
                transitionStart: transitionStart,
                transitionEnd: transitionEnd,
                overlapSeconds: overlapSeconds,
                beats: overlapBeats,
                fadeBeats: overlapBeats,
                handoffFraction: TransitionPlan.defaultHandoffFraction,
                bedPosition: TransitionPlan.defaultBedPosition,
                bassSwapFraction: bassSwapFraction(
                    analysis,
                    nextAnalysis,
                    transitionStart: transitionStart,
                    incomingCueTime: incomingCueTime,
                    outgoingBeatSeconds: outgoingBeatSeconds,
                    incomingBeatSeconds: incomingBeatSeconds,
                    overlapSeconds: overlapSeconds,
                    overlapBeats: overlapBeats
                ),
                filterSweep: filterSweep,
                outgoingBPM: outgoingBPM,
                incomingBPM: incomingBPM,
                stretchRatio: stretchRatio,
                incomingCueTime: incomingCueTime,
                incomingDropTime: incomingDropTime,
                incomingHandoffTime: incomingHandoffTime,
                incomingResumeTime: incomingResumeTime
            ))
    }

    /// The most ambitious move available: run the incoming track's instrumental intro underneath
    /// the outgoing one and close on its drop. Nil is a routing decision: the caller falls back to
    /// the adaptive overlap.
    static func phraseSwitch(
        _ analysis: TrackAnalysis,
        _ nextAnalysis: TrackAnalysis,
        length: Double,
        nextLength: Double
    ) -> TransitionPlan? {
        if !harmonicallyCompatible(trustedKey(analysis), trustedKey(nextAnalysis)) { return nil }

        guard
            case .planned(let planned) = planWsolaTransition(
                analysis,
                nextAnalysis,
                duration: length,
                nextDuration: nextLength
            )
        else { return nil }

        let overlap = planned.transitionEnd - planned.transitionStart
        return TransitionPlan(
            markerVisible: true,
            transitionStart: planned.transitionStart,
            transitionEnd: planned.transitionEnd,
            fadeSeconds: overlap,
            transitionStyle: .djBlend,
            incomingCueTime: planned.incomingCueTime,
            incomingHandoffTime: planned.incomingHandoffTime,
            incomingPlaybackRate: roundedTo4(planned.stretchRatio),
            handoffStartSeconds: 0,
            handoffDuration: overlap,
            pickupSeconds: TransitionPolicy.audibleStart(of: nextAnalysis),
            transitionBeats: planned.beats,
            bassSwap: true,
            handoffFraction: planned.handoffFraction,
            bedPosition: planned.bedPosition,
            bassSwapFraction: planned.bassSwapFraction,
            // Deliberately not `planned.filterSweep`. A phrase switch is the one case where both
            // decks are genuinely on the same grid, and the move there is to hand the low end
            // over on a beat, not to hide the outgoing track behind a filter. The renderer reads
            // a nonzero sweep as "ride the filter instead", so this says zero.
            filterSweep: 0,
            // The separation this style *does* need, and the one it cannot get from alignment:
            // two tracks on a shared grid are the worst case for overlapping voices. The renderer
            // uses this to deepen the entry high-pass and the exit low-pass.
            vocalOverlap: plannedVocalOverlap(
                analysis,
                nextAnalysis,
                transitionStart: planned.transitionStart,
                transitionEnd: planned.transitionEnd,
                incomingCueTime: planned.incomingCueTime,
                incomingPlaybackRate: planned.stretchRatio
            ),
            outgoingBPM: planned.outgoingBPM,
            incomingBPM: planned.incomingBPM
        )
    }

    struct Overlap {
        var overlap: Double
        var transitionBeats: Int
        var incomingPlaybackRate: Double
    }

    /// How long a mix should run when the tracks are related but not phrase-switchable.
    static func adaptiveOverlap(_ analysis: TrackAnalysis, _ nextAnalysis: TrackAnalysis) -> Overlap {
        let currentBPM = analysis.bpm.orZero
        let nextBPM = nextAnalysis.bpm.orZero
        if currentBPM <= 0 || nextBPM <= 0 {
            return Overlap(overlap: autoFallbackSeconds, transitionBeats: 0, incomingPlaybackRate: 1)
        }

        let ratio = normalizedTempoRatio(currentBPM, nextBPM)
        let distance = keyDistance(trustedKey(analysis), trustedKey(nextAnalysis))
        let vocalConflict = analysis.vocalProbability >= 0.62 && nextAnalysis.vocalProbability >= 0.62
        let transitionBeats = !vocalConflict && (abs(1 - ratio) > 0.07 || (distance.map { $0 > 4 } ?? false)) ? 16 : 8
        let beatSeconds = 60 / currentBPM
        let minimumOverlap = currentBPM >= 140 ? autoFastTrackMinSeconds : autoMinSeconds

        return Overlap(
            overlap: automixClamp(Double(transitionBeats) * beatSeconds, minimumOverlap, autoTransitionMaxSeconds),
            transitionBeats: transitionBeats,
            incomingPlaybackRate: (0.9...1.1).contains(ratio) ? roundedTo4(automixClamp(1 / ratio, 0.9, 1.1)) : 1
        )
    }
}

extension TransitionPlanner {

    static func standardTransition(
        length: Double,
        playbackTime: Double,
        fadeSeconds: Double,
        minFadeSeconds: Double,
        reason: String = "standard"
    ) -> TransitionPlan {
        let fade = automixClamp(fadeSeconds, minFadeSeconds, 12)
        let transitionStart = max(0, length - fade)
        let started = playbackTime >= transitionStart
        return TransitionPlan(
            shouldStart: started,
            markerVisible: true,
            reason: started ? reason : "before-\(reason)-window",
            transitionStart: transitionStart,
            transitionEnd: length,
            fadeSeconds: fade,
            transitionStyle: .equalPower
        )
    }

    /// A stale analysis paired with the wrong track is worse than no analysis at all.
    static func analysisReady(_ analysis: TrackAnalysis, for track: TransitionTrackInfo?) -> Bool {
        if analysis.status.isBlank { return true }
        if analysis.status != TrackAnalysis.statusReady { return false }
        guard let trackId = track?.id, !trackId.isBlank else { return true }
        return analysis.trackId.isBlank || analysis.trackId == trackId
    }

    private static func roundedTo4(_ value: Double) -> Double { (value * 10000).rounded() / 10000 }
}
