// Modeled on Orchard's own TrackAnalyzer (https://github.com/SFG5453/Orchard).
// Phase 1 is the DSP-only pass (AutomixAnalyzer/analyzer/audio_analysis.cpp);
// Phase 2 adds the Beat This! Core ML model (see BeatTracker) and Phase 3 the
// open-unmix vocal mask (see VocalTracker), both over the head and tail of
// the track, which is the only part a transition ever reads.
//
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

import Foundation
import os

extension TrackAnalyzer {

    // MARK: - Passes

    /// The opening window only: a beat grid, and only the fields that describe an *entry* — where
    /// the file starts making sound, the pickup, the end of the intro, the mix-in candidates.
    ///
    /// Everything describing the rest of the track (content end, outro, mix-out anchors, the energy
    /// curve and so the vocal mask) is dropped: over a 30 s head that pass does not fail, it answers
    /// confidently about a track that is mostly missing, and the planner could not tell.
    func analyzeHead(
        trackId: String,
        uri: URL,
        durationSeconds: Double,
        rendition: AutomixRendition
    ) async -> TrackAnalysis? {
        // A sibling rendition can be a different cut. A header that will not parse yet is not held
        // against the rendition — more bytes may fix it — but a length that disagrees is.
        if durationSeconds.isFinite && durationSeconds > 0, rendition.key != renditions?.cacheKey(of: uri) {
            guard let length = await AutomixAudioDecoder.containerDuration(of: rendition.fileURL), length > 0 else {
                Self.logger.debug(
                    """
                    Head rendition \(rendition.key, privacy: .private) for \(trackId, privacy: .private) has\
                     no readable duration yet
                    """
                )
                return nil
            }
            if abs(length - durationSeconds) > Self.renditionDurationTolerance {
                Self.logger.debug(
                    """
                    Head rendition \(rendition.key, privacy: .private) rejected for\
                     \(trackId, privacy: .private): \(length)s against \(durationSeconds)s expected
                    """
                )
                _ = withLock { badRenditions.insert(rendition.key) }
                return nil
            }
        }

        guard
            let head = await region(
                rendition.fileURL, from: 0, to: BeatTracker.windowSeconds, features: nil, deriveFeatures: true)
        else {
            if !stopped {
                Self.logger.debug(
                    """
                    Head pass for \(trackId, privacy: .private) could not decode rendition\
                     \(rendition.key, privacy: .private)
                    """
                )
            }
            return nil
        }
        // What was decoded, not what was asked for: a tempo read off a few seconds is a much more
        // credulous measurement, and the planner cannot see the difference.
        if head.seconds < Self.minHeadSeconds {
            Self.logger.debug("Head pass for \(trackId, privacy: .private) decoded only \(head.seconds)s; too short")
            return nil
        }
        let grid = head.grid
        let entry = head.features
        if grid == nil && entry == nil { return nil }

        Self.logger.debug(
            """
            Analysed head of \(trackId, privacy: .private): bpm=\(grid?.bpm ?? entry?.bpm ?? 0)\
             conf=\(grid?.beatConfidence ?? entry?.beatConfidence ?? 0) over \(head.seconds)s
            """
        )

        return TrackAnalysis(
            status: TrackAnalysis.statusReady,
            trackId: trackId,
            duration: durationSeconds,
            bpm: grid?.bpm ?? entry?.bpm ?? 0,
            beatInterval: grid?.beatInterval ?? entry?.beatInterval ?? 0,
            beatConfidence: grid?.beatConfidence ?? entry?.beatConfidence ?? 0,
            downbeats: grid?.downbeats ?? entry?.downbeats ?? [],
            firstBeat: grid?.firstBeat ?? entry?.firstBeat ?? 0,
            key: entry?.key ?? "",
            keyConfidence: entry?.keyConfidence ?? 0,
            audibleStartTime: entry?.audibleStartTime,
            pickupTime: entry?.pickupTime,
            introEndTime: entry?.introEndTime ?? 0,
            mixInTime: entry?.mixInTime ?? 0,
            mixInCandidates: entry?.mixInCandidates ?? []
        )
    }

    /// What a whole-track pass came back with. `decodedShort` separates "this copy is broken,
    /// strike it" from "there was no copy to read", which are counted very differently.
    struct WholeTrack {
        var analysis: TrackAnalysis?
        var decodedShort = false
    }

