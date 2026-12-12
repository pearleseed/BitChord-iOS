import BitChordCore
import Lyrics
import SwiftUI
import XCTest

@testable import BitChord

extension SyncedLyricsPanelTests {

    // MARK: The sweep's edge

    func testWholeWordHighlightWithReducedMotionOnlyRedrawsAtWordBoundaries() throws {
        let view = hostedLineView()
        let line = LyricLine(
            timeMs: 1_000, text: "chào bạn",
            words: [
                LyricWord(startMs: 1_000, endMs: 1_500, text: "chào"),
                LyricWord(startMs: 1_800, endMs: 2_400, text: "bạn")
            ])
        let clock = LyricFrameClock(positionMs: 1_000)
        view.configure(
            line: line, style: LyricVoiceStyle(typeface: .synced, letterByLetter: false, rises: false),
            rightToLeftLayout: false, dimAlpha: 0.45, glowAlpha: 0, clock: clock, animated: false)
        view.layoutIfNeeded()
        let lit = try XCTUnwrap(view.layer.sublayers?[2])
        lit.displayIfNeeded()

        clock.report(positionMs: 1_200, isPlaying: false)
        XCTAssertFalse(lit.needsDisplay())
        clock.report(positionMs: 1_800, isPlaying: false)
        XCTAssertTrue(lit.needsDisplay())
        lit.displayIfNeeded()
        clock.report(positionMs: 1_000, isPlaying: false)
        XCTAssertTrue(lit.needsDisplay())
    }

    func testTextKitReusesOfferedAndHuggedLayoutsAndSweepsUnicodeClusters() {
        let view = LyricLineUIView()
        let text = "a\u{0323}👩🏽‍🎤m"
        let style = LyricVoiceStyle(typeface: .strip, maxLines: 1, hugs: true)
        view.configure(
            line: LyricLine(timeMs: 0, text: text), style: style, rightToLeftLayout: false,
            dimAlpha: 1, glowAlpha: 0, clock: nil, animated: false)
        let offered = view.textLayout(forWidth: 340)
        let huggedWidth = view.fittingSize(forWidth: 340).width
        let hugged = view.textLayout(forWidth: huggedWidth)
        XCTAssertNotIdentical(offered, hugged)
        XCTAssertIdentical(offered, view.textLayout(forWidth: 340))
        XCTAssertIdentical(hugged, view.textLayout(forWidth: huggedWidth))
        let firstEnd = Float("a\u{0323}".utf16.count)
        let emojiEnd = Float("a\u{0323}👩🏽‍🎤".utf16.count)
        let from = offered.sweepEdge(revealed: firstEnd, row: 0)
        let end = offered.sweepEdge(revealed: emojiEnd, row: 0)
        XCTAssertGreaterThan(end, from)
        XCTAssertEqual(offered.sweepEdge(revealed: (firstEnd + emojiEnd) / 2, row: 0), (from + end) / 2, accuracy: 0.01)
    }

    func testRTLWordSweepMovesLeftAndKeepsJoinedGlyphsTogether() {
        let layout = LyricTextLayout(text: "مرحبا بالعالم", typeface: .synced, width: 340, rightToLeftLayout: true)
        XCTAssertTrue(layout.rightToLeftText)
        XCTAssertFalse(layout.canMoveCharactersIndependently(0..<5))
        XCTAssertGreaterThan(layout.sweepEdge(revealed: 1, row: 0), layout.sweepEdge(revealed: 5, row: 0))
    }

    func testBackingVoiceFadesOnItsOwnTiming() {
        let backing = LyricLine(timeMs: 1_650, text: "ah", sungUntilMs: 2_450)
        XCTAssertEqual(LyricRowStyle.backingOpacity(line: backing, positionMs: 1_000), 0.46, accuracy: 0.001)
        XCTAssertGreaterThan(LyricRowStyle.backingOpacity(line: backing, positionMs: 1_650), 0.46)
        XCTAssertEqual(LyricRowStyle.backingOpacity(line: backing, positionMs: 2_320), 1)
        XCTAssertLessThan(LyricRowStyle.backingOpacity(line: backing, positionMs: 2_600), 1)
        XCTAssertEqual(LyricRowStyle.backingOpacity(line: backing, positionMs: 2_900), 0.46, accuracy: 0.001)
        XCTAssertEqual(LyricRowStyle.backingOpacity(line: LyricLine(timeMs: 0, text: "plain"), positionMs: 0), 1)
    }

