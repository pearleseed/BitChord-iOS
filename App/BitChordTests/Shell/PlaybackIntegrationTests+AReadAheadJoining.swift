import AVFoundation
import AudioCache
import Automix
import BitChordCore
import Foundation
import InnerTube
import ListenTogether
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Sources
import XCTest
import os

@testable import BitChord

extension ReadAheadWiringTests {

    func testExpiredSharedLookupRefreshesBeforeOpeningWithoutCache() async throws {
        let stale = ResolvedStream(
            url: URL(string: "https://example.com/expired")!, origin: .addon, expiresAt: .distantPast)
        let fresh = ResolvedStream(url: URL(string: "https://example.com/fresh")!, origin: .addon)
        let resolver = SequenceResolver([stale, fresh])
        let factory = PlaybackSourceFactory(
            resolver: resolver, youTube: nil, cache: nil, facts: StreamFactsBook(),
            request: { Self.queueOnly }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        let song = Song(videoId: "expiredJoin", title: "Expired", artist: "Artist")
        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("Expected resolvedAsset source")
        }
        let opened = try await open()
        XCTAssertEqual(opened.asset.url, fresh.url)
        XCTAssertEqual(resolver.requests.count, 2)
        XCTAssertEqual(resolver.requests.last?.waitsForSources, true)
        XCTAssertEqual(resolver.requests.last?.readsAheadFromSources, false)
    }

