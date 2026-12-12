import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

extension SourceResolverTests {

    // MARK: What a lossy source has to beat to become a file

    func testA320FromASourceIsWorthKeepingOverYouTubesAac() {
        XCTAssertTrue(SourceResolver.beatsYouTubeAac(StreamFormat(codec: "mp4", kbps: 320)))
    }

    func testAThinnerRenditionLosesToYouTubesAac() {
        XCTAssertFalse(SourceResolver.beatsYouTubeAac(StreamFormat(codec: "mp3", kbps: 128)))
        XCTAssertFalse(SourceResolver.beatsYouTubeAac(StreamFormat(codec: "mp4", kbps: 160)))
        XCTAssertFalse(SourceResolver.beatsYouTubeAac(StreamFormat(codec: "aac", kbps: 256)))
    }

    func testAnUnstatedRenditionIsNotWorthKeeping() {
        XCTAssertFalse(SourceResolver.beatsYouTubeAac(StreamFormat()))
        XCTAssertFalse(SourceResolver.beatsYouTubeAac(StreamFormat(codec: "mp4")))
    }

    func testOnlyTheQuickSourceIsWorthResolvingAheadOfPlayback() {
        XCTAssertTrue(SourceKind.jioSaavn.worthPrefetching)
        XCTAssertFalse(SourceKind.module.worthPrefetching)
        XCTAssertFalse(SourceKind.customModule.worthPrefetching)
        XCTAssertFalse(SourceKind.youtube.worthPrefetching)
    }
    func raceTarget() -> TrackMatcher.Target { TrackMatcher.Target(raceTitle, raceArtist, durationSec: 120) }

    @MainActor
    func resolver(
        _ sources: [FakeSource] = [], youTube: StreamResolving? = nil, atmos: Bool = true,
        directSourceWait: TimeInterval = SourceResolver.directSourceWait,
        aheadSourceWait: TimeInterval = SourceResolver.aheadSourceWait,
        substituteTimeout: TimeInterval = SourceResolver.substituteTimeout,
        upgradeLookupTimeout: TimeInterval? = nil
    ) -> (SourceResolver, SourceRegistry) {
        let environment = SourceEnvironment(
            session: media.makeSession(),
            deviceCodecs: .fixed(true),
            dolbyAtmosEnabled: { atmos },
            youTubeStreams: youTube
        )
        let byId = Dictionary(uniqueKeysWithValues: sources.map { ($0.configId, $0) })
        let registry = SourceRegistry(
            store: nil, environment: environment,
            factory: { config, _ in
                byId[config.id] ?? FakeSource(config.id, after: 0, format: nil, kind: config.kind)
            })
        return (
            SourceResolver(
                registry: registry, directSourceWait: directSourceWait, aheadSourceWait: aheadSourceWait,
                substituteTimeout: substituteTimeout, upgradeLookupTimeout: upgradeLookupTimeout), registry
        )
    }

    @MainActor
    func testJioSaavnSubstitutionRefusesConflictingAlbumsWithoutATargetAlbum() async throws {
        var villager = song("Brown Rang", "Yo Yo Honey Singh", "2:59", id: "international-villager")
        villager.albumName = "International Villager"
        var chaarIkke = song("Brown Rang", "Yo Yo Honey Singh", "2:54", id: "chaar-ikke")
        chaarIkke.albumName = "Chaar Ikke"
        let source = FakeSource(
            "JioSaavn", after: 0, format: StreamFormat(codec: "mp4", kbps: 320), candidates: [villager, chaarIkke])
        let (resolver, _) = resolver()
        let found = try await resolver.bestAcross(
            [source], TrackMatcher.Target("Brown Rang", "Yo Yo Honey Singh", durationSec: 175), .best)
        XCTAssertNil(found)
    }

