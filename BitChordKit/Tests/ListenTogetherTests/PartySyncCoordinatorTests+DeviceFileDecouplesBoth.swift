import BitChordCore
import BitChordTestSupport
import XCTest

@testable import ListenTogether

extension PartySyncCoordinatorTests {

    func testDeviceFileDecouplesBothDirections() async throws {
        let track = PartyTestFixtures.track("a")
        let (client, bridge, coordinator) = try await setup(
            playback: PartyPlayback(seq: 2, track: track, isPlaying: true, positionMs: 1_000),
            bridgeSnapshot: PartyPlayerSnapshot(
                songs: [song("content://media/1")], currentIndex: 0, positionMs: 1_000, isPlaying: true))
        await coordinator.reconcile(party: client.state)
        XCTAssertFalse(bridge.commands.contains("load"))
    }

    func testEnteringAPartyStashesTheIndexOfTheCurrentSongWithDeviceFilesLeftOut() async throws {
        let (store, _) = try PartyTestFixtures.makeStore()
        let client = PartyTestFixtures.makeClient(store: store)
        let bridge = FakePartyBridge(
            snapshot: PartyPlayerSnapshot(
                songs: [song("content://media/1"), song("a"), song("b"), song("c")], currentIndex: 2, positionMs: 1_000,
                isPlaying: true))
        let stash = FakePartyStash()
        let coordinator = PartySyncCoordinator(client: client, bridge: bridge, stash: stash)
        await coordinator.notePartyCodeChanged(previous: nil, current: "J4M001")
        XCTAssertEqual(["a", "b", "c"], stash.stashed?.songs.map(\.videoId))
        XCTAssertEqual(1, stash.stashed?.index)
    }

    func testLockedListenerPausedLocallyStaysPausedWhenThePartyChangesTrack() async throws {
        let (client, bridge, coordinator) = try await setup(
            playback: PartyPlayback(seq: 2, track: PartyTestFixtures.track("a"), isPlaying: true, positionMs: 1_000),
            hostOnly: true,
            bridgeSnapshot: PartyPlayerSnapshot(
                songs: [song("a")], currentIndex: 0, positionMs: 1_000, isPlaying: true))
        _ = await coordinator.onLockedTransport(playing: false)
        var party = await client.state
        party.playback.seq = 3
        party.playback.track = PartyTestFixtures.track("b")
        party.clockSynced = true
        await coordinator.reconcile(party: party)
        XCTAssertEqual("b", bridge.loaded.first?.tracks.first?.videoId)
        XCTAssertEqual(false, bridge.loaded.first?.startPlaying)
    }

    func testLeavingDropsALocalPauseSoTheNextLockedPartyIsFollowed() async throws {
        let (client, bridge, coordinator) = try await setup(
            playback: PartyPlayback(seq: 2, track: PartyTestFixtures.track("a"), isPlaying: true, positionMs: 1_000),
            hostOnly: true,
            bridgeSnapshot: PartyPlayerSnapshot(
                songs: [song("a")], currentIndex: 0, positionMs: 1_000, isPlaying: true))
        _ = await coordinator.onLockedTransport(playing: false)
        await coordinator.notePartyCodeChanged(previous: "J4M001", current: nil)
        // Next locked party: its host pauses while this device plays.
        bridge.current?.isPlaying = true
        bridge.commands = []
        var party = await client.state
        party.playback.isPlaying = false
        await coordinator.reconcile(party: party)
        XCTAssertTrue(bridge.commands.contains("pause"))
    }

    func testQuietWindowLiftsOnceTheLocalControlsComeBack() async throws {
        let track = PartyTestFixtures.track("a")
        let (client, bridge, coordinator) = try await setup(
            playback: PartyPlayback(seq: 2, track: track, isPlaying: true, positionMs: 1_000, anchorMs: 1_000),
            bridgeSnapshot: PartyPlayerSnapshot(
                songs: [song("a")], currentIndex: 0, positionMs: 1_050, isPlaying: false))
        let published = PublishedActions()
        await client.setControlSink { published.append($0.action) }
        await coordinator.noteLocalIntent()
        let sent = await client.waitUntil(timeoutSeconds: 5) { _ in published.values.count == 2 }
        XCTAssertTrue(sent)
        // Both echoes are in, and somebody else has since moved the paused party on.
        var party = await client.state
        party.queue.seq += 1
        party.playback.seq = 4
        party.playback.isPlaying = false
        party.playback.positionMs = 9_000
        // Well inside the 4.5 s quiet window an unanswered control would hold.
        let updatedParty = party
        let synced = await eventually(timeout: .seconds(2), pollInterval: .milliseconds(25)) {
            if bridge.commands.contains("seek:9000") { return true }
            await coordinator.reconcile(party: updatedParty)
            return bridge.commands.contains("seek:9000")
        }
        XCTAssertTrue(synced)
        XCTAssertTrue(bridge.commands.contains("seek:9000"))
    }

