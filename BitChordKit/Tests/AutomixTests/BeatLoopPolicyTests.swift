import XCTest

@testable import Automix

/// Policy gates for beat-loop transitions: spoken fallback, downbeat-bounded instrumental bars,
/// octave tempo folding, silent-tail avoidance, and graceful retention of existing crossfade behavior
/// when evidence is weak.
final class BeatLoopPolicyTests: XCTestCase {

    // MARK: - Core eligibility contract

    func testSpokenFallback() {
        XCTAssertEqual(BeatLoopPolicy.eligible(beatConfidenceSufficient: true, spoken: true, completeBars: 4), false)
    }

    func testSpokenContentAvoidsLoopingAcrossPolicyAndPlanner() {
        let outgoing = instrumentalTrack(id: "out", bpm: 124, duration: 200)
        let incoming = instrumentalTrack(id: "in", bpm: 124, duration: 180)

        for title in ["Daily Podcast", "Episode 12", "Chapter 1 Audiobook", "Live at Wembley", "The Concert"] {
            let spokenInfo = AnalysisFixtures.info(outgoing, title: title)
            XCTAssertTrue(BeatLoopPolicy.isSpokenOrLive(spokenInfo), title)

            let evaluation = BeatLoopPolicy.evaluate(
                outgoing: outgoing,
                incoming: incoming,
                outgoingTrack: spokenInfo,
                incomingTrack: AnalysisFixtures.info(incoming)
            )
            XCTAssertFalse(evaluation.eligible, "spoken/live track must never loop: \(title)")
            XCTAssertTrue(evaluation.reasons.contains("spoken-or-live"), title)

            let plan = TransitionPlanner.plan(
                analysis: outgoing,
                nextAnalysis: incoming,
                currentTrack: spokenInfo,
                nextTrack: AnalysisFixtures.info(incoming),
                currentTime: 100,
                duration: outgoing.duration,
                mode: .smart
            )
            XCTAssertTrue(plan.blocked, "planner also refuses spoken/live track: \(title)")
            XCTAssertEqual(plan.reason, "blocked-speech-or-live")
        }

        // Ordinary song title containing "Alive" is not spoken/live.
        let normalInfo = AnalysisFixtures.info(outgoing, title: "Alive")
        XCTAssertFalse(BeatLoopPolicy.isSpokenOrLive(normalInfo))
        XCTAssertTrue(
            BeatLoopPolicy.evaluate(
                outgoing: outgoing,
                incoming: incoming,
                outgoingTrack: normalInfo,
                incomingTrack: AnalysisFixtures.info(incoming)
            ).eligible
        )
    }

    func testEligibilityRequiresConfidenceNonSpokenAndAtLeastOneBar() {
        XCTAssertTrue(BeatLoopPolicy.eligible(beatConfidenceSufficient: true, spoken: false, completeBars: 4))
        XCTAssertTrue(BeatLoopPolicy.eligible(beatConfidenceSufficient: true, spoken: false, completeBars: 2))
        XCTAssertTrue(BeatLoopPolicy.eligible(beatConfidenceSufficient: true, spoken: false, completeBars: 1))
        XCTAssertFalse(BeatLoopPolicy.eligible(beatConfidenceSufficient: false, spoken: false, completeBars: 4))
        XCTAssertFalse(BeatLoopPolicy.eligible(beatConfidenceSufficient: true, spoken: false, completeBars: 0))
        XCTAssertFalse(BeatLoopPolicy.eligible(beatConfidenceSufficient: true, spoken: false, completeBars: -2))
    }

    // MARK: - Downbeats, tempo drift, and misplaced bar lines

