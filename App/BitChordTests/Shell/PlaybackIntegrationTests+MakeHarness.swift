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

func waitForFullCache(
    _ cache: AudioStreamCache, _ key: AudioCacheKey, timeout: TimeInterval = 15
) async -> Bool {
    await pollAsync(timeout: timeout, step: .milliseconds(50)) {
        await cache.isFullyCached(key)
    }
}

extension ReadAheadWiringTests {
    func makeHarness(cache: AudioStreamCache) -> PlayerHarness {
        PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session(), canSubstitute: { _ in false })
    }

    /// The tracks ahead get YouTube's URL warmed, as Android's `prefetchQueue` does, and no add-on
    /// is searched or asked for a stream of a track that may never play. Whether a source
    /// outranks YouTube decides if the next track's bytes are read, not who is asked to warm.
    func testReadAheadWarmsYouTubesURLAndAsksNoAddonForTheTracksAhead() async throws {
        for substitutable in [true, false] {
            let addons = FakeStreamResolver()
            let youTube = FakeStreamResolver()
            let ids = ["warmAhead01", "warmAhead02"]
            for id in ids { youTube.serve(id, from: URL(string: "https://rr.test/\(id).m4a")!, origin: .youtube) }
            let cache = try makeTestCache(in: makeTemporaryDirectory(self))
            let factory = PlaybackSourceFactory(
                resolver: addons, youTube: youTube, cache: cache, facts: StreamFactsBook(),
                request: { .playback(.lossless) }, atmosAllowed: { true })
            factory.isPinnedToOriginal = { _ in false }
            factory.canSubstitute = { _ in substitutable }
            let songs = ids.map { Song(videoId: $0, title: "Title \($0)", artist: "Artist", durationText: "3:00") }

            let items = factory.prefetchItems(for: songs)
            XCTAssertEqual(items.count, 2)
            for item in items { try await item.warmUp?() }

            XCTAssertEqual(youTube.requestedIds, ids, "YouTube's URL is warmed (substitutable: \(substitutable))")
            XCTAssertEqual(addons.requestedIds, [], "no add-on is asked (substitutable: \(substitutable))")
        }
    }

    /// Read-ahead asks the add-ons (the whole race, waiting for them) only with Direct source
    /// stream's Queue only; Off warms YouTube's URL alone. Always reads
    /// nothing ahead: the track's own open asks the add-ons, so a YouTube URL would go unused, and
    /// Android switches ordinary read-ahead off in Direct mode.
    func testReadAheadAsksTheAddonsOnlyInQueueOnly() async throws {
        for mode in DirectSourceStream.allCases {
            let addons = FakeStreamResolver()
            let youTube = FakeStreamResolver()
            let id = "askAhead\(mode.rawValue)"
            addons.serve(id, from: URL(string: "https://addon.test/\(id).flac")!)
            youTube.serve(id, from: URL(string: "https://rr.test/\(id).m4a")!, origin: .youtube)
            let cache = try makeTestCache(in: makeTemporaryDirectory(self))
            let factory = PlaybackSourceFactory(
                resolver: addons, youTube: youTube, cache: cache, facts: StreamFactsBook(),
                request: { .playback(.lossless, directSource: mode) }, atmosAllowed: { true })
            factory.isPinnedToOriginal = { _ in false }

            for item in factory.prefetchItems(for: [
                Song(videoId: id, title: "Title", artist: "Artist", durationText: "3:00")
            ]) {
                try await item.warmUp?()
            }

            if mode == .queueOnly {
                XCTAssertEqual(addons.requestedIds, [id], "the add-ons are asked")
                XCTAssertEqual(addons.requests.first?.request.waitsForSources, true, "the race waits for them")
                XCTAssertEqual(youTube.requestedIds, [])
            } else if mode == .always {
                XCTAssertEqual(addons.requestedIds, [], "no add-on is asked ahead (\(mode))")
                XCTAssertEqual(youTube.requestedIds, [], "nor YouTube (\(mode))")
            } else {
                XCTAssertEqual(addons.requestedIds, [], "no add-on is asked (\(mode))")
                XCTAssertEqual(youTube.requestedIds, [id], "YouTube's URL is warmed (\(mode))")
            }
        }
    }

    /// Queue only: a track whose add-on stream read-ahead found starts on that stream, from its
    /// first second and with nothing resolved again, so the upgrade has nothing to swap. A reopen
    /// (a skip onto the preloaded row) plays the same stream; a retry after it died resolves afresh,
    /// without waiting for the add-ons.
    func testAReadAheadTrackPlaysTheAddonStreamReadAheadFound() async throws {
        let addons = FakeStreamResolver()
        let song = Song(videoId: "foundAhead1", title: "Found Ahead", artist: "Artist", durationText: "3:00")
        let found = URL(string: "https://addon.test/foundAhead1.flac")!
        addons.serve(song.videoId, from: found, format: StreamFormat(codec: "flac"))
        let facts = StreamFactsBook()
        let factory = PlaybackSourceFactory(
            resolver: addons, youTube: nil, cache: try makeTestCache(in: makeTemporaryDirectory(self)),
            facts: facts, request: { .playback(.lossless, directSource: .queueOnly) }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        factory.isPlaying = { $0 == song.videoId }
        for item in factory.prefetchItems(for: [song]) { try await item.warmUp?() }
        XCTAssertEqual(addons.requestedIds, [song.videoId], "read-ahead found the add-on's stream")

        let item = factory.item(for: song)
        guard case .resolvedAsset(let open) = item.source else { return XCTFail("a streamed row opens an asset") }
        for _ in 0..<2 {
            _ = try await open()
            let played = facts.stream(for: PlaybackSourceFactory.itemID(for: song))
            XCTAssertEqual(played?.origin, .addon)
            XCTAssertEqual(played?.url, found)
            XCTAssertEqual(played?.belowRequest, false, "nothing for the upgrade to replace")
        }
        XCTAssertEqual(addons.requestedIds, [song.videoId], "the track started without resolving again")

        let retried = await factory.recoveredSource(for: item, reason: .retry(attempt: 1))
        guard case .resolvedAsset(let reopen)? = retried else {
            return XCTFail("a retried stream reopens an asset")
        }
        _ = try await reopen()
        XCTAssertEqual(addons.requestedIds, [song.videoId, song.videoId], "a retry resolves afresh")
        XCTAssertEqual(addons.requests.last?.request.waitsForSources, false, "and doesn't wait for the add-ons")
    }

    /// The engine opens the next row while the current one plays, for a gapless advance. In Queue
    /// only that open is read-ahead too: it waits for the add-ons, and keeps what they answer for a
    /// skip onto the row. Off doesn't wait.
    func testQueueOnlyOpensTheNextRowWaitingForTheAddons() async throws {
        for mode in [DirectSourceStream.off, .queueOnly] {
            let addons = FakeStreamResolver()
            let song = Song(
                videoId: "openAhead\(mode.rawValue)", title: "Open Ahead", artist: "Artist", durationText: "3:00")
            addons.serve(song.videoId, from: URL(string: "https://addon.test/\(song.videoId).flac")!)
            let factory = PlaybackSourceFactory(
                resolver: addons, youTube: nil, cache: try makeTestCache(in: makeTemporaryDirectory(self)),
                facts: StreamFactsBook(), request: { .playback(.lossless, directSource: mode) }, atmosAllowed: { true })
            factory.isPinnedToOriginal = { _ in false }
            var playing: String?
            factory.isPlaying = { $0 == playing }

            guard case .resolvedAsset(let open) = factory.item(for: song).source else {
                return XCTFail("a streamed row opens an asset")
            }
            _ = try await open()
            XCTAssertEqual(addons.requests.last?.request.waitsForSources, mode == .queueOnly, "\(mode)")

            playing = song.videoId
            _ = try await open()
            XCTAssertEqual(
                addons.requestedIds.count, mode == .queueOnly ? 1 : 2,
                "a skip onto the row reuses its stream only in Queue only")
        }
    }

    /// Queue only: a row opened ahead of time waits for the ranked sources as long as nobody is
    /// listening. Once the queue reaches it (a skip, an advance) it keeps waiting until
    /// `lookupJoinWait` after its lookup started, then starts without their copy.
    func testQueueOnlyGivesAPlayingRowItsLookUntilTheJoinWaitThenStarts() async throws {
        let resolver = AddonWaitResolver()
        let song = Song(
            videoId: "aheadThenPlaying", title: "Ahead Then Playing", artist: "Artist", durationText: "3:00")
        let factory = queueOnlyFactory(resolver)
        factory.lookupJoinWait = .seconds(1.5)
        var playing: String?
        factory.isPlaying = { $0 == playing }
        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }

        let started = ContinuousClock.now
        let opening = Task { _ = try await open() }
        await waitUntil("the row is opened ahead, waiting for its sources") { resolver.requests.count == 1 }
        XCTAssertEqual(resolver.requests.first?.waitsForSources, true)
        // Not yet playing: the open keeps waiting, and asks nothing else.
        try await Task.sleep(for: .milliseconds(1_000))
        XCTAssertEqual(resolver.requests.count, 1, "a row that isn't playing yet waits for its sources")
        playing = song.videoId
        try await opening.value
        XCTAssertGreaterThanOrEqual(
            ContinuousClock.now - started, .seconds(1.4), "a playing row still gets the rest of the join wait")
        // Counted from the lookup's start (about 1.5 s in), not from when the row began playing
        // (which would be 2.5 s or later).
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2.2), "and no more")
        XCTAssertEqual(resolver.requests.last?.waitsForSources, false, "then starts as a tapped row does")

        resolver.answerSources()
        await waitUntil("the waited-for answer is kept") {
            factory.readAheadStreams.stream(for: song.videoId, request: Self.queueOnly, atmosAllowed: true) != nil
        }
    }

    func testQueueOnlyUsesLookupThatFinishesWhileCheckingPlaybackState() async throws {
        let resolver = AddonWaitResolver()
        let song = Song(videoId: "skipReady", title: "Skip Ready", artist: "Artist", durationText: "3:00")
        let factory = queueOnlyFactory(resolver)
        let streams = factory.readAheadStreams
        let copy = ResolvedStream(
            url: try XCTUnwrap(URL(string: "https://addon.test/skipReady.flac")), origin: .addon,
            mimeType: "audio/flac", format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16))
        factory.isPlaying = { id in
            // The look-ahead completes between the initial cache miss and the decision to join.
            streams.put(copy, for: id, request: Self.queueOnly, atmosAllowed: true)
            return true
        }
        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        _ = try await open()
        XCTAssertTrue(resolver.requests.isEmpty)
        XCTAssertEqual(factory.facts.stream(for: factory.engineItemID(for: song))?.origin, .addon)
    }

    /// A skip onto a row whose look ahead is still running joins it, and starts on the sources'
    /// copy when it lands inside the join wait: never YouTube first and a swap after.
    func testQueueOnlyASkipOntoARowJoinsItsLookAndStartsOnTheSourcesCopy() async throws {
        let resolver = AddonWaitResolver()
        let song = Song(videoId: "skipJoins", title: "Skip Joins", artist: "Artist", durationText: "3:00")
        let factory = queueOnlyFactory(resolver)
        factory.lookupJoinWait = .seconds(10)
        var playing: String?
        factory.isPlaying = { $0 == playing }
        let items = factory.prefetchItems(for: [song])
        let warming = Task { try await items.first?.warmUp?() }
        await waitUntil("the look ahead is running") { resolver.requests.count == 1 }

        playing = song.videoId
        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        let opening = Task { _ = try await open() }
        await settleAsyncTasks(ticks: 16)
        resolver.answerSources()
        try await opening.value
        warming.cancel()
        XCTAssertEqual(
            resolver.requests.count, 1, "the skip joined the look ahead instead of starting a race of its own")
        XCTAssertEqual(
            factory.facts.stream(for: factory.engineItemID(for: song))?.origin, .addon, "it starts on the sources' copy"
        )
    }

    /// A look ahead outlives the read-ahead that started it (replaced on every queue edit, AutoPlay
    /// appending most often), and once it lands the track's opening is put on disk.
    func testALookAheadOutlivesItsReadAheadAndPutsTheOpeningOnDisk() async throws {
        let directory = makeTemporaryDirectory(self)
        let cache = try makeTestCache(in: directory)
        let file = try TestAudio.tone(seconds: 20, format: .wav, in: directory, name: "aheadOpening")
        let remote = URL(string: "http://addon.test/aheadOpening.wav")!
        FileRangeProtocol.serve(remote, from: file)
        let resolver = AddonWaitResolver(addonURL: remote)
        let song = Song(videoId: "aheadOpening", title: "Ahead Opening", artist: "Artist", durationText: "0:20")
        let factory = PlaybackSourceFactory(
            resolver: resolver, youTube: nil, cache: cache, facts: StreamFactsBook(),
            session: FileRangeProtocol.session(),
            request: { Self.queueOnly }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }

        let first = Task { try await factory.prefetchItems(for: [song]).first?.warmUp?() }
        await waitUntil("the look ahead is running") { resolver.requests.count == 1 }
        first.cancel()
        resolver.answerSources()
        await waitUntil("its answer is kept though the read-ahead was cancelled") {
            factory.readAheadStreams.stream(for: song.videoId, request: Self.queueOnly, atmosAllowed: true) != nil
        }

        // Only the cancelled read-ahead's lookup can put it there: nothing else asks for this track.
        let key = AudioCacheKey.substitute(videoId: song.videoId, atmosAllowed: true)
        _ = await waitForBytes(cache, key, atLeast: 4_096)
        let reader = await cache.reader(for: key, requireComplete: false)
        let head = await reader?.read(at: 0, count: 4_096) ?? Data()
        XCTAssertEqual(head, try Data(contentsOf: file).prefix(4_096), "the track's opening is on disk")
        XCTAssertEqual(resolver.requests.count, 1, "from the one lookup")
    }
}

