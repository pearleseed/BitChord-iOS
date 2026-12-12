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

// MARK: - Starting a track

/// A source in the list. An add-on built with a `song` holds it as one lossless row streamed from
/// `url`; anything else holds nothing.
final class StubAddon: MusicSource, @unchecked Sendable {
    let configId: String
    let kind: SourceKind
    let displayName: String
    let row: Song?
    let url: URL?
    let format: StreamFormat

    /// `format` is what its stream claims; a lossless WAV served as FLAC by default.
    init(
        _ config: SourceConfig, serving song: Song? = nil, at url: URL? = nil,
        format: StreamFormat = StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16)
    ) {
        configId = config.id
        kind = config.kind
        displayName = config.displayName
        row = song.map {
            Song(
                videoId: "\(config.id)-1", title: $0.title, artist: $0.artist, durationText: $0.durationText,
                sourceQuality: .lossless)
        }
        self.url = url
        self.format = format
    }

    func health() async -> SourceHealth { .available() }

    func search(_ query: String, limit: Int, waitForAll: Bool, tier: StreamRequest.Tier?) async throws -> [Song] {
        row.map { [$0] } ?? []
    }

    func stream(trackId: String, tier: StreamRequest.Tier) async throws -> ResolvedStream? {
        url.map {
            ResolvedStream(
                url: $0, origin: .addon, mimeType: format.isLossless == true ? "audio/wav" : "audio/mp4", format: format
            )
        }
    }
}

/// A lossless add-on holding `song` whose searches answer only once ``release()`` is called,
/// counting them.
final class HeldAddon: MusicSource, @unchecked Sendable {
    let configId = "lossless"
    let kind = SourceKind.addon
    let displayName = "Lossless add-on"
    let row: Song
    let url: URL
    let lock = NSLock()
    var released = false
    var asked = 0

    init(serving song: Song, at url: URL) {
        row = Song(
            videoId: "lossless-1", title: song.title, artist: song.artist, durationText: song.durationText,
            sourceQuality: .lossless)
        self.url = url
    }

    var searches: Int { lock.withLock { asked } }
    func release() { lock.withLock { released = true } }

    func health() async -> SourceHealth { .available() }

    func search(_ query: String, limit: Int, waitForAll: Bool, tier: StreamRequest.Tier?) async throws -> [Song] {
        lock.withLock { asked += 1 }
        // Polled, so a search the race cancels ends at once instead of holding the race open.
        while !lock.withLock({ released }) { try await Task.sleep(for: .milliseconds(20)) }
        return [row]
    }

    func stream(trackId: String, tier: StreamRequest.Tier) async throws -> ResolvedStream? {
        ResolvedStream(
            url: url, origin: .addon, mimeType: "audio/wav",
            format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16))
    }
}

@MainActor
final class StartRaceWiringTests: XCTestCase {
    /// A track starts on whichever copy sends audio first. The lossless add-on answers its
    /// search and stream lookup at once (as it does once read-ahead has asked), but its server takes
    /// 3 s to send a byte; YouTube's copy is ready in 300 ms. The start must not wait on the
    /// lossless server: YouTube's copy plays, marked below the request for the upgrade to replace.
    func testASlowLosslessServerDoesNotHoldTheStart() async throws {
        let song = Song(videoId: "slowLossless", title: "Slow Lossless", artist: "Some Artist", durationText: "0:20")
        let harness = try slowLosslessHarness(for: song)

        let tapped = ContinuousClock.now
        harness.player.play([song], startAt: 0)
        await waitUntil("audio starts", timeout: 15) { harness.engine.isPlaying }
        let firstAudio = ContinuousClock.now - tapped

        XCTAssertLessThan(firstAudio, .seconds(2), "the start waited on the lossless server")
        XCTAssertEqual(harness.player.currentStream?.origin, .youtube)
        XCTAssertEqual(harness.player.currentStream?.belowRequest, true, "the lossless copy is left to the upgrade")
    }

