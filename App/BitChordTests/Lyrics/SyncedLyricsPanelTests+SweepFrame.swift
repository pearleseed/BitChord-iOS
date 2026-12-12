import BitChordCore
import Lyrics
import SwiftUI
import XCTest

@testable import BitChord

extension SyncedLyricsPanelTests {

    func sweepFrame(
        _ view: LyricLineUIView, _ line: LyricLine, _ clock: LyricFrameClock, at positionMs: Int,
        style: LyricVoiceStyle = LyricVoiceStyle(typeface: .synced, room: LyricsPanelMetrics.glowRoom, feather: true)
    ) -> SweepFrame {
        clock.reset(positionMs: positionMs, isPlaying: false)
        func render(dim: Double) -> (width: Int, values: [UInt8]) {
            view.configure(
                line: line, style: style, rightToLeftLayout: false, dimAlpha: dim, glowAlpha: 0, clock: clock,
                animated: false)
            view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
                _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
            }
            // A frame with nothing in it would let a test pass without reading a pixel.
            guard let graphics = image.cgImage, graphics.width > 0, graphics.height > 0 else {
                XCTFail("\(positionMs) ms: the renderer gave no image")
                return (0, [])
            }
            var pixels = [UInt8](repeating: 0, count: graphics.width * graphics.height * 4)
            let context = CGContext(
                data: &pixels, width: graphics.width, height: graphics.height, bitsPerComponent: 8,
                bytesPerRow: graphics.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(graphics, in: CGRect(x: 0, y: 0, width: graphics.width, height: graphics.height))
            return (graphics.width, stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] })
        }
        let lit = render(dim: 0)
        let whole = render(dim: 1)
        return SweepFrame(
            scale: CGFloat(lit.width) / view.bounds.width, width: lit.width, lit: lit.values, whole: whole.values)
    }

    /// The glow layer draws through UIKit's current context, which a layer's drawer has none of
    /// until it pushes one: nothing showed on an iPhone, and on a Mac the font read the
    /// missing context and the app stopped. Drawn into a bare bitmap, as Core Animation does.
    func testTheGlowUnderAGrowingWordDrawsIntoItsLayersContext() throws {
        let view = hostedLineView()
        let clock = LyricFrameClock()
        clock.reset(positionMs: 1_000, isPlaying: false)
        let line = LyricLine(timeMs: 0, text: "golden", words: [LyricWord(startMs: 0, endMs: 2_000, text: "golden")])
        XCTAssertTrue(line.isGrowing(1_000), "the fixture holds a word long enough to swell")
        view.configure(
            line: line, style: LyricVoiceStyle(typeface: .synced, room: LyricsPanelMetrics.glowRoom),
            rightToLeftLayout: false,
            dimAlpha: 1, glowAlpha: 1, clock: clock, animated: false)
        view.layoutIfNeeded()
        // The layers are added dim, glow, lit, particles.
        let glow = try XCTUnwrap(view.layer.sublayers?.compactMap { $0 as? LyricDrawingLayer }[1])
        let (width, height) = (Int(view.bounds.width * 2), Int(view.bounds.height * 2))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(
            CGContext(
                data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: 2, y: 2)
        glow.draw(in: context)
        XCTAssertTrue(stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 0 }, "the glow drew no pixels")
    }

    // MARK: Handover motion (Android: PlayerLyrics.kt, the follow effect and ScrollRun)

    /// The motion settings: the page never snaps to a line it can travel to. The
    /// first line of a track is placed at once; the in-app toggle changes nothing about the follow
    /// (Android's Reduce animation gates only the glow and the sub-lyric reveal); iOS's Reduce
    /// Motion swaps the travel for a short ease (Apple: replace the motion, don't remove it).
    func testThePageFollowsALineByTheRightMotionForEachSetting() {
        // A track's first placement jumps, whatever the settings.
        XCTAssertEqual(
            LyricMotion.follow(placed: false, systemReduceMotion: false, rowOnScreen: false, leadMs: 500), .jump)
        XCTAssertEqual(
            LyricMotion.follow(placed: false, systemReduceMotion: true, rowOnScreen: true, leadMs: 500), .jump)
        // Otherwise: the run-up's own duration when the row is on screen, the staged scroll when not.
        XCTAssertEqual(
            LyricMotion.follow(placed: true, systemReduceMotion: false, rowOnScreen: true, leadMs: 420),
            .glide(milliseconds: 420))
        XCTAssertEqual(
            LyricMotion.follow(placed: true, systemReduceMotion: false, rowOnScreen: false, leadMs: 420), .staged)
        // Reduce Motion: a short ease, on screen or not, and never a snap.
        for onScreen in [true, false] {
            let motion = LyricMotion.follow(placed: true, systemReduceMotion: true, rowOnScreen: onScreen, leadMs: 500)
            XCTAssertEqual(motion, .shortEase)
            XCTAssertNotNil(motion.animation, "an ease to the line, not a jump")
        }
        XCTAssertNil(LyricFollow.jump.animation)
    }

    /// The fan-out schedule against Android's own formula (PlayerLyrics.kt:359-366, 1804-1868):
    /// `delay = clamp(behind, 0, 3) * 0.06 * D`, span `D * 1.18`, and a row's offset
    /// `delta * (ease(e / D) - ease((e - delay) / D))` on cubic-bezier(0.41, 0, 0.12, 0.99).
    /// Expected values are that formula worked by hand with an independent bezier solve, not read
    /// back from the helper.
    func testTheRowsFanOutOnAndroidsSchedule() {
        let decimal = 500
        XCTAssertEqual(
            [1, 2, 3, 4, 0, -2].map { LyricHandover.delayMs(behind: $0, durationMs: decimal) }, [30, 60, 90, 90, 0, 0])
        XCTAssertEqual(LyricHandover.delayMs(behind: 3, durationMs: 350), 63, accuracy: 0.001)
        XCTAssertEqual(LyricHandover.spanMs(durationMs: decimal), 590, accuracy: 0.001)
        XCTAssertEqual(LyricHandover.spanMs(durationMs: 350), 413, accuracy: 0.001)

        // Which rows trail: those after the focus row on a forward move, those before it on a back move.
        XCTAssertEqual(LyricHandover.behind(index: 5, focus: 3, delta: 61), 2)
        XCTAssertEqual(LyricHandover.behind(index: 2, focus: 3, delta: 61), -1)
        XCTAssertEqual(LyricHandover.behind(index: 1, focus: 3, delta: -61), 2)
        XCTAssertEqual(LyricHandover.behind(index: 4, focus: 3, delta: -61), -1)

        // Nothing at the start, nothing once the span is over, and the hand-worked points between.
        func shift(_ delta: CGFloat, _ elapsed: Double, _ delay: Double) -> CGFloat {
            LyricHandover.shift(delta: delta, elapsedMs: elapsed, durationMs: decimal, delayMs: delay)
        }
        XCTAssertEqual(shift(61, 0, 90), 0, accuracy: 0.001)
        XCTAssertEqual(shift(61, 590, 90), 0, accuracy: 0.001)
        XCTAssertEqual(shift(61, 900, 90), 0, accuracy: 0.001)
        for (elapsed, expected) in [(100.0, 8.713), (200, 29.442), (300, 11.546), (400, 4.337), (500, 1.107)] {
            XCTAssertEqual(shift(61, elapsed, 90), CGFloat(expected), accuracy: 0.05, "behind 3 at \(elapsed) ms")
        }
        XCTAssertEqual(shift(61, 100, 30), 5.314, accuracy: 0.05)
        XCTAssertEqual(shift(61, 200, 30), 7.952, accuracy: 0.05)
        XCTAssertEqual(shift(-61, 100, 90), -8.713, accuracy: 0.05, "a back move trails the other way")
        XCTAssertEqual(shift(61, 200, 0), 0, "a row with no delay moves with the list")

        // Never negative, and the peak trail of a 61 pt move.
        func peak(_ delta: CGFloat, behind: Int) -> CGFloat {
            let delay = LyricHandover.delayMs(behind: behind, durationMs: decimal)
            let trail = stride(from: 0.0, through: 590, by: 1).map { shift(delta, $0, delay) }
            XCTAssertGreaterThanOrEqual(trail.min() ?? 0, 0)
            return trail.max() ?? 0
        }
        XCTAssertEqual(peak(61, behind: 3), 29.8, accuracy: 0.5)
        XCTAssertEqual(peak(61, behind: 2), 21.5, accuracy: 0.5)
        XCTAssertEqual(peak(61, behind: 1), 11.4, accuracy: 0.5)
        XCTAssertEqual(peak(143, behind: 3), 69.8, accuracy: 0.5)
    }

    /// With the in-app Reduce animation toggle on, a line change still travels: the new line's row
    /// is seen part way to its place in frames between the two, not in one jump (it used to snap).
    func testALineChangeStillGlidesWithTheInAppAnimationToggleOn() {
        let settings = makeTestSettings()
        settings.reduceAnimation = true
        let clock = LyricFrameClock()
        clock.reset(positionMs: 4_000, isPlaying: false)
        let host = hostLyricsPanel(lines: lyricsHandoverLines, clock: clock, settings: settings)
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let next = lyricsHandoverLines[2].text
        guard let before = host.lyricsVoice(next)?.drawnTopInWindow else {
            return XCTFail("the next row is not on screen")
        }

        clock.report(positionMs: 5_700, isPlaying: false)
        let frames = host.recordLyricsTops(of: [next], seconds: 0.9).map { $0[0] }
        let after = frames.last ?? before
        XCTAssertGreaterThan(before - after, 40, "the page moved to the new line (\(before) to \(after))")
        let between = frames.filter { $0 < before - 3 && $0 > after + 3 }
        XCTAssertGreaterThan(between.count, 2, "seen part way along, not jumped (\(between.count) frames between)")
    }

    /// The rows after the new line set off later than the list does and catch up, one a little
    /// behind the next (30, 60, 90 ms at a 500 ms change), so the page opens and closes like
    /// Android's rather than moving as one block. Seen as each row's distance from the new line
    /// opening past where it rests, then closing again.
    func testRowsBelowTheNewLineTrailTheScrollThenCatchUp() throws {
        try XCTSkipIf(
            UIAccessibility.isReduceMotionEnabled,
            "system Reduce Motion is on in this simulator: the fan-out is switched off with it")
        let clock = LyricFrameClock()
        clock.reset(positionMs: 10_000, isPlaying: false)
        let host = hostLyricsPanel(lines: lyricsHandoverLines, clock: clock, settings: makeTestSettings())
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        // Row 3 (several rows tall) hands over to row 4; rows 5, 6, 7 are one, two and three behind.
        let texts = [4, 5, 6, 7].map { lyricsHandoverLines[$0].text }
        let initial = host.recordLyricsTops(of: texts, seconds: 0.03).first
        guard let initial else { return XCTFail("rows 4 to 7 are not on screen") }

        clock.report(positionMs: 11_700, isPlaying: false)
        let frames = host.recordLyricsTops(of: texts, seconds: 1.0)
        guard let last = frames.last else { return XCTFail("no frames") }
        // How far below its place, next to the new line, each trailing row is at its worst.
        let trails = (1...3).map { row in frames.map { ($0[row] - $0[0]) - (last[row] - last[0]) }.max() ?? 0 }
        // Sampled peaks, so the margins are loose: a loaded simulator samples less often and can miss
        // the top of a ~11 pt trail. Without the fan-out every trail is 0.
        XCTAssertGreaterThan(trails[0], 3, "one row behind trails the page (\(trails))")
        XCTAssertGreaterThan(trails[1], trails[0], "two behind trails further (\(trails))")
        XCTAssertGreaterThan(trails[2], trails[1], "three behind trails furthest (\(trails))")
        // And they all arrive: the spacing is what it was before the change.
        for row in 1...3 {
            XCTAssertEqual(last[row] - last[0], initial[row] - initial[0], accuracy: 1.5, "row \(row + 4) catches up")
        }
    }

    /// A line that lands while the page is still moving to the last one comes to rest at
    /// the follow top. An animated scrollTo issued mid-move used to be lost, leaving the sung line a
    /// row low in about half the runs, so the handover is repeated.
    func testALineLandingMidMoveStillComesToRestAtTheFollowTop() throws {
        try XCTSkipIf(
            UIAccessibility.isReduceMotionEnabled,
            """
            system Reduce Motion is on in this simulator: the first move is as short as the wait, so\
             nothing lands mid-move
            """
        )
        let next = lyricsHandoverLines[5].text
        var rests: [CGFloat] = []
        for _ in 0..<6 {
            let clock = LyricFrameClock()
            clock.reset(positionMs: 10_000, isPlaying: false)
            let host = hostLyricsPanel(lines: lyricsHandoverLines, clock: clock, settings: makeTestSettings())
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            clock.report(positionMs: 11_700, isPlaying: false) // row 4's run-up: the page sets off
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            clock.report(positionMs: 14_600, isPlaying: false) // row 5's, 200 ms into that move
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            rests.append((host.lyricsVoice(next)?.drawnTopInWindow ?? 0) - 120)
            host.view.window?.isHidden = true
        }
        XCTAssertTrue(
            rests.allSatisfy { abs($0 - 30) <= 1.5 },
            "the new line rests 30 pt below the panel's top every time: \(rests.map { Int($0) })")
    }
}

