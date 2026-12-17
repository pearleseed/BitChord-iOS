import BitChordCore
import Foundation
import Integrations
import Playback
import XCTest

@testable import BitChord

/// End-to-end tests for `DiscordPresenceObserver`, `DiscordPresenceClient`, and `DiscordGatewaySocket`
/// covering stale gateway callbacks, suspended sends/artwork fetches, disable/logout races,
/// customization updates, token swaps, and foreground reconciliation.
@MainActor
final class PresenceResumeTests: XCTestCase {
    private let songA = Song(
        videoId: "vid-a", title: "Track A", artist: "Artist A",
        thumbnailUrl: "https://artwork.test/a.jpg", durationText: "3:00"
    )
    private let songB = Song(
        videoId: "vid-b", title: "Track B", artist: "Artist B",
        thumbnailUrl: "https://artwork.test/b.jpg", durationText: "4:00"
    )
    private let songC = Song(
        videoId: "vid-c", title: "Track C", artist: "Artist C",
        thumbnailUrl: "https://artwork.test/c.jpg", durationText: "3:30"
    )

    func testLatestPresenceOnly() async throws {
        let settings = makeAccountTestSettings()
        settings.discordToken = "token-1"
        settings.discordRpcEnabled = true
        settings.discordUseDetails = true
        settings.discordStatus = "idle"
        settings.discordActivityType = "listening"
        settings.discordActivityName = "Night Drive"
        settings.discordButton1Visible = true
        settings.discordButton1Text = "Hear {song_name}"
        settings.discordButton2Visible = false
        settings.discordShowAudioQuality = true

        let artworkGate = ControllableArtworkProtocol.Gate()
        let gateway = ControllableGateway()
        let statsB = PlaybackStats(itemID: "item-b", codec: "flac", sampleRateHz: 96_000, channels: 2, bitDepth: 24)

        let observer = DiscordPresenceObserver(
            settings: settings,
            speed: { 1.0 },
            stats: { song in song.videoId == "vid-b" ? statsB : nil },
            makeClient: { token in
                let socket = gateway.makeSocket(token: token)
                return DiscordPresenceClient(token: token, session: artworkGate.makeSession(), socket: socket)
            }
        )

        // 1. Start Track A while gateway has not delivered READY yet, pause, break connectivity,
        //    skip to Track B, then return online and deliver READY.
        observer.playback(
            didStart: songA, durationMs: 180_000, isPlaying: true,
            previous: nil, previousListened: false, previousPositionMs: 0
        )
        try await gateway.waitForConnectionCount(1)
        await gateway.deliverHello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)

        observer.playback(didChangePlaying: false, song: songA, positionMs: 15_000, durationMs: 180_000)
        await gateway.setOffline(true)
        await gateway.dropFromServer(on: 0)

        let beforePlayBMs = Int64(Date().timeIntervalSince1970 * 1_000)
        observer.playback(
            didStart: songB, durationMs: 240_000, isPlaying: true,
            previous: songA, previousListened: false, previousPositionMs: 15_000
        )
        observer.playback(progress: songB, positionMs: 42_000, durationMs: 240_000, isPlaying: true)

        await gateway.setOffline(false)
        try await gateway.waitForConnectionCount(2)
        await gateway.deliverHello(on: 1)
        try await gateway.waitForOp(.identify, on: 1)
        await gateway.deliverReady(on: 1)

        try await eventually("only Track B presence is published") {
            await gateway.allSentPresences().contains { $0.activities?.first??.details == "Track B" }
        }
        try await Task.sleep(nanoseconds: 100_000_000)

        let phase1Presences = await gateway.allSentPresences()
        let phase1Titles = phase1Presences.compactMap { $0.activities?.first??.details }
        XCTAssertEqual(phase1Titles, ["Track B"], "stale Track A must never be published after pause/offline/skip")

