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

extension ReadAheadWiringTests {

    /// A copy the look ahead found counts as expired past its freshness, and the byte source the
    /// track opens on finds it again, from the same source, before reading from it: a long track
    /// can outlive an add-on's URL before it hands over.
    func testACopyFoundAheadIsFoundAgainOnceStaleBeforeItIsRead() async throws {
        let directory = makeTemporaryDirectory(self)
        let cache = try makeTestCache(in: directory)
        let file = try TestAudio.tone(seconds: 5, in: directory, name: "refound")
        let live = URL(string: "http://addon.test/refound.m4a")!
        FileRangeProtocol.serve(live, from: file)
        // As good as expired (inside the margin a fetch needs), as a long track's hand-over finds it.
        let stale = ResolvedStream(
            url: URL(string: "http://addon.test/stale.m4a")!, origin: .addon, mimeType: "audio/mp4",
            expiresAt: Date().addingTimeInterval(30), sourceConfigId: "addon1")
        let resolver = SequenceResolver([
            stale, ResolvedStream(url: live, origin: .addon, mimeType: "audio/mp4", sourceConfigId: "addon1")
        ])
        let factory = PlaybackSourceFactory(
            resolver: resolver, youTube: nil, cache: cache, facts: StreamFactsBook(),
            session: FileRangeProtocol.session(),
            request: { Self.queueOnly }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        let song = Song(videoId: "refound01", title: "Refound", artist: "Artist", durationText: "0:05")

        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        let asset = try await open().asset
        _ = try? await asset.load(.duration)

        await waitUntil("the copy is read from where it was found again") {
            !FileRangeProtocol.requests(for: live).isEmpty
        }
        XCTAssertEqual(resolver.requests.count, 2, "found ahead, then found again before the first read")
        XCTAssertEqual(resolver.requests.last?.waitsForSources, true, "from the ranked sources")
        XCTAssertEqual(resolver.requests.last?.readsAheadFromSources, false, "at play-time limits")
    }

    /// A lookup's copy counts as expired once past its freshness, even when its URL doesn't say.
    func testALookAheadsCopyExpiresWithItsFreshness() async throws {
        let streams = ReadAheadStreams()
        let flac = ResolvedStream(
            url: URL(string: "https://addon.test/fresh.flac")!, origin: .addon, format: StreamFormat(codec: "flac"))
        let found = try await streams.lookUp("freshAhead", request: Self.queueOnly, atmosAllowed: true) { flac }.task
            .value
        let expiry = try XCTUnwrap(found.expiresAt)
        XCTAssertEqual(expiry.timeIntervalSinceNow, ReadAheadStreams.freshness, accuracy: 5)
    }

    /// Queue only: a row reached after the copy found for it went stale looks again and joins that
    /// lookup, rather than starting on YouTube.
    func testQueueOnlyARowWhoseFoundCopyWentStaleLooksAgain() async throws {
        let addons = FakeStreamResolver()
        let song = Song(videoId: "staleAhead01", title: "Stale Ahead", artist: "Artist", durationText: "3:00")
        addons.serve(
            song.videoId, from: URL(string: "https://addon.test/staleAhead01.flac")!,
            format: StreamFormat(codec: "flac"))
        let factory = queueOnlyFactory(addons)
        factory.isPlaying = { $0 == song.videoId }
        let old = ResolvedStream(
            url: URL(string: "https://addon.test/old.flac")!, origin: .addon, format: StreamFormat(codec: "flac"),
            expiresAt: Date().addingTimeInterval(30))
        factory.readAheadStreams.put(old, for: song.videoId, request: Self.queueOnly, atmosAllowed: true)
        XCTAssertTrue(factory.readAheadStreams.wentStale(song.videoId, request: Self.queueOnly, atmosAllowed: true))

        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        _ = try await open()
        XCTAssertEqual(addons.requests.first?.request.waitsForSources, true, "it looked again, waiting for the sources")
        XCTAssertEqual(
            factory.facts.stream(for: factory.engineItemID(for: song))?.url,
            URL(string: "https://addon.test/staleAhead01.flac")!,
            "and starts on what they found, not the stale copy")
    }

    /// Always: a track whose only whole copy on disk is YouTube's asks the ranked sources first and
    /// starts on their copy, rather than playing YouTube's off the disk and swapping mid-song
    /// (Android's `settleDirectEntry`). Off still plays it from disk, and so does a row that fell
    /// back to YouTube after its copy above YouTube broke.
    func testAlwaysAsksTheSourcesBeforePlayingYouTubesCopyFromDisk() async throws {
        let cases: [(mode: DirectSourceStream, refused: Bool)] = [(.always, false), (.off, false), (.always, true)]
        for (mode, refused) in cases {
            let cache = try makeTestCache(in: makeTemporaryDirectory(self))
            let song = Song(
                videoId: "diskYT\(mode.rawValue)\(refused)", title: "Disk YouTube", artist: "Artist",
                durationText: "3:00")
            let filled = await cache.cacheCompletely(
                .youtube(videoId: song.videoId),
                source: InMemoryAudioSource(data: Data(repeating: 7, count: 200_000), mimeType: "audio/mp4"))
            XCTAssertTrue(filled)
            let addons = FakeStreamResolver()
            addons.serve(
                song.videoId, from: URL(string: "https://addon.test/\(song.videoId).flac")!,
                format: StreamFormat(codec: "flac"))
            let factory = PlaybackSourceFactory(
                resolver: addons, youTube: FakeStreamResolver(), cache: cache, facts: StreamFactsBook(),
                request: { .playback(.lossless, directSource: mode) }, atmosAllowed: { true })
            factory.isPinnedToOriginal = { _ in false }
            factory.streamChoice = StreamChoice()
            if refused { factory.streamChoice.refuseSubstitutes(for: song.videoId) }

            guard case .resolvedAsset(let open) = factory.item(for: song).source else {
                return XCTFail("a streamed row opens an asset")
            }
            _ = try await open()
            let asksFirst = mode == .always && !refused
            XCTAssertEqual(addons.requestedIds, asksFirst ? [song.videoId] : [], "\(mode), refused: \(refused)")
            XCTAssertEqual(factory.playingFromCache(for: song.videoId), !asksFirst, "\(mode), refused: \(refused)")
            if asksFirst {
                XCTAssertEqual(
                    factory.facts.stream(for: factory.engineItemID(for: song))?.origin, .addon,
                    "it starts on the add-on's copy")
            }
        }
    }

    /// A song played from the Offline backup page starts on the copy on this device under Always,
    /// with no add-on asked first: on a slow link it sat buffering though every byte was on disk.
    func testAlwaysPlaysASongFromTheOfflineBackupPageOffTheDisk() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        var song = Song(videoId: "backupYT01", title: "Backup", artist: "Artist", durationText: "3:00")
        song.playbackSourceId = LocalBrowseID.offlineBackup
        let filled = await cache.cacheCompletely(
            .youtube(videoId: song.videoId),
            source: InMemoryAudioSource(data: Data(repeating: 7, count: 200_000), mimeType: "audio/mp4"))
        XCTAssertTrue(filled)
        let addons = FakeStreamResolver()
        addons.serve(
            song.videoId, from: URL(string: "https://addon.test/\(song.videoId).flac")!,
            format: StreamFormat(codec: "flac"))
        let factory = PlaybackSourceFactory(
            resolver: addons, youTube: FakeStreamResolver(), cache: cache, facts: StreamFactsBook(),
            request: { .playback(.lossless, directSource: .always) }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        factory.streamChoice = StreamChoice()

        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        _ = try await open()
        XCTAssertEqual(addons.requestedIds, [], "no add-on is asked before it starts")
        XCTAssertTrue(factory.playingFromCache(for: song.videoId), "it plays the copy on disk")
    }

    /// A row that resolved to an add-on's copy and later plays YouTube's whole off the disk drops
    /// what that resolve recorded: a retry of the disk copy isn't counted as dying above YouTube,
    /// and the row's next item isn't declared as the add-on's FLAC.
    func testAWholeCopyOffTheDiskDropsTheFactsOfAnEarlierResolve() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let song = Song(videoId: "staleFacts01", title: "Stale Facts", artist: "Artist", durationText: "3:00")
        let addons = FakeStreamResolver()
        addons.serve(
            song.videoId, from: URL(string: "https://addon.test/staleFacts01.flac")!,
            format: StreamFormat(codec: "flac"))
        let factory = PlaybackSourceFactory(
            resolver: addons, youTube: FakeStreamResolver(), cache: cache, facts: StreamFactsBook(),
            request: { .playback(.lossless) }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        factory.streamChoice = StreamChoice()
        guard case .resolvedAsset(let resolve) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        _ = try await resolve()
        XCTAssertEqual(
            factory.facts.stream(for: factory.engineItemID(for: song))?.origin, .addon,
            "the first play resolved the add-on's copy")

        let filled = await cache.cacheCompletely(
            .youtube(videoId: song.videoId),
            source: InMemoryAudioSource(data: Data(repeating: 7, count: 200_000), mimeType: "audio/mp4"))
        XCTAssertTrue(filled)
        let item = factory.item(for: song)
        guard case .resolvedAsset(let open) = item.source else { return XCTFail("a streamed row opens an asset") }
        _ = try await open()
        XCTAssertTrue(factory.playingFromCache(for: song.videoId), "the replay plays YouTube's copy off the disk")

        XCTAssertFalse(factory.diedAboveYouTube(item), "its retry stays on YouTube's copy")
        XCTAssertNil(factory.item(for: song).declaredFormat, "nothing claims the add-on's FLAC is playing")
    }

    /// A row whose last resolve was an add-on's Atmos mix is built declaring it, before its open
    /// finds YouTube's copy whole on disk and plays that. The engine goes by what the open played:
    /// the AAC goes through the DSP chain rather than past it as Atmos, and the stats describe it,
    /// not the mix.
    func testARowReplayedFromYouTubesCopyOnDiskIsProcessedAfterAnAtmosResolve() async throws {
        let directory = makeTemporaryDirectory(self)
        let cache = try makeTestCache(in: directory)
        let song = Song(videoId: "atmosReplay01", title: "Atmos Replay", artist: "Artist", durationText: "0:06")
        let addons = FakeStreamResolver()
        addons.serve(
            song.videoId, from: URL(string: "https://addon.test/atmosReplay01.ec3")!,
            format: StreamFormat(codec: "eac3-joc", kbps: 768, channels: 6))
        let facts = StreamFactsBook()
        let factory = PlaybackSourceFactory(
            resolver: addons, youTube: FakeStreamResolver(), cache: cache, facts: facts,
            request: { .playback(.lossless) }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        factory.streamChoice = StreamChoice()
        guard case .resolvedAsset(let resolve) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        _ = try await resolve()
        let filled = await cache.fillFullyCachedYouTube(
            song.videoId, from: try TestAudio.tone(seconds: 6, in: directory, name: "atmosReplay01"))
        XCTAssertTrue(filled)
        let item = factory.item(for: song)
        XCTAssertEqual(item.declaredFormat?.isDolbyAtmos, true, "the item still carries the last resolve's claim")

        let processors = [AudioDSPProcessor(facts: facts), AudioDSPProcessor(facts: facts)]
        let engine = AudioPlayerEngine(
            configuration: AudioPlayerEngine.Configuration(
                audioProcessorFactory: { deck in processors[deck == .deckA ? 0 : 1] },
                integratesWithSystem: false,
                scansAheadForSilence: false,
                positionUpdateInterval: 0.05,
                sampleInterval: 0.5
            ))
        addTeardownBlock { @MainActor in engine.shutdown() }
        engine.load(item, playWhenReady: true)
        await waitUntil("the replay opens") { engine.signalPath != nil }
        XCTAssertTrue(factory.playingFromCache(for: song.videoId), "the replay plays YouTube's copy off the disk")
        XCTAssertEqual(engine.signalPath, .processed, "with the DSP chain on, not passed through as Atmos")

        await waitUntil("stats") { engine.stats?.itemID == item.id && engine.stats?.codec != nil }
        XCTAssertEqual(engine.stats?.codec, "aac", "the stats describe YouTube's copy")
        XCTAssertNil(engine.stats?.declared, "and nothing claims the Atmos mix")
    }
}