    /// No line shows through the letter being sung. The soft edge's erase stopped
    /// exactly at the edge, where the lit copy's clip stops too, so the pixel the edge cuts kept
    /// part of the lit copy and shone as a thin bright line inside the dimmer letter. Across a held
    /// word, at many sub-pixel phases of the edge, how lit the letters are only ever falls through
    /// the soft edge, never rises again.
    func testNoLineShowsThroughTheLetterBeingSung() throws {
        // The second "on" is held from 16.35 s to 18.75 s.
        let line = try XCTUnwrap(lines.first { $0.text == "Hold on, hold on to me" })
        let (view, clock) = sweepView()
        var seams: [String] = []
        var checked = 0
        // Fully lit pixels actually read, so a lit copy that drew nothing can't pass.
        var litPixels = 0
        for position in stride(from: 16_400, to: 18_700, by: 97) {
            let frame = sweepFrame(view, line, clock, at: position)
            let layout = view.textLayout(forWidth: view.bounds.width)
            let revealed = line.revealedChars(position)
            // The row the renderer softens: none while the edge sits on a wrap.
            guard
                let index = layout.rows.firstIndex(where: {
                    Float($0.characters.upperBound) > revealed && Float($0.characters.lowerBound) < revealed
                })
            else { continue }
            let row = layout.rows[index]
            let room = LyricsPanelMetrics.glowRoom
            let edge = layout.sweepEdge(revealed: revealed, row: index) + room
            checked += 1
            for vertical in Int((row.top + room - 6) * frame.scale)..<Int((row.bottom + room) * frame.scale) {
                var last: Double?
                for horizontal in Int((edge - 40) * frame.scale)..<Int((edge + 4) * frame.scale) {
                    guard let lit = frame.fraction(horizontal, vertical) else {
                        last = nil
                        continue
                    }
                    if lit > 0.9 { litPixels += 1 }
                    if let last, lit > last + 0.06, lit > 0.08 {
                        seams.append(
                            """
                            \(position) ms: \(Int(lit * 100))% lit after \(Int(last * 100))% at x \(horizontal),\
                             y \(vertical)
                            """
                        )
                        break
                    }
                    last = lit
                }
            }
        }
        XCTAssertGreaterThan(checked, 10, "the edge is measured through the held word")
        XCTAssertGreaterThan(litPixels, 100, "the lit copy is drawn and read")
        XCTAssertEqual(seams.count, 0, "the lit copy brightens again at the edge: \(seams.prefix(4))")
    }

    /// As the sweep reaches the end of a row, the row's last letter is lit by the sweep
    /// itself. The soft edge kept the last letter of each row partly dark until the row was done,
    /// then it came on in one frame, as the line handed over (Android draws the same pop). The
    /// edge now narrows over a row's last stretch.
    func testTheSweepLightsARowsLastLetterBeforeItMovesOn() throws {
        // It wraps: a row's end inside the line, and the line's own.
        let line = try XCTUnwrap(lines.first { $0.text == "Like a lighthouse in the dark" })
        let (view, clock) = sweepView()
        let room = LyricsPanelMetrics.glowRoom
        _ = sweepFrame(view, line, clock, at: line.timeMs)
        let layout = view.textLayout(forWidth: view.bounds.width)
        XCTAssertGreaterThan(layout.rows.count, 1)
        for (index, row) in layout.rows.enumerated() {
            guard !row.characters.isEmpty else {
                XCTFail("row \(index) holds only whitespace")
                continue
            }
            // A frame before the word that ends the row is done.
            // Found from the layout, not assumed: which word ends a row depends on the width.
            guard let word = line.wordSpans.firstIndex(where: { $0.upperBound == row.characters.upperBound }),
                line.words.indices.contains(word)
            else {
                XCTFail("row \(index) ends inside a word")
                continue
            }
            let position = line.words[word].endMs - 1
            let frame = sweepFrame(view, line, clock, at: position)
            let letter = layout.box(ofCharacter: row.characters.upperBound - 1).offsetBy(dx: room, dy: room)
            let edge = layout.sweepEdge(revealed: line.revealedChars(position), row: index) + room
            guard edge - 1 > letter.minX else {
                XCTFail(
                    """
                    row \(index), \(position) ms: the sweep's edge (\(edge)) is not on the row's last letter\
                     (\(letter))
                    """
                )
                continue
            }
            var lit: [Double] = []
            for vertical in Int((letter.minY - 3) * frame.scale)..<Int(letter.maxY * frame.scale) {
                for horizontal in Int(letter.minX * frame.scale)..<Int((edge - 1) * frame.scale) {
                    if let fraction = frame.fraction(horizontal, vertical) { lit.append(fraction) }
                }
            }
            XCTAssertGreaterThan(lit.count, 50, "row \(index): the letter is measured")
            let mean = lit.reduce(0, +) / Double(max(lit.count, 1))
            XCTAssertGreaterThan(
                mean, 0.9,
                "row \(index), \(position) ms: its last letter is lit as the sweep reaches it (\(Int(mean * 100))%)")
        }
    }

