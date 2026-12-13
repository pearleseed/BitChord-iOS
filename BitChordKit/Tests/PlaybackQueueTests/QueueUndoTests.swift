import BitChordCore
import BitChordTestSupport
import XCTest

@testable import PlaybackQueue

@MainActor
final class QueueUndoTests: XCTestCase {

    private var settings: AppSettings!
    private var controller: PlaybackQueueController!
    private var recorder: ItemChangeRecorder!

    override func setUp() async throws {
        await MainActor.run {
            settings = makeSettings()
            controller = PlaybackQueueController(settings: settings)
            recorder = ItemChangeRecorder()
            recorder.attach(to: controller)
        }
    }

    func testDuplicateOccurrence() {
        XCTAssertEqual(QueueUndo.restore(current: ["a1", "b"], removed: "a2", at: 1), ["a1", "a2", "b"])
    }

    func testRestoreClampsBoundsAndIgnoresAlreadyPresentOccurrence() {
        XCTAssertEqual(QueueUndo.restore(current: ["a1", "b"], removed: "a0", at: -4), ["a0", "a1", "b"])
        XCTAssertEqual(QueueUndo.restore(current: ["a1", "b"], removed: "c1", at: 99), ["a1", "b", "c1"])
        XCTAssertEqual(QueueUndo.restore(current: ["a1", "b"], removed: "a1", at: 1), ["a1", "b"])
    }

    func testUndoExpiresWhenPartyTakesOver() throws {
        controller.setItems([testSong("now"), testSong("u1", tier: .userQueue), testSong("c1")], startIndex: 0)
        XCTAssertEqual(controller.removeFromQueue(at: 1), .done)
        let captured = try XCTUnwrap(controller.undoToken)

        controller.party = AutoplayPartyContext(
            code: "PARTY1",
            yourMemberId: "listener",
            members: [.init(memberId: "host", isHost: true), .init(memberId: "listener")],
            hostOnlyControl: false,
            controlsLocked: false
        )

        XCTAssertNil(controller.undoToken)
        XCTAssertNotEqual(controller.queueRevision, captured.revision)
        XCTAssertEqual(controller.undoQueueEdit(), .ignored)
        XCTAssertEqual(controller.undoQueueEdit(using: captured), .ignored)
        XCTAssertEqual(controller.state.ids, ["now", "c1"])

        // Party edits must not leave a personal-queue undo token behind.
        XCTAssertEqual(controller.removeFromQueue(at: 1), .done)
        XCTAssertNil(controller.undoToken)

        // Locking controls while already in a party also expires any pending undo token.
        controller.party = .solo
        controller.setItems([testSong("now"), testSong("u2", tier: .userQueue)], startIndex: 0)
        XCTAssertEqual(controller.removeFromQueue(at: 1), .done)
        XCTAssertNotNil(controller.undoToken)
        controller.party = AutoplayPartyContext(
            code: "PARTY2",
            yourMemberId: "me",
            members: [.init(memberId: "host", isHost: true), .init(memberId: "me")],
            hostOnlyControl: true,
            controlsLocked: true
        )
        XCTAssertNil(controller.undoToken)
        XCTAssertEqual(controller.undoQueueEdit(), .refusedByHost)
    }

    func testUndoRestoresSecondDuplicateOccurrenceAndTierWithoutRestartingPlayback() throws {
        let firstDup = testSong("dup", tier: .userQueue, entryId: "dup-1")
        let secondDup = testSong("dup", tier: .context, entryId: "dup-2")
        controller.setItems(
            [testSong("now", entryId: "np"), firstDup, testSong("mid", entryId: "m"), secondDup],
            startIndex: 0)
        recorder.reset()

        XCTAssertEqual(controller.removeFromQueue(at: 3), .done)
        XCTAssertEqual(controller.state.songs.compactMap(\.queueEntryId), ["np", "dup-1", "m"])
        let token = try XCTUnwrap(controller.undoToken)
        XCTAssertEqual(token.entries.map(\.index), [3])
        XCTAssertEqual(token.entries.map(\.tier), [.context])
        XCTAssertEqual(token.entryIds, ["dup-2"])

        XCTAssertEqual(controller.undoQueueEdit(), .done)
        XCTAssertEqual(controller.state.songs.compactMap(\.queueEntryId), ["np", "dup-1", "m", "dup-2"])
        XCTAssertEqual(controller.state.songs[1].queueTier, .userQueue)
        XCTAssertEqual(controller.state.songs[3].queueTier, .context)
        XCTAssertEqual(controller.state.currentSong?.queueEntryId, "np")
        XCTAssertTrue(recorder.changes.isEmpty, "restoring a removed row must not restart the playing deck")
        XCTAssertNil(controller.undoToken)
    }