    private struct Structural {
        var features: TrackFeatures.Features?
        var decodedShort = false
    }

    /// Decodes the whole track and reduces it to DSP features. Everything it decodes is dead by
    /// the time it returns, which is the point of it being a function of its own.
    private func structure(trackId: String, uri: URL, copy: Copy, effectiveDuration: Double) async -> Structural {
        let abort: @Sendable () -> Bool = { [weak self] in self?.stopped ?? true }
        guard
            let pcm = await AutomixLocalAudioSource.withAccess(
                to: copy.url,
                {
                    await AutomixAudioDecoder.decodeMono(copy.url, from: 0, to: effectiveDuration, abort: abort)
                })
        else { return Structural() }

        // A decode that stops early is indistinguishable, downstream, from a track that goes
        // quiet: the analyzer reads the difference as trailing silence and puts the mix-out anchor
        // where the bytes ran out, and the track is faded out minutes early. Refused outright,
        // because a missing analysis degrades to a plain crossfade and a wrong one does not.
        let decodedSeconds = pcm.durationSeconds
        if decodedSeconds < effectiveDuration * Self.minDecodedFraction {
            Self.logger.warning(
                """
                Analysis of \(trackId, privacy: .private) refused: \(copy.key, privacy: .private) decoded\
                 \(decodedSeconds)s of a \(effectiveDuration)s container —\
                 \(copy.rendition != nil ? "cached with holes?" : "truncated file?", privacy: .public)
                """
            )
            // Both halves are about renditions. A local file has no sibling to route to and is not
            // ours to delete; the three-strike count is the whole bound there.
            if let rendition = copy.rendition {
                let discardsSoFar = withLock { () -> Int in
                    badRenditions.insert(rendition.key)
                    return discarded[rendition.key] ?? 0
                }
                // Thrown off disk, not merely remembered: a file the cache calls complete will
                // never be rewritten, so only deleting it lets a clean copy be fetched.
                if rendition.isComplete && discardsSoFar < Self.maxRenditionDiscards,
                    renditions?.discardBadRendition(for: uri, key: rendition.key) == true
                {
                    // Every memory of that copy goes with the bytes, or the clean replacement
                    // would be filtered straight back out.
                    withLock {
                        discarded[rendition.key, default: 0] += 1
                        badRenditions.remove(rendition.key)
                        triedRenditions.remove(rendition.key)
                        shortDecodes.removeValue(forKey: trackId)
                    }
                }
            }
            return Structural(decodedShort: true)
        }

        let features = await onWorker { () -> TrackFeatures.Features? in
            let samples: [Float]?
            if abs(pcm.sampleRate - TrackFeatures.sampleRate) > 1 {
                samples = AutomixResampler.resample(pcm.samples, from: pcm.sampleRate, to: TrackFeatures.sampleRate)
            } else {
                samples = pcm.samples
            }
            return samples.flatMap { TrackFeatures.analyze($0, durationSeconds: effectiveDuration) }
        }
        return Structural(features: features)
    }

