import BitChordCore
import Lyrics
import SwiftUI
import XCTest

@testable import BitChord

/// PORTING.md "Synced lyrics": line and word highlighting, duet sides, backing vocals,
/// instrumental gaps, blur on unfocused lines — the panel's state, its clock and its renderer.
@MainActor
final class SyncedLyricsPanelTests: XCTestCase {
    let lines = LyricsDemo.wordSynced

}

extension SyncedLyricsPanelTests {

    /// A known track shows word-by-word highlighting in time with the music. As the
    /// clock moves through a line the sweep's edge moves across it, word by word, and the lit
    /// copy is only redrawn while the clock is inside the line.
    func testAKnownTrackHighlightsWordByWordInTimeWithTheMusic() throws {
        let line = lines[5] // "Hold on, hold on to me", 15.0 s on
        let layout = LyricTextLayout(text: line.text, typeface: .synced, width: 320)
        XCTAssertGreaterThan(layout.rows.count, 1, "34 pt heavy wraps at phone width")

        // Before the line nothing is lit, after it everything is.
        XCTAssertEqual(line.revealedChars(14_900), 0)
        XCTAssertEqual(line.revealedChars(line.endMs + 1), Float((line.text as NSString).length))

        // Each word lights over its own timing: halfway through "Hold" (15.0–15.45 s) is two
        // letters in, and the edge advances monotonically across the first row.
        XCTAssertEqual(line.revealedChars(15_225), 2, accuracy: 0.01)
        var previous: CGFloat = -1
        for position in stride(from: 15_000, through: 16_300, by: 50) {
            let revealed = line.revealedChars(position)
            guard let row = layout.rows.firstIndex(where: { Float($0.characters.upperBound) >= revealed }), row == 0
            else { continue }
            let edge = layout.sweepEdge(revealed: revealed, row: 0)
            XCTAssertGreaterThanOrEqual(edge, previous, "the highlight never steps backwards (\(position) ms)")
            previous = edge
        }
        // "on," starts the moment "Hold" ends, so the edge is already past the space.
        XCTAssertEqual(line.revealedChars(15_450), 5)
        XCTAssertEqual(layout.sweepEdge(revealed: 5, row: 0), layout.x(ofBoundary: 5, row: 0), accuracy: 0.5)
        XCTAssertGreaterThan(
            layout.x(ofBoundary: 5, row: 0), layout.x(ofBoundary: 4, row: 0), "\"Hold\" is fully lit as it ends")

        // The renderer follows the frame clock.
        let clock = LyricFrameClock()
        clock.now = { 100 }
        clock.reset(positionMs: 15_225, isPlaying: false)
        let view = LyricLineUIView(frame: CGRect(x: 0, y: 0, width: 340, height: 200))
        view.configure(
            line: line, style: LyricVoiceStyle(typeface: .synced, room: 10, feather: true), rightToLeftLayout: false,
            dimAlpha: LyricRowStyle.unsungAlpha, glowAlpha: 0.62, clock: clock, animated: false)
        view.layoutIfNeeded()
        XCTAssertEqual(view.fittingSize(forWidth: 340).height, layout.size.height + 20, accuracy: 2)
        let renderer = UIGraphicsImageRenderer(size: view.bounds.size)
        let image = renderer.image { view.layer.render(in: $0.cgContext) }
        XCTAssertGreaterThan(image.size.width, 0)
    }

    func testThePlayingRowIsTrackedAndThePageLeadsItByTheRunUp() {
        let model = LyricsPanelModel()
        model.setLines(lines)
        XCTAssertTrue(model.isSynced)

        model.update(positionMs: 2_500)
        XCTAssertEqual(model.activeRows, [1])
        XCTAssertEqual(model.scrollLine, 1)
        XCTAssertTrue(model.isActive(1))
        XCTAssertEqual(model.offset(of: 4), 3)

        // 350–500 ms before the next line lands, the page is already heading for it while the
        // brightness stays on the line still being sung.
        model.update(positionMs: 4_500)
        XCTAssertEqual(model.scrollLine, 1)
        XCTAssertEqual(model.leadLine, 2)
        XCTAssertEqual(model.focusLine, 2)

        // The answering vocal keeps its line active past the lead's own last word.
        model.update(positionMs: 8_200)
        XCTAssertEqual(model.activeRows, [2, 3], "the line with a backing vocal is still sung as the gap opens")
    }