    func testSelectsWholeInstrumentalBarsOnActualDriftingDownbeats() throws {
        // Tempo drifts slightly (+0.02% per beat) across the tail, like a live drummer.
        var beats: [Double] = []
        var time = 140.0
        var beat = 60.0 / 120.0
        while time < 199.5 {
            beats.append(time)
            time += beat
            beat *= 1.0002
        }
        let downbeats = beats.enumerated().compactMap { $0.offset % 4 == 0 ? $0.element : nil }
        var outgoing = instrumentalTrack(id: "drift", bpm: 120, duration: 200)
        outgoing.downbeats = downbeats
        let incoming = instrumentalTrack(id: "in", bpm: 120, duration: 180)

        let evaluation = BeatLoopPolicy.evaluate(outgoing: outgoing, incoming: incoming)
        XCTAssertTrue(evaluation.eligible)
        let outWindow = try XCTUnwrap(evaluation.outgoing)
        XCTAssertTrue(downbeats.contains(outWindow.start), "loop start must land on an actual detected downbeat")
        XCTAssertTrue(downbeats.contains(outWindow.end), "loop end must land on an actual detected downbeat")
        XCTAssertEqual(outWindow.bars, 4)
        let startIndex = try XCTUnwrap(downbeats.firstIndex(of: outWindow.start))
        let endIndex = try XCTUnwrap(downbeats.firstIndex(of: outWindow.end))
        XCTAssertEqual(endIndex - startIndex, 4)
        XCTAssertEqual(outWindow.beatSeconds, (outWindow.end - outWindow.start) / 16.0, accuracy: 1e-12)
    }

    func testRejectsMisplacedDownbeatsAndFallsBackToCleanBars() throws {
        let beat = 0.5
        // Bar lines every 2 s from 140 s, except the 190 s downbeat is shifted 2 beats late (191 s).
        let downbeats = (0..<30).map { index -> Double in
            let nominal = 140.0 + Double(index) * 4.0 * beat
            return abs(nominal - 190.0) < 0.01 ? 191.0 : nominal
        }
        var outgoing = instrumentalTrack(id: "bad-downbeat", bpm: 120, duration: 200)
        outgoing.downbeats = downbeats
        let incoming = instrumentalTrack(id: "in", bpm: 120, duration: 180)

        let evaluation = BeatLoopPolicy.evaluate(outgoing: outgoing, incoming: incoming)
        XCTAssertTrue(evaluation.eligible)
        let outWindow = try XCTUnwrap(evaluation.outgoing)
        XCTAssertFalse(
            (outWindow.start...outWindow.end).contains(191.0),
            "broken intermediate downbeat must not lie inside the selected loop window")
        XCTAssertLessThanOrEqual(outWindow.end, 188.0)
        XCTAssertEqual(outWindow.end - outWindow.start, 4.0 * 4.0 * beat, accuracy: 1e-9)

        // A 4-bar span missing its intermediate downbeats must also be refused.
        var gapped = instrumentalTrack(id: "gapped-downbeat", bpm: 120, duration: 200)
        gapped.downbeats = [180.0, 188.0]
        let gappedEval = BeatLoopPolicy.evaluate(outgoing: gapped, incoming: incoming)
        XCTAssertFalse(gappedEval.eligible)
        XCTAssertTrue(gappedEval.reasons.contains("no-clean-outgoing-bars"))
    }

    func testAcceptsOneBarIncomingLoopStartingAtTimeZero() throws {
        let outgoing = instrumentalTrack(id: "out", bpm: 120, duration: 200)
        // Incoming starts immediately at t = 0.0, sings from 2.2 s onward (so only bar 1 is clean),
        // and its first bar is slightly shorter than nominal (1.92 s, within the 0.125 s tolerance).
        var incoming = instrumentalTrack(
            id: "in-zero",
            bpm: 120,
            duration: 180,
            vocal: { time in time <= 2.0 ? 0.05 : 0.85 }
        )
        incoming.downbeats = [0.0, 1.92, 4.0, 6.0, 8.0]
        // Drop the t = 0.0 sample so the first energy/vocal sample sits slightly past 0 (0.2 s),
        // exercising pre-roll clamping against real non-zero first sample times.
        incoming.energyCurve.removeFirst()
        incoming.vocalActivityMask.removeFirst()

        let evaluation = BeatLoopPolicy.evaluate(outgoing: outgoing, incoming: incoming)
        XCTAssertTrue(evaluation.eligible)
        let inWindow = try XCTUnwrap(evaluation.incoming)
        XCTAssertEqual(inWindow.bars, 1)
        XCTAssertEqual(inWindow.start, 0.0, accuracy: 1e-9)
        XCTAssertEqual(inWindow.end, 1.92, accuracy: 1e-9)
    }

