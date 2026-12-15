import Foundation

/// Gating policy for beat-loop transitions (Phase 14 T38).
///
/// Mirrors the loop-selection constraints in upstream BitChord's `LoopMix.kt` against iOS's
/// ``TrackAnalysis`` model: whole instrumental bars on actual downbeat boundaries, half/double
/// tempo octave folding, quiet-tail avoidance, and strict refusal of spoken/live material,
/// music videos, and weak beat or vocal evidence.
///
/// Nothing here touches PCM or alters ``TransitionPlanner``'s existing crossfade/blend output:
/// loop rendering on iOS is gated behind measured benefit over ordinary crossfade.
public enum BeatLoopPolicy {

    /// Preferred loop lengths in bars, longest first.
    public static let candidateBarLengths = [4, 2, 1]
    /// Minimum complete bars required to form a beat loop.
    public static let minCompleteBars = 1
    /// Maximum fraction of a candidate loop (plus one-beat pre-roll) allowed to read as vocal.
    public static let maxSungShare = 0.03
    /// Longest contiguous vocal run tolerated inside a candidate loop, in seconds.
    public static let maxSungRunSeconds = 0.2
    /// Minimum fraction of the candidate span that must be covered by vocal-mask samples.
    public static let minMaskCoverage = 0.8
    /// Vocal-mask threshold above which a measured frame counts as sung. Mirrors
    /// ``TransitionPolicy/vocalActiveThreshold`` so broadband percussion transients do not false-trip.
    public static let vocalThreshold = TransitionPolicy.vocalActiveThreshold
    /// Minimum bar loudness relative to the 60th-percentile candidate bar in the search stretch.
    public static let minLoudnessFraction = 0.6
    /// Absolute energy floor below which a bar counts as silence regardless of surrounding audio.
    public static let silentEnergyFloor = 0.01
    /// Maximum deviation between a detected downbeat and its nominal bar-length target, in beats.
    public static let downbeatToleranceBeats = 0.25
    /// How far back from the outgoing track's end to search for an exit loop.
    public static let outgoingSearchSeconds = 60.0
    /// How far into the incoming track to search for an entry loop.
    public static let incomingSearchSeconds = 45.0
    /// Minimum remaining incoming duration after an entry loop so it does not land in the outro.
    public static let minIncomingClearanceSeconds = 20.0

    /// One selected whole-bar instrumental window bounded by detected downbeats.
    public struct BarWindow: Sendable, Equatable {
        public var start: Double
        public var end: Double
        public var bars: Int
        public var beatSeconds: Double
        public var bpm: Double
        public var vocalShare: Double

        public init(start: Double, end: Double, bars: Int, beatSeconds: Double, bpm: Double, vocalShare: Double) {
            self.start = start
            self.end = end
            self.bars = bars
            self.beatSeconds = beatSeconds
            self.bpm = bpm
            self.vocalShare = vocalShare
        }

        public var beats: Int { bars * 4 }
        public var duration: Double { end - start }
    }

    /// The result of evaluating whether a track pair satisfies beat-loop transition gates.
    public struct Evaluation: Sendable, Equatable {
        public var eligible: Bool
        public var outgoing: BarWindow?
        public var incoming: BarWindow?
        /// Incoming beats per outgoing beat: 1.0, 2.0 (double-time), or 0.5 (half-time).
        public var tempoFold: Double
        public var foldedIncomingBPM: Double
        /// Most-disqualifying reasons when ``eligible`` is false; empty when eligible.
        public var reasons: [String]

        public init(
            eligible: Bool,
            outgoing: BarWindow? = nil,
            incoming: BarWindow? = nil,
            tempoFold: Double = 1,
            foldedIncomingBPM: Double = 0,
            reasons: [String] = []
        ) {
            self.eligible = eligible
            self.outgoing = outgoing
            self.incoming = incoming
            self.tempoFold = tempoFold
            self.foldedIncomingBPM = foldedIncomingBPM
            self.reasons = reasons
        }
    }

