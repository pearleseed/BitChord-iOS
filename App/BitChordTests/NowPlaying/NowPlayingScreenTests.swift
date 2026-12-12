import BitChordCore
import Lyrics
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

/// PORTING.md 2.3 "Now Playing screen" — done: the user can scrub, skip, and open the lyrics and
/// queue panels.
@MainActor
final class NowPlayingScreenTests: XCTestCase {

}

extension NowPlayingScreenTests {
    // MARK: Panels

    func testLyricsAndTheQueueShareOnePlaceAndTheSleeveIsTheWayBack() {
        var panes = PlayerPaneState()
        XCTAssertEqual(panes.pane, .main)

        panes.toggleLyrics()
        XCTAssertTrue(panes.lyricsOpen)
        // Opening the queue closes the lyrics behind it.
        panes.toggleQueue()
        XCTAssertTrue(panes.queueOpen)
        XCTAssertFalse(panes.lyricsOpen)
        // And the lyrics close the queue.
        panes.openLyrics()
        XCTAssertEqual(panes.pane, .lyrics)
        // The collapsed sleeve goes back to the artwork from either.
        panes.showMain()
        XCTAssertEqual(panes.pane, .main)
        panes.toggleQueue()
        panes.toggleQueue()
        XCTAssertEqual(panes.pane, .main)
    }

    func testThePlayerReopensOnTheSurfaceItWasLeftOn() {
        let settings = makeTestSettings()
        let model = NowPlayingModel(restoring: .queue)
        model.persistPane = { settings.lastPlayerScreen = $0 }
        XCTAssertTrue(model.panes.queueOpen)
        model.panes.openLyrics()
        XCTAssertEqual(settings.lastPlayerScreen, .lyrics)
        XCTAssertEqual(PlayerPaneState(restoring: settings.lastPlayerScreen).pane, .lyrics)
    }

    // MARK: The deck under the lyrics

    /// The lyrics panel's scroll and its lower-half tap reach the deck through the chrome the
    /// portrait player hands it: reading on puts the deck away, coming back up brings it out.
    func testTheLyricsChromePutsTheDeckAwayAndBringsItBack() {
        let model = NowPlayingModel()
        XCTAssertTrue(model.panes.deckShown(picking: false), "the artwork always has its deck")
        model.panes.openLyrics()
        XCTAssertTrue(model.lyricsPanelChrome.controlsOpen, "the lyrics open with the deck up")
        XCTAssertTrue(model.panes.deckShown(picking: false))

        model.lyricsPanelChrome.onHideControls()
        XCTAssertFalse(model.lyricsPanelChrome.controlsOpen)
        XCTAssertFalse(model.panes.deckShown(picking: false), "scrolling on left the deck up")

        model.lyricsPanelChrome.onRevealControls()
        XCTAssertTrue(model.panes.deckShown(picking: false), "scrolling back did not bring the deck out")
        XCTAssertFalse(model.panes.deckShown(picking: true), "a pick owns the screen")

        // Away when the lyrics close, the deck is back on the artwork and up on the next visit.
        model.lyricsPanelChrome.onHideControls()
        model.panes.showMain()
        XCTAssertTrue(model.panes.deckShown(picking: false))
        model.panes.openLyrics()
        XCTAssertTrue(model.lyricsPanelChrome.controlsOpen)
    }

    /// The idle wait is Android's: five seconds, then the deck stands down for the words.
    func testLeftAloneOnTheLyricsTheDeckStandsDown() async {
        XCTAssertEqual(NowPlayingModel.lyricsControlsIdle, .seconds(5))
        let model = NowPlayingModel()
        model.panes.openLyrics()
        await model.hideLyricsControlsWhenIdle(after: .milliseconds(20))
        XCTAssertFalse(model.panes.deckShown(picking: false))

        // Not on the artwork: there is nothing to put away there.
        let main = NowPlayingModel()
        await main.hideLyricsControlsWhenIdle(after: .milliseconds(20))
        XCTAssertTrue(main.panes.deckShown(picking: false))
    }