    // MARK: - Tempo folding

    func testFoldsHalfAndDoubleTempoToClosestOctave() {
        let near = BeatLoopPolicy.foldTempo(outgoingBPM: 120, incomingBPM: 134)
        XCTAssertEqual(near.fold, 1.0, accuracy: 1e-9)
        XCTAssertEqual(near.foldedIncomingBPM, 134.0, accuracy: 1e-9)

        // 111 vs 169: 169 / 2 = 84.5 is closer in log ratio than 169.
        let doubleTime = BeatLoopPolicy.foldTempo(outgoingBPM: 111, incomingBPM: 169)
        XCTAssertEqual(doubleTime.fold, 2.0, accuracy: 1e-9)
        XCTAssertEqual(doubleTime.foldedIncomingBPM, 84.5, accuracy: 1e-9)

        // 170 vs 80: 80 / 0.5 = 160 is closer than 80.
        let halfTime = BeatLoopPolicy.foldTempo(outgoingBPM: 170, incomingBPM: 80)
        XCTAssertEqual(halfTime.fold, 0.5, accuracy: 1e-9)
        XCTAssertEqual(halfTime.foldedIncomingBPM, 160.0, accuracy: 1e-9)
    }

    // MARK: - Silent tails, quiet fades, vocals, and weak evidence

    func testSkipsQuietFadeOutTailForGroovingBars() throws {
        let outgoing = instrumentalTrack(
            id: "fadeout",
            bpm: 120,
            duration: 200,
            energy: { $0 >= 184 ? 0.08 : 1.0 }
        )
        let incoming = instrumentalTrack(id: "in", bpm: 120, duration: 180)

        let evaluation = BeatLoopPolicy.evaluate(outgoing: outgoing, incoming: incoming)
        XCTAssertTrue(evaluation.eligible)
        let outWindow = try XCTUnwrap(evaluation.outgoing)
        XCTAssertLessThanOrEqual(outWindow.end, 184.5, "must avoid looping inside the quiet fade-out tail")
    }

    func testRejectsSilentTailWhenNoGroovingBarsExist() {
        let outgoing = instrumentalTrack(id: "silent", bpm: 120, duration: 200, energy: { _ in 0.002 })
        let incoming = instrumentalTrack(id: "in", bpm: 120, duration: 180)

        let evaluation = BeatLoopPolicy.evaluate(outgoing: outgoing, incoming: incoming)
        XCTAssertFalse(evaluation.eligible)
        XCTAssertTrue(evaluation.reasons.contains("no-clean-outgoing-bars"))
    }

    func testPrefersInstrumentalBarsAndFallsBackToOneBarWhenOnlyOneBarIsClean() throws {
        // Outgoing sings everywhere except 180.5...182.5 (exactly 1 bar at 120 BPM).
        let outgoing = instrumentalTrack(
            id: "one-bar",
            bpm: 120,
            duration: 200,
            vocal: { time in (180.0...182.6).contains(time) ? 0.05 : 0.85 }
        )
        let incoming = instrumentalTrack(id: "in", bpm: 120, duration: 180)

        let evaluation = BeatLoopPolicy.evaluate(outgoing: outgoing, incoming: incoming)
        XCTAssertTrue(evaluation.eligible)
        let outWindow = try XCTUnwrap(evaluation.outgoing)
        XCTAssertEqual(outWindow.bars, 1)
        XCTAssertGreaterThanOrEqual(outWindow.start, 180.0)
        XCTAssertLessThanOrEqual(outWindow.end, 183.0)
    }