    func testBulkRemoveAndUndoRestoresOrderedPositionsAndTiers() throws {
        controller.setItems(
            [
                testSong("now", entryId: "e0"),
                testSong("u1", tier: .userQueue, entryId: "e1"),
                testSong("c1", tier: .context, entryId: "e2"),
                testSong("u2", tier: .userQueue, entryId: "e3"),
                testSong("a1", tier: .autoplay, entryId: "e4")
            ],
            startIndex: 0
        )
        recorder.reset()

        XCTAssertEqual(controller.removeFromQueue(at: IndexSet([1, 3])), .done)
        XCTAssertEqual(controller.state.songs.compactMap(\.queueEntryId), ["e0", "e2", "e4"])
        let token = try XCTUnwrap(controller.undoToken)
        XCTAssertEqual(token.entries.map(\.index), [1, 3])
        XCTAssertEqual(token.entries.map(\.tier), [.userQueue, .userQueue])

        XCTAssertEqual(controller.undoQueueEdit(), .done)
        XCTAssertEqual(controller.state.songs.compactMap(\.queueEntryId), ["e0", "e1", "e2", "e3", "e4"])
        XCTAssertEqual(controller.state.songs.map(\.queueTier), [.context, .userQueue, .context, .userQueue, .autoplay])
        XCTAssertTrue(recorder.changes.isEmpty)
    }

    func testClearUserQueueAndClearPlayedHistoryUndoWithoutRestartingDeck() throws {
        controller.setItems(
            [
                testSong("h1", entryId: "h1"),
                testSong("h2", entryId: "h2"),
                testSong("now", entryId: "np"),
                testSong("u1", tier: .userQueue, entryId: "u1"),
                testSong("c1", tier: .context, entryId: "c1"),
                testSong("u2", tier: .userQueue, entryId: "u2")
            ],
            startIndex: 2
        )
        recorder.reset()

        XCTAssertEqual(controller.clearUserQueue(), .done)
        XCTAssertEqual(controller.state.songs.compactMap(\.queueEntryId), ["h1", "h2", "np", "c1"])
        XCTAssertEqual(controller.undoQueueEdit(), .done)
        XCTAssertEqual(controller.state.songs.compactMap(\.queueEntryId), ["h1", "h2", "np", "u1", "c1", "u2"])
        XCTAssertEqual(controller.state.songs[3].queueTier, .userQueue)
        XCTAssertEqual(controller.state.songs[5].queueTier, .userQueue)
        XCTAssertTrue(recorder.changes.isEmpty)

        XCTAssertEqual(controller.clearPlayedHistory(), .done)
        XCTAssertEqual(controller.state.songs.compactMap(\.queueEntryId), ["np", "u1", "c1", "u2"])
        XCTAssertEqual(controller.state.currentIndex, 0)
        XCTAssertEqual(controller.undoQueueEdit(), .done)
        XCTAssertEqual(controller.state.songs.compactMap(\.queueEntryId), ["h1", "h2", "np", "u1", "c1", "u2"])
        XCTAssertEqual(controller.state.currentIndex, 2)
        XCTAssertEqual(controller.state.currentSong?.queueEntryId, "np")
        XCTAssertTrue(recorder.changes.isEmpty)
    }

    func testUndoTokenIsOneShotLatestOnlyAndInvalidatedByReplacement() throws {
        controller.setItems(
            [testSong("now", entryId: "e0"), testSong("x", entryId: "e1"), testSong("y", entryId: "e2")],
            startIndex: 0
        )
        XCTAssertEqual(controller.removeFromQueue(at: 1), .done)
        let firstToken = try XCTUnwrap(controller.undoToken)

        // A second remove supersedes the first token.
        XCTAssertEqual(controller.removeFromQueue(at: 1), .done)
        let secondToken = try XCTUnwrap(controller.undoToken)
        XCTAssertNotEqual(firstToken.id, secondToken.id)
        XCTAssertEqual(controller.undoQueueEdit(using: firstToken), .ignored)

        // Single consumption expires the second token.
        XCTAssertEqual(controller.undoQueueEdit(), .done)
        XCTAssertNil(controller.undoToken)
        XCTAssertEqual(controller.undoQueueEdit(), .ignored)
        XCTAssertEqual(controller.undoQueueEdit(using: secondToken), .ignored)

        // Replacing the queue via setItems / playFrom / playSong invalidates undo and bumps revision.
        for replacer in [
            { (c: PlaybackQueueController) in c.setItems([testSong("r1")], startIndex: 0) },
            { (c: PlaybackQueueController) in
                c.playFrom([testSong("r2")], index: 0, source: QueueSource(title: "Album", type: .browse, id: "A"))
            },
            { (c: PlaybackQueueController) in
                c.playSong(testSong("r3"), source: QueueSource(title: "Search", type: .search))
            }
        ] {
            controller.setItems([testSong("now"), testSong("drop")], startIndex: 0)
            XCTAssertEqual(controller.removeFromQueue(at: 1), .done)
            let token = try XCTUnwrap(controller.undoToken)
            replacer(controller)
            XCTAssertNil(controller.undoToken)
            XCTAssertNotEqual(controller.queueRevision, token.revision)
            XCTAssertEqual(controller.undoQueueEdit(), .ignored)
            XCTAssertEqual(controller.undoQueueEdit(using: token), .ignored)
        }
    }