    /// A finger on the scrubber or the volume bar holds the deck up; letting go starts the wait.
    func testHoldingTheScrubberOrTheVolumeKeepsTheDeckUp() async {
        let model = NowPlayingModel()
        model.panes.openLyrics()
        let before = model.lyricsControlsIdleKey

        model.scrub.drag(to: 0.3)
        XCTAssertNotEqual(
            model.lyricsControlsIdleKey, before, "taking hold of the scrubber does not start the wait over")
        await model.hideLyricsControlsWhenIdle(after: .milliseconds(20))
        XCTAssertTrue(model.panes.lyricsControlsOpen, "the deck went from under the scrubber")

        // Taken hold of part-way through the wait.
        model.scrub.release()
        let wait = Task { await model.hideLyricsControlsWhenIdle(after: .milliseconds(600)) }
        try? await Task.sleep(for: .milliseconds(100))
        let released = model.lyricsControlsIdleKey
        model.volumeDragging = true
        XCTAssertNotEqual(
            model.lyricsControlsIdleKey, released, "taking hold of the volume does not start the wait over")
        await wait.value
        XCTAssertTrue(model.panes.lyricsControlsOpen, "the deck went from under the volume bar")

        model.volumeDragging = false
        await model.hideLyricsControlsWhenIdle(after: .milliseconds(20))
        XCTAssertFalse(model.panes.lyricsControlsOpen)
    }

    /// The real screen: opened on the lyrics, the transport is there; left alone, it goes, and the
    /// two frames are attached to the result as the before and after.
    func testOnTheLyricsTheDeckGoesAfterFiveIdleSeconds() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        harness.player.play([try harness.playerSong("np-deck")])
        await waitUntil("a song is current") { harness.player.currentSong != nil }
        harness.settings.lastPlayerScreen = .lyrics
        AppSettings.shared.lastPlayerScreen = .lyrics
        defer { AppSettings.shared.lastPlayerScreen = .main }
        let host = hostInScene(NowPlayingScreen().nowPlayingEnvironment(app: app, harness: harness), test: self)
        let window = try XCTUnwrap(host.view.window)