    /// Core eligibility gate: beat looping requires confident beat evidence, non-spoken material,
    /// and at least one complete instrumental bar.
    public static func eligible(beatConfidenceSufficient: Bool, spoken: Bool, completeBars: Int) -> Bool {
        beatConfidenceSufficient && !spoken && completeBars >= minCompleteBars
    }

    /// Whether track metadata identifies spoken word or a live recording that must never loop.
    public static func isSpokenOrLive(_ track: TransitionTrackInfo?) -> Bool {
        let text = TransitionPlanner.itemText(track)
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return TransitionPlanner.blockedText.firstMatch(in: text, range: range) != nil
    }

    /// Folds `incomingBPM` by 1x, 2x, or 0.5x to land closest (in log-tempo ratio) to `outgoingBPM`.
    public static func foldTempo(outgoingBPM: Double, incomingBPM: Double) -> (fold: Double, foldedIncomingBPM: Double)
    {
        guard outgoingBPM.isFinite, incomingBPM.isFinite, outgoingBPM > 0, incomingBPM > 0 else {
            return (1.0, incomingBPM.orZero)
        }
        let fold =
            [1.0, 2.0, 0.5].min { left, right in
                abs(log((incomingBPM / left) / outgoingBPM)) < abs(log((incomingBPM / right) / outgoingBPM))
            } ?? 1.0
        return (fold, incomingBPM / fold)
    }

    /// Evaluates whether a track pair qualifies for a beat-loop transition on actual downbeat
    /// boundaries, returning the selected outgoing/incoming bar windows and folded tempo when
    /// eligible or explicit disqualification reasons otherwise.
    public static func evaluate(
        outgoing: TrackAnalysis,
        incoming: TrackAnalysis,
        outgoingTrack: TransitionTrackInfo? = nil,
        incomingTrack: TransitionTrackInfo? = nil,
        earliestOutgoingTime: Double = 0,
        outgoingIsVideo: Bool = false,
        incomingIsVideo: Bool = false
    ) -> Evaluation {
        var reasons: [String] = []

        if outgoingIsVideo || incomingIsVideo {
            reasons.append("video-origin")
        }

        let spoken = isSpokenOrLive(outgoingTrack) || isSpokenOrLive(incomingTrack)
        if spoken {
            reasons.append("spoken-or-live")
        }

        let outBPM = outgoing.bpm.orZero
        let inBPM = incoming.bpm.orZero
        if outBPM < TransitionPolicy.minBPM || outBPM > TransitionPolicy.maxBPM {
            reasons.append("outgoing-tempo")
        }
        if inBPM < TransitionPolicy.minBPM || inBPM > TransitionPolicy.maxBPM {
            reasons.append("incoming-tempo")
        }

        let confidenceSufficient =
            outgoing.beatConfidence.orZero >= TransitionPolicy.minBeatmatchConfidence
            && incoming.beatConfidence.orZero >= TransitionPolicy.minBeatmatchConfidence
        if !confidenceSufficient {
            reasons.append("beat-confidence")
        }

        if !reasons.isEmpty {
            return Evaluation(eligible: false, reasons: reasons)
        }

        let outDuration = max(outgoing.duration.orZero, TransitionPlanner.trackDurationSeconds(outgoingTrack))
        let inDuration = max(incoming.duration.orZero, TransitionPlanner.trackDurationSeconds(incomingTrack))
        let outContentEnd = outgoing.contentEndTime.orZero.nonZero ?? outDuration
        let outUpper = min(outDuration - 0.5, outContentEnd)
        let outLower = max(max(0, earliestOutgoingTime.orZero), outDuration - outgoingSearchSeconds)

        let outgoingWindow: BarWindow? =
            outUpper > outLower
            ? selectInstrumentalWindow(in: outgoing, searchRange: outLower...outUpper, preferLatest: true)
            : nil

        let inBeat = TransitionPlanner.beatInterval(of: incoming)
        let inUpper = min(
            incomingSearchSeconds + Double(candidateBarLengths[0] * 4) * inBeat,
            inDuration - minIncomingClearanceSeconds)
        let incomingWindow: BarWindow? =
            inUpper > 0
            ? selectInstrumentalWindow(in: incoming, searchRange: 0...inUpper, preferLatest: false)
            : nil

        if outgoingWindow == nil { reasons.append("no-clean-outgoing-bars") }
        if incomingWindow == nil { reasons.append("no-clean-incoming-bars") }

        let completeBars = min(outgoingWindow?.bars ?? 0, incomingWindow?.bars ?? 0)
        guard
            let outPick = outgoingWindow,
            let inPick = incomingWindow,
            eligible(beatConfidenceSufficient: confidenceSufficient, spoken: spoken, completeBars: completeBars)
        else {
            return Evaluation(eligible: false, outgoing: outgoingWindow, incoming: incomingWindow, reasons: reasons)
        }

        let folded = foldTempo(outgoingBPM: outPick.bpm, incomingBPM: inPick.bpm)
        return Evaluation(
            eligible: true,
            outgoing: outPick,
            incoming: inPick,
            tempoFold: folded.fold,
            foldedIncomingBPM: folded.foldedIncomingBPM,
            reasons: []
        )
    }