extension ReadAheadWiringTests {
    func testUploadBypassesSharedBytesAndPublicCopies() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let song = Song(videoId: "private0001", title: "Same title", artist: "Artist", privateUploadOwner: "A")
        let filled = await cache.cacheCompletely(
            .youtube(videoId: song.videoId),
            source: InMemoryAudioSource(data: Data(repeating: 7, count: 200_000), mimeType: "audio/mp4"))
        XCTAssertTrue(filled)
        let addons = FakeStreamResolver()
        addons.serve(song.videoId, from: URL(string: "https://addon.test/public.flac")!)
        let youtube = FakeStreamResolver()
        let factory = PlaybackSourceFactory(
            resolver: addons, youTube: youtube, cache: cache, facts: StreamFactsBook(),
            request: { .playback(.lossless) }, atmosAllowed: { true })
        XCTAssertTrue(factory.prefetchItems(for: [song]).isEmpty)
        XCTAssertNil(OfflineBackup.trackID(of: song))
        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("Uploads require authenticated resolution")
        }
        do {
            _ = try await open()
            XCTFail("An inaccessible upload must stay unavailable")
        } catch {
            XCTAssertEqual(youtube.requestedIds, [song.videoId])
            XCTAssertTrue(addons.requestedIds.isEmpty)
        }
    }

    func testPremiumRequestDoesNotReuseStandardBytes() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let song = Song(videoId: "premium0001", title: "Song", artist: "Artist")
        let filled = await cache.cacheCompletely(
            .youtube(videoId: song.videoId),
            source: InMemoryAudioSource(data: Data(repeating: 7, count: 200_000), mimeType: "audio/mp4"))
        XCTAssertTrue(filled)
        let youtube = FakeStreamResolver()
        youtube.serve(
            song.videoId, from: URL(string: "https://rr.test/audio.m4a")!,
            format: StreamFormat(codec: "aac", kbps: 257), origin: .youtube)
        let factory = PlaybackSourceFactory(
            resolver: youtube, youTube: youtube, cache: cache, facts: StreamFactsBook(),
            request: { .playback(.lossless) }, atmosAllowed: { true })
        factory.premiumEnabled = { true }
        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("Expected stream")
        }
        let (_, stream) = try await open()
        XCTAssertEqual(stream?.format.kbps, 257)
        XCTAssertFalse(factory.playingFromCache(for: song.videoId))
    }

    func testCachedCopyRespectsPremiumRenditionAndOfflineFallback() {
        let standard = AudioCacheRendition(key: .youtube(videoId: "v1"), contentLength: 100, cachedPrefix: 100)
        let premium = AudioCacheRendition(
            key: .youtube(videoId: "v1", rendition: "premium"), contentLength: 200, cachedPrefix: 200)

        XCTAssertNil(
            PlaybackSourceFactory.cachedCopy(
                among: [standard], videoId: "v1", pinned: false, wantsLossless: false, atmosAllowed: false,
                offline: false, wantsPremium: true))
        XCTAssertEqual(
            PlaybackSourceFactory.cachedCopy(
                among: [standard, premium], videoId: "v1", pinned: false, wantsLossless: false, atmosAllowed: false,
                offline: false, wantsPremium: true),
            premium.key)
        XCTAssertEqual(
            PlaybackSourceFactory.cachedCopy(
                among: [standard, premium], videoId: "v1", pinned: false, wantsLossless: false, atmosAllowed: false,
                offline: false, wantsPremium: false),
            standard.key)
        XCTAssertEqual(
            PlaybackSourceFactory.cachedCopy(
                among: [standard], videoId: "v1", pinned: false, wantsLossless: false, atmosAllowed: false,
                offline: true, wantsPremium: true),
            standard.key)
    }
}
