import AVFoundation
import BitChordTestSupport
import ImageIO
import MediaPlayer
import UniformTypeIdentifiers
import XCTest

@testable import Playback

/// Interruptions and "headphones unplugged" — the iOS forms of Android's audio focus and
/// becoming-noisy handling. The events are fed by hand; on iOS the engine's session controller
/// feeds the same method from `AVAudioSession` notifications.
@MainActor
final class AudioSessionEventTests: EngineTestCase {
    func testAnInterruptionPausesAndResumesWhenTheSystemSaysSo() async throws {
        let item = try tone(6, name: "session-interrupt")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }

        testHarness.engine.handleAudioSessionEvent(.interruptionBegan)
        XCTAssertFalse(testHarness.engine.playWhenReady)
        await waitUntil("stopped") { !testHarness.engine.isPlaying }
        testHarness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertTrue(testHarness.engine.playWhenReady)
        await waitUntil("resumed") { testHarness.engine.isPlaying }
    }

    func testEveryAudioSessionEventIsAlsoHandedToTheHost() async throws {
        let item = try tone(6, name: "session-host")
        let testHarness = harness(queue: [item])
        var seen: [AudioSessionEvent] = []
        testHarness.engine.onAudioSessionEvent = { seen.append($0) }
        testHarness.engine.handleAudioSessionEvent(.interruptionBegan)
        testHarness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: false))
        XCTAssertEqual(seen, [.interruptionBegan, .interruptionEnded(shouldResume: false)])
    }

    func testAnInterruptionEndingWithoutTheHintStaysPaused() async throws {
        let item = try tone(6, name: "session-noresume")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }
        testHarness.engine.handleAudioSessionEvent(.interruptionBegan)
        testHarness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: false))
        XCTAssertFalse(testHarness.engine.playWhenReady)
    }

    func testAnInterruptionWhilePausedDoesNotStartPlayback() async throws {
        let item = try tone(6, name: "session-paused")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: false)
        testHarness.engine.handleAudioSessionEvent(.interruptionBegan)
        testHarness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertFalse(testHarness.engine.playWhenReady, "the listener had paused; an ended call must not start music")
    }

    func testPullingTheHeadphonesPausesForGood() async throws {
        let item = try tone(6, name: "session-noisy")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }
        testHarness.engine.handleAudioSessionEvent(.outputDeviceUnavailable)
        XCTAssertFalse(testHarness.engine.playWhenReady)
        await waitUntil("stopped") { !testHarness.engine.isPlaying }
        // An interruption ending afterwards is no reason to start blaring out of the speaker.
        testHarness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        XCTAssertFalse(testHarness.engine.playWhenReady)
    }

    func testAMediaServicesResetRebuildsThePlayersAndCarriesOn() async throws {
        let item = try tone(8, name: "session-reset")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying && testHarness.engine.position > 1 }
        let before = testHarness.engine.deck(.deckA).player
        testHarness.engine.handleAudioSessionEvent(.mediaServicesReset)
        XCTAssertFalse(testHarness.engine.deck(.deckA).player === before, "new players")
        XCTAssertEqual(testHarness.engine.currentItem?.id, item.id)
        await waitUntil("playing again") { testHarness.engine.isPlaying }
        XCTAssertGreaterThan(testHarness.engine.position, 0.9, "from where it was, not from the top")
        XCTAssertEqual(testHarness.delegate.changes.count, 1, "the same item, not announced again")
    }

    /// What AVFoundation does when media services restart: the item says so, as if it had failed.
    private func report(_ code: Int, on entry: DeckEntry) {
        NotificationCenter.default.post(
            name: AVPlayerItem.failedToPlayToEndTimeNotification, object: entry.playerItem,
            userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(domain: AVFoundationErrorDomain, code: code)])
    }

    /// Observed on an iPad: the playing and the queued item fail with `-11819` in the same
    /// millisecond, and the session's notification follows seconds later. The copy is opened again
    /// where it was, on new players, as one recovery that spends nothing.
    func testAResetTheItemsReportReopensTheSameItemWhereItWasOnNewPlayers() async throws {
        let item = try tone(10, name: "reset-items")
        let next = try tone(4, name: "reset-items-next")
        let testHarness = harness(queue: [item, next])
        var reasons: [RecoveryReason] = []
        testHarness.engine.sourceRecovery = { _, reason in
            reasons.append(reason)
            return nil
        }
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing, the next one queued") {
            testHarness.engine.isPlaying && testHarness.engine.position > 1 && testHarness.engine.active.queued != nil
        }
        let reached = testHarness.engine.position
        let before = testHarness.engine.deck(.deckA).player

        // Read first: the first report empties the deck, and with it goes the second's listener.
        let current = try XCTUnwrap(testHarness.engine.active.current)
        let queued = try XCTUnwrap(testHarness.engine.active.queued)
        report(-11819, on: current)
        report(-11819, on: queued)

        await waitUntil("new players, playing") {
            testHarness.engine.deck(.deckA).player !== before && testHarness.engine.isPlaying
        }
        XCTAssertEqual(reasons, [.systemFault], "one recovery for both items, and never a retry")
        XCTAssertGreaterThanOrEqual(testHarness.engine.position, reached - 0.5, "from where it was, not from the top")
        XCTAssertEqual(testHarness.engine.currentItem?.id, item.id)
        XCTAssertEqual(testHarness.delegate.changes.count, 1, "the same item, not announced again")
        XCTAssertEqual(
            testHarness.engine.recovery.attemptCount(for: item.id), 0, "a reset spends none of the item's retries")
        XCTAssertTrue(testHarness.delegate.failures.isEmpty, "nothing failed as far as the listener goes")
        XCTAssertNil(testHarness.engine.lastError)
        await waitUntil("the next item queued again") { testHarness.engine.active.queued?.item.id == next.id }

        // The notification arriving late finds the players it has to replace, and costs a reopen.
        let rebuilt = testHarness.engine.deck(.deckA).player
        testHarness.engine.handleAudioSessionEvent(.mediaServicesReset)
        await waitUntil("playing on again") {
            testHarness.engine.deck(.deckA).player !== rebuilt && testHarness.engine.isPlaying
        }
        XCTAssertGreaterThanOrEqual(testHarness.engine.position, reached - 0.5)
        XCTAssertEqual(reasons, [.systemFault, .systemFault])
        XCTAssertEqual(testHarness.engine.recovery.attemptCount(for: item.id), 0)
    }

    /// Which item says so first is chance. The queued one saying so isn't a fault in that item: the
    /// playing one's player is just as dead.
    func testAResetTheQueuedItemReportsFirstRebuildsThePlayersToo() async throws {
        let item = try tone(10, name: "reset-queued")
        let next = try tone(4, name: "reset-queued-next")
        let testHarness = harness(queue: [item, next])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing, the next one queued") {
            testHarness.engine.isPlaying && testHarness.engine.position > 1 && testHarness.engine.active.queued != nil
        }
        let reached = testHarness.engine.position
        let before = testHarness.engine.deck(.deckA).player

        report(-11819, on: try XCTUnwrap(testHarness.engine.active.queued))

        await waitUntil("new players, playing") {
            testHarness.engine.deck(.deckA).player !== before && testHarness.engine.isPlaying
        }
        XCTAssertEqual(testHarness.engine.currentItem?.id, item.id)
        XCTAssertGreaterThanOrEqual(testHarness.engine.position, reached - 0.5)
    }

    #if os(iOS)
        /// A reset takes the session's set-up with it. The notification may come much later or not at
        /// all, so the items' report sets it up and activates it again itself.
        func testAResetTheItemsReportSetsTheAudioSessionUpAgain() async throws {
            let item = try tone(8, name: "reset-session")
            let testHarness = harness(queue: [item])
            let session = FakeAudioSession()
            testHarness.engine.audioSession = session
            testHarness.engine.load(item, playWhenReady: true)
            await waitUntil("playing") { testHarness.engine.isPlaying && testHarness.engine.position > 0.3 }
            let activations = session.activations
            let before = testHarness.engine.deck(.deckA).player

            report(-11819, on: try XCTUnwrap(testHarness.engine.active.current))

            await waitUntil("playing again") {
                testHarness.engine.deck(.deckA).player !== before && testHarness.engine.isPlaying
            }
            XCTAssertEqual(session.resets, 1)
            XCTAssertEqual(session.activations, activations + 1)
        }

        func testAsyncActivationCoalescesRetriesAndDropsStaleCompletions() async throws {
            var completions: [@Sendable (Bool, Error?) -> Void] = []
            let controller = AudioSessionController(
                onEvent: { _ in },
                activator: { completion in
                    completions.append(completion)
                }
            )

            controller.activate()
            controller.activate()
            XCTAssertEqual(completions.count, 1, "in-flight activation coalesces duplicate calls")
            XCTAssertFalse(controller.isActive)

            completions[0](false, NSError(domain: "AudioSessionEventTests", code: 1))
            await Task.yield()
            await Task.yield()
            XCTAssertFalse(controller.isActive)

            controller.activate()
            XCTAssertEqual(completions.count, 2, "failed activation allows a retry")

            controller.mediaServicesWereReset()
            completions[1](true, nil)
            await Task.yield()
            await Task.yield()
            XCTAssertFalse(controller.isActive, "stale completion after reset must be dropped")

            controller.activate()
            XCTAssertEqual(completions.count, 3)
            completions[2](true, nil)
            await waitUntil("async activation completes") { controller.isActive }

            controller.activate()
            XCTAssertEqual(completions.count, 3, "active session ignores redundant activate()")
        }
    #endif

    /// A decoder taken away for now is the system's fault as well, with no player lost: an ordinary
    /// retry on the item's budget, which doesn't ask for the copy to be thrown away.
    func testAnotherSystemErrorRetriesTheSameCopyOnTheItemsBudget() async throws {
        let item = try tone(8, name: "system-decoder")
        let testHarness = harness(queue: [item])
        var reasons: [RecoveryReason] = []
        testHarness.engine.sourceRecovery = { _, reason in
            reasons.append(reason)
            return nil
        }
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying && testHarness.engine.position > 1 }
        let reached = testHarness.engine.position
        // As a failing item's player is. One still playing isn't retried.
        testHarness.engine.active.player.pause()
        await waitUntil("stopped") { !testHarness.engine.active.isPlaying }

        report(-11839, on: try XCTUnwrap(testHarness.engine.active.current))

        await waitUntil("retried") { !reasons.isEmpty }
        await waitUntil("playing again") {
            testHarness.engine.isPlaying && testHarness.engine.position >= reached - 0.5
        }
        XCTAssertEqual(reasons, [.systemFault])
        XCTAssertEqual(testHarness.engine.recovery.attemptCount(for: item.id), 1)
    }
}