    func testRejectsWhenVocalsCoverSearchWindowOrMaskIsMissing() {
        let allVocal = instrumentalTrack(id: "vocal", bpm: 120, duration: 200, vocal: { _ in 0.85 })
        let incoming = instrumentalTrack(id: "in", bpm: 120, duration: 180)
        let vocalEval = BeatLoopPolicy.evaluate(outgoing: allVocal, incoming: incoming)
        XCTAssertFalse(vocalEval.eligible)

        // Neutral unmeasured vocal mask (0.5 everywhere) is no evidence of instrumental bars.
        let unmeasured = AnalysisFixtures.track(id: "unmeasured", bpm: 120, duration: 200, vocal: { _ in 0.5 })
        let unmeasuredEval = BeatLoopPolicy.evaluate(outgoing: unmeasured, incoming: incoming)
        XCTAssertFalse(unmeasuredEval.eligible)

        // Empty vocal mask also refuses looping.
        let noMask = AnalysisFixtures.track(id: "nomask", bpm: 120, duration: 200, vocal: nil)
        XCTAssertFalse(BeatLoopPolicy.evaluate(outgoing: noMask, incoming: incoming).eligible)
    }

    func testWeakEvidenceAndVideoOriginRetainExistingCrossfadeBehavior() {
        let weakOut = instrumentalTrack(id: "weak-out", bpm: 120, confidence: 0.35, duration: 200)
        let strongIn = instrumentalTrack(id: "strong-in", bpm: 120, confidence: 0.9, duration: 180)

        let weakEval = BeatLoopPolicy.evaluate(outgoing: weakOut, incoming: strongIn)
        XCTAssertFalse(weakEval.eligible)
        XCTAssertTrue(weakEval.reasons.contains("beat-confidence"))

        let videoEval = BeatLoopPolicy.evaluate(
            outgoing: strongIn, incoming: strongIn, outgoingIsVideo: true, incomingIsVideo: false)
        XCTAssertFalse(videoEval.eligible)
        XCTAssertTrue(videoEval.reasons.contains("video-origin"))

        // Weak confidence still produces the existing TransitionPlanner non-looping plan.
        let plan = TransitionPlanner.plan(
            analysis: weakOut,
            nextAnalysis: strongIn,
            currentTrack: AnalysisFixtures.info(weakOut),
            nextTrack: AnalysisFixtures.info(strongIn),
            currentTime: 100,
            duration: weakOut.duration,
            mode: .smart
        )
        XCTAssertFalse(plan.blocked)
        XCTAssertEqual(plan.transitionStyle, .djBlend)
    }

    func testDeduplicatesOverlappingDownbeatsAndAllowsSubThresholdPercussiveMask() throws {
        var outgoing = instrumentalTrack(
            id: "percussive",
            bpm: 120,
            duration: 48,
            // Sub-threshold percussive energy (0.28) across measured frames; unmeasured neutral 0.5 past 40.5 s.
            vocal: { time in time > 40.5 ? TrackAnalyzer.neutralVocal : 0.28 }
        )
        // Simulate TrackAnalyzer merging overlapping head/tail downbeats ~10 ms apart.
        outgoing.downbeats += outgoing.downbeats.filter { $0 >= 18 && $0 <= 29 }.map { $0 + 0.01 }
        let incoming = instrumentalTrack(id: "in", bpm: 120, duration: 48, vocal: { _ in 0.28 })

        let evaluation = BeatLoopPolicy.evaluate(outgoing: outgoing, incoming: incoming)
        XCTAssertTrue(evaluation.eligible)
        let outWindow = try XCTUnwrap(evaluation.outgoing)
        XCTAssertEqual(outWindow.bars, 4)
        XCTAssertLessThanOrEqual(outWindow.end, 40.6, "must exclude unmeasured neutralVocal (0.5) tail")
        XCTAssertEqual(outWindow.vocalShare, 0, accuracy: 1e-9)
    }