    func testInstrumentalBreaksDuetSidesAndBackingVocals() throws {
        let model = LyricsPanelModel()
        model.setLines(lines)
        XCTAssertTrue(model.isDuet, "a song naming a second voice is laid out in two lanes")
        model.update(positionMs: 10_000)
        XCTAssertEqual(model.scrollLine, 3)
        XCTAssertTrue(lines[3].isGap, "the break is the playing row")

        let backing = try XCTUnwrap(lines[2].background).withoutBracketPunctuation()
        XCTAssertEqual(backing.text, "calling me home")
        XCTAssertEqual(backing.words.map(\.text), ["calling", "me", "home"], "the sweep still finds each word")

        let single = LyricsPanelModel()
        single.setLines(LyricsDemo.japanese)
        XCTAssertFalse(single.isDuet)
        let plain = LyricsPanelModel()
        plain.setLines(LyricsDemo.plain)
        XCTAssertFalse(plain.isSynced)
        plain.update(positionMs: 5_000)
        XCTAssertEqual(plain.activeRows, [], "plain lyrics don't follow the song")
    }

    func testUnfocusedLinesFallAwayAndBlurUnlessBrowsingOrSwitchedOff() {
        XCTAssertEqual(LyricRowStyle.alpha(synced: true, active: true, browsing: false, distance: 0), 1)
        XCTAssertEqual(LyricRowStyle.alpha(synced: true, active: false, browsing: false, distance: 1), 0.8)
        XCTAssertEqual(LyricRowStyle.alpha(synced: true, active: false, browsing: false, distance: -9), 0.50)
        XCTAssertEqual(
            LyricRowStyle.alpha(synced: true, active: false, browsing: true, distance: 3), 0.8,
            "reading by hand flattens the stack")
        XCTAssertEqual(LyricRowStyle.alpha(synced: false, active: false, browsing: false, distance: 3), 0.95)

        XCTAssertEqual(
            LyricRowStyle.blur(synced: true, active: false, browsing: false, distance: 4, blurEnabled: true), 1.8)
        XCTAssertEqual(
            LyricRowStyle.blur(synced: true, active: true, browsing: false, distance: 0, blurEnabled: true), 0)
        XCTAssertEqual(
            LyricRowStyle.blur(synced: true, active: false, browsing: true, distance: 4, blurEnabled: true), 0)
        XCTAssertEqual(
            LyricRowStyle.blur(synced: true, active: false, browsing: false, distance: 4, blurEnabled: false), 0)

        XCTAssertEqual(LyricRowStyle.scale(pressed: true, active: true), 0.96)
        XCTAssertEqual(LyricRowStyle.scale(pressed: false, active: false), 0.98)
        XCTAssertEqual(LyricRowStyle.tailAlpha(sung: false), 0.45)
        XCTAssertEqual(LyricRowStyle.litAlpha(synced: true, sung: false, active: false), 0.45)
        XCTAssertEqual(LyricRowStyle.litAlpha(synced: false, sung: false, active: false), 1)
    }

    func testTheClockCarriesAReportForwardAndJumpsOnASeek() {
        var now: CFTimeInterval = 10
        let clock = LyricFrameClock()
        clock.now = { now }
        clock.isRunnable = false
        clock.reset(positionMs: 1_000, isPlaying: true)
        now += 0.2
        clock.advance()
        XCTAssertEqual(clock.positionMs, 1_200, "a frame carries the last report forward")
        // A late report slightly behind the display is a delivery delay, not a seek: held.
        clock.report(positionMs: 1_150, isPlaying: true)
        XCTAssertEqual(clock.positionMs, 1_200)
        // A real seek jumps at once.
        now += 0.05
        clock.report(positionMs: 40_000, isPlaying: true)
        XCTAssertEqual(clock.positionMs, 40_000)
        // Pausing settles on the report.
        clock.report(positionMs: 39_900, isPlaying: false)
        XCTAssertEqual(clock.positionMs, 39_900)
        XCTAssertFalse(clock.isTicking)
    }

    func testThePanelRendersEveryState() {
        let settings = makeTestSettings()
        let clock = LyricFrameClock()
        clock.reset(positionMs: 15_900, isPlaying: false)
        let translation = LyricsTranslationController()
        for (lines, looking) in [(LyricsDemo.wordSynced, false), (LyricsDemo.plain, false), ([], true), ([], false)] {
            let host = renderLyricsView(
                LyricsPanelContent(
                    lines: lines, subLines: nil, looking: looking, trackKey: "t", clock: clock, isPlaying: false,
                    translation: translation, onSeek: { _ in }),
                settings: settings
            )
            XCTAssertNotNil(host.view)
            if lines == LyricsDemo.wordSynced {
                XCTAssertFalse(
                    host.view.lyricsDescendants(of: LyricLineUIView.self).isEmpty,
                    "lines are drawn by the lyric renderer")
            }
        }
        // The entry view on its own: no player, no session injected.
        renderLyricsView(LyricsPanel(), settings: settings)
    }

    // MARK: The line's own crossfades

