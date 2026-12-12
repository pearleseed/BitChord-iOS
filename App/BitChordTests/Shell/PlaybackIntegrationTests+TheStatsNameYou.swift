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

    /// The same replay through the player: the row becomes current with its last resolve's add-on
    /// stream on record, and only then does its open pick YouTube's copy off the disk. The stats and
    /// the pipeline's Source name YouTube, and the add-on's 96 kHz FLAC claim doesn't call YouTube's
    /// AAC downgraded.
    func testTheStatsNameYouTubeForARowReplayedFromItsCopyOnDisk() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let store = JSONFileStore(directory: makeTemporaryDirectory(self))
        // What the app keeps across launches: the restart snapshot, and each row's last resolve.
        let facts = StreamFactsBook()
        let song: Song
        do {
            // Not lossless: the add-on's copy this play leaves on disk would be picked over YouTube's.
            let first = PlayerHarness(
                test: self, lastPlayed: LastPlayedStore(store: store), cache: cache,
                request: { .playback(.high) }, facts: facts)
            song = try first.song(
                "diskSource01", seconds: 8,
                streamFormat: StreamFormat(codec: "flac", sampleRateHz: 96_000, bitDepth: 24))
            first.player.play([song])
            await waitUntil("the add-on's stream is current") { first.player.currentStream?.origin == .addon }
            first.player.flushPersistence()
            first.engine.shutdown()
            let filled = await cache.fillFullyCachedYouTube(
                song.videoId, from: first.directory.appending(path: "diskSource01.m4a"))
            XCTAssertTrue(filled)
        }

        // Relaunched: the same row comes back and opens again, now off the disk.
        let harness = PlayerHarness(
            test: self, lastPlayed: LastPlayedStore(store: store), cache: cache,
            request: { .playback(.high) }, facts: facts)
        XCTAssertTrue(harness.player.restore())
        harness.player.play()
        await waitUntil("the replay is measured") {
            harness.player.sources.playingFromCache(for: song.videoId)
                && harness.player.stats?.itemID == PlayerQuality.playingItemID(harness.player)
                && harness.player.stats?.codec != nil
        }
        let snapshot = try XCTUnwrap(PlayerQuality.snapshot(player: harness.player))
        XCTAssertEqual(snapshot.sourceName, "YouTube", "the Source row names YouTube, not the add-on")
        XCTAssertNil(snapshot.claimed, "nothing claims the add-on's FLAC")
        XCTAssertFalse(snapshot.downgraded)
    }

    /// Off with a quick source (JioSaavn) ranked above YouTube: the engine's early open of the next
    /// row asks it first and starts on its copy, and read-ahead puts that same copy on disk whole,
    /// under the key the open reads (Android's `prefetchQueue` with `prefetchSubstitute`). One
    /// question between them, and no race.
    func testOffPutsTheQuickSourcesCopyOfTheNextTrackWholeOnDiskAndStartsOnIt() async throws {
        let (factory, cache, racer, quick, file) = try offFactoryWithAQuickCopy("quickNext")
        let song = Song(videoId: "quickNext01", title: "Quick Next", artist: "Artist", durationText: "0:20")
        quick.release()

        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        _ = try await open()
        await cache.prefetch(factory.prefetchItems(for: [song]))

        let key = AudioCacheKey.substitute(videoId: song.videoId, atmosAllowed: true)
        let whole = await waitForFullCache(cache, key)
        XCTAssertTrue(whole, "the next track's quick copy is whole on disk")
        let bytes = try Data(contentsOf: file)
        let reader = await cache.reader(for: key, requireComplete: true)
        let onDisk = await reader?.read(at: 0, count: bytes.count)
        XCTAssertEqual(onDisk, bytes, "and it is that copy")
        XCTAssertEqual(
            factory.facts.stream(for: factory.engineItemID(for: song))?.origin, .jioSaavn, "the row starts on it")
        XCTAssertEqual(quick.asked, [song.videoId], "asked once between them")
        XCTAssertEqual(racer.requestedIds, [], "and nothing raced")
        await cache.cancelPrefetch()
    }

    /// Off: a row reached before its quick copy answers races as before, and the late answer is let
    /// go of, so nothing is fetched under the key the race's copy fills.
    func testOffARowReachedBeforeItsQuickCopyAnswersRacesAndKeepsNothing() async throws {
        let (factory, cache, racer, quick, _) = try offFactoryWithAQuickCopy("quickLate")
        let song = Song(videoId: "quickLate01", title: "Quick Late", artist: "Artist", durationText: "0:20")
        racer.serve(song.videoId, from: URL(string: "https://rr.test/quickLate01.m4a")!, origin: .youtube)
        var playing: String?
        factory.isPlaying = { $0 == playing }

        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        let opening = Task { _ = try await open() }
        await waitUntil("the quick source is asked") { quick.asked.count == 1 }
        playing = song.videoId
        try await opening.value
        XCTAssertEqual(racer.requestedIds, [song.videoId], "the reached row races, as Off does")

        quick.release()
        await cache.prefetch(factory.prefetchItems(for: [song]))
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertNil(
            factory.readAheadStreams.stream(for: song.videoId, request: .playback(.lossless), atmosAllowed: true),
            "the late answer isn't kept")
        let held = await heldBytes(cache, .substitute(videoId: song.videoId, atmosAllowed: true))
        XCTAssertEqual(held, 0, "and nothing is fetched under the sources' key")
        await cache.cancelPrefetch()
    }

    /// An Off factory whose quick source answers every track with one 20 s WAV served over HTTP,
    /// once ``QuickCopyStub/release()`` is called, and whose race answers nothing unless told.
    private func offFactoryWithAQuickCopy(_ name: String) throws -> (
        PlaybackSourceFactory, AudioStreamCache, FakeStreamResolver, QuickCopyStub, URL
    ) {
        let directory = makeTemporaryDirectory(self)
        let cache = try makeTestCache(in: directory, prefetchDelay: .zero)
        let file = try TestAudio.tone(seconds: 20, format: .wav, in: directory, name: name)
        let remote = URL(string: "http://saavn.test/\(name).wav")!
        FileRangeProtocol.serve(remote, from: file)
        let racer = FakeStreamResolver()
        let factory = PlaybackSourceFactory(
            resolver: racer, youTube: nil, cache: cache, facts: StreamFactsBook(), session: FileRangeProtocol.session(),
            request: { .playback(.lossless) }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        // JioSaavn's AAC on a lossless request comes back below it; Off would start on it anyway.
        let quick = QuickCopyStub(
            ResolvedStream(
                url: remote, origin: .jioSaavn, mimeType: "audio/wav", belowRequest: true, sourceConfigId: "saavn"))
        factory.quickCopy = { song, _ in try await quick.answer(song) }
        return (factory, cache, racer, quick, file)
    }

    /// A Queue only factory whose add-on answers every track with one 20 s WAV (about 3.5 MB, past
    /// the opening), served over HTTP so the cache fetches it, with no read-ahead delay.
    func queueOnlyFactoryServingAFile(_ name: String) throws -> (
        PlaybackSourceFactory, AudioStreamCache, AddonWaitResolver, URL
    ) {
        let directory = makeTemporaryDirectory(self)
        let cache = try makeTestCache(in: directory, prefetchDelay: .zero)
        let file = try TestAudio.tone(seconds: 20, format: .wav, in: directory, name: name)
        let remote = URL(string: "http://addon.test/\(name).wav")!
        FileRangeProtocol.serve(remote, from: file)
        let resolver = AddonWaitResolver(addonURL: remote)
        let factory = PlaybackSourceFactory(
            resolver: resolver, youTube: nil, cache: cache, facts: StreamFactsBook(),
            session: FileRangeProtocol.session(),
            request: { Self.queueOnly }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        factory.isUnmetered = { true }
        return (factory, cache, resolver, file)
    }

    func heldBytes(_ cache: AudioStreamCache, _ key: AudioCacheKey) async -> Int64 {
        await cache.cachedRanges(of: key).reduce(Int64(0)) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    func waitForBytes(
        _ cache: AudioStreamCache, _ key: AudioCacheKey, atLeast bytes: Int64, timeout: TimeInterval = 15
    ) async -> Int64 {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let held = await heldBytes(cache, key)
            if held >= bytes { return held }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await heldBytes(cache, key)
    }

    func queueOnlyFactory(_ resolver: StreamResolving) -> PlaybackSourceFactory {
        let factory = PlaybackSourceFactory(
            resolver: resolver, youTube: nil, cache: try? makeTestCache(in: makeTemporaryDirectory(self)),
            facts: StreamFactsBook(), request: { Self.queueOnly }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        return factory
    }

    /// A track ahead keeps a source's answer, never YouTube's stand-in taken while the sources were
    /// still looking: kept, the track would start on YouTube, which is what Queue only is there to
    /// avoid (in one log the add-on's FLAC came 2 s after the look ahead settled for AAC).
    func testReadAheadKeepsASourcesAnswerButNotYouTubesStandIn() {
        let streams = ReadAheadStreams()
        let request = StreamRequest.playback(.lossless, directSource: .queueOnly)
        let standIn = ResolvedStream(
            url: URL(string: "https://youtube.test/a.m4a")!, origin: .youtube, belowRequest: true)
        streams.put(standIn, for: "aheadKeep", request: request, atmosAllowed: true)
        XCTAssertNil(streams.stream(for: "aheadKeep", request: request, atmosAllowed: true))

        let flac = ResolvedStream(
            url: URL(string: "https://addon.test/a.flac")!, origin: .addon, format: StreamFormat(codec: "flac"))
        streams.put(flac, for: "aheadKeep", request: request, atmosAllowed: true)
        XCTAssertEqual(streams.stream(for: "aheadKeep", request: request, atmosAllowed: true)?.url, flac.url)
        streams.put(standIn, for: "aheadKeep", request: request, atmosAllowed: true)
        XCTAssertEqual(
            streams.stream(for: "aheadKeep", request: request, atmosAllowed: true)?.url, flac.url,
            "a later stand-in leaves the source's answer standing")
    }

    func testTheNextTrackReadsAheadIntoTheCacheWithoutStarting() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self), prefetchDelay: .zero)
        let harness = makeHarness(cache: cache)
        let first = try harness.song("readAhead01", seconds: 30, origin: .youtube)
        let next = try harness.song("readAhead02", seconds: 30, origin: .youtube)

        harness.player.play([first, next], startAt: 0)
        await waitUntil("the current track is loaded and told to play", timeout: 30) {
            harness.engine.currentItem?.song?.videoId == first.videoId && harness.engine.playWhenReady
        }

        let cached = await waitForFullCache(cache, .youtube(videoId: next.videoId))
        XCTAssertTrue(cached, "the next track is fetched whole while the current one plays")
        XCTAssertEqual(harness.player.currentSong?.videoId, first.videoId, "the next track never started")
        XCTAssertEqual(harness.player.currentIndex, 0)
        XCTAssertEqual(harness.engine.currentItem?.song?.videoId, first.videoId)
    }

    func testReorderingTheQueueRetargetsTheReadAhead() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self), prefetchDelay: .zero)
        let harness = makeHarness(cache: cache)
        let first = try harness.song("retarget01", seconds: 30, origin: .youtube)
        let second = try harness.song("retarget02", seconds: 30, origin: .youtube)
        let third = try harness.song("retarget03", seconds: 30, origin: .youtube)

        harness.player.play([first, second, third], startAt: 0)
        await waitUntil("the current track is loaded and told to play", timeout: 30) {
            harness.engine.currentItem?.song?.videoId == first.videoId && harness.engine.playWhenReady
        }
        let secondCached = await waitForFullCache(cache, .youtube(videoId: second.videoId))
        XCTAssertTrue(secondCached, "the next track is read ahead first")

        _ = harness.player.move(from: 2, to: 1)

        XCTAssertEqual(harness.player.songs.map(\.videoId), [first.videoId, third.videoId, second.videoId])
        let thirdCached = await waitForFullCache(cache, .youtube(videoId: third.videoId))
        XCTAssertTrue(thirdCached, "the read-ahead followed the reorder to the new next track")
    }

    func testStoppingPlaybackCancelsTheReadAhead() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self), prefetchDelay: .zero)
        let harness = makeHarness(cache: cache)
        let first = try harness.song("stopCancel1", seconds: 8, origin: .youtube)
        let next = try harness.song("stopCancel2", seconds: 8, origin: .youtube)
        // Hold every resolve of the next track open, so the read-ahead is genuinely in flight when
        // playback stops. Releasing it afterwards proves the stop, not a lost race, is what stopped
        // the fetch.
        let gate = harness.resolver.gate(next.videoId)

        harness.player.play([first, next], startAt: 0)
        await waitUntil("the next track is being resolved", timeout: 30) {
            harness.resolver.requestedIds.contains(next.videoId)
        }
        // A turn for the read-ahead's own resolve to reach the gate too (the engine's preload may
        // have been the first caller).
        try await Task.sleep(for: .milliseconds(300))

        harness.queue.setItems([], startIndex: 0, playback: .pause)
        await waitUntil("playback stopped") { !harness.engine.isPlaying }

        gate.open()
        try await Task.sleep(for: .seconds(1))
        let cached = await cache.isFullyCached(.youtube(videoId: next.videoId))
        XCTAssertFalse(cached, "a read-ahead cancelled by the stop writes nothing")
    }
}