        let publishedB = try XCTUnwrap(phase1Presences.last)
        XCTAssertEqual(publishedB.status, "idle")
        let activityB = try XCTUnwrap(publishedB.activities?.first ?? nil)
        XCTAssertEqual(activityB.name, "Night Drive")
        XCTAssertEqual(activityB.state, "Artist B")
        XCTAssertEqual(activityB.statusDisplayType, DiscordStatusDisplayType.details.rawValue)
        XCTAssertEqual(activityB.buttons, ["Hear Track B"])
        XCTAssertEqual(activityB.assets?.largeText, DiscordCard.audioQualityLine(statsB, enabled: true))
        let stamps = try XCTUnwrap(activityB.timestamps)
        let start = try XCTUnwrap(stamps.start)
        let end = try XCTUnwrap(stamps.end)
        XCTAssertEqual(end - start, 240_000)
        XCTAssertGreaterThanOrEqual(start, beforePlayBMs - 5_000)

        // 2. Suspend artwork fetch for Track C, then disable RPC, verify clear + close,
        //    resolve the suspended artwork fetch + any delayed READY, and assert no activity is republished.
        artworkGate.suspend(urlContaining: "c.jpg")
        observer.playback(
            didStart: songC, durationMs: 210_000, isPlaying: true,
            previous: songB, previousListened: true, previousPositionMs: 42_000
        )
        try await artworkGate.waitForSuspended(urlContaining: "c.jpg")
        await gateway.clearRecordedPresences()

        settings.discordRpcEnabled = false
        try await eventually("transport 1 closed after disabling RPC") {
            await gateway.isClosed(on: 1)
        }
        let sentBeforeRelease = await gateway.allSentPresences()
        XCTAssertTrue(
            sentBeforeRelease.allSatisfy { ($0.activities ?? []).isEmpty },
            "disabling RPC must only clear, never publish an activity"
        )

        artworkGate.release(urlContaining: "c.jpg")
        await gateway.deliverReady(on: 1)
        try await Task.sleep(nanoseconds: 150_000_000)

        let postDisableActivities = await gateway.allSentPresences().flatMap { $0.activities ?? [] }
        XCTAssertTrue(
            postDisableActivities.isEmpty,
            "suspended Track C or delayed READY must not publish after disable"
        )

        // Also verify logout (`clearDiscordAccount`) clears + closes and ignores subsequent progress ticks.
        settings.discordRpcEnabled = true
        let connectionsBeforeReenable = await gateway.connectionCount()
        observer.playback(
            didStart: songB, durationMs: 240_000, isPlaying: true,
            previous: nil, previousListened: false, previousPositionMs: 0
        )
        try await gateway.waitForConnectionCount(connectionsBeforeReenable + 1)
        let connIdx2 = connectionsBeforeReenable
        await gateway.deliverHello(on: connIdx2)
        try await gateway.waitForOp(.identify, on: connIdx2)
        await gateway.deliverReady(on: connIdx2)
        try await eventually("Track B published on re-enable") {
            await gateway.allSentPresences().contains { $0.activities?.first??.details == "Track B" }
        }

        await gateway.clearRecordedPresences()
        settings.clearDiscordAccount()
        try await eventually("transport closed after logout") {
            await gateway.isClosed(on: connIdx2)
        }
        observer.playback(progress: songB, positionMs: 50_000, durationMs: 240_000, isPlaying: true)
        observer.reconcileForeground()
        try await Task.sleep(nanoseconds: 150_000_000)

        let postLogoutActivities = await gateway.allSentPresences().flatMap { $0.activities ?? [] }
        XCTAssertTrue(postLogoutActivities.isEmpty, "no activity may be published after logout")
        let countAfterLogout = await gateway.connectionCount()
        XCTAssertEqual(countAfterLogout, connIdx2 + 1, "logout must not open a new gateway connection")

        // 3. Foreground recovery reconnects and reconciles only active Track B with elapsed position,
        //    and stays cleared when paused or logged out.
        settings.discordToken = "token-2"
        observer.playback(
            didStart: songB, durationMs: 240_000, isPlaying: true,
            previous: nil, previousListened: false, previousPositionMs: 0
        )
        observer.playback(progress: songB, positionMs: 30_000, durationMs: 240_000, isPlaying: true)

