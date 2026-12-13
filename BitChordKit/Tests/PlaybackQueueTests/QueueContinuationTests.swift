import BitChordCore
import XCTest

@testable import PlaybackQueue

/// Tests for `QueueContinuation` and playlist continuation loading during playback (T16).
@MainActor
final class QueueContinuationTests: XCTestCase {

    // MARK: - Helper Fake Page Loader

    final class FakePageLoader: @unchecked Sendable {
        struct LoadError: Error {}

        private let lock = NSLock()
        private var pages: [String: QueueContinuation.Page] = [:]
        private var failures: [String: Int] = [:]
        private var gates: [String: RadioGate] = [:]
        private var requestedTokens: [String] = []

        func setPage(_ token: String, songs: [Song], continuation: String? = nil) {
            lock.withLock {
                pages[token] = QueueContinuation.Page(songs: songs, continuation: continuation)
            }
        }

        func setFailure(_ token: String, times: Int = .max) {
            lock.withLock { failures[token] = times }
        }

        func setGate(_ token: String, _ gate: RadioGate?) {
            lock.withLock { gates[token] = gate }
        }

        var requests: [String] { lock.withLock { requestedTokens } }

        func load(token: String) async throws -> QueueContinuation.Page {
            let gate = lock.withLock {
                requestedTokens.append(token)
                return gates[token]
            }
            await gate?.wait()
            return try lock.withLock {
                if let remaining = failures[token], remaining > 0 {
                    failures[token] = remaining == .max ? .max : remaining - 1
                    throw LoadError()
                }
                return pages[token] ?? QueueContinuation.Page(songs: [], continuation: nil)
            }
        }
    }

    private func makeController(
        autoplay: Bool = true,
        radio: FakeRadioSource? = nil
    ) -> PlaybackQueueController {
        let controller = PlaybackQueueController(
            settings: makeSettings(autoplay: autoplay),
            radioSource: radio
        )
        controller.autoplayEmptyRefreshDelay = .milliseconds(10)
        return controller
    }

    // MARK: - Pure Policy & Tracking Tests

    func testPageBeforeRadio() {
        XCTAssertEqual(QueueContinuation.mayStartRadio(hasManual: false, pendingPage: true, exhausted: false), false)
        XCTAssertEqual(QueueContinuation.mayStartRadio(hasManual: true, pendingPage: false, exhausted: true), false)
        XCTAssertEqual(QueueContinuation.mayStartRadio(hasManual: true, pendingPage: true, exhausted: false), false)
        XCTAssertEqual(QueueContinuation.mayStartRadio(hasManual: false, pendingPage: false, exhausted: false), false)
        XCTAssertEqual(QueueContinuation.mayStartRadio(hasManual: false, pendingPage: false, exhausted: true), true)
    }

    func testStalePagesCannotReplaceAChangedAlbum() async {
        // Pure state check: generation and browseId mismatches are rejected.
        var state = QueueContinuation(
            generation: 2,
            browseId: "MPREb_albumB",
            nextToken: "b-page-2",
            seenTokens: [],
            isLoading: false,
            isExhausted: false
        )
        XCTAssertFalse(
            state.applySuccess(
                token: "a-page-2",
                nextContinuation: "a-page-3",
                expectedGeneration: 1,
                expectedBrowseId: "MPREb_albumA"
            ))
        XCTAssertFalse(
            state.applySuccess(
                token: "b-page-2",
                nextContinuation: nil,
                expectedGeneration: 1,
                expectedBrowseId: "MPREb_albumB"
            ))
        XCTAssertEqual(state.nextToken, "b-page-2")
        XCTAssertFalse(state.isExhausted)

        // End-to-end controller check: Album A page 2 is delayed while user switches to Album B.
        let loaderA = FakePageLoader()
        let gateA = RadioGate()
        loaderA.setGate("a-t2", gateA)
        loaderA.setPage("a-t2", songs: [testSong("a3"), testSong("a4")], continuation: nil)

        let loaderB = FakePageLoader()
        loaderB.setPage("b-t2", songs: [testSong("b3")], continuation: nil)

        let controller = makeController(autoplay: false)
        let albumA = QueueSource(title: "Album A", type: .browse, id: "MPREb_albumA")
        let albumB = QueueSource(title: "Album B", type: .browse, id: "MPREb_albumB")

        controller.playFrom(
            [testSong("a1"), testSong("a2")],
            index: 1,
            source: albumA,
            continuation: QueueContinuation.Source(
                browseId: "MPREb_albumA",
                nextToken: "a-t2",
                loadPage: { try await loaderA.load(token: $0) }
            )
        )
        await waitUntil { loaderA.requests == ["a-t2"] }

        // Switch to Album B before Album A's delayed page 2 resolves.
        controller.playFrom(
            [testSong("b1"), testSong("b2")],
            index: 0,
            source: albumB,
            continuation: QueueContinuation.Source(
                browseId: "MPREb_albumB",
                nextToken: "b-t2",
                loadPage: { try await loaderB.load(token: $0) }
            )
        )
        await controller.waitForContinuation()

        // Now release Album A's late response: it must be ignored completely.
        gateA.release()
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertEqual(controller.state.ids, ["b1", "b2", "b3"])
        XCTAssertEqual(controller.continuation?.browseId, "MPREb_albumB")
        XCTAssertEqual(controller.continuation?.isExhausted, true)
    }

