import XCTest

@testable import Lyrics

extension WordSyncTests {

    // MARK: LyricsPlus / YouLy+ syllables

    func singer(_ id: String) -> LyricsJSON {
        var object = LyricsJSONObject()
        object["singer"] = .string(id)
        return .object(object)
    }

    /// The same duet the TTML tests cover, as LyricsPlus states it.
    func testLaysOutALyricsPlusDuetFromTheVoicesItNames() {
        let sides = LyricsPlusProvider.parse(
            .init(
                lines: [
                    .init(time: 1_000, duration: 1_000, text: "mine", element: singer("v1")),
                    .init(time: 2_000, duration: 1_000, text: "yours", element: singer("v2")),
                    .init(time: 3_000, duration: 1_000, text: "still yours", element: singer("v2")),
                    .init(time: 4_000, duration: 1_000, text: "mine again", element: singer("v1")),
                    .init(time: 5_000, duration: 1_000, text: "both", element: singer("v1000"))
                ],
                agents: [("v1", "person", nil), ("v2", "person", nil), ("v1000", "group", nil)]
            )
        ).sung.map(\.alignment)
        XCTAssertEqual(sides, [.start, .end, .end, .start, .start])
    }

    func testAVoiceNamedByAliasIsMatchedToItsDeclaration() {
        let sides = LyricsPlusProvider.parse(
            .init(
                lines: [
                    .init(time: 1_000, duration: 500, text: "solo", element: singer("v2")),
                    .init(time: 2_000, duration: 500, text: "everyone", element: singer("v1"))
                ],
                // Declared under one key, referred to by another.
                agents: [("agent1", "group", "v1")]
            )
        ).sung.map(\.alignment)
        // A group line stays left beside the lead. Without the alias v1 would read as a
        // second person answering, and sit on the right.
        XCTAssertEqual(sides, [.start, .start])
    }

    func testTheOlderTagListStillMarksTheAnsweringSide() {
        let sides = LyricsPlusProvider.parse(
            .init(lines: [
                .init(time: 1_000, duration: 500, text: "mine"),
                .init(time: 2_000, duration: 500, text: "yours", element: .array([.string("opposite")]))
            ])
        ).sung.map(\.alignment)
        XCTAssertEqual(sides, [.start, .end])
    }

    func testAPayloadThatSaysNothingAboutVoicesStaysOnOneSide() {
        let sides = LyricsPlusProvider.parse(
            .init(lines: [
                .init(time: 1_000, duration: 500, text: "one"),
                .init(time: 2_000, duration: 500, text: "two")
            ])
        ).sung.map(\.alignment)
        XCTAssertEqual(sides, [.start, .start])
    }

    func testMergesLyricsPlusSyllablesOnTheirTrailingSpace() throws {
        let lines = LyricsPlusProvider.parse(
            .init(
                type: "Word",
                lines: [
                    .init(
                        time: 30_189, duration: 2_340, text: "long enough",
                        syllabus: [
                            .init(time: 30_189, duration: 341, text: "long "),
                            .init(time: 31_839, duration: 157, text: "e"),
                            .init(time: 31_996, duration: 533, text: "nough")
                        ])
                ])
        ).sung
        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(line.text, "long enough")
        XCTAssertEqual(line.words.map(\.text), ["long", "enough"])
        XCTAssertEqual(line.words[0].startMs, 30_189)
        XCTAssertEqual(line.words[1].endMs, 32_529)
    }

    // MARK: Instrumental breaks

    private func lineSyncedPlus(_ rows: [(Int, Int?, String)]) -> [LyricLine] {
        LyricsPlusProvider.parse(
            .init(type: "Line", lines: rows.map { .init(time: $0.0, duration: $0.1, text: $0.2, syllabus: []) }))
    }

