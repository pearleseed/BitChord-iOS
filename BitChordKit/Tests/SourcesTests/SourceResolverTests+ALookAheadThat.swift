import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

extension SourceResolverTests {

    /// A look ahead that gives up marks YouTube's copy for the upgrade even when YouTube was ready
    /// late: the hold is counted from the race's start, so it runs out before the sources' limit.
    @MainActor
    func testALookAheadThatGivesUpMarksALateYouTubeCopyForTheUpgrade() async throws {
        // Sources' limit: 1.0 + (0.5 − 0.2) = 1.3 s from the start. YouTube is ready at 0.6 s, past
        // the 0.3 s margin, so a hold counted from YouTube's readiness would end at 1.6 s, after it.
        let addon = FakeSource("addon", after: 30_000, format: StreamFormat(codec: "flac"), kind: .addon)
        let (resolver, registry) = resolver(
            [addon], youTube: FakeYouTubeResolver(delay: 600), directSourceWait: 0.2, aheadSourceWait: 1,
            substituteTimeout: 0.5)
        seed(registry, [addon])
        var ahead = waiting
        ahead.readsAheadFromSources = true
        let stream = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt125"), request: ahead)
        XCTAssertEqual(stream.origin, .youtube)
        XCTAssertTrue(stream.belowRequest, "marked for the upgrade, so it isn't kept as the track's answer")
    }