    /// Finds the best whole-bar instrumental window bounded by detected downbeats inside
    /// `searchRange`, trying 4, 2, then 1 bars while avoiding quiet fades and vocal passages.
    public static func selectInstrumentalWindow(
        in analysis: TrackAnalysis,
        searchRange: ClosedRange<Double>,
        preferLatest: Bool
    ) -> BarWindow? {
        let nominalBeat = TransitionPlanner.beatInterval(of: analysis)
        guard nominalBeat > 0, nominalBeat.isFinite else { return nil }
        let downbeats = deduplicatedDownbeats(analysis.downbeats, minSpacing: nominalBeat * downbeatToleranceBeats)
        guard downbeats.count >= 2 else { return nil }
        let curve = analysis.energyCurve
        let mask = analysis.vocalActivityMask
        guard !curve.isEmpty, mask.count == curve.count else { return nil }
        let sampleStep = medianSampleStep(curve)
        guard sampleStep > 0 else { return nil }

        for bars in candidateBarLengths {
            guard downbeats.count >= bars + 1 else { continue }
            var candidates = downbeatLoops(
                downbeats: downbeats,
                nominalBeat: nominalBeat,
                bars: bars,
                searchRange: searchRange
            )
            if candidates.isEmpty { continue }
            if preferLatest { candidates.reverse() }

            let quietest = candidates.map { quietestBarEnergy(curve: curve, start: $0.start, end: $0.end, bars: bars) }
            let known = quietest.compactMap { $0 }.sorted()
            guard !known.isEmpty else { continue }
            let typical = known[min(known.count - 1, Int(floor(Double(known.count) * 0.6)))]

            for (index, candidate) in candidates.enumerated() {
                guard let barEnergy = quietest[index] else { continue }
                if barEnergy < typical * minLoudnessFraction || barEnergy <= silentEnergyFloor { continue }
                guard
                    let vocal = vocalStats(
                        curve: curve,
                        mask: mask,
                        sampleStep: sampleStep,
                        from: candidate.start - nominalBeat,
                        to: candidate.end
                    )
                else { continue }
                if vocal.share > maxSungShare || vocal.longestRunSeconds > maxSungRunSeconds { continue }

                let beatSeconds = (candidate.end - candidate.start) / Double(bars * 4)
                guard beatSeconds > 0, beatSeconds.isFinite else { continue }
                return BarWindow(
                    start: candidate.start,
                    end: candidate.end,
                    bars: bars,
                    beatSeconds: beatSeconds,
                    bpm: 60.0 / beatSeconds,
                    vocalShare: vocal.share
                )
            }
        }
        return nil
    }

    // MARK: - Helpers

    private struct CandidateLoop {
        var start: Double
        var end: Double
    }