        let connIdx3 = countAfterLogout
        try await gateway.waitForConnectionCount(connIdx3 + 1)
        await gateway.deliverHello(on: connIdx3)
        try await gateway.waitForOp(.identify, on: connIdx3)
        await gateway.deliverReady(on: connIdx3)
        try await eventually("initial Track B published on token-2") {
            await gateway.sentPresences(on: connIdx3).contains { $0.activities?.first??.details == "Track B" }
        }

        // Simulate socket dropping while backgrounded, then foreground return.
        await gateway.dropFromServer(on: connIdx3)
        try await eventually("dropped connection triggers reconnect") {
            await gateway.connectionCount() > connIdx3 + 1
        }
        let connIdx4 = await gateway.connectionCount() - 1
        await gateway.clearRecordedPresences()

        let beforeReconcileMs = Int64(Date().timeIntervalSince1970 * 1_000)
        observer.reconcileForeground()
        await gateway.deliverHello(on: connIdx4)
        try await gateway.waitForOp(.resume, on: connIdx4)
        await gateway.deliverResumed(on: connIdx4)

        try await eventually("foreground reconcile publishes Track B") {
            await gateway.sentPresences(on: connIdx4).contains { $0.activities?.first??.details == "Track B" }
        }
        let connIdx4Presences = await gateway.sentPresences(on: connIdx4)
        let reconciled = try XCTUnwrap(
            connIdx4Presences.last { $0.activities?.first??.details == "Track B" }
        )
        let reconciledStamps = try XCTUnwrap(reconciled.activities?.first??.timestamps)
        let reconciledStart = try XCTUnwrap(reconciledStamps.start)
        let reconciledEnd = try XCTUnwrap(reconciledStamps.end)
        XCTAssertEqual(reconciledEnd - reconciledStart, 240_000)
        XCTAssertLessThanOrEqual(
            reconciledStart, beforeReconcileMs - 25_000,
            "reconciled timestamp must preserve the 30s elapsed position"
        )

        // Pause, drop socket, reconcile foreground -> stays cleared (never republishes Track B).
        observer.playback(didChangePlaying: false, song: songB, positionMs: 35_000, durationMs: 240_000)
        try await eventually("pause clears presence on connIdx4") {
            await gateway.sentPresences(on: connIdx4).contains { ($0.activities ?? []).isEmpty }
        }
        await gateway.dropFromServer(on: connIdx4)
        try await eventually("paused reconnect opens next socket") {
            await gateway.connectionCount() > connIdx4 + 1
        }
        let connIdx5 = await gateway.connectionCount() - 1
        await gateway.clearRecordedPresences()

        observer.reconcileForeground()
        await gateway.deliverHello(on: connIdx5)
        try await gateway.waitForOp(.resume, on: connIdx5)
        await gateway.deliverResumed(on: connIdx5)
        try await Task.sleep(nanoseconds: 150_000_000)

        let pausedReconcileActivities = await gateway.sentPresences(on: connIdx5).flatMap { $0.activities ?? [] }
        XCTAssertTrue(pausedReconcileActivities.isEmpty, "foreground reconcile while paused must stay cleared")