    /// Holding is for a stream YouTube has: a YouTube failure still waits on the sources.
    @MainActor
    func testWaitingForSourcesStillWaitsOnTheSourcesWhenYouTubeFails() async throws {
        let addon = FakeSource("addon", after: 150, format: StreamFormat(codec: "flac"), kind: .addon)
        let (resolver, registry) = resolver(
            [addon], youTube: FakeYouTubeResolver(delay: 0, fails: true), directSourceWait: 0.05)
        seed(registry, [addon])
        let stream = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: waiting)
        XCTAssertEqual(stream.sourceConfigId, "addon")
    }

    /// Medium quality permits YouTube alone, so no source is raced at all.
    @MainActor
    func testResolveStreamUnderMediumQualityGoesStraightToYouTube() async throws {
        let addon = FakeSource("addon", after: 0, format: StreamFormat(codec: "flac"), kind: .addon)
        let youTube = FakeYouTubeResolver(delay: 0)
        let (resolver, registry) = resolver([addon], youTube: youTube)
        seed(registry, [addon])
        let stream = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: .playback(.medium))
        XCTAssertEqual(stream.origin, .youtube)
        XCTAssertFalse(addon.asked)
        XCTAssertFalse(stream.belowRequest)
    }

    /// An age-gated track YouTube will never serve: its quick failure must not end the race while a
    /// catalogue that has it is still answering.
    @MainActor
    func testResolveStreamWaitsForASourceWhenYouTubeFailsFirst() async throws {
        let addon = FakeSource("addon", after: 150, format: StreamFormat(codec: "flac"), kind: .addon)
        let youTube = FakeYouTubeResolver(delay: 0, fails: true)
        let (resolver, registry) = resolver([addon], youTube: youTube)
        seed(registry, [addon])
        let stream = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: .playback(.lossless))
        XCTAssertEqual(stream.sourceConfigId, "addon")
    }

    /// A source-backed track plays from its pin; a disabled pin is not reopened, and the track
    /// falls to another source.
    @MainActor
    func testASourceBackedTrackPlaysFromItsPinUnlessThePinIsSwitchedOff() async throws {
        let pinned = FakeSource("pinned", after: 0, format: StreamFormat(codec: "mp4", kbps: 320), kind: .addon)
        let other = FakeSource("other", after: 0, format: StreamFormat(codec: "mp3", kbps: 256), kind: .addon)
        let (resolver, registry) = resolver([pinned, other])
        seed(registry, [pinned, other])
        let track = song(raceTitle, raceArtist, "2:00", id: SourceRegistry.trackKey(configId: "pinned", trackId: "t1"))

        let first = try await resolver.resolveStream(
            for: track, request: .playback(.high).with(sources: [.addon, .youtube]))
        XCTAssertEqual(first.sourceConfigId, "pinned")
        XCTAssertEqual(pinned.streamedIds, ["t1"])

        registry.setEnabled("pinned", false)
        let second = try await resolver.resolveStream(
            for: track, request: .playback(.high).with(sources: [.addon, .youtube]))
        XCTAssertEqual(second.sourceConfigId, "other")
    }

    /// With lossless asked for and a lossy pin, a lossless-capable source above it goes first — and
    /// only a genuinely lossless answer from it counts.
    @MainActor
    func testALossyPinIsUpgradedByALosslessSourceRankedAboveIt() async throws {
        let addon = FakeSource("addon", after: 0, format: StreamFormat(codec: "flac"), kind: .addon)
        let jio = FakeSource("jio", after: 0, format: StreamFormat(codec: "mp4", kbps: 320), kind: .jioSaavn)
        let (resolver, registry) = resolver([addon])
        seed(registry, [addon])
        let jioId = registry.configs.first { $0.kind == .jioSaavn }!.id
        _ = jio
        let track = song(
            raceTitle, raceArtist, "2:00", id: SourceRegistry.trackKey(configId: jioId, trackId: "saavn-1"))
        let stream = try await resolver.resolveStream(for: track, request: .playback(.lossless))
        XCTAssertEqual(stream.format.codec, "flac")
        XCTAssertEqual(stream.sourceConfigId, "addon")
    }

    /// Downloads: the Standard (capped) rung is YouTube's alone; lossless takes a bit-exact file;
    /// High refuses one and keeps a 320 over YouTube.
    @MainActor
    func testDownloadsFollowTheDownloadQualityNotTheStreamingCeiling() async throws {
        let addon = FakeSource("addon", after: 0, format: StreamFormat(codec: "flac"), kind: .addon)
        let jio = FakeSource("jio", after: 0, format: StreamFormat(codec: "mp4", kbps: 320), kind: .jioSaavn)
        let (resolver, registry) = resolver([addon, jio])
        seed(registry, [addon, jio])
        let target = raceTarget()

        let standard = try await resolver.forDownload(target, request: .download(.standard))
        XCTAssertNil(standard)
        let lossless = try await resolver.forDownload(target, request: .download(.lossless))
        XCTAssertEqual(lossless?.format.codec, "flac")
        let high = try await resolver.forDownload(target, request: .download(.high))
        XCTAssertEqual(high?.format.kbps, 320, "High keeps JioSaavn's 320 and refuses the FLAC")
    }

    @MainActor
    func testADownloadFallsToYouTubeWhenNothingBeatsItsAac() async throws {
        let thin = FakeSource("jio", after: 0, format: StreamFormat(codec: "mp4", kbps: 160), kind: .jioSaavn)
        let youTube = FakeYouTubeResolver(delay: 0)
        let (resolver, registry) = resolver([thin], youTube: youTube)
        seed(registry, [thin])
        let stream = try await resolver.resolveStream(
            for: song(raceTitle, raceArtist, "2:00", id: "yt123"), request: .download(.high))
        XCTAssertEqual(stream.origin, .youtube)
        XCTAssertTrue(thin.asked)
    }

    @MainActor
    func testUpgradeForSkipsTheSourceAlreadyServingTheTrack() async throws {
        let serving = FakeSource("serving", after: 0, format: StreamFormat(codec: "flac"), kind: .addon)
        let other = FakeSource("other", after: 0, format: StreamFormat(codec: "mp4", kbps: 320), kind: .addon)
        let (resolver, registry) = resolver([serving, other])
        seed(registry, [serving, other])
        let stream = try await resolver.upgradeFor(
            raceTarget(), playing: StreamFormat(codec: "aac", kbps: 128), servedBy: "serving",
            request: .playback(.lossless))
        XCTAssertEqual(stream?.sourceConfigId, "other")
        XCTAssertFalse(serving.asked)
    }

    /// Two add-ons hold the recording and the first ranks higher, but its server answers its copy
    /// with a 502. The second look takes the second add-on's copy instead of handing the
    /// swap a dead link and giving up.
    @MainActor
    func testUpgradeForPassesOverADeadCopyToTheNextAddon() async throws {
        let first = FakeSource("first", after: 0, format: StreamFormat(codec: "flac"), kind: .addon)
        let second = FakeSource("second", after: 0, format: StreamFormat(codec: "flac"), kind: .addon)
        media.register(host: "first") { _ in .status(502) }
        let (resolver, registry) = resolver([first, second])
        seed(registry, [first, second])
        let stream = try await resolver.upgradeFor(
            raceTarget(), playing: StreamFormat(codec: "aac", kbps: 128), request: .playback(.lossless))
        XCTAssertEqual(stream?.sourceConfigId, "second")
        XCTAssertTrue(first.asked)
    }

    /// One add-on that stops answering can't hold the second look: once a copy worth swapping
    /// is in hand, the others get a few seconds to beat it, not their whole timeouts.
    @MainActor
    func testUpgradeForDoesNotWaitOutADeadAddon() async throws {
        let dead = FakeSource("dead", after: 30_000, format: StreamFormat(codec: "flac"), kind: .addon)
        let quick = FakeSource("quick", after: 5, format: StreamFormat(codec: "flac"), kind: .addon)
        let (resolver, registry) = resolver([dead, quick])
        seed(registry, [dead, quick])
        let started = Date()
        let stream = try await resolver.upgradeFor(
            raceTarget(), playing: StreamFormat(codec: "aac", kbps: 128), request: .playback(.lossless))
        XCTAssertEqual(stream?.sourceConfigId, "quick")
        XCTAssertLessThan(Date().timeIntervalSince(started), 15, "the second look waited out the dead add-on")
    }

    @MainActor
    func testCanSubstituteForYouTubeOnlyWhenSomethingOutranksIt() {
        let addon = FakeSource("addon", after: 0, format: nil, kind: .addon)
        let (resolver, registry) = resolver([addon])
        XCTAssertFalse(
            resolver.canSubstituteForYouTube(.playback(.lossless)), "JioSaavn is off by default and no addon yet")
        seed(registry, [addon])
        XCTAssertTrue(resolver.canSubstituteForYouTube(.playback(.lossless)))
        XCTAssertFalse(resolver.canSubstituteForYouTube(.playback(.low)))
        for config in registry.configs where config.kind == .jioSaavn { registry.setEnabled(config.id, false) }
        XCTAssertFalse(resolver.hasUpgradeSource(.playback(.lossless), excluding: addon.configId))
    }

    @MainActor
    func testYouTubeOnlyReturnsThePlayableStreamAtEveryQualityWithoutAnUpgrade() async throws {
        let (resolver, _) = resolver(youTube: FakeYouTubeResolver(delay: 0))
        let track = song(raceTitle, raceArtist, "2:00", id: "yt123")
        for quality in [AudioQuality.medium, .high, .lossless] {
            let request = StreamRequest.playback(quality)
            let stream = try await resolver.resolveStream(for: track, request: request)
            XCTAssertEqual(stream.origin, .youtube)
            XCTAssertFalse(stream.belowRequest)
            XCTAssertNil(resolver.takeStillLooking(track.videoId))
            let upgrade = try await resolver.upgradeFor(raceTarget(), playing: stream.format, request: request)
            XCTAssertNil(upgrade)
        }
    }

    @MainActor
    func testRemovedSourceCannotReturnAnUpgradeFromItsRunningLookup() async throws {
        let addon = FakeSource("removed", after: 150, format: StreamFormat(codec: "flac"), kind: .addon)
        let (resolver, registry) = resolver([addon])
        registry.add(SourceConfig(id: addon.configId, kind: .addon, baseUrl: "https://removed.test"))
        let lookup = Task {
            try await resolver.upgradeFor(
                raceTarget(), playing: StreamFormat(codec: "aac", kbps: 128), request: .playback(.lossless))
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while !addon.asked, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(addon.asked)
        registry.remove(addon.configId)
        let upgrade = try await lookup.value
        XCTAssertNil(upgrade)
        XCTAssertFalse(resolver.canSubstituteForYouTube(.playback(.lossless)))
    }

    @MainActor
    func testUpgradeCancellationDoesNotWaitForAnUnresponsiveProvider() async throws {
        let addon = FakeSource(
            "slow", after: 1_000, format: StreamFormat(codec: "flac"), kind: .addon, ignoresCancellation: true)
        let (resolver, registry) = resolver([addon])
        seed(registry, [addon])
        let lookup = Task {
            try await resolver.upgradeFor(
                raceTarget(), playing: StreamFormat(codec: "aac", kbps: 128), request: .playback(.lossless))
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while !addon.asked, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(addon.asked)
        let started = ContinuousClock.now
        lookup.cancel()
        do {
            _ = try await lookup.value
            XCTFail("The cancelled lookup returned a verdict")
        } catch is CancellationError {
            XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(500))
        }
    }

    @MainActor
    func testUpgradeSettlesWhenNoProviderAnswersBeforeTheDeadline() async throws {
        let addon = FakeSource(
            "stalled", after: 1_000, format: StreamFormat(codec: "flac"), kind: .addon, ignoresCancellation: true)
        let (resolver, registry) = resolver([addon], upgradeLookupTimeout: 0.10)
        seed(registry, [addon])
        let started = ContinuousClock.now
        let upgrade = try await resolver.upgradeFor(
            raceTarget(), playing: StreamFormat(codec: "aac", kbps: 128), request: .playback(.lossless))
        XCTAssertTrue(addon.asked)
        XCTAssertNil(upgrade)
        XCTAssertLessThan(ContinuousClock.now - started, .milliseconds(500))
    }
}