    /// Direct source stream's Queue only: a track tapped from outside the queue (search, an album,
    /// a link) starts on YouTube at once, as with the setting off, and the upgrade can bring the
    /// add-on's copy in. Always would hold YouTube's ready stream for the add-on's 3 s server.
    func testQueueOnlyStartsATappedTrackOnYouTubeWithoutWaitingForTheAddon() async throws {
        let song = Song(videoId: "tappedQueue", title: "Tapped Queue Only", artist: "Some Artist", durationText: "0:20")
        let harness = try slowLosslessHarness(for: song, request: { .playback(.lossless, directSource: .queueOnly) })
        // As the app wires it: a row opened while it is the current song is being played now.
        harness.factory.isPlaying = { [weak player = harness.player] in player?.currentSong?.videoId == $0 }

        let tapped = ContinuousClock.now
        harness.player.play([song], startAt: 0)
        await waitUntil("audio starts", timeout: 15) { harness.engine.isPlaying }
        let firstAudio = ContinuousClock.now - tapped

        XCTAssertLessThan(firstAudio, .seconds(2), "the tapped track waited on the add-on")
        XCTAssertEqual(harness.player.currentStream?.origin, .youtube)
        XCTAssertEqual(harness.player.currentStream?.belowRequest, true, "the add-on's copy is left to the upgrade")
    }

    /// YouTube wins the start while the lossless add-on is still searching: the add-on's
    /// lookup isn't cancelled but handed to the second look, which swaps its copy in once it lands,
    /// rather than searching the add-on again (Android `DirectSourceGate.startedOnYouTube`).
    func testTheLookupThatLostTheRaceIsSwappedInWithOneAddonSearch() async throws {
        let song = Song(videoId: "lostRace001", title: "Lost Race", artist: "Some Artist", durationText: "0:20")
        let directory = makeTemporaryDirectory(self)
        let youTube = FakeStreamResolver()
        youTube.serve(
            song.videoId, from: try TestAudio.tone(seconds: 20, in: directory, name: "lostRaceYouTube"),
            origin: .youtube)
        let addon = HeldAddon(
            serving: song, at: try TestAudio.tone(seconds: 20, format: .wav, in: directory, name: "lostRaceFlac"))
        let registry = SourceRegistry(
            store: nil,
            environment: SourceEnvironment(
                session: BitChordHTTP.session, dolbyAtmosEnabled: { false }, youTubeStreams: youTube),
            factory: { config, _ in config.kind == .addon ? addon as MusicSource : StubAddon(config) }
        )
        registry.add(
            SourceConfig(
                id: "lossless", kind: .addon, label: "Lossless add-on", baseUrl: "https://addon.test", enabled: true))
        let resolver = SourceResolver(registry: registry)
        let harness = PlayerHarness(test: self, streams: resolver)
        let stats = NerdStats()
        let search = SourceUpgradeSearch(resolver: resolver, registry: registry, request: { .playback(.lossless) })
        let upgrades = QualityUpgradeController(
            upgrade: QualityUpgrade(
                search: search, requestForNow: { .playback(.lossless) },
                streamChoice: StreamChoice(), nerdStats: stats),
            search: search, nerdStats: stats, settings: harness.settings, isPinned: { _ in false }, minRemaining: 0
        )
        harness.player.qualityUpgrades = upgrades

        harness.player.play([song], startAt: 0)
        await waitUntil("YouTube's copy plays while the add-on searches", timeout: 15) {
            harness.engine.isPlaying && upgrades.status?.phase == QualityUpgradeStatus.Phase.searching
        }
        XCTAssertEqual(harness.player.currentStream?.origin, .youtube)
        XCTAssertEqual(addon.searches, 1)

        // The add-on answers once YouTube's copy is playing, as a slow one does seconds after.
        addon.release()

        await waitUntil("the add-on's copy is swapped in", timeout: 20) {
            harness.engine.currentItem?.id.hasSuffix("#hifi") == true && harness.engine.isPlaying
        }
        XCTAssertEqual(harness.player.currentStream?.format.codec, "flac")
        XCTAssertEqual(
            addon.searches, 1, "the second look took the race's lookup instead of searching the add-on again")
    }