        // Log out while paused, reconcile foreground -> closes client and does not publish.
        settings.clearDiscordAccount()
        observer.reconcileForeground()
        try await eventually("logout closes connIdx5") {
            await gateway.isClosed(on: connIdx5)
        }
    }

    func testCustomizationChangeWhilePlayingRepublishesImmediately() async throws {
        let settings = makeAccountTestSettings()
        settings.discordToken = "token-custom"
        settings.discordRpcEnabled = true
        settings.discordUseDetails = false
        settings.discordStatus = "online"

        let artworkGate = ControllableArtworkProtocol.Gate()
        let gateway = ControllableGateway()
        let observer = DiscordPresenceObserver(
            settings: settings,
            speed: { 1.0 },
            stats: { _ in nil },
            makeClient: { token in
                DiscordPresenceClient(
                    token: token, session: artworkGate.makeSession(), socket: gateway.makeSocket(token: token))
            }
        )

        observer.playback(
            didStart: songA, durationMs: 180_000, isPlaying: true,
            previous: nil, previousListened: false, previousPositionMs: 0
        )
        try await gateway.waitForConnectionCount(1)
        await gateway.deliverHello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)
        await gateway.deliverReady(on: 0)
        try await eventually("initial Track A published") {
            await gateway.sentPresences(on: 0).count == 1
        }

        settings.discordUseDetails = true
        settings.discordStatus = "dnd"
        settings.discordButton1Visible = false

        try await eventually("customization change republishes Track A") {
            await gateway.sentPresences(on: 0).last?.status == "dnd"
        }
        let updatedPresence = await gateway.sentPresences(on: 0).last
        let updated = try XCTUnwrap(updatedPresence)
        let activity = try XCTUnwrap(updated.activities?.first ?? nil)
        XCTAssertEqual(activity.statusDisplayType, DiscordStatusDisplayType.details.rawValue)
        XCTAssertEqual(activity.buttons, [DiscordPresenceClient.defaultButton2])
    }

    func testTokenSwapTearsDownPreviousClient() async throws {
        let settings = makeAccountTestSettings()
        settings.discordToken = "token-old"
        settings.discordRpcEnabled = true

        let artworkGate = ControllableArtworkProtocol.Gate()
        let gateway = ControllableGateway()
        let observer = DiscordPresenceObserver(
            settings: settings,
            speed: { 1.0 },
            stats: { _ in nil },
            makeClient: { token in
                DiscordPresenceClient(
                    token: token, session: artworkGate.makeSession(), socket: gateway.makeSocket(token: token))
            }
        )

        observer.playback(
            didStart: songA, durationMs: 180_000, isPlaying: true,
            previous: nil, previousListened: false, previousPositionMs: 0
        )
        try await gateway.waitForConnectionCount(1)
        await gateway.deliverHello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)
        await gateway.deliverReady(on: 0)
        try await eventually("old token publishes Track A") {
            await gateway.sentPresences(on: 0).contains { $0.activities?.first??.details == "Track A" }
        }

        settings.discordToken = "token-new"
        try await eventually("old client closes and new token publishes") {
            let closed = await gateway.isClosed(on: 0)
            let count = await gateway.connectionCount()
            return closed && count >= 2
        }
        await gateway.deliverHello(on: 1)
        try await gateway.waitForOp(.identify, on: 1)
        await gateway.deliverReady(on: 1)
        try await eventually("new token publishes Track A") {
            await gateway.sentPresences(on: 1).contains { $0.activities?.first??.details == "Track A" }
        }
        let tokens = await gateway.dialedTokens()
        XCTAssertEqual(tokens, ["token-old", "token-new"])
    }

    func testSuspendedTransportSendSupersededByNextTrack() async throws {
        let settings = makeAccountTestSettings()
        settings.discordToken = "token-suspend"
        settings.discordRpcEnabled = true

        let artworkGate = ControllableArtworkProtocol.Gate()
        let gateway = ControllableGateway()
        await gateway.holdNextPresenceSend()

        let observer = DiscordPresenceObserver(
            settings: settings,
            speed: { 1.0 },
            stats: { _ in nil },
            makeClient: { token in
                DiscordPresenceClient(
                    token: token, session: artworkGate.makeSession(), socket: gateway.makeSocket(token: token))
            }
        )

        observer.playback(
            didStart: songA, durationMs: 180_000, isPlaying: true,
            previous: nil, previousListened: false, previousPositionMs: 0
        )
        try await gateway.waitForConnectionCount(1)
        await gateway.deliverHello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)
        await gateway.deliverReady(on: 0)
        try await eventually("Track A presence send is suspended on transport") {
            await gateway.hasHeldSend()
        }

        observer.playback(
            didStart: songB, durationMs: 240_000, isPlaying: true,
            previous: songA, previousListened: false, previousPositionMs: 0
        )
        try await eventually("Track B is delivered even while Track A send was suspended") {
            await gateway.sentPresences(on: 0).contains { $0.activities?.first??.details == "Track B" }
        }
        await gateway.failHeldSends()
        try await Task.sleep(nanoseconds: 50_000_000)
        let lastTitle = await gateway.sentPresences(on: 0).last?.activities?.first??.details
        XCTAssertEqual(lastTitle, "Track B")
    }

    func testReconnectDuringInFlightArtworkSkipDoesNotReplayPreviousTrack() async throws {
        let settings = makeAccountTestSettings()
        settings.discordToken = "token-skip-reconnect"
        settings.discordRpcEnabled = true

        let artworkGate = ControllableArtworkProtocol.Gate()
        let gateway = ControllableGateway()
        let observer = DiscordPresenceObserver(
            settings: settings,
            speed: { 1.0 },
            stats: { _ in nil },
            makeClient: { token in
                DiscordPresenceClient(
                    token: token, session: artworkGate.makeSession(), socket: gateway.makeSocket(token: token))
            }
        )

        observer.playback(
            didStart: songA, durationMs: 180_000, isPlaying: true,
            previous: nil, previousListened: false, previousPositionMs: 0
        )
        try await gateway.waitForConnectionCount(1)
        await gateway.deliverHello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)
        await gateway.deliverReady(on: 0)
        try await eventually("Track A published on conn 0") {
            await gateway.sentPresences(on: 0).contains { $0.activities?.first??.details == "Track A" }
        }

        // Drop connectivity and skip A -> B with B's artwork suspended.
        artworkGate.suspend(urlContaining: "b.jpg")
        await gateway.dropFromServer(on: 0)
        observer.playback(
            didStart: songB, durationMs: 240_000, isPlaying: true,
            previous: songA, previousListened: false, previousPositionMs: 0
        )
        try await artworkGate.waitForSuspended(urlContaining: "b.jpg")

        // Reconnect completes RESUMED while Track B's artwork is still suspended.
        try await gateway.waitForConnectionCount(2)
        await gateway.deliverHello(on: 1)
        try await gateway.waitForOp(.resume, on: 1)
        await gateway.deliverResumed(on: 1)
        try await Task.sleep(nanoseconds: 80_000_000)

        let replayed = await gateway.sentPresences(on: 1)
        XCTAssertTrue(replayed.isEmpty, "RESUMED while Track B artwork is in flight must not replay Track A")

        artworkGate.release(urlContaining: "b.jpg")
        try await eventually("Track B published on conn 1") {
            await gateway.sentPresences(on: 1).contains { $0.activities?.first??.details == "Track B" }
        }
        let titles = await gateway.sentPresences(on: 1).compactMap { $0.activities?.first??.details }
        XCTAssertEqual(titles, ["Track B"])
    }

    func testSettingsWriteFollowedImmediatelyByPlaybackPublishesOnce() async throws {
        let settings = makeAccountTestSettings()
        settings.discordToken = ""
        settings.discordRpcEnabled = false

        let artworkGate = ControllableArtworkProtocol.Gate()
        let gateway = ControllableGateway()
        let observer = DiscordPresenceObserver(
            settings: settings,
            speed: { 1.0 },
            stats: { _ in nil },
            makeClient: { token in
                DiscordPresenceClient(
                    token: token, session: artworkGate.makeSession(), socket: gateway.makeSocket(token: token))
            }
        )

        // Write settings and immediately start playback in the same main-actor turn before
        // ChangeTracker's deferred handleSettingsChanged() runs on the next turn.
        settings.discordToken = "token-single-publish"
        settings.discordRpcEnabled = true
        observer.playback(
            didStart: songA, durationMs: 180_000, isPlaying: true,
            previous: nil, previousListened: false, previousPositionMs: 0
        )

        try await gateway.waitForConnectionCount(1)
        await gateway.deliverHello(on: 0)
        try await gateway.waitForOp(.identify, on: 0)
        await gateway.deliverReady(on: 0)
        try await eventually("Track A published") {
            await gateway.sentPresences(on: 0).contains { $0.activities?.first??.details == "Track A" }
        }
        try await Task.sleep(nanoseconds: 150_000_000)

        let presences = await gateway.sentPresences(on: 0)
        XCTAssertEqual(
            presences.compactMap { $0.activities?.first??.details },
            ["Track A"],
            "ChangeTracker turn must not cancel/republish an already-published track with identical settings"
        )
    }

    func testTeardownWhileArtworkInFlightPreventsPublish() async throws {
        let settings = makeAccountTestSettings()
        settings.discordToken = "token-teardown"
        settings.discordRpcEnabled = true

        let artworkGate = ControllableArtworkProtocol.Gate()
        let gateway = ControllableGateway()
        let observer = DiscordPresenceObserver(
            settings: settings,
            speed: { 1.0 },
            stats: { _ in nil },
            makeClient: { token in
                DiscordPresenceClient(
                    token: token, session: artworkGate.makeSession(), socket: gateway.makeSocket(token: token))
            }
        )

        artworkGate.suspend(urlContaining: "a.jpg")
        observer.playback(
            didStart: songA, durationMs: 180_000, isPlaying: true,
            previous: nil, previousListened: false, previousPositionMs: 0
        )
        try await artworkGate.waitForSuspended(urlContaining: "a.jpg")

        // Disable triggers synchronous tearDownClient() -> beginTeardown(); immediately release artwork.
        settings.discordRpcEnabled = false
        artworkGate.release(urlContaining: "a.jpg")
        try await Task.sleep(nanoseconds: 150_000_000)

        let activities = await gateway.allSentPresences().flatMap { $0.activities ?? [] }
        XCTAssertTrue(activities.isEmpty, "suspended Track A must never publish after synchronous beginTeardown")
    }

    // MARK: - Helpers

    private func eventually(
        _ what: String,
        timeout: TimeInterval = 5,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !(await condition()) {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
    }
}