    /// The whole-track pass. A nil analysis means "not now, try again".
    func analyze(trackId: String, uri: URL, durationSeconds: Double) async -> WholeTrack {
        guard let copy = await copyToRead(trackId: trackId, uri: uri, durationSeconds: durationSeconds) else {
            return WholeTrack()
        }
        // Recorded before the outcome is known: what this gates is whether a written-off track is
        // worth reopening, and that is only ever "yes" for a copy that has not been read yet.
        _ = withLock { triedRenditions.insert(copy.key) }

        var effectiveDuration = durationSeconds
        if !effectiveDuration.isFinite || effectiveDuration <= 0 {
            effectiveDuration =
                await AutomixLocalAudioSource.withAccess(to: copy.url) {
                    await AutomixAudioDecoder.containerDuration(of: copy.url)
                } ?? 0
        }
        if effectiveDuration <= 0 {
            Self.logger.debug(
                "Skipping \(trackId, privacy: .private): \(copy.key, privacy: .private) has no readable duration")
            return WholeTrack(analysis: empty(trackId, 0))
        }

        // Pass 1 (DSP): the whole track at the analyzer's low rate — the energy curve, phrase
        // structure and mix-out anchor all read the tail, not just a window of it.
        let structural = await structure(trackId: trackId, uri: uri, copy: copy, effectiveDuration: effectiveDuration)
        // Read *before* the two lines below: an abort comes back as a decode that produced
        // nothing, and that is exactly what they would record as "cannot be analysed".
        if stopped { return WholeTrack() }
        if structural.decodedShort { return WholeTrack(decodedShort: true) }
        guard let features = structural.features else { return WholeTrack(analysis: empty(trackId, effectiveDuration)) }

        // Pass 2 (models): the beat grid and the vocal mask over the head and tail only. A
        // transition reads the tail of the outgoing track and the head of the incoming one, and a
        // track is both of those at different moments; the middle is never decoded for this.
        let window = BeatTracker.windowSeconds
        let tailStart = max(0, effectiveDuration - window)
        let head = await region(copy.url, from: 0, to: min(window, effectiveDuration), features: features)
        if stopped { return WholeTrack() }
        let tail =
            tailStart > window / 2
            ? await region(copy.url, from: tailStart, to: effectiveDuration, features: features)
            : nil
        // An abort during the tail leaves `tail` nil, which is indistinguishable from a window the
        // models found nothing in; a result assembled from a half-finished analysis is worse than none.
        if stopped { return WholeTrack() }

        let headGrid = head?.grid
        let tailGrid = tail?.grid
        // The tail governs where the outgoing track is mixed out, so it takes precedence; the head
        // is what a track uses when it is the *incoming* side of a different transition.
        let leading = tailGrid ?? headGrid

        Self.logger.debug(
            """
            Analysed \(trackId, privacy: .private): bpm=\(leading?.bpm ?? features.bpm)\
             conf=\(leading?.beatConfidence ?? features.beatConfidence)\
             key=\(features.key, privacy: .private) contentEnd=\(features.contentEndTime)\
             grid=\(leading != nil ? "model" : "dsp", privacy: .public)\
             beats=\(headGrid?.beats.count ?? 0)+\(tailGrid?.beats.count ?? 0)\
             downbeats=\(headGrid?.downbeats.count ?? 0)+\(tailGrid?.downbeats.count ?? 0)\
             vocalMask=\(head?.vocalMask != nil || tail?.vocalMask != nil ? "model" : "dsp", privacy: .public)
            """
        )

        var downbeats = (headGrid?.downbeats ?? []) + (tailGrid?.downbeats ?? [])
        if downbeats.isEmpty { downbeats = features.downbeats }
        return WholeTrack(
            analysis: TrackAnalysis(
                status: TrackAnalysis.statusReady,
                trackId: trackId,
                duration: effectiveDuration,
                bpm: leading?.bpm ?? features.bpm,
                beatInterval: leading?.beatInterval ?? features.beatInterval,
                beatConfidence: leading?.beatConfidence ?? features.beatConfidence,
                downbeats: downbeats.sorted(),
                phraseBoundaries: features.phraseBoundaries,
                firstBeat: headGrid?.firstBeat ?? features.firstBeat,
                key: features.key,
                keyConfidence: features.keyConfidence,
                audibleStartTime: features.audibleStartTime,
                pickupTime: features.pickupTime,
                introEndTime: features.introEndTime,
                contentEndTime: features.contentEndTime > 0 ? features.contentEndTime : effectiveDuration,
                outroStartTime: features.outroStartTime,
                mixInTime: features.mixInTime,
                mixOutTime: features.mixOutTime,
                mixInCandidates: features.mixInCandidates,
                mixOutCandidates: features.mixOutCandidates,
                energyCurve: features.energyCurve,
                lowEnergyCurve: features.lowEnergyCurve,
                // The model's mask where it ran, the DSP heuristic's where it didn't: the policy reads
                // an absent mask and a neutral one identically, so a failed model pass would otherwise
                // silently discard the estimate the DSP pass already had.
                vocalActivityMask: Self.mergeMasks(
                    size: features.energyCurve.count, head: head?.vocalMask, tail: tail?.vocalMask)
                    ?? features.vocalActivityMask,
                vocalProbability: features.vocalProbability
            ))
    }

    /// Everything a decoded region contributes, once its audio has been let go of.
    struct Region {
        var grid: BeatTracker.Grid?
        var vocalMask: [Double]?
        /// What was actually decoded, which for a partially cached file is not what was asked for.
        var seconds: Double
        var features: TrackFeatures.Features?
    }
}