    /// "Qayde Se", as LyricsPlus actually serves it: `type: Line`, empty syllabus, and each
    /// line's duration running right up to the next stamp. Ten seconds between stamps is one
    /// line sung over ten seconds, not a ten-second break.
    func testASlowlySungLineSyncedSongGetsNoBreakBetweenItsLines() {
        let lines = lineSyncedPlus([
            (19_740, 10_020, "दिल जला के मुस्कुराने की जो आदत हुई है मुझे"),
            (29_760, 9_910, "लग रहा है, क़ायदे से अब मोहब्बत हुई है मुझे"),
            (39_670, 10_000, "मेरी तुम्हीं से है जवाब-दारी")
        ])
        // Only the 19.7s run-up before the first word.
        XCTAssertEqual(lines.filter(\.isGap).count, 1)
        XCTAssertTrue(lines[0].isGap)
        XCTAssertEqual(lines.sung.count, 3)
    }

    /// A break stamped at the same millisecond as a line shadows it forever, because the
    /// cursor takes the *last* line whose stamp has passed.
    func testNoBreakEverSharesAStampWithTheLineItFollows() {
        let lines = lineSyncedPlus([(19_740, 10_020, "one"), (29_760, 9_910, "two"), (39_670, 10_000, "three")])
        let sungStamps = Set(lines.sung.map(\.timeMs))
        XCTAssertEqual(lines.filter { $0.isGap && $0.timeMs > 0 }, [], "these lines run right up to the next stamp")
        XCTAssertEqual(lines.filter { $0.isGap && sungStamps.contains($0.timeMs) }, [])

        // And where a break is real it is stamped when the singing stopped, not on a line.
        let withBreaks = lineSyncedPlus([(1_000, 2_000, "one"), (30_000, 2_000, "two"), (60_000, 2_000, "three")])
        let breaks = withBreaks.filter { $0.isGap && $0.timeMs > 0 }
        XCTAssertEqual(breaks.map(\.timeMs), [3_000, 32_000])
        let stamps = Set(withBreaks.sung.map(\.timeMs))
        XCTAssertEqual(breaks.filter { stamps.contains($0.timeMs) }, [])
    }

    /// With no duration to go on, the distance to the next stamp proves nothing.
    func testALineSyncedSourceWithNoDurationsGetsNoSynthesisedBreaks() {
        XCTAssertEqual(lineSyncedPlus([(1_000, nil, "one"), (20_000, nil, "two")]).filter(\.isGap).count, 0)
    }

    /// A stated end well short of the next line is a real break, and is drawn.
    func testAStatedLineEndShortOfTheNextStampIsMarkedAsABreak() throws {
        let lines = lineSyncedPlus([(1_000, 2_000, "before the solo"), (30_000, 2_000, "after the solo")])
        let gap = try XCTUnwrap(lines.first { $0.isGap && $0.timeMs > 0 })
        // The note lands when the singing stopped, not when the next line was due.
        XCTAssertEqual(gap.timeMs, 3_000)
    }

    /// Same for line-synced TTML, where the end lives on the `<p>`.
    func testLineSyncedTTMLTakesItsBreakFromTheParagraphEnd() {
        let lines = TTMLLyrics.parse(
            """
            <tt><body><div>
              <p begin="1.0" end="3.0">before the solo</p>
              <p begin="30.0" end="32.0">after the solo</p>
            </div></body></tt>
            """)
        XCTAssertEqual(lines.sung.count, 2)
        XCTAssertEqual(lines.first { $0.isGap && $0.timeMs > 0 }?.timeMs, 3_000)
    }

    func testRevealRunsAcrossAWordOverThatWordsOwnSpan() {
        XCTAssertEqual(line.revealedChars(500), 0, accuracy: 0.01)
        XCTAssertEqual(line.revealedChars(1_000), 0, accuracy: 0.01)
        // Halfway through "one".
        XCTAssertEqual(line.revealedChars(1_250), 1.5, accuracy: 0.01)
        XCTAssertEqual(line.revealedChars(1_500), 3, accuracy: 0.01)
    }

    func testThePauseBetweenWordsFillsTheSpaceBetweenThem() {
        // 1500..2000 is silence; the space fills across it rather than the highlight sitting
        // still on the end of "one".
        XCTAssertEqual(line.revealedChars(1_750), 3.5, accuracy: 0.01)
        XCTAssertEqual(line.revealedChars(2_000), 4, accuracy: 0.01)
    }