    /// Polls for a command for less than one tick (`PartyLimits.tickMs`, 700 ms), by the clock
    /// rather than by iterations so a slow sleep cannot stretch it, so only a reconcile driven by
    /// the state change itself can satisfy it.
    private func commandWithinATick(_ command: String, on bridge: FakePartyBridge) async throws -> Bool {
        await eventually(timeout: .milliseconds(400), pollInterval: .milliseconds(20)) {
            bridge.commands.contains(command)
        }
    }

    func testTheFirstPongStartsADeviceThatJoinedAPlayingPartyWithoutWaitingForATick() async throws {
        let (client, bridge, coordinator) = try await setup(
            playback: PartyPlayback(
                seq: 2, track: PartyTestFixtures.track("a"), isPlaying: true, positionMs: 1_000, anchorMs: 1_000),
            bridgeSnapshot: PartyPlayerSnapshot(
                songs: [song("a")], currentIndex: 0, positionMs: 1_050, isPlaying: false))
        await coordinator.start()
        await client.receiveForTesting(#"{"type":"pong","clientMs":10000,"serverMs":50000}"#)
        let started = try await commandWithinATick("play", on: bridge)
        await coordinator.stop()
        XCTAssertTrue(started)
    }

    func testARemoteControlIsFollowedAtOnceAndEndsTheQuietWindowOnTheEcho() async throws {
        let (client, bridge, coordinator) = try await setup(
            playback: PartyPlayback(
                seq: 2, track: PartyTestFixtures.track("a"), isPlaying: true, positionMs: 1_000, anchorMs: 1_000),
            bridgeSnapshot: PartyPlayerSnapshot(
                songs: [song("a")], currentIndex: 0, positionMs: 1_050, isPlaying: false))
        let published = PublishedActions()
        await client.setControlSink { published.append($0.action) }
        await coordinator.noteLocalIntent()
        let sent = await client.waitUntil(timeoutSeconds: 5) { _ in published.values.count == 2 }
        XCTAssertTrue(sent)
        // Started only now, so the first tick is still 700 ms away when the echoes arrive.
        await coordinator.start()
        // Both echoes land, the second carrying a pause somebody else pressed: the quiet window
        // (4.5 s) would otherwise keep this device deaf to it.
        await client.receiveForTesting(#"{"type":"queue","queue":{"seq":1,"index":-1,"items":[]}}"#)
        await client.receiveForTesting(
            #"""
            {"type":"state","playback":{"seq":4,"track":{"videoId":"a"},"queueSeq":1,"queueIndex":\#
            -1,"isPlaying":false,"positionMs":9000,"anchorMs":1000}}
            """#
        )
        let followed = try await commandWithinATick("seek:9000", on: bridge)
        await coordinator.stop()
        XCTAssertTrue(followed)
    }
}

extension PartyClient {
    func setControlSink(_ sink: @escaping @Sendable (PartyControlMessage) -> Void) {
        controlSinkForTesting = sink
    }
}

/// Sendable action ledger for `@Sendable` control sinks.
final class PublishedActions: @unchecked Sendable {
    let lock = NSLock()
    private var _values: [PartyControlAction] = []
    private var _messages: [PartyControlMessage] = []

    var values: [PartyControlAction] {
        lock.withLock { _values }
    }

    var messages: [PartyControlMessage] {
        lock.withLock { _messages }
    }

    func append(_ action: PartyControlAction) {
        lock.withLock { _values.append(action) }
    }

    func append(_ message: PartyControlMessage) {
        lock.withLock {
            _values.append(message.action)
            _messages.append(message)
        }
    }
}
