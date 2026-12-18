import AVFoundation
import AudioCache
import Automix
import BitChordCore
import Foundation
import ListenTogether
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Sources
import XCTest

@testable import BitChord

// MARK: - Listen Together

@MainActor
final class ListenTogetherWiringTests: XCTestCase {
    private func partyState(
        code: String = "ABC123", hostOnly: Bool = true, youAreHost: Bool = false
    ) -> PartySessionState {
        let host = PartyMember(memberId: "m-host", displayName: "Host", isHost: true, connected: true)
        let you = PartyMember(memberId: "m-you", displayName: "You", isHost: youAreHost, connected: true)
        var playback = PartyPlayback()
        playback.autoplayEnabled = false
        let items = [
            PartyTrack(videoId: "partyTrack0", title: "Zero", artist: "A", durationMs: 200_000),
            PartyTrack(videoId: "partyTrack1", title: "One", artist: "B", durationMs: 180_000),
            PartyTrack(videoId: "partyTrack2", title: "Two", artist: "C", durationMs: 190_000, fromAutoplay: true)
        ]
        return PartySessionState(
            code: code, you: you, members: [host, you], hostOnlyControl: hostOnly, playback: playback,
            queue: PartyQueue(seq: 3, index: 0, items: items), connection: .live)
    }

    func testPartyStateReachesTheQueueContext() {
        let context = ListenTogetherSession.context(from: partyState())

        XCTAssertEqual(context.code, "ABC123")
        XCTAssertEqual(context.yourMemberId, "m-you")
        XCTAssertEqual(context.members.map(\.memberId), ["m-host", "m-you"])
        XCTAssertEqual(context.members.first?.isHost, true)
        XCTAssertFalse(context.partyAutoplayEnabled, "the party's AutoPlay switch, not this phone's")
        XCTAssertTrue(context.hostOnlyControl)
        XCTAssertTrue(context.controlsLocked, "a listener in a locked party")
        XCTAssertEqual(
            context.upcomingTracks.map(\.videoId), ["partyTrack1", "partyTrack2"],
            "the party's queue after its current track")
        XCTAssertEqual(context.upcomingTracks.map(\.queueTier), [.userQueue, .autoplay])
        XCTAssertEqual(AutoplayPolicy.supplierId(party: context), "m-host")

        XCTAssertFalse(
            ListenTogetherSession.context(from: partyState(youAreHost: true)).controlsLocked,
            "the host is never locked out")
        XCTAssertEqual(ListenTogetherSession.context(from: PartySessionState()), .solo)
    }

    func testJoiningAndLeavingStartsAndStopsTheSyncAndGivesTheQueueBack() async throws {
        let stash = PartyPersonalQueueStash(store: JSONFileStore(directory: makeTemporaryDirectory(self)))
        let harness = PlayerHarness(test: self, partyStash: stash)
        let songs = try (1...2).map { try harness.song("personal000\($0)") }
        harness.player.play(songs, startAt: 1)
        await waitUntil("playing") { harness.engine.isPlaying }
        let client = PartyClient(
            store: PartyServerStore(
                files: JSONFileStore(directory: makeTemporaryDirectory(self)), defaultServer: "http://127.0.0.1:9"))
        let sync = PartySyncCoordinator(
            client: client, bridge: PartyPlaybackBridge(player: harness.player),
            stash: PartyQueueStashAdapter(queue: harness.queue, player: harness.player))
        let session = ListenTogetherSession(client: client, sync: sync, player: harness.player)

        await session.apply(partyState())

        XCTAssertTrue(session.isSyncing, "the sync coordinator starts on joining")
        XCTAssertEqual(harness.queue.party.code, "ABC123", "the party reaches the queue")
        XCTAssertTrue(harness.player.controlsLocked)
        XCTAssertTrue(harness.player.isInParty)
        XCTAssertTrue(harness.engine.transitionsSuspended, "every device changes track together: no crossfades")
        XCTAssertNotNil(stash.load(), "the personal queue is put aside")
        XCTAssertFalse(harness.player.next(), "a locked listener can't skip")

        // The party's queue replaces this device's while in it.
        harness.queue.setItems(
            [Song(videoId: "partyTrack0", title: "Zero", artist: "A")], startIndex: 0, playback: .pause)

        await session.apply(PartySessionState())

        XCTAssertFalse(session.isSyncing, "the sync coordinator stops on leaving")
        XCTAssertEqual(harness.queue.party, .solo)
        XCTAssertFalse(harness.player.isInParty)
        XCTAssertFalse(harness.engine.transitionsSuspended)
        XCTAssertEqual(harness.player.songs.map(\.videoId), songs.map(\.videoId), "the personal queue comes back")
        XCTAssertEqual(harness.player.currentSong?.videoId, songs[1].videoId, "on the track it was on")
        XCTAssertNil(stash.load())
    }

