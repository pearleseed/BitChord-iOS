import XCTest

@testable import Lyrics

/// Word-level timing in every format that carries it, the instrumental breaks between
/// lines, and the arithmetic of the sweep (ported from Android's `WordSyncTest`).
final class WordSyncTests: XCTestCase {

    // MARK: Apple TTML, as BetterLyrics serves it

    /// Trimmed from a live lyrics-api.boidu.dev response.
    private let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" itunes:timing="Word" xml:lang="en">
          <body dur="3:21.570">
            <div begin="27.395" end="32.529" itunes:songPart="Verse">
              <p begin="27.395" end="28.960" itunes:key="L1" ttm:agent="v1">
                <span begin="27.395" end="27.549">Paint</span> <span begin="27.549" end="27.740">frame</span>\
         <span begin="27.740" end="28.077">clever</span> <span begin="28.077" end="28.960">paper</span>
              </p>
              <p begin="30.189" end="32.529" itunes:key="L2" ttm:agent="v1">
                <span begin="30.189" end="30.396">shake</span> <span begin="31.839" end="31.996">q</span><span\
         begin="31.996" end="32.529">uiet</span>
              </p>
            </div>
          </body>
        </tt>
        """

    /// Two named voices trading lines, as Apple writes a duet.
    let duet = """
        <tt xmlns="http://www.w3.org/ns/ttml">
          <head><metadata>
            <ttm:agent type="person" xml:id="v1"/>
            <ttm:agent type="person" xml:id="v2"/>
            <ttm:agent type="group" xml:id="v1000"/>
          </metadata></head>
          <body><div>
            <p begin="1.0" end="2.0" ttm:agent="v1">mine</p>
            <p begin="2.0" end="3.0" ttm:agent="v2">yours</p>
            <p begin="3.0" end="4.0" ttm:agent="v2">still yours</p>
            <p begin="4.0" end="5.0" ttm:agent="v1">mine again</p>
            <p begin="5.0" end="6.0" ttm:agent="v1000">both of us</p>
          </div></body>
        </tt>
        """

    // MARK: The sweep's own arithmetic

    let line = LyricLine(
        timeMs: 1_000,
        text: "one two",
        words: [
            LyricWord(startMs: 1_000, endMs: 1_500, text: "one"), LyricWord(startMs: 2_000, endMs: 2_400, text: "two")
        ]
    )

}

extension WordSyncTests {

    func testRevealAllocatesEqualSingingTimeToEachVisibleCharacter() {
        let text = "a\u{0323}👩🏽‍🎤م"
        let line = LyricLine(timeMs: 100, text: text, words: [.init(startMs: 100, endMs: 400, text: text)])
        XCTAssertEqual(line.revealedChars(200), Float("a\u{0323}".utf16.count), accuracy: 0.001)
        XCTAssertEqual(line.revealedChars(300), Float("a\u{0323}👩🏽‍🎤".utf16.count), accuracy: 0.001)
        XCTAssertEqual(line.revealedChars(400), Float(text.utf16.count), accuracy: 0.001)
    }

    func testWholeWordModeLightsEachWordAtItsOwnStartAndRewinds() {
        XCTAssertEqual(line.revealedChars(999, letterByLetter: false), 0)
        XCTAssertEqual(line.revealedChars(1_000, letterByLetter: false), 3)
        XCTAssertEqual(line.revealedChars(1_999, letterByLetter: false), 3)
        XCTAssertEqual(line.revealedChars(2_000, letterByLetter: false), 7)
        XCTAssertEqual(line.revealedChars(1_300, letterByLetter: false), 3)
    }

    func testTTMLUsesSyllableTimestampsForRevealAndKeepsWholeWordMode() throws {
        let parsed = TTMLLyrics.parse(
            """
            <tt><body><div><p begin="1" end="2">
            <span begin="1" end="1.25">e</span><span begin="1.5" end="2">nough</span>
            </p></div></body></tt>
            """)
        let line = try XCTUnwrap(parsed.first)
        XCTAssertEqual(line.words.map(\.text), ["enough"])
        XCTAssertEqual(line.revealedChars(1_375), 1)
        XCTAssertEqual(line.revealedChars(1_750), 3.5, accuracy: 0.001)
        XCTAssertEqual(line.revealedChars(1_000, letterByLetter: false), 6)
        let restored = try JSONDecoder().decode(LyricLine.self, from: JSONEncoder().encode(line))
        XCTAssertEqual(restored.revealedChars(1_375), 1)
    }

    func testTranslatedRevealKeepsItsSourceTimingInEachMode() {
        let translated = LyricLine(timeMs: 1_000, text: "một hai", timingSource: line)
        XCTAssertEqual(translated.revealedChars(1_250), 1.5, accuracy: 0.001)
        XCTAssertEqual(translated.revealedChars(1_250, letterByLetter: false), 3)
        XCTAssertEqual(translated.revealedChars(2_000, letterByLetter: false), 7)
    }

    func testReadsWordTimingsOutOfAppleTTML() {
        let lines = TTMLLyrics.parse(ttml).sung
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].text, "Paint frame clever paper")
        XCTAssertEqual(lines[0].timeMs, 27_395)
        XCTAssertTrue(lines[0].isWordSynced)
        XCTAssertEqual(lines[0].words.map(\.text), ["Paint", "frame", "clever", "paper"])
        XCTAssertEqual(lines[0].words[0].endMs, 27_549)
        XCTAssertEqual(lines[0].endMs, 28_960)
    }

    func testMergesAdjacentSpansWithNoSpaceBetweenThemIntoOneWord() {
        // "e" + "nough" are separate spans; split, they would render "e nough".
        let line = TTMLLyrics.parse(ttml).sung[1]
        XCTAssertEqual(line.text, "shake quiet")
        XCTAssertEqual(line.words.map(\.text), ["shake", "quiet"])
        XCTAssertEqual(line.words[1].startMs, 31_839)
        XCTAssertEqual(line.words[1].endMs, 32_529)
    }

    /// A span holding only a space is the gap between two words, the same as a text node.
    func testATimedSpanOfOnlyWhitespaceSeparatesTheWordsAroundIt() throws {
        let line = try XCTUnwrap(
            TTMLLyrics.parse(
                """
                <tt><body><div>
                  <p begin="27.395" end="27.9"><span begin="27.395" end="27.549">I</span><span begin="27.549"\
                 end="27.600"> </span><span begin="27.600" end="27.9">been</span></p>
                </div></body></tt>
                """
            ).sung.first)
        XCTAssertEqual(line.text, "I been")
        XCTAssertEqual(line.words.map(\.text), ["I", "been"])
        XCTAssertEqual(line.words[1].startMs, 27_600)
    }

    func testSkipsTranslationsAndHangsBackgroundVocalsUnderTheLead() throws {
        let lines = TTMLLyrics.parse(
            """
            <tt><body><div>
              <p begin="1.0" end="2.0">
                <span begin="1.0" end="2.0">hello</span>
                <span ttm:role="x-bg" begin="1.5" end="2.4"><span begin="1.5" end="2.4">(ooh)</span></span>
                <span ttm:role="x-translation" xml:lang="es" begin="1.0" end="2.0">hola</span>
              </p>
            </div></body></tt>
            """
        ).sung
        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(line.text, "hello")
        XCTAssertEqual(line.background?.text, "(ooh)")
        // Its own stamp, not the lead's — it starts partway through the line.
        XCTAssertEqual(line.background?.timeMs, 1_500)
        XCTAssertEqual(line.background?.isWordSynced, true)
        // And the line is not over until the answer is.
        XCTAssertEqual(line.endMs, 2_400)
    }

    /// A backing span written as a single timed leaf, with no syllables in it.
    func testReadsABackgroundVocalThatIsOneTimedSpan() throws {
        let line = try XCTUnwrap(
            TTMLLyrics.parse(
                """
                <tt><body><div>
                  <p begin="1.0" end="2.0">
                    <span begin="1.0" end="2.0">hello</span>
                    <span ttm:role="x-bg" begin="1.5" end="2.0">(ooh)</span>
                  </p>
                </div></body></tt>
                """
            ).sung.first)
        XCTAssertEqual(line.text, "hello")
        XCTAssertEqual(line.background?.text, "(ooh)")
    }

    func testFallsBackToPlainTextForLineSyncedTTML() throws {
        let lines = TTMLLyrics.parse(#"<tt><body><div><p begin="00:12.50">just a line</p></div></body></tt>"#).sung
        let line = try XCTUnwrap(lines.first)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(line.text, "just a line")
        XCTAssertEqual(line.timeMs, 12_500)
        XCTAssertTrue(line.words.isEmpty)
    }

    func testLaysADuetOutOnAlternatingSides() {
        XCTAssertEqual(
            TTMLLyrics.parse(duet).sung.map(\.alignment),
            // The same voice twice running stays where it was: the side changes when the
            // singer does. Sung by everyone, the last belongs to neither side.
            [.start, .end, .end, .start, .start]
        )
    }

    func testASongWithOneVoiceIsAllOnOneSide() {
        XCTAssertEqual(TTMLLyrics.parse(ttml).sung.map(\.alignment), [.start, .start])
    }

    func testASongThatWouldLandEntirelyOnTheRightIsFlippedBack() {
        // One voice, declared `other` — the side the walk starts away from.
        let sides = TTMLLyrics.parse(
            """
            <tt><head><metadata><ttm:agent type="other" xml:id="v2"/></metadata></head>
            <body><div>
              <p begin="1.0" end="2.0" ttm:agent="v2">one</p>
              <p begin="2.0" end="3.0" ttm:agent="v2">two</p>
            </div></body></tt>
            """
        ).sung.map(\.alignment)
        XCTAssertEqual(sides, [.start, .start])
    }

    func testParsesEveryTTMLClockShape() {
        XCTAssertEqual(TTMLLyrics.time("27.395"), 27_395)
        XCTAssertEqual(TTMLLyrics.time("1:05.20"), 65_200)
        XCTAssertEqual(TTMLLyrics.time("1:02:03.4"), 3_723_400)
        XCTAssertEqual(TTMLLyrics.time("1.5s"), 1_500)
        XCTAssertEqual(TTMLLyrics.time("250ms"), 250)
        XCTAssertNil(TTMLLyrics.time(""))
        XCTAssertNil(TTMLLyrics.time(nil))
    }

    func testBadXMLYieldsNothingRatherThanThrowing() {
        XCTAssertEqual(TTMLLyrics.parse("<tt><body><p begin="), [])
    }

    func testAnXMLEntityInsideASpanStaysInItsWord() {
        let line = TTMLLyrics.parse(
            #"""
            <tt><body><p begin="1" end="2"><span begin="1" end="1.5">rock&amp;</span><span\#
             begin="1.5" end="2">roll</span></p></body></tt>
            """#
        ).sung
        XCTAssertEqual(line.first?.words.map(\.text), ["rock&roll"])
    }

    /// The real document BiniLyrics served for "Get Lucky" (radio edit): Apple's word timing
    /// with a second voice and backing vocals.
    func testParsesARealAppleDocument() throws {
        let lines = TTMLLyrics.parse(try Fixture.text("binilyrics-USQX91300809.ttml"))
        let sung = lines.sung
        XCTAssertGreaterThan(sung.count, 40)
        XCTAssertTrue(sung.allSatisfy(\.isWordSynced))
        XCTAssertEqual(sung.first?.text, "Tile press soft fast press hang, shadow")
        XCTAssertEqual(sung.first?.timeMs, 14_865)
        // The intro before the first word is an instrumental break.
        XCTAssertTrue(lines[0].isGap)
        // Sorted, and every word inside its own line's run.
        XCTAssertEqual(sung.map(\.timeMs), sung.map(\.timeMs).sorted())
        XCTAssertTrue(sung.contains { $0.background != nil })
        // Two declared voices, so some lines sit on the other side.
        XCTAssertTrue(sung.contains { $0.alignment == .end })
    }

    // MARK: Enhanced LRC, as SimpMusic serves rich sync

    func testReadsWordTimingsOutOfEnhancedLRC() {
        let lines = EnhancedLRC.parse(
            """
            [00:27.39]<00:27.39>Paint <00:27.54>frame <00:27.74>clever <00:28.07>paper
            [00:30.18]<00:30.18>pillow <00:30.39>shop <00:30.64>drum
            """
        ).sung
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].text, "Paint frame clever paper")
        XCTAssertEqual(lines[0].words.map(\.text), ["Paint", "frame", "clever", "paper"])
        // Only starts are written down, so a word ends where the next begins...
        XCTAssertEqual(lines[0].words[0].endMs, 27_540)
        // ...and the last word of a line ends where the next line starts.
        XCTAssertEqual(lines[0].words.last?.endMs, 30_180)
    }

    func testPlainLRCIsLeftForTheLineSyncedParser() {
        XCTAssertEqual(EnhancedLRC.parse("[00:12.00] no word stamps here\n[00:15.00] none here either"), [])
    }

    func testDecodesTheHTMLEntitiesSimpMusicEscapes() {
        XCTAssertEqual(
            EnhancedLRC.parse("[00:01.00]<00:01.00>don&#x27;t <00:01.50>stop").sung.first?.text, "don't stop")
    }

    func testDoesNotDoubleDecodeAnEscapedAmpersand() {
        XCTAssertEqual(EnhancedLRC.decodeEntities("&amp;#x27;"), "&#x27;")
    }
}
