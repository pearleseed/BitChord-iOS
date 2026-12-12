import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

extension SourceResolverTests {

    // MARK: Entry points

    @MainActor
    func seed(_ registry: SourceRegistry, _ sources: [FakeSource]) {
        for source in sources {
            registry.add(
                SourceConfig(
                    id: source.configId, kind: source.kind, label: source.displayName,
                    baseUrl: "https://\(source.configId).example", enabled: true))
        }
        // Enable JioSaavn built-in and order user-added first (rank does that).
        for config in registry.configs where config.kind == .jioSaavn { registry.setEnabled(config.id, true) }
    }

    /// Observed on an iPad: gglos answered first with a 3:17 copy of the same title and artist, and
    /// took the row from Qobuz's right 2:42.
    @MainActor
    func testTheStartRefusesASongRowsCopyFarFromItsLengthForTheRightOne() async throws {
        let wrong = FakeSource(
            "gglos", after: 0, format: StreamFormat(codec: "flac"), kind: .addon,
            candidates: [song(bangBang, "Nancy Sinatra", "3:17", id: "wrong")])
        let right = FakeSource(
            "Qobuz", after: 5, format: StreamFormat(codec: "flac"), kind: .addon,
            candidates: [song(bangBang, "Nancy Sinatra", "2:42", id: "right")])
        let (resolver, registry) = resolver([wrong, right], youTube: FakeYouTubeResolver(delay: 1_000))
        seed(registry, [wrong, right])

        let stream = try await resolver.resolveStream(
            for: song(bangBang, "Nancy Sinatra", "2:42", id: "bQD-mcJUbR4"), request: .playback(.lossless))

        XCTAssertEqual(stream.sourceConfigId, "Qobuz")
        XCTAssertEqual(wrong.streamedIds, [], "the wrong copy isn't even opened")
    }

    /// Nothing near the row's length: the source has missed, and YouTube's upload plays the song
    /// that was asked for.
    @MainActor
    func testACopyFarFromASongRowsLengthLeavesTheRowToYouTube() async throws {
        let wrong = FakeSource(
            "gglos", after: 0, format: StreamFormat(codec: "flac"), kind: .addon,
            candidates: [song(bangBang, "Nancy Sinatra", "3:17")])
        let (resolver, registry) = resolver([wrong], youTube: FakeYouTubeResolver(delay: 5))
        seed(registry, [wrong])

        let stream = try await resolver.resolveStream(
            for: song(bangBang, "Nancy Sinatra", "2:42", id: "bQD-mcJUbR4"), request: .playback(.lossless))

        XCTAssertEqual(stream.origin, .youtube)
        XCTAssertEqual(wrong.streamedIds, [])
    }

    /// The limit itself: the only copy there is starts the row at 5 s off, and not at 6.
    @MainActor
    func testASongRowIsStartedByACopyUpToTheLimitOffAndNotBeyond() async throws {
        let target = TrackMatcher.Target("Feeling Good", "Nina Simone", durationSec: 174)
        func found(_ duration: String) async throws -> Bool {
            let source = FakeSource(
                "addon", after: 0, format: StreamFormat(codec: "flac"), kind: .addon,
                candidates: [song("Feeling Good", "Nina Simone", duration)])
            let (resolver, _) = resolver()
            return try await resolver.bestAcross([source], target, .lossless) != nil
        }
        let atLimit = try await found("2:59")
        let beyond = try await found("3:00")
        XCTAssertEqual(SourceResolver.startDriftSec, 5)
        XCTAssertTrue(atLimit)
        XCTAssertFalse(beyond)
    }

    /// A video row runs long on its intro and outro: it keeps the matcher's allowance.
    @MainActor
    func testAVideoRowKeepsItsAllowance() async throws {
        let source = FakeSource(
            "addon", after: 0, format: StreamFormat(codec: "flac"), kind: .addon,
            candidates: [song(bangBang, "Nancy Sinatra", "3:17")])
        let (resolver, _) = resolver()
        let found = try await resolver.bestAcross(
            [source], TrackMatcher.Target(bangBang, "Nancy Sinatra", durationSec: 162, isVideo: true), .lossless)
        XCTAssertNotNil(found)
    }