    func testAPartyLeftWhileItWasStillBeingJoinedEndsSolo() async throws {
        // A kick (or the party closing) right behind the join: the leave must not be overtaken by
        // the join's own start of the sync.
        let stash = PartyPersonalQueueStash(store: JSONFileStore(directory: makeTemporaryDirectory(self)))
        let harness = PlayerHarness(test: self, partyStash: stash)
        let songs = try (1...2).map { try harness.song("kickedSong\($0)") }
        harness.player.play(songs, startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }
        let client = PartyClient(
            store: PartyServerStore(
                files: JSONFileStore(directory: makeTemporaryDirectory(self)), defaultServer: "http://127.0.0.1:9"))
        let session = ListenTogetherSession(
            client: client,
            sync: PartySyncCoordinator(
                client: client, bridge: PartyPlaybackBridge(player: harness.player),
                stash: PartyQueueStashAdapter(queue: harness.queue, player: harness.player)),
            player: harness.player)

        let join = Task { await session.apply(partyState()) }
        let leave = Task { await session.apply(PartySessionState()) }
        await join.value
        await leave.value

        XCTAssertFalse(session.isSyncing, "the sync is stopped, not restarted by the join finishing late")
        XCTAssertEqual(harness.queue.party, .solo)
        XCTAssertFalse(harness.player.isInParty)
        XCTAssertFalse(harness.engine.transitionsSuspended)
        XCTAssertEqual(harness.player.songs.map(\.videoId), songs.map(\.videoId), "the personal queue is still there")
    }

    func testAPartyMemberWhoStartedTheTrackIsNamed() async throws {
        let harness = PlayerHarness(test: self)
        let song = try harness.song("partyTrack0")
        harness.player.play([song], startAt: 0)
        let client = PartyClient(
            store: PartyServerStore(
                files: JSONFileStore(directory: makeTemporaryDirectory(self)), defaultServer: "http://127.0.0.1:9"))
        let session = ListenTogetherSession(
            client: client,
            sync: PartySyncCoordinator(client: client, bridge: PartyPlaybackBridge(player: harness.player)),
            player: harness.player)
        var state = partyState(hostOnly: false)
        state.playback.track = PartyTrack(videoId: song.videoId, title: song.title)
        state.playback.startedBy = "m-host"
        state.playback.startedByName = "Host"
        await session.apply(state)

        XCTAssertEqual(harness.player.playedBy?(song), "Host")
        await session.apply(PartySessionState())
        XCTAssertNil(harness.player.playedBy?(song))
    }

    func testLeavingPartyRestoresPersonalQueueAndSupersedesAnnualStoryRestoration() async throws {
        let stash = PartyPersonalQueueStash(store: JSONFileStore(directory: makeTemporaryDirectory(self)))
        let harness = PlayerHarness(test: self, partyStash: stash)
        let songs = try (1...2).map { try harness.song("personal000\($0)") }
        harness.player.play(songs, startAt: 1)
        await waitUntil("playing") { harness.engine.isPlaying }
        let client = PartyClient(
            store: PartyServerStore(
                files: JSONFileStore(directory: makeTemporaryDirectory(self)), defaultServer: "http://127.0.0.1:9"))
        let sync = PartySyncCoordinator(
            client: client, bridge: PartyPlaybackBridge(player: harness.player),
            stash: PartyQueueStashAdapter(queue: harness.queue, player: harness.player))
        let session = ListenTogetherSession(client: client, sync: sync, player: harness.player)

        await session.apply(partyState())
        harness.queue.setItems(
            [Song(videoId: "partyTrack0", title: "Zero", artist: "A")], startIndex: 0, playback: .play)

        let clipPlayer = YearClipPlayer { _ in nil }
        clipPlayer.beginStory(with: harness.player)
        XCTAssertFalse(clipPlayer.guardState.supersededByNewPlayback)

        await session.apply(PartySessionState())
        XCTAssertTrue(clipPlayer.guardState.supersededByNewPlayback)
        XCTAssertEqual(harness.player.songs.map(\.videoId), songs.map(\.videoId))

        clipPlayer.endStory(with: harness.player)
        XCTAssertEqual(harness.player.songs.map(\.videoId), songs.map(\.videoId))
        XCTAssertEqual(harness.player.currentSong?.videoId, songs[1].videoId)
    }
}

/// Blocks the calling thread: work that never checks for cancellation (a decode, an AVFoundation
/// load). Synchronous so the async test can call it without Swift 6's sleep-in-async warning.
func blockThread(seconds: TimeInterval) {
    let semaphore = DispatchSemaphore(value: 0)
    _ = semaphore.wait(timeout: .now() + seconds)
}

