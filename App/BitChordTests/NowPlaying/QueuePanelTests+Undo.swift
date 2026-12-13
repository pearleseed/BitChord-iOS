import BitChordCore
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
private final class StartCountObserver: PlaybackEventObserver {
    var starts = 0

    func playback(
        didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool,
        previousPositionMs: Int64
    ) {
        starts += 1
    }
}

extension QueuePanelTests {

    func testQueuePanelUndoBarRestoresSecondDuplicateWithoutRestartingDeck() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        let player = harness.player
        let observer = StartCountObserver()
        player.addObserver(observer)

        let now = try harness.song("qp-now", seconds: 8)
        let mid = try harness.song("qp-mid", seconds: 8)
        let dupContext = try harness.song("qp-dup", seconds: 8)
        let dupManual = try harness.song("qp-dup", seconds: 8)

        player.play([now, mid, dupContext])
        await waitUntil("the current song is playing") { player.isPlaying && observer.starts == 1 }
        player.playNext([dupManual])
        await waitUntil("the manual duplicate is queued") { player.sections.user.count == 1 }

        let expectedEntryIds = player.songs.compactMap(\.queueEntryId)
        XCTAssertEqual(expectedEntryIds.count, 4)
        let playingItemId = try XCTUnwrap(harness.engine.currentItem?.id)
        let startsBeforeEdit = observer.starts

        let host = hostAndLayOut(QueuePanel().padding().nowPlayingEnvironment(app: app, harness: harness))
        addTeardownBlock { @MainActor in host.view.window?.isHidden = true }

        // Remove the second duplicate (context occurrence).
        XCTAssertEqual(player.remove(at: 3), .done)
        XCTAssertEqual(player.songs.compactMap(\.queueEntryId), Array(expectedEntryIds.prefix(3)))
        XCTAssertEqual(try XCTUnwrap(player.queueUndo?.entryIds), [expectedEntryIds[3]])

        let undoButton = await host.view.control(identifier: "queue.undo", label: L10n.undo)
        let button = try XCTUnwrap(undoButton, "undo button not rendered: \(host.view.renderedLabels)")
        XCTAssertTrue(host.view.renderedLabels.contains(L10n.queueUndoRemovedSong(dupContext.title)))
        XCTAssertTrue(button.accessibilityActivate(), "tapping the Undo button failed")