    func testRevealCoversTheWholeLineOnceTheLastWordIsDone() {
        XCTAssertEqual(line.revealedChars(2_400), 7, accuracy: 0.01)
        XCTAssertEqual(line.revealedChars(99_000), 7, accuracy: 0.01)
    }

    func testARepeatedWordLinesUpWithItsOwnOccurrence() {
        let repeated = LyricLine(
            timeMs: 0, text: "go go go",
            words: [
                LyricWord(startMs: 0, endMs: 100, text: "go"),
                LyricWord(startMs: 1_000, endMs: 1_100, text: "go"),
                LyricWord(startMs: 2_000, endMs: 2_100, text: "go")
            ])
        // Start of the third "go" is character 6, not character 0.
        XCTAssertEqual(repeated.revealedChars(2_000), 6, accuracy: 0.01)
        XCTAssertEqual(repeated.wordSpans, [0..<2, 3..<5, 6..<8])
    }

    func testOffsetsAreUTF16SoTheyMatchTextKitRanges() {
        let emoji = LyricLine(
            timeMs: 0, text: "🎵 la",
            words: [
                LyricWord(startMs: 0, endMs: 100, text: "🎵"),
                LyricWord(startMs: 100, endMs: 200, text: "la")
            ])
        XCTAssertEqual(emoji.wordSpans, [0..<2, 3..<5])
        XCTAssertEqual(emoji.revealedChars(200), 5, accuracy: 0.01)
    }

    func testTheLiftRisesAndSettlesAroundEachWord() {
        XCTAssertEqual(line.wordLift(0, 1_000), 0, accuracy: 0.001)
        XCTAssertGreaterThan(line.wordLift(0, 1_300), 0)
        // Past its own end by the whole rise, it has settled.
        XCTAssertEqual(line.wordLift(0, 2_300), 0, accuracy: 0.001)
        XCTAssertEqual(line.wordFall(0, 1_400), 1, accuracy: 0.001)
        XCTAssertEqual(line.wordLift(9, 1_300), 0)
        XCTAssertFalse(line.isLifted(1_000))
        XCTAssertTrue(line.isLifted(1_200))
        XCTAssertFalse(line.isLifted(3_200))
    }
}

extension WordSyncTests {

    // MARK: Words held long enough to animate letter by letter

    private func held(_ text: String, _ heldMs: Int) -> LyricLine {
        LyricLine(timeMs: 0, text: text, words: [LyricWord(startMs: 0, endMs: heldMs, text: text)])
    }

    func testANoteCarriedEarnsTheLetterByLetterTreatmentAndPatterDoesNot() {
        XCTAssertEqual(held("hold", 1_500).growingWords.count, 1)
        XCTAssertTrue(held("hold", 300).growingWords.isEmpty)
    }

    func testHowLongAWordMustBeHeldDependsOnHowLongItIs() {
        // Two letters over a second and a half is unmistakably a held note; the same second
        // and a half spread over seven letters is ordinary singing.
        XCTAssertFalse(held("ah", 1_500).growingWords.isEmpty)
        XCTAssertTrue(held("holding", 900).growingWords.isEmpty)
        XCTAssertFalse(held("holding", 1_500).growingWords.isEmpty)
        // Past seven letters there is no wave left to run, however long it goes.
        XCTAssertTrue(held("standing", 4_000).growingWords.isEmpty)
    }

    func testWordsThatDoNotComeApartIntoLettersAreLeftAlone() {
        XCTAssertTrue(held("一二三", 2_000).growingWords.isEmpty)
        XCTAssertTrue(held("re-do", 2_000).growingWords.isEmpty)
        XCTAssertTrue(held("שלום", 2_000).growingWords.isEmpty)
    }

    func testTheSwellTravelsAlongTheWordRatherThanPulsingAtOnce() throws {
        let word = try XCTUnwrap(held("golden", 2_000).growingWords.first)
        // Early on, the first letter is well up and the last has not started.
        XCTAssertGreaterThan(word.sample(0, 500).scale, word.sample(5, 500).scale)
        XCTAssertEqual(word.sample(5, 500).scale, 1, accuracy: 0.001)
        // Later the order reverses: the front is settling while the tail is still coming up.
        XCTAssertGreaterThan(word.sample(5, 2_600).scale, word.sample(0, 2_600).scale)
    }