extension SyncedLyricsPanelTests {

    /// Through an instrumental break, the rows below the three dots travel with the page
    /// as the dots open and close, and the line after the break comes to rest at the follow top like
    /// any other line. The row used to change height on its own clock: the rows below jumped 56 pt
    /// in one frame each way, and the line after the break, already at the top, was pulled up past
    /// it and left there.
    func testABreakOpensAndClosesWithThePageAndTheLineAfterItRestsAtTheFollowTop() {
        let lines: [LyricLine] = [
            LyricsDemo.line(1_000, [("One", 300), ("line", 300), ("before", 400)]),
            LyricsDemo.line(2_400, [("Then", 300), ("the", 300), ("break", 600)]),
            LyricLine(timeMs: 3_600, text: ""),
            LyricsDemo.line(7_600, [("Back", 300), ("again", 500), ("now", 500)]),
            LyricsDemo.line(9_300, [("And", 300), ("on", 300), ("we", 300), ("go", 500)]),
            LyricsDemo.line(11_000, [("Still", 300), ("more", 300), ("words", 500)])
        ]
        let clock = LyricFrameClock()
        clock.reset(positionMs: 2_700, isPlaying: false)
        let host = hostLyricsPanel(lines: lines, clock: clock, settings: makeTestSettings())
        host.view.backgroundColor = .black // white words, for the snapshots
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        let after = "Back again now"
        let below = [after, "And on we go"]
        var jumps: [String] = []
        // Plays from `from` to `to`, noting a row below the break that moves faster than the
        // page's glide. The limit is per elapsed time, not per runner frame, so a loaded runner
        // does not turn one sparse sample into a false jump.
        func play(from: Int, to end: Int) {
            clock.reset(positionMs: from, isPlaying: true)
            var last: (tops: [CGFloat], at: Date)?
            while clock.positionMs < end {
                RunLoop.main.run(until: Date().addingTimeInterval(0.008))
                // A row's layer seen before its first commit reads as the window's origin: skipped.
                let tops = below.compactMap { host.lyricsVoice($0)?.drawnTopInWindow }.filter { abs($0) > 0.5 }
                let now = Date()
                guard tops.count == below.count else {
                    last = nil
                    continue
                }
                if let last {
                    let maximumTravel = CGFloat(1_400 * now.timeIntervalSince(last.at) + 8)
                    for ((text, was), top) in zip(zip(below, last.tops), tops) where abs(top - was) > maximumTravel {
                        jumps.append("\(text) \(Int(was - 120)) to \(Int(top - 120)) at \(clock.positionMs) ms")
                    }
                }
                last = (tops, now)
            }
        }
        play(from: 2_900, to: 4_200) // the page moves onto the break and the dots open
        uiSnapshot(host, "lyrics-break-open")
        play(from: 6_900, to: 8_300) // and off it, onto the line after it
        clock.report(positionMs: 8_300, isPlaying: false)
        XCTAssertEqual(jumps, [], "the rows below the dots moved with the page, not in one frame")

        var rested = 0
        let deadline = Date().addingTimeInterval(1.0)
        while rested < 3, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if let top = host.lyricsVoice(after)?.drawnTopInWindow, abs(top - 120 - 30) <= 1 {
                rested += 1
            } else {
                rested = 0
            }
        }
        uiSnapshot(host, "lyrics-after-break")
        guard let voice = host.lyricsVoice(after) else { return XCTFail("the line after the break is not on screen") }
        let top = voice.drawnTopInWindow - 120
        XCTAssertEqual(top, 30, accuracy: 1, "the line after the break rests 30 pt below the panel's top")
    }

    /// The gap opens on the first placement before playback reaches its stamp. It
    /// must already be exposed to VoiceOver during that run-up.
    func testAnInstrumentalRunUpIsAccessibleOnFirstPlacement() async {
        let lines: [LyricLine] = [
            LyricsDemo.line(1_000, [("Before", 500), ("the", 300), ("break", 400)]),
            LyricLine(timeMs: 3_600, text: ""),
            LyricsDemo.line(7_600, [("After", 500), ("the", 300), ("break", 400)])
        ]
        await enableAccessibilityTree() // SwiftUI builds the labels VoiceOver reads only while this is on
        let clock = LyricFrameClock()
        // The gap's 350 ms run-up has started, but its own stamp is still ahead.
        clock.reset(positionMs: 3_300, isPlaying: false)
        let host = hostLyricsPanel(lines: lines, clock: clock, settings: makeTestSettings())
        let labels = await renderedLabelsSettling(host)

        XCTAssertTrue(
            labels.contains(L10n.instrumental),
            "the open gap is available before its first silent beat")
    }

    /// A line followed late catches up in the time left to its stamp, between the Reduce
    /// Motion ease and the run-up, instead of taking a whole run-up after the wait.
    func testALateFollowCatchesUpInTheTimeLeft() {
        XCTAssertEqual(LyricMotion.catchUpMs(lineStartMs: 15_000, positionMs: 14_600, runUpMs: 500), 400)
        XCTAssertEqual(
            LyricMotion.catchUpMs(lineStartMs: 15_000, positionMs: 14_950, runUpMs: 500), 200, "never a snap")
        XCTAssertEqual(
            LyricMotion.catchUpMs(lineStartMs: 15_000, positionMs: 15_300, runUpMs: 500), 200,
            "already sung: the short ease")
        XCTAssertEqual(
            LyricMotion.catchUpMs(lineStartMs: 15_000, positionMs: 14_000, runUpMs: 450), 450,
            "never longer than the run-up")
    }

    /// The page's busy window belongs to the track it was moving over. A new track's
    /// first placement used to wait out the old track's move, up to one move late.
    func testAMoveOnOneTrackDoesNotMakeAnotherTracksFirstPlacementWait() throws {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        let scroll = FollowScroll()
        XCTAssertNil(scroll.remaining(track: "a", now: start), "nothing has moved yet")
        scroll.began(track: "a", now: start, duration: 0.5)
        XCTAssertEqual(
            try XCTUnwrap(scroll.remaining(track: "a", now: start.addingTimeInterval(0.2))), 0.3, accuracy: 0.001)
        XCTAssertNil(
            scroll.remaining(track: "b", now: start.addingTimeInterval(0.2)), "another track has no move to wait for")
        XCTAssertNil(scroll.remaining(track: "a", now: start.addingTimeInterval(0.6)), "the move is over")
    }
}