// MARK: - Controllable Gateway & Transport

private actor ControllableGateway {
    private let baseURL = URL(string: "wss://gateway.test/?v=9&encoding=json")!
    private var transports: [ControllableTransport] = []
    private var tokens: [String] = []
    private var offline = false
    private var holdNextPresence = false

    nonisolated func makeSocket(token: String) -> DiscordGatewaySocket {
        DiscordGatewaySocket(
            token: token,
            gatewayURL: baseURL,
            configuration: DiscordGatewaySocket.Configuration(
                initialBackoffNanoseconds: 20_000_000,
                maxBackoffNanoseconds: 80_000_000,
                sessionWaitNanoseconds: 5_000_000_000,
                staleGraceNanoseconds: 60_000_000_000
            ),
            makeTransport: { [self] _ in try await self.dial(token: token) },
            backoffSleep: { ns in try? await Task.sleep(nanoseconds: ns) }
        )
    }

    func setOffline(_ value: Bool) { offline = value }
    func holdNextPresenceSend() { holdNextPresence = true }

    private func dial(token: String) throws -> ControllableTransport {
        if offline { throw URLError(.notConnectedToInternet) }
        let transport = ControllableTransport(holdFirstPresence: holdNextPresence)
        holdNextPresence = false
        transports.append(transport)
        tokens.append(token)
        return transport
    }

    func connectionCount() -> Int { transports.count }
    func dialedTokens() -> [String] { tokens }

    func waitForConnectionCount(
        _ count: Int, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let deadline = Date().addingTimeInterval(5)
        while transports.count < count {
            if Date() > deadline {
                XCTFail("timed out waiting for \(count) connections (got \(transports.count))", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func deliverHello(on index: Int) async {
        guard transports.indices.contains(index) else { return }
        await transports[index].push(#"{"op":10,"d":{"heartbeat_interval":41250}}"#)
    }

    func deliverReady(on index: Int) async {
        guard transports.indices.contains(index) else { return }
        await transports[index].push(
            #"{"op":0,"s":1,"t":"READY","d":{"session_id":"SID","resume_gateway_url":"wss://resume.test"}}"#
        )
    }

    func deliverResumed(on index: Int) async {
        guard transports.indices.contains(index) else { return }
        await transports[index].push(#"{"op":0,"s":2,"t":"RESUMED","d":{}}"#)
    }

    func dropFromServer(on index: Int) async {
        guard transports.indices.contains(index) else { return }
        await transports[index].closeFromServer(code: nil)
    }

    func isClosed(on index: Int) async -> Bool {
        guard transports.indices.contains(index) else { return false }
        return await transports[index].isClosed
    }

    func waitForOp(_ op: DiscordOpCode, on index: Int, file: StaticString = #filePath, line: UInt = #line) async throws
    {
        try await waitForConnectionCount(index + 1, file: file, line: line)
        let transport = transports[index]
        let deadline = Date().addingTimeInterval(5)
        while !(await transport.sentOps().contains(op)) {
            if Date() > deadline {
                XCTFail("timed out waiting for op \(op) on \(index)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func sentPresences(on index: Int) async -> [DiscordPresence] {
        guard transports.indices.contains(index) else { return [] }
        return await transports[index].sentPresences()
    }

    func allSentPresences() async -> [DiscordPresence] {
        var result: [DiscordPresence] = []
        for transport in transports {
            result.append(contentsOf: await transport.sentPresences())
        }
        return result
    }

    func clearRecordedPresences() async {
        for transport in transports {
            await transport.clearRecordedPresences()
        }
    }

    func hasHeldSend() async -> Bool {
        for transport in transports {
            let held = await transport.hasHeldSend
            if held { return true }
        }
        return false
    }

    func failHeldSends() async {
        for transport in transports {
            await transport.failHeldSends()
        }
    }
}

private actor ControllableTransport: DiscordGatewayTransport {
    private var inbox: [Result<String, Error>] = []
    private var receiveWaiter: CheckedContinuation<String, Error>?
    private var sent: [String] = []
    private var holdFirstPresence: Bool
    private var heldSends: [CheckedContinuation<Void, Error>] = []
    private(set) var isClosed = false

    init(holdFirstPresence: Bool) {
        self.holdFirstPresence = holdFirstPresence
    }

    var hasHeldSend: Bool { !heldSends.isEmpty }

    func push(_ text: String) {
        deliver(.success(text))
    }

    func closeFromServer(code: Int?) {
        deliver(.failure(DiscordTransportClosed(code: code)))
    }

    func sentOps() -> [DiscordOpCode] {
        sent.compactMap { (try? DiscordGatewayPayload.decode($0))?.operation }
    }

    func sentPresences() -> [DiscordPresence] {
        sent.compactMap { text -> DiscordPresence? in
            guard let payload = try? DiscordGatewayPayload.decode(text),
                payload.operation == .presenceUpdate,
                let payloadData = payload.payloadData,
                let data = try? JSONEncoder().encode(payloadData)
            else { return nil }
            return try? JSONDecoder().decode(DiscordPresence.self, from: data)
        }
    }

    func clearRecordedPresences() {
        sent.removeAll { text in
            (try? DiscordGatewayPayload.decode(text))?.operation == .presenceUpdate
        }
    }

    func failHeldSends() {
        let waiters = heldSends
        heldSends.removeAll()
        for waiter in waiters { waiter.resume(throwing: DiscordTransportClosed()) }
    }

    func send(_ text: String) async throws {
        if isClosed { throw DiscordTransportClosed() }
        if holdFirstPresence,
            let payload = try? DiscordGatewayPayload.decode(text),
            payload.operation == .presenceUpdate
        {
            holdFirstPresence = false
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if isClosed {
                    continuation.resume(throwing: DiscordTransportClosed())
                } else {
                    heldSends.append(continuation)
                }
            }
        }
        if isClosed { throw DiscordTransportClosed() }
        sent.append(text)
    }

    func receive() async throws -> String {
        if !inbox.isEmpty { return try inbox.removeFirst().get() }
        if isClosed { throw DiscordTransportClosed() }
        return try await withCheckedThrowingContinuation { receiveWaiter = $0 }
    }

    func close() async {
        isClosed = true
        if let receiveWaiter {
            self.receiveWaiter = nil
            receiveWaiter.resume(throwing: DiscordTransportClosed())
        }
        let waiters = heldSends
        heldSends.removeAll()
        for waiter in waiters { waiter.resume(throwing: DiscordTransportClosed()) }
    }

    private func deliver(_ item: Result<String, Error>) {
        if let receiveWaiter {
            self.receiveWaiter = nil
            receiveWaiter.resume(with: item)
        } else {
            inbox.append(item)
        }
    }
}

// MARK: - Controllable Artwork URLProtocol

private final class ControllableArtworkProtocol: URLProtocol {
    final class Gate: @unchecked Sendable {
        fileprivate static let header = "X-Controllable-Artwork-Gate"
        private static let lock = NSLock()
        nonisolated(unsafe) private static var registry: [String: WeakGate] = [:]

        private let id = UUID().uuidString
        private let lock = NSLock()
        private var suspendedSubstrings: Set<String> = []
        private var held: [(bodyURL: String, finish: @Sendable (String) -> Void)] = []

        init() {
            Self.lock.withLock { Self.registry[id] = WeakGate(self) }
        }

        deinit {
            _ = Self.lock.withLock { Self.registry.removeValue(forKey: id) }
        }

        func makeSession() -> URLSession {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ControllableArtworkProtocol.self]
            config.httpAdditionalHeaders = [Self.header: id]
            return URLSession(configuration: config)
        }

        func suspend(urlContaining substring: String) {
            _ = lock.withLock { suspendedSubstrings.insert(substring) }
        }

        func waitForSuspended(
            urlContaining substring: String, file: StaticString = #filePath, line: UInt = #line
        ) async throws {
            let deadline = Date().addingTimeInterval(5)
            while lock.withLock({ !held.contains { $0.bodyURL.contains(substring) } }) {
                if Date() > deadline {
                    XCTFail("timed out waiting for suspended artwork '\(substring)'", file: file, line: line)
                    throw CancellationError()
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        func release(urlContaining substring: String) {
            let matching: [(bodyURL: String, finish: @Sendable (String) -> Void)] = lock.withLock {
                suspendedSubstrings.remove(substring)
                let matched = held.filter { $0.bodyURL.contains(substring) }
                held.removeAll { $0.bodyURL.contains(substring) }
                return matched
            }
            for item in matching {
                item.finish("123/art")
            }
        }

        fileprivate static func gate(for request: URLRequest) -> Gate? {
            guard let id = request.value(forHTTPHeaderField: header) else { return nil }
            return lock.withLock { registry[id]?.gate }
        }

        fileprivate func handle(_ proto: ControllableArtworkProtocol, bodyText: String) {
            let shouldHold = lock.withLock {
                if suspendedSubstrings.contains(where: { bodyText.contains($0) }) {
                    nonisolated(unsafe) let protocolInstance = proto
                    held.append((bodyText, { assetPath in protocolInstance.finish(assetPath: assetPath) }))
                    return true
                }
                return false
            }
            if !shouldHold {
                proto.finish(assetPath: "123/art")
            }
        }
    }

    private final class WeakGate {
        weak var gate: Gate?
        init(_ gate: Gate) { self.gate = gate }
    }

    private let lock = NSLock()
    private var stopped = false

    override static func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: Gate.header) != nil
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let gate = Gate.gate(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let bodyData = Self.readBody(request)
        let bodyText = String(data: bodyData, encoding: .utf8) ?? ""
        gate.handle(self, bodyText: bodyText)
    }

    override func stopLoading() {
        lock.withLock { stopped = true }
    }

    func finish(assetPath: String) {
        let isStopped = lock.withLock { stopped }
        guard !isStopped, let url = request.url else { return }
        let body = Data(#"[{"url":"https://x","external_asset_path":"\#(assetPath)"}]"#.utf8)
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func readBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