    func testPlayNextAcrossPageBoundaryUndoSecondDuplicateAndRestart() async throws {
        let dir = try makeTemporaryDirectory()
        let store = LastPlayedStore(store: JSONFileStore(directory: dir))
        controller = PlaybackQueueController(settings: settings, lastPlayed: store)
        recorder = ItemChangeRecorder()
        recorder.attach(to: controller)

        var p1Song = testSong("s1")
        p1Song.setVideoId = "sv-1"
        var mutableDup = testSong("dup")
        mutableDup.setVideoId = "sv-dup-context"
        let p2Dup = mutableDup
        var mutableTail = testSong("s2")
        mutableTail.setVideoId = "sv-2"
        let p2Tail = mutableTail

        let source = QueueSource(title: "Playlist", type: .browse, id: "VL1")
        let continuation = QueueContinuation.Source(
            browseId: "VL1",
            nextToken: "page2",
            loadPage: { token in
                XCTAssertEqual(token, "page2")
                return QueueContinuation.Page(songs: [p2Dup, p2Tail], continuation: nil)
            }
        )

        controller.playFrom([p1Song], index: 0, source: source, continuation: continuation)
        await controller.waitForContinuation()
        XCTAssertEqual(controller.state.ids, ["s1", "dup", "s2"])

        // Queue Play Next with the same videoId ("dup"): two distinct occurrences with distinct tiers.
        XCTAssertEqual(controller.playNext(testSong("dup")), .added(count: 1))
        XCTAssertEqual(controller.state.ids, ["s1", "dup", "dup", "s2"])
        let userEntryId = try XCTUnwrap(controller.state.songs[1].queueEntryId)
        let contextEntryId = try XCTUnwrap(controller.state.songs[2].queueEntryId)
        XCTAssertNotEqual(userEntryId, contextEntryId)
        XCTAssertEqual(controller.state.songs[1].queueTier, .userQueue)
        XCTAssertEqual(controller.state.songs[2].queueTier, .context)

        controller.recordPlayhead(positionMs: 12_345, isPlaying: true)
        recorder.reset()

        // Remove the second duplicate (context occurrence from page 2), then undo.
        XCTAssertEqual(controller.removeFromQueue(at: 2), .done)
        XCTAssertEqual(
            controller.state.songs.compactMap(\.queueEntryId),
            [
                controller.state.songs[0].queueEntryId!,
                userEntryId,
                controller.state.songs[2].queueEntryId!
            ])
        XCTAssertEqual(controller.undoQueueEdit(), .done)
        XCTAssertTrue(recorder.changes.isEmpty)

        XCTAssertEqual(controller.state.songs[1].queueEntryId, userEntryId)
        XCTAssertEqual(controller.state.songs[1].queueTier, .userQueue)
        XCTAssertEqual(controller.state.songs[2].queueEntryId, contextEntryId)
        XCTAssertEqual(controller.state.songs[2].queueTier, .context)

        // Restart into a fresh controller backed by the same LastPlayedStore.
        controller.flushPersistence(positionMs: 12_345, isPlaying: true)
        let relaunched = PlaybackQueueController(
            settings: settings,
            lastPlayed: LastPlayedStore(store: JSONFileStore(directory: dir))
        )
        let relaunchRecorder = ItemChangeRecorder()
        relaunchRecorder.attach(to: relaunched)
        XCTAssertTrue(relaunched.restore())

        XCTAssertEqual(relaunched.state.songs.count, 4)
        XCTAssertEqual(relaunched.state.songs[1].queueEntryId, userEntryId)
        XCTAssertEqual(relaunched.state.songs[1].queueTier, .userQueue)
        XCTAssertEqual(relaunched.state.songs[2].queueEntryId, contextEntryId)
        XCTAssertEqual(relaunched.state.songs[2].queueTier, .context)
        XCTAssertEqual(relaunchRecorder.last?.startPositionMs, 12_345)
        XCTAssertEqual(relaunchRecorder.last?.reason, .restored)
    }