        await waitUntil("the deck is up under the lyrics") {
            host.view.accessibilityElement(labeled: L10n.widgetNext) != nil
        }
        attach(windowFrame(window, "np-lyrics-deck-up"), "lyrics, deck up")
        await waitUntil("the deck stood down", timeout: 8) {
            host.view.accessibilityElement(labeled: L10n.widgetNext) == nil
        }
        try await Task.sleep(for: .milliseconds(600))
        attach(windowFrame(window, "np-lyrics-deck-away"), "lyrics, deck away")
    }

    private func attach(_ image: UIImage, _ name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Scrubbing

    func testAReleasedScrubHoldsTheDropPointUntilThePlayerCatchesUp() {
        let scrub = PlayerScrub()
        let start = Date()
        scrub.drag(to: 0.5)
        XCTAssertTrue(scrub.scrubbing)
        XCTAssertEqual(scrub.shown(position: 10, duration: 200), 0.5)
        XCTAssertEqual(scrub.release(now: start), 0.5)
        // Still buffering: the old position is reported, the handle stays where it was dropped.
        scrub.positionDidChange(10, duration: 200, now: start.addingTimeInterval(0.5))
        XCTAssertEqual(scrub.shown(position: 10, duration: 200), 0.5)
        // Within 1.5 s of the target: hand over to the real position.
        scrub.positionDidChange(99.2, duration: 200, now: start.addingTimeInterval(1))
        XCTAssertNil(scrub.pendingSeek)
        XCTAssertEqual(scrub.shown(position: 99.2, duration: 200), 0.496, accuracy: 0.0001)
    }

    func testASeekThatNeverSettlesLetsGoAfterFourSeconds() {
        let scrub = PlayerScrub()
        let start = Date()
        scrub.drag(to: 0.9)
        scrub.release(now: start)
        scrub.positionDidChange(3, duration: 100, now: start.addingTimeInterval(3.9))
        XCTAssertEqual(scrub.pendingSeek, 0.9)
        scrub.positionDidChange(3, duration: 100, now: start.addingTimeInterval(4.1))
        XCTAssertNil(scrub.pendingSeek)
        XCTAssertEqual(scrub.shown(position: 3, duration: 100), 0.03, accuracy: 0.0001)
    }

    func testATrackChangeDropsAHeldScrub() {
        let scrub = PlayerScrub()
        scrub.drag(to: 0.7)
        scrub.release()
        scrub.trackDidChange()
        XCTAssertNil(scrub.pendingSeek)
        XCTAssertEqual(scrub.shown(position: 0, duration: 100), 0)
    }

    func testTheTimesReadElapsedAndRemaining() {
        XCTAssertEqual(PlayerTime.format(0), "0:00")
        XCTAssertEqual(PlayerTime.format(187.9), "3:07")
        XCTAssertEqual(PlayerTime.format(3_725), "62:05")
        let labels = PlayerTime.labels(fraction: 0.25, duration: 200)
        XCTAssertEqual(labels.elapsed, "0:50")
        XCTAssertEqual(labels.remaining, "-2:30")
    }

    // MARK: Skipping

    func testASidewaysFlingPastTheThresholdSkips() {
        XCTAssertEqual(PlayerSkipSwipe.outcome(translation: -80, controlsLocked: false), .next)
        XCTAssertEqual(PlayerSkipSwipe.outcome(translation: 80, controlsLocked: false), .previous)
        XCTAssertEqual(PlayerSkipSwipe.outcome(translation: 40, controlsLocked: false), .none)
        // Towards the leading edge is "next" in a right-to-left layout too.
        XCTAssertEqual(PlayerSkipSwipe.outcome(translation: 80, controlsLocked: false, rightToLeft: true), .next)
        // A party host holds the controls: say why nothing happened, only for a real fling.
        XCTAssertEqual(PlayerSkipSwipe.outcome(translation: -80, controlsLocked: true), .blocked)
        XCTAssertEqual(PlayerSkipSwipe.outcome(translation: -20, controlsLocked: true), .none)
        XCTAssertEqual(PlayerSkipSwipe.artworkOffset(translation: 100), 35)
    }

    func testDraggingTheArtworkDownClosesAndUpOpensTheQueue() {
        XCTAssertEqual(PlayerVerticalDrag.outcome(translation: 160, predictedEnd: 170, queueTravel: 300), .dismiss)
        XCTAssertEqual(PlayerVerticalDrag.outcome(translation: 40, predictedEnd: 400, queueTravel: 300), .dismiss)
        XCTAssertEqual(PlayerVerticalDrag.outcome(translation: 40, predictedEnd: 50, queueTravel: 300), .none)
        XCTAssertEqual(PlayerVerticalDrag.outcome(translation: -100, predictedEnd: -105, queueTravel: 300), .openQueue)
        XCTAssertEqual(PlayerVerticalDrag.outcome(translation: -50, predictedEnd: -52, queueTravel: 300), .none)
        // A flick opens it on its own.
        XCTAssertEqual(PlayerVerticalDrag.outcome(translation: -20, predictedEnd: -200, queueTravel: 300), .openQueue)
    }

    func testBackIsLitWhileThereIsSomewhereToGoOrSomethingToRestart() {
        XCTAssertTrue(PlayerTransportState.previousEnabled(controlsLocked: false, hasPrevious: true, position: 0))
        XCTAssertTrue(PlayerTransportState.previousEnabled(controlsLocked: false, hasPrevious: false, position: 12))
        XCTAssertFalse(PlayerTransportState.previousEnabled(controlsLocked: false, hasPrevious: false, position: 4))
        XCTAssertFalse(PlayerTransportState.previousEnabled(controlsLocked: true, hasPrevious: true, position: 30))
        XCTAssertFalse(PlayerTransportState.nextEnabled(controlsLocked: true, hasNext: true))
        XCTAssertFalse(PlayerTransportState.nextEnabled(controlsLocked: false, hasNext: false))
    }

    func testThePausedSleeveShrinksBack() {
        XCTAssertEqual(PlayerArtworkPose.portraitScale(isPlaying: true), 1)
        XCTAssertEqual(PlayerArtworkPose.portraitScale(isPlaying: false), 0.86)
    }

    // MARK: Done criterion

    func testTheUserCanScrubSkipAndOpenTheLyricsAndQueuePanels() async throws {
        let harness = PlayerHarness(test: self)
        let songs = try ["np-a", "np-b", "np-c"].map { try harness.song($0, seconds: 8) }
        harness.player.play(songs)
        await waitUntil("the first song plays") { harness.player.isPlaying }

        // Scrub: drag the handle to half way and let go.
        let model = NowPlayingModel()
        model.scrub.drag(to: 0.5)
        let fraction = model.scrub.release()
        harness.player.seek(to: fraction * harness.player.duration)
        await waitUntil("the playhead lands near the drop point") { abs(harness.player.position - 4) < 1 }

        // Skip.
        XCTAssertTrue(harness.player.next())
        await waitUntil("the second song is current") { harness.player.currentSong?.videoId == "np-b" }

        // Open the lyrics and the queue panels.
        withAnimation { model.panes.openLyrics() }
        XCTAssertTrue(model.panes.lyricsOpen)
        withAnimation { model.panes.toggleQueue() }
        XCTAssertTrue(model.panes.queueOpen)
    }
}