extension SourceResolverTests {

    func testTargetIsReadBackOutOfAPlaybackURI() {
        let target = SourceResolver.target(
            in: "bitchord://source?s=c&t=t&n=Paniyon%20Sa&a=Atif%20Aslam&d=247&l=Satyameva&e=1&m=1")
        XCTAssertEqual(
            target,
            TrackMatcher.Target(
                "Paniyon Sa", "Atif Aslam", durationSec: 247, album: "Satyameva", isExplicit: true, isVideo: true))
    }
}

extension StreamRequest {
    func with(sources: Set<SourceKind>) -> StreamRequest {
        var copy = self
        copy.permittedSources = sources
        return copy
    }
}

/// A source that answers after `after` milliseconds with a stream of `format` (per-row formats
/// override), or with nothing when `format` is nil and no rows are given.
final class FakeSource: MusicSource, @unchecked Sendable {
    let configId: String
    let displayName: String
    let kind: SourceKind
    var config: SourceConfig?
    let delay: UInt64
    let format: StreamFormat?
    let candidates: [Song]?
    let formats: [String: StreamFormat]
    let ignoresCancellation: Bool
    private let lock = NSLock()
    private var _asked = false
    private var _cancelled = false
    private var _streamed: [String] = []

    init(
        _ name: String, after milliseconds: UInt64, format: StreamFormat?, kind: SourceKind = .jioSaavn,
        candidates: [Song]? = nil, formats: [String: StreamFormat] = [:], config: SourceConfig? = nil,
        ignoresCancellation: Bool = false
    ) {
        self.config = config
        configId = name
        displayName = name
        self.kind = kind
        delay = milliseconds
        self.format = format
        self.candidates = candidates
        self.formats = formats
        self.ignoresCancellation = ignoresCancellation
    }