        await waitUntil("undo restores the second duplicate") {
            player.queueUndo == nil && player.songs.count == 4
        }
        XCTAssertEqual(player.songs.compactMap(\.queueEntryId), expectedEntryIds)
        XCTAssertEqual(player.songs[1].queueTier, .userQueue)
        XCTAssertEqual(player.songs[3].queueTier, .context)
        XCTAssertEqual(harness.engine.currentItem?.id, playingItemId)
        XCTAssertEqual(observer.starts, startsBeforeEdit, "undo must not restart the playing deck")
        XCTAssertTrue(player.isPlaying)
    }

    func testQueuePanelClearBulkRemoveAndExpirationOnReplacementAndParty() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        let player = harness.player
        let observer = StartCountObserver()
        player.addObserver(observer)

        let now = try harness.song("qu-now", seconds: 8)
        let c1 = try harness.song("qu-c1", seconds: 8)
        let u1 = try harness.song("qu-u1", seconds: 8)
        let u2 = try harness.song("qu-u2", seconds: 8)

        player.play([now, c1])
        await waitUntil("the track plays") { player.isPlaying && observer.starts == 1 }
        player.addToQueue([u1, u2])
        await waitUntil("the user queue has two tracks") { player.sections.user.count == 2 }
        let fullEntryIds = player.songs.compactMap(\.queueEntryId)
        let playingItemId = try XCTUnwrap(harness.engine.currentItem?.id)

        let host = hostAndLayOut(QueuePanel().padding().nowPlayingEnvironment(app: app, harness: harness))
        addTeardownBlock { @MainActor in host.view.window?.isHidden = true }

        // Clear user queue -> localized bar -> tap Undo -> restored intact.
        XCTAssertEqual(player.clearQueue(), .done)
        XCTAssertTrue(player.sections.user.isEmpty)
        let clearControl = await host.view.control(identifier: "queue.undo", label: L10n.undo)
        let clearUndoButton = try XCTUnwrap(
            clearControl,
            "clear undo button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(host.view.renderedLabels.contains(L10n.queueUndoClearedQueue))
        XCTAssertTrue(clearUndoButton.accessibilityActivate())
        await waitUntil("clear undo restores user queue") {
            player.queueUndo == nil && player.songs.count == 4
        }
        XCTAssertEqual(player.songs.compactMap(\.queueEntryId), fullEntryIds)
        XCTAssertEqual(player.songs[1].queueTier, .userQueue)
        XCTAssertEqual(player.songs[2].queueTier, .userQueue)
        XCTAssertEqual(harness.engine.currentItem?.id, playingItemId)
        XCTAssertEqual(observer.starts, 1)

        // Bulk remove -> localized count -> tap Undo -> restored intact.
        XCTAssertEqual(player.remove(at: IndexSet([1, 3])), .done)
        XCTAssertEqual(player.songs.count, 2)
        let bulkControl = await host.view.control(identifier: "queue.undo", label: L10n.undo)
        let bulkUndoButton = try XCTUnwrap(
            bulkControl,
            "bulk undo button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(host.view.renderedLabels.contains(L10n.queueUndoRemovedCount(2)))
        XCTAssertTrue(bulkUndoButton.accessibilityActivate())
        await waitUntil("bulk undo restores both removed rows") {
            player.queueUndo == nil && player.songs.count == 4
        }
        XCTAssertEqual(player.songs.compactMap(\.queueEntryId), fullEntryIds)
        XCTAssertEqual(player.songs[1].queueTier, .userQueue)
        XCTAssertEqual(player.songs[3].queueTier, .context)
        XCTAssertEqual(observer.starts, 1)

        // Clear played history -> localized bar -> tap Undo -> history restored without restarting.
        harness.settings.showQueueHistory = true
        XCTAssertEqual(player.jump(to: 1), .done)
        await waitUntil("second track is playing") { player.currentSong?.videoId == u1.videoId }
        let startsAfterJump = observer.starts
        let jumpedItemId = try XCTUnwrap(harness.engine.currentItem?.id)
        let withHistoryEntryIds = player.songs.compactMap(\.queueEntryId)
        XCTAssertEqual(player.clearPlayedHistory(), .done)
        XCTAssertEqual(player.currentIndex, 0)
        let historyControl = await host.view.control(identifier: "queue.undo", label: L10n.undo)
        let historyUndoButton = try XCTUnwrap(
            historyControl,
            "history undo button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(host.view.renderedLabels.contains(L10n.queueUndoClearedHistory))
        XCTAssertTrue(historyUndoButton.accessibilityActivate())
        await waitUntil("history undo restores played entry") {
            player.queueUndo == nil && player.currentIndex == 1
        }
        XCTAssertEqual(player.songs.compactMap(\.queueEntryId), withHistoryEntryIds)
        XCTAssertEqual(harness.engine.currentItem?.id, jumpedItemId)
        XCTAssertEqual(observer.starts, startsAfterJump)

        // Queue replacement expires undo immediately.
        XCTAssertEqual(player.remove(at: 1), .done)
        XCTAssertNotNil(player.queueUndo)
        player.play([try harness.song("qu-replacement", seconds: 8)])
        await waitUntil("replacement queue clears undo") {
            player.queueUndo == nil && !host.view.renderedIdentifiers.contains("queue.undoBar")
        }

        // Party takeover expires undo immediately.
        player.addToQueue([try harness.song("qu-extra", seconds: 8)])
        await waitUntil("extra row queued") { player.sections.user.count == 1 }
        XCTAssertEqual(player.remove(at: 1), .done)
        XCTAssertNotNil(player.queueUndo)
        player.queue.party = AutoplayPartyContext(
            code: "PARTY9",
            yourMemberId: "listener",
            members: [.init(memberId: "host", isHost: true), .init(memberId: "listener")],
            hostOnlyControl: true,
            controlsLocked: true
        )
        await waitUntil("party takeover hides undo bar") {
            player.queueUndo == nil && !host.view.renderedIdentifiers.contains("queue.undoBar")
        }
    }
}