// MARK: - Read-ahead

/// Answers the audio cache's range reads for a local file, so read-ahead can be driven in a test
/// with no network. `HTTPAudioSource` fetches through `URLSession`, which won't open a `file://`
/// URL unless a protocol class claims it.
final class FileRangeProtocol: URLProtocol {
    /// Local files standing behind `http` URLs: an upgrade rendition is remote in production and
    /// the cache only warms it over HTTP, so its stub must be a URL the cache will fetch rather
    /// than a file it would never cache.
    static let lock = NSLock()
    nonisolated(unsafe) private static var remoteFiles: [String: URL] = [:]
    nonisolated(unsafe) private static var delays: [String: TimeInterval] = [:]
    nonisolated(unsafe) private static var refusals: [String: Int64] = [:]
    nonisolated(unsafe) private static var requested: [String: [Range<Int64>]] = [:]
    private let stateLock = NSLock()
    var stopped = false

    /// Answers range requests to `url` with the bytes of `file`, each answer `after` seconds late:
    /// a server slow to its first byte. A range reaching past `refusingPast` is answered 500: a
    /// server that sends the opening and then fails.
    static func serve(_ url: URL, from file: URL, after delay: TimeInterval = 0, refusingPast cut: Int64? = nil) {
        lock.withLock {
            remoteFiles[url.absoluteString] = file
            delays[url.absoluteString] = delay
            refusals[url.absoluteString] = cut
        }
    }

    /// The byte ranges asked of `url` so far, in order.
    static func requests(for url: URL) -> [Range<Int64>] {
        lock.withLock { requested[url.absoluteString] ?? [] }
    }

    /// The local file `serve(_:from:)` registered for `url`, if any.
    static func file(behind url: URL) -> URL? {
        guard url.scheme == "http" || url.scheme == "https" else { return nil }
        return lock.withLock { remoteFiles[url.absoluteString] }
    }

    override static func canInit(with request: URLRequest) -> Bool {
        guard let url = request.url else { return false }
        return url.isFileURL || file(behind: url) != nil
    }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let delay = request.url.map { url in Self.lock.withLock { Self.delays[url.absoluteString] ?? 0 } } ?? 0
        guard delay > 0 else { return answer() }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.stateLock.withLock({ self.stopped }) else { return }
            self.answer()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: work)
    }

    func answer() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let file = url.isFileURL ? url : Self.file(behind: url)
        guard let file, let data = try? Data(contentsOf: file) else {
            client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
            return
        }
        let total = Int64(data.count)
        let range = request.value(forHTTPHeaderField: "Range").flatMap(Self.parseRange)
        if let range { Self.lock.withLock { Self.requested[url.absoluteString, default: []].append(range) } }
        if let cut = Self.lock.withLock({ Self.refusals[url.absoluteString] }),
            min(range?.upperBound ?? total, total) > cut
        {
            if let refused = HTTPURLResponse(
                url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "0"])
            {
                client?.urlProtocol(self, didReceive: refused, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var headers: [String: String] = ["Accept-Ranges": "bytes", "Content-Type": "audio/mp4"]
        let status: Int
        let body: Data
        if let range {
            let lower = min(range.lowerBound, total)
            let upper = min(range.upperBound, total)
            body = data.subdata(in: Int(lower)..<Int(upper))
            status = 206
            headers["Content-Range"] = "bytes \(lower)-\(max(lower, upper - 1))/\(total)"
        } else {
            body = data
            status = 200
        }
        headers["Content-Length"] = String(body.count)
        guard
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        stateLock.withLock { stopped = true }
    }

    /// A session that routes the cache's range reads through this protocol.
    static func session() -> URLSession {
        let configuration = BitChordHTTP.makeConfiguration()
        configuration.protocolClasses = [FileRangeProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func parseRange(_ header: String) -> Range<Int64>? {
        guard header.hasPrefix("bytes=") else { return nil }
        let parts = header.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let start = Int64(parts[0]) else { return nil }
        if parts[1].isEmpty { return start..<Int64.max }
        guard let end = Int64(parts[1]) else { return nil }
        return start..<(end + 1)
    }
}

/// The queue hands the cache the tracks ahead of the one playing, the cache fetches the next one
/// whole, and a reorder or a stop moves the target. Exercised through the real
/// `PlayerController`, a real `AudioStreamCache` and a resolver whose only source is local bytes.
@MainActor
final class ReadAheadWiringTests: XCTestCase {

    nonisolated static let queueOnly = StreamRequest.playback(.lossless, directSource: .queueOnly)

}