    func testSkipWakesPreloadWithoutWaitingForThePoll() async {
        let signal = QueueChangeSignal()
        let started = AppAsyncSignal()
        let ready = OSAllocatedUnfairLock(initialState: false)
        let hold = Task {
            await PlaybackSourceFactory.held(
                until: {
                    let result = ready.withLock { $0 }
                    await started.signal()
                    return result
                }, atMost: .seconds(2), poll: .seconds(1), changes: signal)
        }
        await started.wait()
        let start = ContinuousClock.now
        ready.withLock { $0 = true }
        signal.notify()
        await hold.value
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(500))
    }

    func testHoldRespectsRemainingStartupBudget() async {
        let start = ContinuousClock.now
        await PlaybackSourceFactory.held(until: { false }, atMost: .milliseconds(20), poll: .seconds(1))
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(500))
    }

    /// The engine's early open of the next row can start its lookup before read-ahead does; the
    /// read-ahead joining it still gets the track's opening onto disk.
    func testAReadAheadJoiningTheOpensLookupStillPutsTheOpeningOnDisk() async throws {
        let directory = makeTemporaryDirectory(self)
        let cache = try makeTestCache(in: directory)
        let file = try TestAudio.tone(seconds: 20, format: .wav, in: directory, name: "joinedOpening")
        let remote = URL(string: "http://addon.test/joinedOpening.wav")!
        FileRangeProtocol.serve(remote, from: file)
        let resolver = AddonWaitResolver(addonURL: remote)
        let song = Song(videoId: "joinedOpening", title: "Joined Opening", artist: "Artist", durationText: "0:20")
        let factory = PlaybackSourceFactory(
            resolver: resolver, youTube: nil, cache: cache, facts: StreamFactsBook(),
            session: FileRangeProtocol.session(),
            request: { Self.queueOnly }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        factory.isPlaying = { _ in false }
        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }

        let opening = Task { _ = try await open() }
        await waitUntil("the early open's lookup is running") { resolver.requests.count == 1 }
        let warming = Task { try await factory.prefetchItems(for: [song]).first?.warmUp?() }
        await settleAsyncTasks()
        resolver.answerSources()
        try await opening.value
        _ = try await warming.value

        let key = AudioCacheKey.substitute(videoId: song.videoId, atmosAllowed: true)
        _ = await waitForBytes(cache, key, atLeast: 4_096)
        let reader = await cache.reader(for: key, requireComplete: false)
        let head = await reader?.read(at: 0, count: 4_096) ?? Data()
        XCTAssertEqual(head, try Data(contentsOf: file).prefix(4_096), "the joined lookup warmed the opening")
        XCTAssertEqual(resolver.requests.count, 1, "one lookup between them")
    }

    /// Queue only: once its look ahead lands, the next track's add-on copy goes onto disk whole,
    /// under the key the open reads, so a skip onto it starts from disk. The track after it gets
    /// only its opening.
    func testQueueOnlyPutsTheNextTracksCopyWholeOnDiskAndOnlyTheOpeningOfTheOneAfter() async throws {
        let (factory, cache, resolver, file) = try queueOnlyFactoryServingAFile("wholeAhead")
        let next = Song(videoId: "wholeNext", title: "Whole Next", artist: "Artist", durationText: "0:20")
        let after = Song(videoId: "openingAfter", title: "Opening After", artist: "Artist", durationText: "0:20")

        await cache.prefetch(factory.prefetchItems(for: [next, after]))
        await waitUntil("both look aheads are running") { resolver.requests.count == 2 }
        resolver.answerSources()

        let nextKey = AudioCacheKey.substitute(videoId: next.videoId, atmosAllowed: true)
        let whole = await waitForFullCache(cache, nextKey)
        XCTAssertTrue(whole, "the next track's copy is whole on disk")
        let reader = await cache.reader(for: nextKey, requireComplete: true)
        let bytes = try Data(contentsOf: file)
        let onDisk = await reader?.read(at: 0, count: bytes.count)
        XCTAssertEqual(onDisk, bytes, "and it is the add-on's file")

        let afterKey = AudioCacheKey.substitute(videoId: after.videoId, atmosAllowed: true)
        let opening = await waitForBytes(cache, afterKey, atLeast: PlaybackSourceFactory.openingBytes)
        XCTAssertEqual(opening, PlaybackSourceFactory.openingBytes, "the track after it has its opening")
        await settleAsyncTasks(ticks: 16)
        let held = await heldBytes(cache, afterKey)
        XCTAssertEqual(held, PlaybackSourceFactory.openingBytes, "and only its opening")
        XCTAssertEqual(resolver.requests.count, 2, "one lookup each")
        await cache.cancelPrefetch()
    }

    /// The queue moving on (a skip, a reorder) stops the whole-copy fetch: a track that is no
    /// longer next keeps only its opening, and the new next track is the one fetched whole.
    func testQueueOnlyRetargetingStopsTheWholeCopyFetch() async throws {
        let (factory, cache, resolver, _) = try queueOnlyFactoryServingAFile("retargetWhole")
        let first = Song(videoId: "wasNext", title: "Was Next", artist: "Artist", durationText: "0:20")
        let second = Song(videoId: "nowNext", title: "Now Next", artist: "Artist", durationText: "0:20")

        await cache.prefetch(factory.prefetchItems(for: [first, second]))
        await waitUntil("both look aheads are running") { resolver.requests.count == 2 }
        // Read-ahead retargets while the first track's whole-copy fetch waits on its look ahead.
        await cache.prefetch(factory.prefetchItems(for: [second]))
        resolver.answerSources()

        let secondKey = AudioCacheKey.substitute(videoId: second.videoId, atmosAllowed: true)
        let whole = await waitForFullCache(cache, secondKey)
        XCTAssertTrue(whole, "the new next track is fetched whole")
        let firstKey = AudioCacheKey.substitute(videoId: first.videoId, atmosAllowed: true)
        let opening = await waitForBytes(cache, firstKey, atLeast: PlaybackSourceFactory.openingBytes)
        XCTAssertEqual(opening, PlaybackSourceFactory.openingBytes, "the track that was next still has its opening")
        await settleAsyncTasks(ticks: 16)
        let held = await heldBytes(cache, firstKey)
        XCTAssertEqual(held, PlaybackSourceFactory.openingBytes, "and nothing past it: its whole-copy fetch stopped")
        await cache.cancelPrefetch()
    }

    /// On a metered connection (cellular, Low Data Mode) the next track's add-on copy isn't fetched
    /// whole: by design it gets its opening, like the tracks after it.
    func testQueueOnlyOnAMeteredConnectionPutsOnlyTheNextTracksOpeningOnDisk() async throws {
        let (factory, cache, resolver, _) = try queueOnlyFactoryServingAFile("meteredNext")
        factory.isUnmetered = { false }
        let next = Song(videoId: "meteredNext", title: "Metered Next", artist: "Artist", durationText: "0:20")

        await cache.prefetch(factory.prefetchItems(for: [next]))
        await waitUntil("the look ahead is running") { resolver.requests.count == 1 }
        resolver.answerSources()

        let key = AudioCacheKey.substitute(videoId: next.videoId, atmosAllowed: true)
        let opening = await waitForBytes(cache, key, atLeast: PlaybackSourceFactory.openingBytes)
        XCTAssertEqual(opening, PlaybackSourceFactory.openingBytes, "the next track has its opening")
        await settleAsyncTasks(ticks: 16)
        let held = await heldBytes(cache, key)
        XCTAssertEqual(held, PlaybackSourceFactory.openingBytes, "and only its opening")
        await cache.cancelPrefetch()
    }

    /// Nothing is looked up for a track ahead until the playing one sounds: on a weak link its
    /// start has the connection to itself. Queue only still looks the next track up as a song
    /// starts, a moment later, and the engine's early open shares that lookup.
    func testALookAheadWaitsUntilThePlayingTrackSounds() async throws {
        let addons = FakeStreamResolver()
        let song = Song(videoId: "holdAhead01", title: "Hold Ahead", artist: "Artist", durationText: "3:00")
        addons.serve(
            song.videoId, from: URL(string: "https://addon.test/holdAhead01.flac")!, format: StreamFormat(codec: "flac")
        )
        let factory = queueOnlyFactory(addons)
        var sounding = false
        factory.isSounding = { sounding }

        let warming = Task { try await factory.prefetchItems(for: [song]).first?.warmUp?() }
        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        let opening = Task { _ = try await open() }
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(addons.requestedIds, [], "nothing is asked before the playing track sounds")

        sounding = true
        try await opening.value
        _ = try await warming.value
        XCTAssertEqual(addons.requestedIds, [song.videoId], "then one lookup, shared by read-ahead and the open")
    }

    /// The engine's early open of the next row asks after its wait for the playing track's start,
    /// by when read-ahead's look ahead may have landed already. It takes that answer: the add-on is
    /// asked once, whichever of the two asks second.
    func testAnEarlyOpenTakesTheAnswerOfALookAheadThatLandedWhileItWaited() async throws {
        let addons = FakeStreamResolver()
        let song = Song(videoId: "landedAhead1", title: "Landed Ahead", artist: "Artist", durationText: "3:00")
        addons.serve(
            song.videoId, from: URL(string: "https://addon.test/landedAhead1.flac")!,
            format: StreamFormat(codec: "flac"))
        let factory = queueOnlyFactory(addons)
        var sounding = false
        var waiting = false
        factory.isSounding = {
            waiting = true
            return sounding
        }

        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        let opening = Task { _ = try await open() }
        await waitUntil("the open waits for the playing track to sound") { waiting }

        // Read-ahead's own wait has run out: its look ahead asks and lands while the open still waits.
        factory.soundingWait = .zero
        try await factory.prefetchItems(for: [song]).first?.warmUp?()
        XCTAssertEqual(addons.requestedIds, [song.videoId], "read-ahead's look ahead asked")

        sounding = true
        try await opening.value
        XCTAssertEqual(addons.requestedIds, [song.videoId], "the open took its answer rather than asking again")
        XCTAssertEqual(
            factory.facts.stream(for: factory.engineItemID(for: song))?.origin, .addon,
            "and starts on the add-on's copy")
    }

    /// Off: YouTube's tracks ahead wait for the playing one to sound too, the next track's first
    /// bytes and the URL warm-ups after it alike. Read-ahead's own 2 s grace alone let the next
    /// track's opening compete with a start still struggling on a weak link (Android waits
    /// 8 s before reading ahead).
    func testOffReadAheadWaitsUntilThePlayingTrackSounds() async throws {
        let youTube = FakeStreamResolver()
        let songs = ["offHold01", "offHold02"].map {
            Song(videoId: $0, title: "Title \($0)", artist: "Artist", durationText: "3:00")
        }
        for song in songs {
            youTube.serve(song.videoId, from: URL(string: "https://rr.test/\(song.videoId).m4a")!, origin: .youtube)
        }
        let cache = try makeTestCache(in: makeTemporaryDirectory(self), prefetchDelay: .zero)
        let factory = PlaybackSourceFactory(
            resolver: youTube, youTube: youTube, cache: cache, facts: StreamFactsBook(),
            request: { .playback(.lossless) }, atmosAllowed: { true })
        factory.isPinnedToOriginal = { _ in false }
        factory.canSubstitute = { _ in false }
        var sounding = false
        factory.isSounding = { sounding }

        await cache.prefetch(factory.prefetchItems(for: songs))
        try await Task.sleep(for: .milliseconds(1_000))
        XCTAssertEqual(youTube.requestedIds, [], "nothing is resolved before the playing track sounds")

        sounding = true
        await waitUntil("then the next track's bytes and the one after's URL") {
            Set(youTube.requestedIds) == Set(songs.map(\.videoId))
        }
        await cache.cancelPrefetch()
    }

    /// The wait for the playing track's start isn't counted against a skip's join: a row reached
    /// after a slow start still gets `lookupJoinWait` from when its lookup began asking.
    func testTheWaitForThePlayingTracksStartIsNotChargedToASkipsJoin() async throws {
        let resolver = AddonWaitResolver()
        let song = Song(videoId: "slowStartJoin", title: "Slow Start Join", artist: "Artist", durationText: "3:00")
        let factory = queueOnlyFactory(resolver)
        factory.lookupJoinWait = .seconds(1)
        var sounding = false
        factory.isSounding = { sounding }
        var playing: String?
        factory.isPlaying = { $0 == playing }

        let warming = Task { try await factory.prefetchItems(for: [song]).first?.warmUp?() }
        // Longer than the join wait before the playing track sounds.
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertEqual(resolver.requests.count, 0)
        sounding = true
        await waitUntil("the look ahead starts asking") { resolver.requests.count == 1 }

        playing = song.videoId
        guard case .resolvedAsset(let open) = factory.item(for: song).source else {
            return XCTFail("a streamed row opens an asset")
        }
        let opening = Task { _ = try await open() }
        await settleAsyncTasks()
        resolver.answerSources()
        try await opening.value
        warming.cancel()
        XCTAssertEqual(resolver.requests.count, 1, "the skip joined the look ahead")
        XCTAssertEqual(
            factory.facts.stream(for: factory.engineItemID(for: song))?.origin, .addon,
            "and starts on the sources' copy")
    }

    func testQueueOnlyNonNextAndMeteredItemsUseSubstituteKeyAndScopeChangesOnConfig() async throws {
        let (factory, _, _, _) = try queueOnlyFactoryServingAFile("keyScope")
        factory.isUnmetered = { false }
        let first = Song(videoId: "scopeFirst", title: "First", artist: "Artist", durationText: "0:20")
        let second = Song(videoId: "scopeSecond", title: "Second", artist: "Artist", durationText: "0:20")
        let meteredItems = factory.prefetchItems(for: [first, second])
        XCTAssertEqual(
            meteredItems.map(\.key),
            [
                AudioCacheKey.substitute(videoId: first.videoId, atmosAllowed: true),
                AudioCacheKey.substitute(videoId: second.videoId, atmosAllowed: true)
            ])

        factory.fallBackToYouTube(first)
        let refusedItems = factory.prefetchItems(for: [first, second])
        XCTAssertEqual(
            refusedItems.map(\.key),
            [
                AudioCacheKey.youtube(videoId: first.videoId),
                AudioCacheKey.substitute(videoId: second.videoId, atmosAllowed: true)
            ])

        var launch = AppLaunchOptions()
        launch.restoresQueue = false
        launch.integratesWithSystem = false
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "bitchord.scope.\(UUID().uuidString)"))
        let model = AppModel(
            settings: makeTestSettings(),
            likeState: LikeState(),
            searchHistory: SearchHistory(defaults: defaults),
            network: NetworkMonitor(),
            innerTube: InnerTubeClient(),
            audioCache: nil,
            launch: launch
        )
        let engine = model.engine
        addTeardownBlock { @MainActor in engine.shutdown() }
        let initialScope = model.player.sources.readAheadScope()
        model.settings.dolbyAtmos.toggle()
        XCTAssertNotEqual(model.player.sources.readAheadScope(), initialScope)
    }
}