    /// The '9:45' case as a race: JioSaavn's quick 320 starts the track; the slow source is asked,
    /// just not waited for.
    @MainActor
    func testTakesTheQuickAnswerRatherThanWaitingForASlowBetterOne() async throws {
        let slow = FakeSource("Ricky's Addon", after: 2_000, format: StreamFormat(codec: "flac"), kind: .addon)
        let quick = FakeSource("JioSaavn", after: 5, format: StreamFormat(codec: "mp4", kbps: 320))
        let (resolver, _) = resolver()
        let started = Date()
        let found = try await resolver.bestAcross([slow, quick], raceTarget(), .lossless)
        XCTAssertEqual(found?.0.displayName, "JioSaavn")
        XCTAssertEqual(found?.1.format.kbps, 320)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1, "it waited for the slow source")
        XCTAssertTrue(slow.asked)
    }

    @MainActor
    func testAbandonsTheSourcesStillRunningOnceItHasAnAnswer() async throws {
        let slow = FakeSource("Ricky's Addon", after: 2_000, format: StreamFormat(codec: "flac"), kind: .addon)
        let quick = FakeSource("JioSaavn", after: 5, format: StreamFormat(codec: "mp4", kbps: 320))
        let (resolver, _) = resolver()
        _ = try await resolver.bestAcross([slow, quick], raceTarget(), .lossless)
        XCTAssertTrue(slow.cancelled, "the slow source was left running")
    }

    @MainActor
    func testPrefersTheBetterOfTwoAnswersThatArriveTogether() async throws {
        let worse = FakeSource("Ricky's Addon", after: 5, format: StreamFormat(codec: "mp3", kbps: 128), kind: .addon)
        let better = FakeSource("JioSaavn", after: 5, format: StreamFormat(codec: "mp4", kbps: 320))
        let (resolver, _) = resolver()
        let found = try await resolver.bestAcross([worse, better], raceTarget(), .lossless)
        XCTAssertEqual(found?.0.displayName, "JioSaavn")
        XCTAssertEqual(found?.1.format.kbps, 320)
    }

    @MainActor
    func testKeepsWaitingWhenTheFirstSourceToAnswerHasNothing() async throws {
        let empty = FakeSource("Ricky's Addon", after: 5, format: nil, kind: .addon)
        let holder = FakeSource("JioSaavn", after: 200, format: StreamFormat(codec: "mp4", kbps: 320))
        let (resolver, _) = resolver()
        let found = try await resolver.bestAcross([empty, holder], raceTarget(), .lossless)
        XCTAssertEqual(found?.0.displayName, "JioSaavn")
    }

    @MainActor
    func testHasNothingWhenNoSourceHoldsTheTrack() async throws {
        let (resolver, _) = resolver()
        let found = try await resolver.bestAcross(
            [FakeSource("A", after: 5, format: nil), FakeSource("B", after: 10, format: nil)],
            raceTarget(), .lossless
        )
        XCTAssertNil(found)
    }

    /// The patient upgrade must not let JioSaavn's quick 320 cancel a slower FLAC.
    @MainActor
    func testPatientUpgradeChoosesTheBetterLaterAnswer() async throws {
        let playing = StreamFormat(codec: "opus", kbps: 141)
        let slowLossless = FakeSource("Ricky's Addon", after: 200, format: StreamFormat(codec: "flac"), kind: .addon)
        let quickLossy = FakeSource("JioSaavn", after: 5, format: StreamFormat(codec: "mp4", kbps: 320))
        let (resolver, _) = resolver()
        let found = try await resolver.bestAcross(
            [slowLossless, quickLossy], raceTarget(), .lossless,
            waitForAll: true, strictLength: true,
            accept: { _, stream in SourceResolver.worthSwapping(stream.format, playing: playing) }
        )
        XCTAssertEqual(found?.0.displayName, "Ricky's Addon")
        XCTAssertEqual(found?.1.format.codec, "flac")
        XCTAssertFalse(slowLossless.cancelled)
    }

    @MainActor
    func testUpgradeRefusesSameTitleAndRuntimeFromADifferentArtist() async throws {
        let wrongMexico = FakeSource(
            "Ricky's Addon", after: 0, format: StreamFormat(codec: "flac"), kind: .addon,
            candidates: [song("Mexico", "CAKE", "3:26")])
        let (resolver, _) = resolver()
        let found = try await resolver.bestAcross(
            [wrongMexico], TrackMatcher.Target("Mexico", "Karan Aujla", durationSec: 207), .lossless,
            waitForAll: true, strictLength: true, requireSharedArtist: true
        )
        XCTAssertNil(found)
    }

    @MainActor
    func testKeepsWaitingWhenTheQuickAnswerIsRefused() async throws {
        let playing = StreamFormat(codec: "opus", kbps: 141)
        let quickRefused = FakeSource(
            "Ricky's Addon", after: 5, format: StreamFormat(codec: "mp3", kbps: 128), kind: .addon)
        let slowTaken = FakeSource("JioSaavn", after: 200, format: StreamFormat(codec: "mp4", kbps: 320))
        let (resolver, _) = resolver()
        let found = try await resolver.bestAcross(
            [quickRefused, slowTaken], raceTarget(), .lossless,
            accept: { _, stream in SourceResolver.worthSwapping(stream.format, playing: playing) }
        )
        XCTAssertEqual(found?.0.displayName, "JioSaavn")
    }

    /// A lossless request answered with an MP3 is kept only as a floor, marked below request, and
    /// the best refused rendition is the floor rather than the first.
    @MainActor
    func testAnUnderQualityAnswerIsAFloorMarkedBelowRequest() async throws {
        let rows = [
            song(raceTitle, raceArtist, "2:00", id: "row-128"),
            song(raceTitle, raceArtist, "2:00", id: "row-320")
        ]
        let source = FakeSource(
            "Addon", after: 0, format: nil, kind: .addon, candidates: rows,
            formats: [
                "row-128": StreamFormat(codec: "mp3", kbps: 128),
                "row-320": StreamFormat(codec: "aac", kbps: 320)
            ])
        let (resolver, _) = resolver()
        let stream = try await resolver.matchAndStream(source, raceTarget(), .lossless)
        XCTAssertEqual(stream?.format.kbps, 320)
        XCTAssertEqual(stream?.belowRequest, true)
        XCTAssertEqual(stream?.durationSeconds, 120)
        XCTAssertEqual(stream?.sourceConfigId, "Addon")
    }
}
