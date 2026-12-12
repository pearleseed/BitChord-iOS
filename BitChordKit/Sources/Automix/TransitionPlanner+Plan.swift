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

    /// Plans the transition out of `currentTrack` and into `nextTrack`.
    ///
    /// Called on every playback tick; the returned plan describes the transition whether or not it
    /// has started yet.
    ///
    /// - Parameters:
    ///   - albumSequential: true only when this is an album genuinely being played through in
    ///     order, which is the sole case that earns a gapless handoff instead of a mix.
    ///   - currentTime: the outgoing track's playhead, in seconds.
    ///   - fadeSeconds: the fallback fade, used before analysis lands or when the evidence
    ///     supports nothing beyond a plain crossfade.
    public static func plan(
        analysis: TrackAnalysis = TrackAnalysis(),
        nextAnalysis: TrackAnalysis = TrackAnalysis(),
        currentTrack: TransitionTrackInfo? = nil,
        nextTrack: TransitionTrackInfo? = nil,
        currentTime: Double = 0,
        duration: Double = 0,
        fadeSeconds: Double = 6,
        minFadeSeconds: Double = 1,
        mode: TransitionPlanMode = .standard,
        albumSequential: Bool = false
    ) -> TransitionPlan {
        let length = max(duration.orZero, trackDurationSeconds(currentTrack))
        let playbackTime = max(0, currentTime.orZero)
        if length <= 0 { return blocked("no-duration") }

        let standardFade = automixClamp(fadeSeconds, minFadeSeconds, 12)
        if mode != .smart {
            return standardTransition(
                length: length, playbackTime: playbackTime, fadeSeconds: standardFade, minFadeSeconds: minFadeSeconds)
        }

        if length < minSmartDurationSeconds {
            return blocked("short-duration-guard", transitionStart: length, transitionEnd: length)
        }

        let analyzedContentEnd = analysis.contentEndTime.orZero.nonZero ?? length
        let finalMixAnchor = analyzedContentEnd > 0 && analyzedContentEnd <= length ? analyzedContentEnd : length
        let mixOutAnchor = TransitionPolicy.resolveMixOutAnchor(analysis, contentEnd: finalMixAnchor, duration: length)
        let hasInteriorMixOut = mixOutAnchor.time < finalMixAnchor - 1

        if albumSequential && sameAlbum(currentTrack, nextTrack) && !hasInteriorMixOut {
            let transitionStart = max(0, length - 0.45)
            let started = playbackTime >= transitionStart
            return TransitionPlan(
                shouldStart: started,
                markerVisible: true,
                reason: started ? "same-album-gapless" : "before-gapless-window",
                transitionStart: transitionStart,
                transitionEnd: length,
                fadeSeconds: 0.12,
                transitionStyle: .gapless
            )
        }

        let text = "\(itemText(currentTrack)) \(itemText(nextTrack))"
        if blockedText.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            return blocked("blocked-speech-or-live")
        }

        if !analysisReady(analysis, for: currentTrack) || !analysisReady(nextAnalysis, for: nextTrack) {
            return standardTransition(
                length: length,
                playbackTime: playbackTime,
                fadeSeconds: standardFade,
                minFadeSeconds: minFadeSeconds,
                reason: "smart-analysis-fallback"
            )
        }

        let preferredMixAnchor = min(length, mixOutAnchor.time)
        let mixAnchor =
            playbackTime >= preferredMixAnchor - 0.05 && preferredMixAnchor < finalMixAnchor - 1
            ? finalMixAnchor
            : preferredMixAnchor

        let policy = TransitionPolicy.assessTier(analysis, nextAnalysis)
        if policy.tier == .plainCrossfade {
            let transitionStart = max(0, mixAnchor - standardFade)
            let started = playbackTime >= transitionStart
            return TransitionPlan(
                shouldStart: started,
                markerVisible: true,
                reason: started ? "smart-plain-crossfade" : "before-plain-crossfade-window",
                transitionStart: transitionStart,
                transitionEnd: mixAnchor,
                fadeSeconds: mixAnchor - transitionStart,
                transitionStyle: .equalPower,
                incomingCueTime: incomingStartPoint(nextAnalysis),
                policyReasons: policy.reasons
            )
        }

        let nextLength = max(nextAnalysis.duration.orZero, trackDurationSeconds(nextTrack))

        if var plan = phraseSwitch(analysis, nextAnalysis, length: length, nextLength: nextLength),
            playbackTime < plan.transitionEnd
        {
            let started = playbackTime >= plan.transitionStart
            plan.shouldStart = started
            plan.policyReasons = policy.reasons
            plan.reason = started ? "smart-phrase-switch" : "before-phrase-switch"
            return plan
        }

        let adaptive = adaptiveOverlap(analysis, nextAnalysis)
        let overlap = adaptive.overlap
        let transitionBeats = adaptive.transitionBeats
        let incomingPlaybackRate = adaptive.incomingPlaybackRate
        let currentBPM = analysis.bpm.orZero
        let nextBPM = nextAnalysis.bpm.orZero
        let handoffBPM = currentBPM > 0 ? currentBPM : nextBPM
        let sameBeatBlend =
            currentBPM > 0 && nextBPM > 0 && abs(1 - normalizedTempoRatio(currentBPM, nextBPM)) <= 0.05
            && (analysis.beatConfidence.orZero >= 0.2 || nextAnalysis.beatConfidence.orZero >= 0.2)
        let outgoingArrangementOverlap =
            sameBeatBlend && mixOutAnchor.type == "content_end"
            ? min(Double(arrangementOverlapBeats) * 60 / currentBPM, TransitionPolicy.maxDiscardedMusicSeconds)
            : 0
        let mixEnd = max(0, mixAnchor - outgoingArrangementOverlap)
        let maximumOverlap = min(
            handoffBPM > 0 ? (autoTransitionMaxBeats * 60) / handoffBPM : autoTransitionMaxSeconds,
            autoTransitionMaxSeconds,
            mixEnd * 0.4,
            nextLength > 0 ? nextLength * 0.4 : autoTransitionMaxSeconds
        )
        let handoffBeats = sameBeatBlend ? 8.0 : 4.0
        let beatSeconds = handoffBPM > 0 ? 60 / handoffBPM : 0.5
        let handoffSeconds =
            handoffBPM > 0
            ? automixClamp((handoffBeats * 60) / handoffBPM, 2, sameBeatBlend ? 6 : 5)
            : 4
        let analyzedPickup = nextAnalysis.audibleStartTime ?? nextAnalysis.pickupTime
        let pickupSeconds: Double
        if let analyzedPickup, analyzedPickup.isFinite, analyzedPickup >= 0 {
            pickupSeconds = analyzedPickup
        } else {
            pickupSeconds = 0
        }
        let incomingDropTime = incomingCuePoint(nextAnalysis)
        let alignedIncomingBPM = TransitionPolicy.alignTempoOctave(outgoingBPM: currentBPM, incomingBPM: nextBPM)
        let requestedIncomingHandoff =
            sameBeatBlend && alignedIncomingBPM > 0
            ? incomingDropTime + Double(arrangementOverlapBeats) * 60 / alignedIncomingBPM
            : incomingDropTime
        let maxIncomingHandoff = nextLength - minIncomingClearanceSeconds
        let incomingHandoffTime =
            maxIncomingHandoff >= incomingDropTime
            ? min(requestedIncomingHandoff, maxIncomingHandoff)
            : incomingDropTime
        let rawIncomingCueTime = incomingStartPoint(nextAnalysis)
        let analyzedIncomingHandoff = nextAnalysis.mixInTime
        let hasIncomingPreroll = analyzedIncomingHandoff.isFinite && analyzedIncomingHandoff > rawIncomingCueTime + 0.5
        let incomingCueTime = hasIncomingPreroll ? rawIncomingCueTime : incomingHandoffTime
        let introPreroll = max(
            0,
            (hasIncomingPreroll ? incomingHandoffTime - incomingCueTime : 0) / max(0.8, incomingPlaybackRate)
        )

        let finalIncomingCueTime: Double
        let transitionStart: Double

        if sameBeatBlend && beatSeconds > 0 {
            let introDropTime = incomingHandoffTime / max(0.8, incomingPlaybackRate)
            let totalOverlap = automixClamp(introDropTime, min(12, maximumOverlap), maximumOverlap)
            let targetStart = max(0, mixEnd - totalOverlap)
            let earliestTransitionStart = max(0, mixEnd - maximumOverlap)
            transitionStart = alignedTransitionStart(
                analysis,
                target: targetStart,
                end: mixEnd - 0.05,
                preferEarlier: true,
                minimum: earliestTransitionStart
            )
            finalIncomingCueTime = max(0, incomingHandoffTime - (mixEnd - transitionStart) * incomingPlaybackRate)
        } else {
            let desiredOverlap = max(overlap, introPreroll + handoffSeconds * 0.42)
            let actualOverlap = automixClamp(desiredOverlap, min(handoffSeconds, maximumOverlap), maximumOverlap)
            let targetStart = max(0, mixEnd - actualOverlap)
            let earliestTransitionStart = max(0, mixEnd - maximumOverlap)
            transitionStart = alignedTransitionStart(
                analysis,
                target: targetStart,
                end: mixEnd - 0.05,
                preferEarlier: desiredOverlap > overlap + 0.5,
                minimum: earliestTransitionStart
            )
            finalIncomingCueTime =
                hasIncomingPreroll
                ? max(0, incomingHandoffTime - (mixEnd - transitionStart) * incomingPlaybackRate)
                : incomingCueTime
        }

        let alignedOverlap = mixEnd - transitionStart
        let hasBassContent = !analysis.lowEnergyCurve.isEmpty || !nextAnalysis.lowEnergyCurve.isEmpty
        let started = playbackTime >= transitionStart
        return TransitionPlan(
            shouldStart: started,
            markerVisible: true,
            reason: started ? "smart-duration" : "before-smart-duration",
            transitionStart: transitionStart,
            transitionEnd: mixEnd,
            fadeSeconds: alignedOverlap,
            transitionStyle: sameBeatBlend ? .djBlend : .djFilter,
            incomingCueTime: finalIncomingCueTime,
            incomingHandoffTime: incomingHandoffTime,
            incomingPlaybackRate: incomingPlaybackRate,
            handoffStartSeconds: 0,
            handoffDuration: alignedOverlap,
            pickupSeconds: pickupSeconds,
            transitionBeats: transitionBeats,
            bassSwap: sameBeatBlend || hasBassContent,
            // The two styles are alternatives, not a scale: a matched pair hands the low end over
            // on a beat and otherwise stays open, while an unmatched pair has no shared grid and
            // instead pulls the outgoing track behind a closing low-pass. Zero on the blend branch
            // so the renderer doesn't do both at once.
            filterSweep: sameBeatBlend ? 0 : filterSweep,
            vocalOverlap: plannedVocalOverlap(
                analysis,
                nextAnalysis,
                transitionStart: transitionStart,
                transitionEnd: mixEnd,
                incomingCueTime: finalIncomingCueTime,
                incomingPlaybackRate: incomingPlaybackRate
            ),
            policyReasons: policy.reasons
        )
    }
}

extension String {
    /// Kotlin's `isBlank`: empty or whitespace only.
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}

extension Int {
    /// Kotlin's `coerceIn` for integers.
    func clamped(_ lower: Int, _ upper: Int) -> Int { Swift.max(lower, Swift.min(upper, self)) }
}