    private static func downbeatLoops(
        downbeats: [Double],
        nominalBeat: Double,
        bars: Int,
        searchRange: ClosedRange<Double>
    ) -> [CandidateLoop] {
        let tolerance = nominalBeat * downbeatToleranceBeats
        var loops: [CandidateLoop] = []
        for start in downbeats {
            if start < searchRange.lowerBound { continue }
            let target = start + Double(bars * 4) * nominalBeat
            guard let end = nearestDownbeat(in: downbeats, target: target) else { continue }
            if end <= start || end > searchRange.upperBound { continue }
            if abs(end - target) > tolerance { continue }
            loops.append(CandidateLoop(start: start, end: end))
        }
        return loops
    }

    private static func nearestDownbeat(in sorted: [Double], target: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        var low = 0
        var high = sorted.count - 1
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] < target { low = mid + 1 } else { high = mid }
        }
        let after = sorted[low]
        guard low > 0 else { return after }
        let before = sorted[low - 1]
        return abs(before - target) <= abs(after - target) ? before : after
    }

    private static func quietestBarEnergy(curve: [EnergySample], start: Double, end: Double, bars: Int) -> Double? {
        guard bars > 0, end > start else { return nil }
        let barSpan = (end - start) / Double(bars)
        var lowest = Double.infinity
        for bar in 0..<bars {
            let from = start + Double(bar) * barSpan
            let to = start + Double(bar + 1) * barSpan
            guard let mean = meanEnergy(curve: curve, from: from, to: to) else { return nil }
            lowest = min(lowest, mean)
        }
        return lowest.isFinite ? lowest : nil
    }

    private static func meanEnergy(curve: [EnergySample], from: Double, to: Double) -> Double? {
        var sum = 0.0
        var count = 0
        for point in curve {
            if !point.time.isFinite || !point.energy.isFinite || point.energy < 0 { continue }
            if point.time < from { continue }
            if point.time >= to { break }
            sum += point.energy
            count += 1
        }
        return count > 0 ? sum / Double(count) : nil
    }

    private struct VocalStats {
        var share: Double
        var longestRunSeconds: Double
    }

    private static func vocalStats(
        curve: [EnergySample],
        mask: [Double],
        sampleStep: Double,
        from: Double,
        to: Double
    ) -> VocalStats? {
        let span = to - from
        guard span > 0 else { return nil }
        var total = 0
        var sung = 0
        var currentRun = 0
        var longestRun = 0
        for index in mask.indices {
            let time = curve[index].time
            if !time.isFinite || time < from { continue }
            if time > to { break }
            let value = mask[index]
            // TrackAnalyzer leaves unmeasured frames at exact neutralVocal (0.5); exclude them
            // from coverage so unmeasured stretches can never pass as verified instrumental bars.
            if !value.isFinite || value == TrackAnalyzer.neutralVocal { continue }
            total += 1
            if value >= vocalThreshold {
                sung += 1
                currentRun += 1
                longestRun = max(longestRun, currentRun)
            } else {
                currentRun = 0
            }
        }
        let covered = Double(total) * sampleStep
        guard total > 0, covered >= span * minMaskCoverage else { return nil }
        return VocalStats(
            share: Double(sung) / Double(total),
            longestRunSeconds: Double(longestRun) * sampleStep
        )
    }

    private static func deduplicatedDownbeats(_ raw: [Double], minSpacing: Double) -> [Double] {
        let sorted = raw.filter { $0.isFinite && $0 >= 0 }.sorted()
        var unique: [Double] = []
        unique.reserveCapacity(sorted.count)
        for beat in sorted {
            if let last = unique.last, beat - last < minSpacing { continue }
            unique.append(beat)
        }
        return unique
    }

    private static func medianSampleStep(_ curve: [EnergySample]) -> Double {
        guard curve.count > 1 else { return 0 }
        let gaps = zip(curve, curve.dropFirst())
            .map { $1.time - $0.time }
            .filter { $0.isFinite && $0 > 0 }
            .sorted()
        return gaps.isEmpty ? 0 : gaps[gaps.count / 2]
    }
}