extension ReadAheadWiringTests {

    func testASubstitutableNextTrackIsWarmedButNotFetched() async throws {
        // With a source outranking YouTube, read-ahead must warm the stream URL only: fetching
        // bytes would write them into an entry a substitute is about to fill from another server.
        let cache = try makeTestCache(in: makeTemporaryDirectory(self), prefetchDelay: .zero)
        let harness = PlayerHarness(
            test: self, cache: cache, session: FileRangeProtocol.session(), canSubstitute: { _ in true })
        let first = try harness.song("warmOnly01", seconds: 30, origin: .youtube)
        let next = try harness.song("warmOnly02", seconds: 30, origin: .youtube)

        harness.player.play([first, next], startAt: 0)
        await waitUntil("the current track is loaded and told to play", timeout: 30) {
            harness.engine.currentItem?.song?.videoId == first.videoId && harness.engine.playWhenReady
        }
        await waitUntil("the next track's URL is warmed", timeout: 30) {
            harness.resolver.requestedIds.contains(next.videoId)
        }
        // Give the byte half every chance to (wrongly) run.
        try await Task.sleep(for: .seconds(1))
        let cached = await cache.isFullyCached(.youtube(videoId: next.videoId))
        XCTAssertFalse(cached, "a substitutable next track is warmed, never fetched")
    }