    var asked: Bool { lock.withLock { _asked } }
    var cancelled: Bool { lock.withLock { _cancelled } }
    var streamedIds: [String] { lock.withLock { _streamed } }

    func health() async -> SourceHealth { .available() }

    func search(_ query: String, limit: Int, waitForAll: Bool, tier: StreamRequest.Tier?) async throws -> [Song] {
        lock.withLock { _asked = true }
        do {
            if ignoresCancellation {
                let delay = delay
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(delay))) {
                        continuation.resume()
                    }
                }
            } else {
                try await Task.sleep(nanoseconds: delay * 1_000_000)
            }
        } catch {
            lock.withLock { _cancelled = true }
            throw error
        }
        if let candidates { return candidates }
        guard format != nil else { return [] }
        return [Song(videoId: "\(configId)-1", title: "Paniyon Sa", artist: "Atif Aslam", durationText: "2:00")]
    }

    func stream(trackId: String, tier: StreamRequest.Tier) async throws -> ResolvedStream? {
        lock.withLock { _streamed.append(trackId) }
        guard let chosen = formats[trackId] ?? format else { return nil }
        let host = configId.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "'", with: "")
        return ResolvedStream(
            url: URL(string: "https://\(host)/\(trackId)")!,
            origin: kind == .addon ? .addon : .jioSaavn, format: chosen)
    }
}