    // MARK: - Delayed Page 2, Play Next Priority, and Confirmed Exhaustion Radio

    func testDelayedPageTwoLetsPlayNextWinThenAppendsOnceAndStartsRadioOnlyWhenExhausted() async {
        let loader = FakePageLoader()
        let gate = RadioGate()
        loader.setGate("t2", gate)
        // Include a duplicate of page 1 ("p1") to verify deduping, plus two fresh page-2 tracks.
        loader.setPage("t2", songs: [testSong("p1"), testSong("p3"), testSong("p4")], continuation: nil)

        let radio = FakeRadioSource()
        radio.setStation("p2", station("rp", count: 3))
        radio.setStation("m1", station("rm1_", count: 3))
        radio.setStation("m2", station("rm", count: 3))
        radio.setStation("p4", station("r4", count: 3))

        let controller = makeController(autoplay: true, radio: radio)
        let source = QueueSource(title: "Paged Playlist", type: .browse, id: "VLPL_PAGED")

        // Start at the end of page 1 ("p2") while page 2 is delayed.
        controller.playFrom(
            [testSong("p1"), testSong("p2")],
            index: 1,
            source: source,
            continuation: QueueContinuation.Source(
                browseId: "VLPL_PAGED",
                nextToken: "t2",
                loadPage: { try await loader.load(token: $0) }
            )
        )
        await waitUntil { loader.requests == ["t2"] }
        await Task.yield()

        // Radio must NOT start while page 2 is still pending.
        XCTAssertTrue(radio.requests.isEmpty)
        XCTAssertEqual(controller.continuation?.isLoading, true)
        XCTAssertEqual(controller.continuation?.isExhausted, false)

        // Insert Play Next while page 2 is delayed.
        XCTAssertEqual(controller.playNext(testSong("m1")), .added(count: 1))
        XCTAssertEqual(controller.state.ids, ["p1", "p2", "m1"])
        XCTAssertEqual(controller.state.songs[2].queueTier, .userQueue)

        // End of page 1 finishes before page 2 resolves: Play Next ("m1") plays first.
        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 2))
        XCTAssertEqual(controller.state.currentSong?.videoId, "m1")
        XCTAssertTrue(radio.requests.isEmpty, "radio still blocked while page 2 is pending")

        // Add a second manual track ahead of page 2 to verify manual items consume before radio.
        XCTAssertEqual(controller.playNext(testSong("m2")), .added(count: 1))

        // Resolve page 2 while "m1" is playing and "m2" is in .userQueue.
        gate.release()
        await controller.waitForContinuation()

        // Page 2 appends once after manual items (.userQueue), deduped, with fresh entry IDs.
        XCTAssertEqual(controller.state.ids, ["p1", "p2", "m1", "m2", "p3", "p4"])
        XCTAssertEqual(
            controller.state.songs.map(\.queueTier),
            [.context, .context, .userQueue, .userQueue, .context, .context]
        )
        let entryIds = controller.state.songs.compactMap(\.queueEntryId)
        XCTAssertEqual(entryIds.count, 6)
        XCTAssertEqual(Set(entryIds).count, 6)
        XCTAssertEqual(controller.continuation?.isExhausted, true)

        // Radio must still wait while manual track "m2" remains ahead (hasManual == true).
        await controller.waitForAutoplay()
        XCTAssertTrue(radio.requests.isEmpty)

        // Consume "m2": now no manual items remain and continuation is confirmed exhausted.
        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 3))
        XCTAssertEqual(controller.state.currentSong?.videoId, "m2")
        await controller.waitForAutoplay()
        XCTAssertEqual(radio.requests, ["m2"])
        XCTAssertEqual(
            controller.state.ids,
            ["p1", "p2", "m1", "m2", "p3", "p4", "rm1", "rm2", "rm3"]
        )

        // Advancing into page 2 ("p3") prunes played .userQueue entries so repeat-all only loops context.
        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 2))
        XCTAssertEqual(controller.state.currentSong?.videoId, "p3")
        XCTAssertEqual(controller.state.ids, ["p1", "p2", "p3", "p4", "rm1", "rm2", "rm3"])
    }

    // MARK: - Cycle Detection

    func testRepeatedContinuationTokenMarksExhaustedWithoutLooping() async {
        let loader = FakePageLoader()
        loader.setPage("t1", songs: [testSong("p2")], continuation: "t2")
        loader.setPage("t2", songs: [testSong("p3")], continuation: "t1")

        let radio = FakeRadioSource()
        radio.setStation("p1", station("r", count: 2))

        let controller = makeController(autoplay: true, radio: radio)
        controller.playFrom(
            [testSong("p1")],
            index: 0,
            source: QueueSource(title: "Cyclic", type: .browse, id: "VLPL_CYCLE"),
            continuation: QueueContinuation.Source(
                browseId: "VLPL_CYCLE",
                nextToken: "t1",
                loadPage: { try await loader.load(token: $0) }
            )
        )
        await controller.waitForContinuation()
        await controller.waitForAutoplay()

        XCTAssertEqual(loader.requests, ["t1", "t2"])
        XCTAssertEqual(controller.continuation?.seenTokens, ["t1", "t2"])
        XCTAssertNil(controller.continuation?.nextToken)
        XCTAssertEqual(controller.continuation?.isExhausted, true)
        XCTAssertEqual(controller.state.ids, ["p1", "p2", "p3", "r1", "r2"])
    }

    // MARK: - Failure & Retry

    func testFailedPageDoesNotExhaustAndAllowsRetryWithoutDuplicates() async {
        let loader = FakePageLoader()
        loader.setPage("t2", songs: [testSong("p2"), testSong("p3")], continuation: "t3")
        loader.setFailure("t3", times: 1)
        loader.setPage("t3", songs: [testSong("p2"), testSong("p3"), testSong("p4")], continuation: nil)

        let radio = FakeRadioSource()
        radio.setStation("p2", station("r", count: 2))
        radio.setStation("p3", station("r", count: 2))

        let controller = makeController(autoplay: true, radio: radio)
        let recorder = ItemChangeRecorder()
        recorder.attach(to: controller)

        controller.playFrom(
            [testSong("p1")],
            index: 0,
            source: QueueSource(title: "Retry Playlist", type: .browse, id: "VLPL_RETRY"),
            continuation: QueueContinuation.Source(
                browseId: "VLPL_RETRY",
                nextToken: "t2",
                loadPage: { try await loader.load(token: $0) }
            )
        )
        await controller.waitForContinuation()
        await controller.waitForAutoplay()

        // Page 2 ("t2") succeeded, page 3 ("t3") failed once: must NOT be exhausted or start radio.
        XCTAssertEqual(loader.requests, ["t2", "t3"])
        XCTAssertEqual(controller.state.ids, ["p1", "p2", "p3"])
        XCTAssertEqual(controller.continuation?.nextToken, "t3")
        XCTAssertEqual(controller.continuation?.isExhausted, false)
        XCTAssertEqual(controller.continuation?.isLoading, false)
        XCTAssertEqual(controller.continuation?.lastLoadFailed, true)
        XCTAssertTrue(radio.requests.isEmpty, "failed page must not trigger radio")

        // Advance to "p2": retry loads "t3" without duplicating p2/p3, then confirms exhaustion and starts radio.
        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 1))
        await controller.waitForContinuation()
        await controller.waitForAutoplay()
        XCTAssertEqual(loader.requests, ["t2", "t3", "t3"])
        XCTAssertEqual(controller.state.ids, ["p1", "p2", "p3", "p4", "r1", "r2"], "no duplicate p2/p3 on retry")
        XCTAssertEqual(controller.continuation?.isExhausted, true)
    }

    func testExplicitRetryOnLastTrackLoadsPageAndResumesPlayback() async {
        let loader = FakePageLoader()
        loader.setFailure("t2", times: 1)
        loader.setPage("t2", songs: [testSong("p2"), testSong("p3")], continuation: nil)

        let controller = makeController(autoplay: false)
        let recorder = ItemChangeRecorder()
        recorder.attach(to: controller)

        controller.playFrom(
            [testSong("p1")],
            index: 0,
            source: QueueSource(title: "Retry At End", type: .browse, id: "VLPL_RETRY_END"),
            continuation: QueueContinuation.Source(
                browseId: "VLPL_RETRY_END",
                nextToken: "t2",
                loadPage: { try await loader.load(token: $0) }
            )
        )
        await controller.waitForContinuation()
        XCTAssertEqual(controller.continuation?.lastLoadFailed, true)
        XCTAssertEqual(controller.continuation?.isExhausted, false)

        // Last track ends while page 2 had failed: trackDidFinish retries page 2 and plays p2 on arrival.
        XCTAssertEqual(controller.trackDidFinish(), .ended)
        await controller.waitForContinuation()
        XCTAssertEqual(loader.requests, ["t2", "t2"])
        XCTAssertEqual(controller.state.ids, ["p1", "p2", "p3"])
        XCTAssertEqual(controller.state.currentSong?.videoId, "p2")
        XCTAssertEqual(recorder.last?.playback, .play)
        XCTAssertEqual(controller.continuation?.isExhausted, true)
    }

    // MARK: - Repeat-All at Page Boundary

    func testRepeatAllAtPageBoundaryLoadsOrWrapsWithoutPrematureRadio() async {
        // Case 1: Page 2 is delayed when reaching the end of page 1 under repeat-all -> wraps cleanly,
        // then page 2 resolves and appends once without premature radio.
        let loader = FakePageLoader()
        let gate = RadioGate()
        loader.setGate("t2", gate)
        loader.setPage("t2", songs: [testSong("p3"), testSong("p4")], continuation: nil)

        let radio = FakeRadioSource()
        radio.setStation("p2", station("r", count: 3))
        radio.setStation("p1", station("r", count: 3))

        let controller = makeController(autoplay: true, radio: radio)
        controller.setRepeatMode(.all)
        controller.playFrom(
            [testSong("p1"), testSong("p2")],
            index: 1,
            source: QueueSource(title: "Repeat Playlist", type: .browse, id: "VLPL_REP"),
            continuation: QueueContinuation.Source(
                browseId: "VLPL_REP",
                nextToken: "t2",
                loadPage: { try await loader.load(token: $0) }
            )
        )
        await waitUntil { loader.requests == ["t2"] }

        // Finish p2 while page 2 is delayed: repeat-all wraps cleanly back to index 0 (p1).
        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 0))
        XCTAssertEqual(controller.state.currentSong?.videoId, "p1")
        XCTAssertTrue(radio.requests.isEmpty)

        // Page 2 resolves: appends once after p2; then playback advances through p2, p3, p4 and wraps to p1.
        gate.release()
        await controller.waitForContinuation()
        await controller.waitForAutoplay()
        XCTAssertEqual(controller.state.ids, ["p1", "p2", "p3", "p4"])
        XCTAssertTrue(radio.requests.isEmpty)

        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 1)) // p2
        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 2)) // p3
        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 3)) // p4
        XCTAssertEqual(controller.trackDidFinish(), .advanced(index: 0)) // wraps to p1
        XCTAssertEqual(controller.state.currentSong?.videoId, "p1")

        // Case 2: Page 2 resolves while on p2 before track finishes -> advances into p3 instead of wrapping early.
        let loader2 = FakePageLoader()
        loader2.setPage("t2", songs: [testSong("q3"), testSong("q4")], continuation: nil)
        let controller2 = makeController(autoplay: true, radio: radio)
        controller2.setRepeatMode(.all)
        controller2.playFrom(
            [testSong("q1"), testSong("q2")],
            index: 1,
            source: QueueSource(title: "Repeat Immediate", type: .browse, id: "VLPL_REP2"),
            continuation: QueueContinuation.Source(
                browseId: "VLPL_REP2",
                nextToken: "t2",
                loadPage: { try await loader2.load(token: $0) }
            )
        )
        await controller2.waitForContinuation()
        XCTAssertEqual(controller2.state.ids, ["q1", "q2", "q3", "q4"])
        XCTAssertEqual(controller2.trackDidFinish(), .advanced(index: 2))
        XCTAssertEqual(controller2.state.currentSong?.videoId, "q3")
        XCTAssertTrue(radio.requests.isEmpty)
    }

    func testRepeatAllWithRotatedHistoryInsertsContinuationBeforeCycleTail() async {
        let loader = FakePageLoader()
        let gate = RadioGate()
        loader.setGate("t2", gate)
        loader.setPage("t2", songs: [testSong("p29"), testSong("p30")], continuation: nil)

        let controller = makeController(autoplay: false)
        controller.setRepeatMode(.all)
        let page1 = (1...28).map { testSong("p\($0)") }
        // Start at index 17 so 11 context songs remain ahead (< 12 -> triggers t2) and advancing past
        // index 25 rotates p1, p2 to the tail while t2 is still delayed.
        controller.playFrom(
            page1,
            index: 17,
            source: QueueSource(title: "Long Repeat", type: .browse, id: "VLPL_LONG_REP"),
            continuation: QueueContinuation.Source(
                browseId: "VLPL_LONG_REP",
                nextToken: "t2",
                loadPage: { try await loader.load(token: $0) }
            )
        )
        await waitUntil { loader.requests == ["t2"] }

        // Advance past QueueHistory.maxEntries (25) so p1 and p2 rotate to the cycle tail.
        for _ in 0..<10 {
            controller.trackDidFinish()
        }
        XCTAssertEqual(controller.state.currentSong?.videoId, "p28")
        XCTAssertEqual(controller.state.upcomingIds, ["p1", "p2"])

        // Page 2 arrives: p29 and p30 must insert ahead of rotated [p1, p2].
        gate.release()
        await controller.waitForContinuation()
        XCTAssertEqual(controller.state.upcomingIds, ["p29", "p30", "p1", "p2"])
    }

    func testContinuationWithShuffleEnabledPreservesCanonicalUnshuffledOrder() async {
        let loader = FakePageLoader()
        loader.setPage("t2", songs: [testSong("p3"), testSong("p4")], continuation: nil)

        let controller = makeController(autoplay: false)
        controller.shuffler = { Array($0.reversed()) }
        controller.enableShuffleForNextQueue()
        controller.playFrom(
            [testSong("p1"), testSong("p2")],
            index: 0,
            source: QueueSource(title: "Shuffled Paged", type: .browse, id: "VLPL_SHUF"),
            continuation: QueueContinuation.Source(
                browseId: "VLPL_SHUF",
                nextToken: "t2",
                loadPage: { try await loader.load(token: $0) }
            )
        )
        await controller.waitForContinuation()

        XCTAssertEqual(controller.state.ids, ["p1", "p2", "p4", "p3"])
        controller.toggleShuffle()
        XCTAssertEqual(controller.state.ids, ["p1", "p2", "p3", "p4"])
    }
}