    func testDownloadedPinnedAndSourceBackedRowsAreNeverReadAhead() async throws {
        let sourceBacked = Song(videoId: "src:jiosaavn::abc", title: "Source", artist: "A", durationText: "3:00")

        try await assertReadAheadSkips(
            makeFiltered: { try $0.song("filterDown1", seconds: 30, origin: .youtube) },
            configure: { harness, filtered in
                harness.factory.savedFile = { song in
                    song.videoId == filtered.videoId
                        ? SavedAudioFile(
                            url: harness.directory.appending(path: "filterDown1.m4a"), isYouTubeOrigin: false)
                        : nil
                }
            })
        try await assertReadAheadSkips(
            makeFiltered: { try $0.song("filterPin01", seconds: 30, origin: .youtube) },
            configure: { harness, filtered in
                harness.factory.isPinnedToOriginal = { $0 == filtered.videoId }
            })
        try await assertReadAheadSkips(makeFiltered: { _ in sourceBacked }, configure: { _, _ in })
    }

    /// Puts `filtered` between the playing track and an eligible control. The control becoming
    /// fully cached is the proof read-ahead ran and skipped `filtered`, rather than never starting
    /// (a negative assertion alone can pass on a plan that never fired).
    private func assertReadAheadSkips(
        makeFiltered: (PlayerHarness) throws -> Song,
        configure: (PlayerHarness, Song) -> Void
    ) async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self), prefetchDelay: .zero)
        let harness = makeHarness(cache: cache)
        let playing = try harness.song("filterPlay1", seconds: 30, origin: .youtube)
        let filtered = try makeFiltered(harness)
        let control = try harness.song("filterCtrl1", seconds: 30, origin: .youtube)
        configure(harness, filtered)

        harness.player.play([playing, filtered, control], startAt: 0)
        await waitUntil("the current track is loaded and told to play", timeout: 30) {
            harness.engine.currentItem?.song?.videoId == playing.videoId && harness.engine.playWhenReady
        }
        let controlCached = await waitForFullCache(cache, .youtube(videoId: control.videoId))
        XCTAssertTrue(controlCached, "read-ahead ran: the eligible control was fetched")
        let filteredCached = await cache.isFullyCached(.youtube(videoId: filtered.videoId))
        XCTAssertFalse(filteredCached, "\(filtered.videoId) must never be read ahead")
    }
}

/// A settable clock for ``AudioCacheRenditions``'s `now`.
final class SweepTestClock: @unchecked Sendable {
    var date = Date()
}