    /// No length to measure on either side: nothing to refuse it on, as before.
    @MainActor
    func testARowOrACopyWithNoKnownLengthIsNotRefused() async throws {
        let stated = FakeSource(
            "stated", after: 0, format: StreamFormat(codec: "flac"), kind: .addon,
            candidates: [song(bangBang, "Nancy Sinatra", "3:17")])
        let unstated = FakeSource(
            "unstated", after: 0, format: StreamFormat(codec: "flac"), kind: .addon,
            candidates: [song(bangBang, "Nancy Sinatra")])
        let (resolver, _) = resolver()
        let forNoLength = try await resolver.bestAcross(
            [stated], TrackMatcher.Target(bangBang, "Nancy Sinatra"), .lossless)
        let ofNoLength = try await resolver.bestAcross(
            [unstated], TrackMatcher.Target(bangBang, "Nancy Sinatra", durationSec: 162), .lossless)
        XCTAssertNotNil(forNoLength)
        XCTAssertNotNil(ofNoLength)
    }

    /// A YouTube track: a ranked source that answers first wins the race and plays.
    @MainActor
    func testResolveStreamPrefersARankedSourceThatAnswersFirst() async throws {
        let addon = FakeSource("addon", after: 5, format: StreamFormat(codec: "flac"), kind: .addon)
        let youTube = FakeYouTubeResolver(delay: 1_000)
        let (resolver, registry) = resolver([addon], youTube: youTube)
        seed(registry, [addon])
        let stream = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: .playback(.lossless))
        XCTAssertEqual(stream.format.codec, "flac")
        XCTAssertEqual(stream.sourceConfigId, "addon")
        XCTAssertFalse(stream.belowRequest)
        XCTAssertNil(resolver.takeStillLooking("yt123"), "a lookup that won leaves nothing for the second look")
    }

    /// YouTube answering first plays at once, marked for a second look while sources still search.
    /// The sources' lookup isn't cancelled: it is handed over, once, and lands their copy (Android
    /// `DirectSourceGate.stillLooking`).
    @MainActor
    func testResolveStreamStartsOnYouTubeWhenItWinsAndMarksItForASecondLook() async throws {
        let addon = FakeSource("addon", after: 2_000, format: StreamFormat(codec: "flac"), kind: .addon)
        let youTube = FakeYouTubeResolver(delay: 5)
        let (resolver, registry) = resolver([addon], youTube: youTube)
        seed(registry, [addon])
        let stream = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: .playback(.lossless))
        XCTAssertEqual(stream.origin, .youtube)
        XCTAssertTrue(stream.belowRequest)

        let lookup = try XCTUnwrap(
            resolver.takeStillLooking("yt123"), "the lookup still running is handed to the second look")
        XCTAssertNil(resolver.takeStillLooking("yt123"), "handed over once")
        let late = await lookup.value
        XCTAssertEqual(late?.sourceConfigId, "addon")
        XCTAssertEqual(late?.format.codec, "flac")
        XCTAssertFalse(addon.cancelled, "YouTube's win didn't cancel the add-on's search")
    }

    /// A handed-over lookup is still under the sources' limit: a source that never answers ends it
    /// empty at the limit, not whenever the source gives up.
    @MainActor
    func testALookupHandedToTheSecondLookEndsAtTheSourcesLimit() async throws {
        let addon = FakeSource("addon", after: 60_000, format: StreamFormat(codec: "flac"), kind: .addon)
        let (resolver, registry) = resolver([addon], youTube: FakeYouTubeResolver(delay: 5), substituteTimeout: 0.5)
        seed(registry, [addon])
        let started = ContinuousClock.now
        _ = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: .playback(.lossless))

        let lookup = try XCTUnwrap(resolver.takeStillLooking("yt123"))
        let late = await lookup.value
        XCTAssertNil(late)
        XCTAssertLessThan(started.duration(to: .now), .seconds(10))
        XCTAssertTrue(addon.cancelled, "the stuck search is let go at the limit")
    }

    @MainActor
    func testHandedOffLookupEndsAtItsDeadlineEvenWhenTheProviderIgnoresCancellation() async throws {
        let addon = FakeSource(
            "stalled", after: 1_200, format: StreamFormat(codec: "flac"), kind: .addon, ignoresCancellation: true)
        let (resolver, registry) = resolver([addon], youTube: FakeYouTubeResolver(delay: 5), substituteTimeout: 0.10)
        seed(registry, [addon])
        let track = song(raceTitle, raceArtist, "2:00", id: "yt123")
        let stream = try await resolver.resolveStream(for: track, request: .playback(.lossless))
        XCTAssertEqual(stream.origin, .youtube)
        XCTAssertTrue(stream.belowRequest)

        let lookup = try XCTUnwrap(resolver.takeStillLooking(track.videoId))
        let started = ContinuousClock.now
        let late = await lookup.value

        XCTAssertTrue(addon.asked)
        XCTAssertNil(late)
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(600))
    }

    var waiting: StreamRequest {
        var request = StreamRequest.playback(.lossless)
        request.waitsForSources = true
        return request
    }

    /// Direct source stream: YouTube is ready at once, but a ranked source answering inside the cap
    /// starts the track, in lossless from the first second and with nothing left to upgrade.
    @MainActor
    func testWaitingForSourcesPlaysARankedSourceThatAnswersWithinTheCap() async throws {
        let addon = FakeSource("addon", after: 100, format: StreamFormat(codec: "flac"), kind: .addon)
        let (resolver, registry) = resolver([addon], youTube: FakeYouTubeResolver(delay: 0), directSourceWait: 5)
        seed(registry, [addon])
        let stream = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: waiting)
        XCTAssertEqual(stream.sourceConfigId, "addon")
        XCTAssertEqual(stream.format.codec, "flac")
        XCTAssertFalse(stream.belowRequest)
    }

    /// The ranked sources finishing with nothing releases YouTube's held stream at once: not marked
    /// below request, and well before the cap.
    @MainActor
    func testWaitingForSourcesPlaysYouTubeAtOnceWhenNoSourceHasTheTrack() async throws {
        let addon = FakeSource("addon", after: 50, format: nil, kind: .addon)
        let (resolver, registry) = resolver([addon], youTube: FakeYouTubeResolver(delay: 0), directSourceWait: 30)
        seed(registry, [addon])
        let started = ContinuousClock.now
        let stream = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: waiting)
        XCTAssertEqual(stream.origin, .youtube)
        XCTAssertFalse(stream.belowRequest)
        XCTAssertLessThan(started.duration(to: .now), .seconds(10))
    }

    /// A source slower than the cap loses to YouTube, which plays marked for the usual mid-song upgrade.
    @MainActor
    func testWaitingForSourcesPlaysYouTubeBelowRequestOncePastTheCap() async throws {
        let addon = FakeSource("addon", after: 30_000, format: StreamFormat(codec: "flac"), kind: .addon)
        let (resolver, registry) = resolver([addon], youTube: FakeYouTubeResolver(delay: 0), directSourceWait: 0.2)
        seed(registry, [addon])
        let started = ContinuousClock.now
        let stream = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: waiting)
        XCTAssertEqual(stream.origin, .youtube)
        XCTAssertTrue(stream.belowRequest)
        XCTAssertLessThan(started.duration(to: .now), .seconds(10))
    }

    /// Queue only's look at a track ahead outwaits both play-time limits (the hold on YouTube's
    /// stream and the sources' own search limit): a source slower than either still wins, so the
    /// track starts on its copy rather than YouTube's.
    @MainActor
    func testALookAheadInQueueOnlyWaitsPastThePlayTimeCapForTheSources() async throws {
        // A resolver each, so neither answer comes out of the other's cache.
        let playNow = FakeSource("addon", after: 1_500, format: StreamFormat(codec: "flac"), kind: .addon)
        let (nowResolver, nowRegistry) = resolver(
            [playNow], youTube: FakeYouTubeResolver(delay: 0), directSourceWait: 0.2, aheadSourceWait: 10,
            substituteTimeout: 0.5)
        seed(nowRegistry, [playNow])
        let atPlayTime = try await nowResolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: waiting)
        XCTAssertEqual(atPlayTime.origin, .youtube, "played now, the cap still lets YouTube start")

        let lookAhead = FakeSource("addon", after: 1_500, format: StreamFormat(codec: "flac"), kind: .addon)
        let (aheadResolver, aheadRegistry) = resolver(
            [lookAhead], youTube: FakeYouTubeResolver(delay: 0), directSourceWait: 0.2, aheadSourceWait: 10,
            substituteTimeout: 0.5)
        seed(aheadRegistry, [lookAhead])
        var ahead = waiting
        ahead.readsAheadFromSources = true
        let lookedAhead = try await aheadResolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: ahead)
        XCTAssertNotEqual(lookedAhead.origin, .youtube, "a track ahead starts on the source's copy")
        XCTAssertFalse(lookedAhead.belowRequest)
    }
}