    func testEveryLetterComesToRestAtTheLiftAnOrdinarySungWordCarries() throws {
        let word = try XCTUnwrap(held("golden", 2_000).growingWords.first)
        let settled = word.sample(0, word.restsAtMs)
        XCTAssertEqual(settled.scale, 1, accuracy: 0.001)
        XCTAssertEqual(settled.shift, 0, accuracy: 0.001)
        XCTAssertEqual(settled.rise, 1, accuracy: 0.001)
        XCTAssertEqual(settled.bloom, 0, accuracy: 0.001)
    }

    func testTheBloomPeaksPartwayUpAndIsGoneBeforeTheLetterSettles() throws {
        let word = try XCTUnwrap(held("golden", 2_000).growingWords.first)
        XCTAssertEqual(word.sample(0, 0).bloom, 0, accuracy: 0.001)
        XCTAssertGreaterThan(word.sample(0, 800).bloom, 0.3)
        XCTAssertEqual(word.sample(0, 2_400).bloom, 0, accuracy: 0.001)
    }

    func testHeldAccentedCharacterGlowsAsOneClusterAndFadesAfterRelease() throws {
        let word = try XCTUnwrap(held("a\u{0323}", 2_000).growingWords.first)
        XCTAssertEqual(word.letterCount, 1)
        XCTAssertEqual(word.releaseBloom(at: 1_880), 0)
        XCTAssertGreaterThan(word.releaseBloom(at: 2_000), word.releaseBloom(at: 2_250))
        XCTAssertGreaterThan(word.releaseBloom(at: 2_250), 0)
        XCTAssertEqual(word.releaseBloom(at: 2_560), 0)
    }

    func testLettersLeanAwayFromTheMiddleOfTheWordAsItSwells() throws {
        let word = try XCTUnwrap(held("golden", 2_000).growingWords.first)
        XCTAssertLessThan(word.sample(0, 800).shift, 0)
        XCTAssertGreaterThan(word.sample(5, 2_300).shift, 0)
    }

    func testALineOfOrdinarySyllablesHasNothingToAnimate() {
        let patter = LyricLine(
            timeMs: 0, text: "one two three",
            words: [
                LyricWord(startMs: 0, endMs: 200, text: "one"),
                LyricWord(startMs: 200, endMs: 400, text: "two"),
                LyricWord(startMs: 400, endMs: 700, text: "three")
            ])
        XCTAssertTrue(patter.growingWords.isEmpty)
        XCTAssertFalse(patter.isGrowing(300))
    }

    func testALineWithNoWordTimingsHasNothingToAnimate() {
        XCTAssertTrue(LyricLine(timeMs: 0, text: "no timings here").growingWords.isEmpty)
        XCTAssertFalse(LyricLine(timeMs: 0, text: "no timings here").isGrowing(500))
    }

    func testALineWithNoWordTimingsRevealsWhole() {
        let plain = LyricLine(timeMs: 1_000, text: "no timings here")
        XCTAssertEqual(plain.revealedChars(999), 0, accuracy: 0.01)
        XCTAssertEqual(plain.revealedChars(1_000), 15, accuracy: 0.01)
    }

    func testChangingAWordRecomputesTheCachedSpans() {
        var copy = line
        XCTAssertEqual(copy.wordSpans, [0..<3, 4..<7])
        copy.text = "xx one two"
        XCTAssertEqual(copy.wordSpans, [3..<6, 7..<10])
        // The original is untouched by its copy's edit.
        XCTAssertEqual(line.wordSpans, [0..<3, 4..<7])
    }

    func testALineSurvivesACodableRoundTrip() throws {
        var original = line
        original.background = LyricLine(timeMs: 1_200, text: "(echo)", sungUntilMs: 2_000)
        original.alignment = .end
        let decoded = try JSONDecoder().decode(LyricLine.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
    }
}