    func testRecordedSoundHelixFixturesRetainExistingCrossfadeBehavior() throws {
        let dir = try SyntheticAudio.temporaryDirectory(for: self)
        let song1URL = try XCTUnwrap(
            Bundle.module.url(forResource: "Fixtures/soundhelix-song-1.analysis", withExtension: "json"))
        let song2URL = try XCTUnwrap(
            Bundle.module.url(forResource: "Fixtures/soundhelix-song-2.analysis", withExtension: "json"))
        try FileManager.default.copyItem(
            at: song1URL, to: dir.appendingPathComponent(AutomixAnalysisStore.fileName(for: "sh1")))
        try FileManager.default.copyItem(
            at: song2URL, to: dir.appendingPathComponent(AutomixAnalysisStore.fileName(for: "sh2")))
        let store = AutomixAnalysisStore(directory: dir)
        let song1 = try XCTUnwrap(store.load("sh1"))
        let song2 = try XCTUnwrap(store.load("sh2"))

        // SoundHelix Song 1 has no tail downbeats, so beat-looping is refused while ordinary DJ blend holds.
        let evaluation = BeatLoopPolicy.evaluate(outgoing: song1, incoming: song2)
        XCTAssertFalse(evaluation.eligible)
        XCTAssertTrue(evaluation.reasons.contains("no-clean-outgoing-bars"))

        let plan = TransitionPlanner.plan(
            analysis: song1,
            nextAnalysis: song2,
            currentTrack: AnalysisFixtures.info(song1),
            nextTrack: AnalysisFixtures.info(song2),
            currentTime: 100,
            duration: song1.duration,
            mode: .smart
        )
        XCTAssertFalse(plan.blocked)
        XCTAssertEqual(plan.transitionStyle, .djBlend)
    }

    // MARK: - Helpers

    private func instrumentalTrack(
        id: String,
        bpm: Double,
        confidence: Double = 0.9,
        duration: Double,
        energy: ((Double) -> Double)? = nil,
        vocal: ((Double) -> Double)? = nil
    ) -> TrackAnalysis {
        let beat = 60.0 / bpm
        var downbeats: [Double] = []
        var time = 0.5
        while time < duration {
            downbeats.append(time)
            time += beat * 4.0
        }
        // Dense 0.2 s energy + vocal grid so 1-bar windows (2 s at 120 BPM) have plenty of samples.
        let step = 0.2
        let count = Int((duration / step).rounded()) + 1
        let times = (0..<count).map { Double($0) * step }
        let energyCurve = times.map { sampleTime in
            EnergySample(time: sampleTime, energy: energy?(sampleTime) ?? (sampleTime < duration - 0.5 ? 1.0 : 0.0))
        }
        let vocalMask = times.map { sampleTime in vocal?(sampleTime) ?? 0.05 }
        return TrackAnalysis(
            status: TrackAnalysis.statusReady,
            trackId: id,
            duration: duration,
            bpm: bpm,
            beatInterval: beat,
            beatConfidence: confidence,
            downbeats: downbeats,
            phraseBoundaries: downbeats.enumerated().compactMap { $0.offset % 8 == 0 ? $0.element : nil },
            firstBeat: 0.5,
            key: "A minor",
            keyConfidence: 0.7,
            audibleStartTime: 0.5,
            pickupTime: 0.5,
            introEndTime: 0.5 + beat * 32.0,
            contentEndTime: duration - 0.5,
            outroStartTime: duration - beat * 32.0,
            mixInTime: 0.5 + beat * 32.0,
            mixOutTime: duration - 0.5,
            mixInCandidates: [
                MixCandidate(time: 0.5, score: 0.8, type: "pickup"),
                MixCandidate(time: 0.5 + beat * 32.0, score: 0.9, type: "intro_drop")
            ],
            mixOutCandidates: [
                MixCandidate(time: duration - 0.5, score: 0.75, type: "content_end")
            ],
            energyCurve: energyCurve,
            vocalActivityMask: vocalMask,
            vocalProbability: 0.1
        )
    }
}