    /// The strip over the scrubber cuts a long line at an ellipsis, and its sweep waits there while
    /// the hidden words are sung. That wait keeps its soft edge: only a row's real end narrows it.
    func testARowCutForAnEllipsisKeepsItsSoftEdge() throws {
        let line = try XCTUnwrap(lines.first { $0.text == "Like a lighthouse in the dark" })
        let strip = LyricVoiceStyle(typeface: .strip, room: 0, sweeps: true, rises: false, feather: true, maxLines: 1)
        let (view, clock) = sweepView(width: 140, height: 40)
        let position = 4_200 // "dark", past the ellipsis
        let frame = sweepFrame(view, line, clock, at: position, style: strip)
        let layout = view.textLayout(forWidth: view.bounds.width)
        guard let row = layout.rows.first, row.truncatedFrom != nil else {
            return XCTFail("the line is cut for an ellipsis at 140 pt (\(layout.rows))")
        }
        let edge = layout.sweepEdge(revealed: line.revealedChars(position), row: 0)
        XCTAssertEqual(edge, row.right, accuracy: 0.5, "the sweep waits at the ellipsis")
        var lit: [Double] = []
        for vertical in Int(row.top * frame.scale)..<Int(row.bottom * frame.scale) {
            for horizontal in Int((edge - 12) * frame.scale)..<Int((edge - 1) * frame.scale) {
                if let fraction = frame.fraction(horizontal, vertical) { lit.append(fraction) }
            }
        }
        XCTAssertGreaterThan(lit.count, 10, "the end of the row is measured")
        let mean = lit.reduce(0, +) / Double(max(lit.count, 1))
        XCTAssertLessThan(mean, 0.8, "the last points before the ellipsis are still soft (\(Int(mean * 100))% lit)")
    }

    /// A line view drawn the way the panel draws the line being sung, on black in a window.
    private func sweepView(width: CGFloat = 340, height: CGFloat = 130) -> (LyricLineUIView, LyricFrameClock) {
        let view = hostedLineView()
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.backgroundColor = .black
        return (view, LyricFrameClock())
    }

    /// One frame of the sweep at the screen's scale, drawn twice from the same layout: the lit
    /// copy alone, and every letter at full brightness (the dim copy at 1 under it).
    struct SweepFrame {
        let scale: CGFloat
        let width: Int
        let lit: [UInt8]
        let whole: [UInt8]

        /// How lit the letters are at device pixel (x, y), 0…1; nil off the letters and on their
        /// anti-aliased rims, where two part-covered copies don't add up to one.
        func fraction(_ horizontal: Int, _ vertical: Int) -> Double? {
            let index = vertical * width + horizontal
            guard horizontal >= 0, horizontal < width, vertical >= 0, index < whole.count, index < lit.count,
                whole[index] == 255
            else {
                return nil
            }
            return Double(lit[index]) / Double(whole[index])
        }
    }
}