    func testUndoAfterSkippingForwardKeepsUpcomingRestoredEntryAheadOfCurrentTrack() {
        controller.setItems(
            [
                testSong("now", entryId: "e0"),
                testSong("u1", tier: .userQueue, entryId: "e1"),
                testSong("c1", entryId: "e2")
            ],
            startIndex: 0
        )
        XCTAssertEqual(controller.removeFromQueue(at: 1), .done)
        XCTAssertEqual(controller.skipToNext(), .done)
        XCTAssertEqual(controller.state.currentSong?.queueEntryId, "e2")

        XCTAssertEqual(controller.undoQueueEdit(), .done)
        let currentIdx = controller.state.currentIndex
        XCTAssertEqual(controller.state.currentSong?.queueEntryId, "e2")
        let restoredIdx = controller.state.songs.firstIndex { $0.queueEntryId == "e1" }
        XCTAssertNotNil(restoredIdx)
        XCTAssertGreaterThan(restoredIdx!, currentIdx, "upcoming entry must not be inserted into played history")
    }

    func testUndoAfterRemovingOnlyTrackRestoresQueueAndReloadsItem() {
        controller.setItems([testSong("solo", entryId: "only")], startIndex: 0)
        recorder.reset()
        XCTAssertEqual(controller.removeFromQueue(at: 0), .done)
        XCTAssertTrue(controller.state.isEmpty)
        XCTAssertNil(recorder.last?.song)

        XCTAssertEqual(controller.undoQueueEdit(), .done)
        XCTAssertEqual(controller.state.songs.compactMap(\.queueEntryId), ["only"])
        XCTAssertEqual(recorder.last?.song?.queueEntryId, "only")
        XCTAssertEqual(recorder.last?.reason, .queueEdit)
    }

    func testUndoInvalidatesOnPlayNextAddToQueueMoveInQueueAndToggleShuffle() throws {
        let userMutations: [(String, (PlaybackQueueController) -> Void)] = [
            ("playNext", { c in _ = c.playNext(testSong("next-1")) }),
            ("addToQueue", { c in _ = c.addToQueue(testSong("queued-1")) }),
            ("moveInQueue", { c in _ = c.moveInQueue(from: 1, to: 2) }),
            ("toggleShuffle", { c in c.toggleShuffle() })
        ]

        for (label, mutate) in userMutations {
            controller.settings.shuffleEnabled = false
            controller.setItems(
                [
                    testSong("now", entryId: "e0"),
                    testSong("c1", entryId: "e1"),
                    testSong("c2", entryId: "e2"),
                    testSong("drop", entryId: "e3")
                ],
                startIndex: 0
            )
            XCTAssertEqual(controller.removeFromQueue(at: 3), .done)
            let token = try XCTUnwrap(controller.undoToken, "\(label): expected undo token")

            mutate(controller)

            XCTAssertNil(controller.undoToken, "\(label) must invalidate undo token")
            XCTAssertNotEqual(controller.queueRevision, token.revision, "\(label) must bump queueRevision")
            XCTAssertEqual(controller.undoQueueEdit(), .ignored, "\(label) must reject undo")
            XCTAssertEqual(controller.undoQueueEdit(using: token), .ignored, "\(label) must reject stale token")
        }
    }

    func testUndoSurvivesBackgroundContinuationPageAppends() async throws {
        let continuation = QueueContinuation.Source(
            browseId: "VL-undo-cont",
            nextToken: "p2",
            loadPage: { token in
                XCTAssertEqual(token, "p2")
                try? await Task.sleep(for: .milliseconds(30))
                return QueueContinuation.Page(songs: [testSong("c3"), testSong("c4")], continuation: nil)
            }
        )

        controller.playFrom(
            [testSong("now"), testSong("u1"), testSong("c2")],
            index: 0,
            source: QueueSource(title: "Playlist", type: .browse, id: "VL-undo-cont"),
            continuation: continuation
        )
        XCTAssertEqual(controller.removeFromQueue(at: 1), .done)
        let token = try XCTUnwrap(controller.undoToken)

        await controller.waitForContinuation()

        XCTAssertEqual(controller.state.ids, ["now", "c2", "c3", "c4"])
        XCTAssertEqual(controller.undoToken, token, "background continuation load must keep undo bar intact")
        XCTAssertEqual(controller.undoQueueEdit(), .done)
        XCTAssertEqual(controller.state.ids, ["now", "u1", "c2", "c3", "c4"])
    }
}