    /// A row played whole off the disk is adopted with a floor measured off the decoder or the
    /// entry (YouTube's Opus at about 130 kbps). The sources' search weighs a lossy copy against
    /// that floor too: it used to be asked against none, which nothing lossy clears, so a cached
    /// row could only ever be upgraded to lossless.
    func testACachedRowsSecondLookWeighsALossyCopyAgainstItsMeasuredFloor() async throws {
        let song = Song(videoId: "cachedFloor1", title: "Cached Floor", artist: "Some Artist", durationText: "0:20")
        let copy = try TestAudio.tone(seconds: 20, in: makeTemporaryDirectory(self), name: "cachedFloor320")
        let registry = SourceRegistry(
            store: nil,
            environment: SourceEnvironment(
                session: BitChordHTTP.session, dolbyAtmosEnabled: { false }, youTubeStreams: FakeStreamResolver()),
            factory: { config, _ in
                config.kind == .addon
                    ? StubAddon(config, serving: song, at: copy, format: StreamFormat(codec: "aac", kbps: 320))
                    : StubAddon(config)
            }
        )
        registry.add(
            SourceConfig(id: "lossy", kind: .addon, label: "Lossy add-on", baseUrl: "https://addon.test", enabled: true)
        )
        let search = SourceUpgradeSearch(
            resolver: SourceResolver(registry: registry), registry: registry, request: { .playback(.lossless) })
        let upgrade = QualityUpgrade(
            search: search, requestForNow: { .playback(.lossless) }, streamChoice: StreamChoice(),
            nerdStats: NerdStats())
        let adopted = upgrade.adoptUnresolved(
            song.videoId, uri: PlaybackURI.forStreaming(song, pinnedToOriginal: false),
            target: QualityUpgrade.Target(song: song), playingMime: "audio/webm", playing: StreamFormat(kbps: 130))
        XCTAssertTrue(adopted)

        let found = await upgrade.lookAgain(song.videoId, playingDurationSec: 20)

        XCTAssertEqual(found?.format.kbps, 320, "a 320 kbps copy clears a 130 kbps floor")
        XCTAssertEqual(found?.sourceConfigId, "lossy")
    }

    /// A player over the real SourceResolver, with one lossless add-on that has `song` and answers
    /// its search and stream lookup at once, but whose server takes 3 s to send a byte. YouTube's
    /// copy is ready in 300 ms.
    private func slowLosslessHarness(
        for song: Song,
        request: @escaping @Sendable () -> StreamRequest = { .playback(.lossless) }
    ) throws -> PlayerHarness {
        let directory = makeTemporaryDirectory(self)
        let cache = try makeTestCache(in: directory)
        let youTube = FakeStreamResolver()
        youTube.serve(
            song.videoId, from: try TestAudio.tone(seconds: 20, in: directory, name: "\(song.videoId)YouTube"),
            origin: .youtube)
        youTube.delay(song.videoId, by: .milliseconds(300))
        let remote = URL(string: "http://lossless.test/\(song.videoId).wav")!
        FileRangeProtocol.serve(
            remote, from: try TestAudio.tone(seconds: 20, format: .wav, in: directory, name: "\(song.videoId)Flac"),
            after: 3)
        let session = FileRangeProtocol.session()
        let registry = SourceRegistry(
            store: nil,
            environment: SourceEnvironment(session: session, dolbyAtmosEnabled: { false }, youTubeStreams: youTube),
            factory: { config, _ in
                config.kind == .addon ? StubAddon(config, serving: song, at: remote) : StubAddon(config)
            }
        )
        registry.add(
            SourceConfig(
                id: "lossless", kind: .addon, label: "Lossless add-on", baseUrl: "https://addon.test", enabled: true))
        return PlayerHarness(
            test: self, cache: cache, session: session, request: request, streams: SourceResolver(registry: registry))
    }
}