    /// Hosts a `LyricLineUIView` in a key window, the way the panel does, so Core Animation
    /// actually renders its fades and the presentation layers sample right.
    func hostedLineView() -> LyricLineUIView {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window =
            scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let view = LyricLineUIView(frame: CGRect(x: 0, y: 0, width: 340, height: 90))
        window.addSubview(view)
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return view
    }

    /// A line-synced line's brightness (the "lit" state carried by the dim copy,
    /// Android's default spring) crossfades instead of popping. The inert fade this replaces —
    /// a Core Animation action with no start or end — lands the new brightness in one frame,
    /// which is the sharp step a listener sees when a line starts.
    func testALineSyncedLinesBrightnessCrossfadesInsteadOfPopping() async throws {
        let view = hostedLineView()
        // Sample the layer clock directly. A busy simulator can resume a 50 ms sleep
        // after the entire spring has settled.
        view.layer.speed = 0
        view.layer.timeOffset = 1
        func advance(by seconds: CFTimeInterval) {
            CATransaction.flush()
            view.layer.timeOffset += seconds
            CATransaction.flush()
        }

        let style = LyricVoiceStyle(typeface: .plain, room: 0, sweeps: false, rises: false)
        let line = LyricsDemo.japanese[2] // 遠い波の音が窓をたたく朝, line-synced
        view.configure(
            line: line, style: style, rightToLeftLayout: false,
            dimAlpha: LyricRowStyle.unsungAlpha, glowAlpha: 0, clock: nil, animated: false)
        advance(by: 0.1)
        XCTAssertEqual(view.layer.sublayers?.count ?? 0, 4, "the dim, bloom, lit and particle copies")
        let dim = view.layer.sublayers![0] as CALayer
        let glow = view.layer.sublayers![1] as CALayer
        XCTAssertEqual(dim.opacity, Float(LyricRowStyle.unsungAlpha), accuracy: .ulpOfOne, "the unsung line starts dim")

        // The line starts: its brightness rises on the spring, not in one frame.
        view.configure(
            line: line, style: style, rightToLeftLayout: false,
            dimAlpha: 1, glowAlpha: 0, clock: nil, animated: true)
        advance(by: 0.05)
        let mid = try XCTUnwrap(dim.presentation()).opacity
        XCTAssertGreaterThan(mid, 0.46, "still rising from the unsung tail (\(mid))")
        XCTAssertLessThan(mid, 0.99, "not there yet at 50 ms (\(mid))")
        advance(by: 1)
        await waitUntil("the fade settles") { dim.presentation()?.opacity ?? 1 >= 0.999 }
        XCTAssertEqual(dim.opacity, 1 as Float)

        // The bloom crossfades the same way (a held note's glow): held at 1.0 first, then
        // fifty ms into its 420 ms fade down to 0.62 it is already partway down — mid-fade,
        // not the 0.62 an inert action would land in the first frame.
        view.configure(
            line: LyricsDemo.wordSynced[5], style: style, rightToLeftLayout: false,
            dimAlpha: 1, glowAlpha: 1, clock: nil, animated: false)
        advance(by: 0.05)
        XCTAssertEqual(glow.opacity, 1, "the bloom starts held at full")
        view.configure(
            line: LyricsDemo.wordSynced[5], style: style, rightToLeftLayout: false,
            dimAlpha: 1, glowAlpha: LyricRowStyle.glowAlpha, clock: nil, animated: true)
        advance(by: 0.05)
        let glowMid = try XCTUnwrap(glow.presentation()).opacity
        XCTAssertGreaterThanOrEqual(glowMid, 0.62, "the bloom is on its way down, not stepped (\(glowMid))")
        XCTAssertLessThan(glowMid, 0.999, "and not landed yet (\(glowMid))")
        advance(by: 1)
        await waitUntil("the bloom fades down to its rest strength") { glow.presentation()?.opacity ?? 1 <= 0.621 }
        XCTAssertEqual(glow.opacity, Float(LyricRowStyle.glowAlpha))
    }

    /// With the fade off (Reduce Motion, or a layout pass), the brightness lands at once.
    func testABrightnessChangeWithoutAnimationLandsAtOnce() {
        let view = hostedLineView()
        let style = LyricVoiceStyle(typeface: .plain, room: 0, sweeps: false, rises: false)
        view.configure(
            line: LyricsDemo.japanese[2], style: style, rightToLeftLayout: false,
            dimAlpha: LyricRowStyle.unsungAlpha, glowAlpha: 0, clock: nil, animated: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        view.configure(
            line: LyricsDemo.japanese[2], style: style, rightToLeftLayout: false,
            dimAlpha: 1, glowAlpha: 0, clock: nil, animated: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        let dim = view.layer.sublayers![0] as CALayer
        XCTAssertEqual(dim.presentation()?.opacity ?? 0, 1, accuracy: 0.001, "no fade when animated is false")
    }
}
