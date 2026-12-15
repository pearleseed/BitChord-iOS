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

// The four integration gaps the shell left: Automix's planner and the cache's renditions, the song
// ↔ music video switch landing at the aligned position, the quality upgrade of a stream that came
// back below the request, and Listen Together's state reaching the queue.

// MARK: - Automix

/// Recorded analyses standing in for the analyzer.
@MainActor
final class RecordedAnalyses: AutomixAnalysisProviding {
    var analyses: [String: TrackAnalysis] = [:]
    var requested: [(trackId: String, uri: URL, duration: Double)] = []

    func analysis(for trackId: String) -> TrackAnalysis { analyses[trackId] ?? TrackAnalysis(trackId: trackId) }

    func state(of trackId: String) -> AutomixAnalysisState {
        analyses[trackId]?.isUsable == true ? .analysed : .waiting
    }

    func request(trackId: String, uri: URL, durationSeconds: Double) {
        requested.append((trackId, uri, durationSeconds))
    }

    /// A fixture recorded by Automix's live test (SoundHelix songs 1 and 2, both models), read
    /// through the analysis store's own file format.
    static func recorded(_ name: String, as trackId: String, test: XCTestCase) throws -> TrackAnalysis {
        let fixture = try XCTUnwrap(
            Bundle(for: PlaybackIntegrationFixtures.self).url(forResource: "\(name).analysis", withExtension: "json")
                ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(
                    path: "Fixtures/\(name).analysis.json"),
            "fixture \(name)"
        )
        let directory = makeTemporaryDirectory(test)
        try FileManager.default.copyItem(at: fixture, to: directory.appending(path: storeFileName(for: trackId)))
        return try XCTUnwrap(AutomixAnalysisStore(directory: directory).load(trackId))
    }

    /// The store's file name for a track id: Java's `String.hashCode` as unsigned, then the
    /// UTF-16 length (AutomixAnalysisStore keeps Android's scheme).
    static func storeFileName(for trackId: String) -> String {
        var hash: Int32 = 0
        for unit in trackId.utf16 { hash = hash &* 31 &+ Int32(unit) }
        return "\(UInt32(bitPattern: hash))_\(trackId.utf16.count).json"
    }
}

final class PlaybackIntegrationFixtures {}

@MainActor
final class AutomixPlannerWiringTests: XCTestCase {
    func context(
        outgoing: Song, incoming: Song, position: TimeInterval, duration: TimeInterval, incomingDuration: TimeInterval?
    ) -> TransitionContext {
        TransitionContext(
            outgoing: PlayableItem(song: outgoing, source: .file(URL(fileURLWithPath: "/dev/null"))),
            incoming: PlayableItem(song: incoming, source: .file(URL(fileURLWithPath: "/dev/null"))),
            position: position,
            duration: duration,
            incomingDuration: incomingDuration,
            fallbackOverlap: 6
        )
    }

    func testTwoRecordedAnalysesBecomeABeatMatchedBlendTheEngineExecutes() throws {
        let analyzer = RecordedAnalyses()
        let outgoing = try RecordedAnalyses.recorded("soundhelix-song-1", as: "shSong00001", test: self)
        let incoming = try RecordedAnalyses.recorded("soundhelix-song-2", as: "shSong00002", test: self)
        analyzer.analyses = ["shSong00001": outgoing, "shSong00002": incoming]
        let planner = AutomixTransitionPlanner { analyzer }
        let first = Song(videoId: "shSong00001", title: "Song 1", artist: "SoundHelix")
        let second = Song(videoId: "shSong00002", title: "Song 2", artist: "SoundHelix")

        let spec = try XCTUnwrap(
            planner.transitionSpec(
                for: context(
                    outgoing: first, incoming: second, position: 30, duration: outgoing.duration,
                    incomingDuration: incoming.duration
                )))

        // What the live run planned from the same numbers (Automix's RecordedAnalysisPlanningTests),
        // carried over into the engine's terms.
        XCTAssertEqual(spec.startTime, 361.810, accuracy: 0.01, "the blend starts at the analysed mix-out")
        XCTAssertEqual(spec.overlap, 5.329, accuracy: 0.01, "eight beats long")
        XCTAssertEqual(
            spec.incomingCueTime, 40.576, accuracy: 0.01, "the incoming track is cued into its intro, not 0:00")
        let expectedRate = (1 / (incoming.bpm / outgoing.bpm) * 10000).rounded() / 10000
        XCTAssertEqual(spec.incomingRate, expectedRate, accuracy: 1e-9, "stretched onto the outgoing tempo")
        guard case .ride(let ride) = spec.filters else { return XCTFail("a DJ blend rides the filters") }
        XCTAssertEqual(ride.style, .djBlend)
        XCTAssertTrue(ride.bassSwap, "the low end changes hands on the beat")
        XCTAssertTrue(spec.isRealMix)
        XCTAssertTrue(spec.markerVisible, "both sides measured: the window may be drawn")

        XCTAssertEqual(
            Set(analyzer.requested.map(\.trackId)), ["shSong00001", "shSong00002"], "both sides are asked for")
        XCTAssertEqual(analyzer.requested.first?.uri.absoluteString, "bitchord://watch?v=shSong00001")
        XCTAssertEqual(planner.pairStatus?.style, .djBlend)
        XCTAssertEqual(planner.pairStatus?.current, .analysed)
        let preview = try XCTUnwrap(planner.mixPreview)
        XCTAssertEqual(preview.outgoingTrackID, "shSong00001")
        XCTAssertEqual(preview.incomingTrackID, "shSong00002")
        XCTAssertTrue(preview.isRealMix)
        XCTAssertFalse(preview.outgoingBars.isEmpty)
        XCTAssertFalse(preview.incomingBars.isEmpty)
        XCTAssertTrue(preview.outgoingBars.allSatisfy { $0 >= 0 && $0 <= 1 })
        XCTAssertTrue(preview.incomingBars.allSatisfy { $0 >= 0 && $0 <= 1 })
        XCTAssertEqual(planner.previewBuildCount, 1)

        // Repeated idle 4 Hz ticks for the same pair and plan must hit the memoized preview cache.
        for offset in stride(from: 31.0, through: 35.0, by: 1.0) {
            _ = planner.transitionSpec(
                for: context(
                    outgoing: first, incoming: second, position: offset, duration: outgoing.duration,
                    incomingDuration: incoming.duration
                ))
        }
        XCTAssertEqual(planner.previewBuildCount, 1, "preview bars should not be recomputed while plan is unchanged")

        // Changing the pair invalidates the memoized key and rebuilds once.
        _ = planner.transitionSpec(
            for: context(
                outgoing: second, incoming: first, position: 30, duration: incoming.duration,
                incomingDuration: outgoing.duration
            ))
        XCTAssertEqual(planner.previewBuildCount, 2)
    }

    func testWithoutAnalysisTheCrossfadeIsTheFallback() {
        let analyzer = RecordedAnalyses()
        let planner = AutomixTransitionPlanner { analyzer }
        let first = Song(videoId: "noAnalysis1", title: "One", artist: "A")
        let second = Song(videoId: "noAnalysis2", title: "Two", artist: "B")

        let spec = planner.transitionSpec(
            for: context(outgoing: first, incoming: second, position: 10, duration: 200, incomingDuration: 180))

        XCTAssertEqual(spec?.startTime ?? 0, 194, accuracy: 0.01, "the fallback fade ends with the track")
        XCTAssertEqual(spec?.overlap ?? 0, 6, accuracy: 0.01)
        XCTAssertEqual(spec?.incomingCueTime, 0)
        XCTAssertEqual(spec?.incomingRate, 1)
        XCTAssertEqual(spec?.isRealMix, false)
        XCTAssertEqual(spec?.markerVisible, false, "nothing measured: no window on the scrubber")
        XCTAssertNil(planner.mixPreview)
    }

    func testInvalidModelAssetsPreservePlainCrossfadeAndClearPreview() throws {
        XCTAssertTrue(
            AutomixTransitionPlanner.bundledModelsAvailable(),
            "production AnalysisModelPolicy gate sees both bundled Core ML models")
        let analyzer = RecordedAnalyses()
        let outgoing = try RecordedAnalyses.recorded("soundhelix-song-1", as: "shSong00001", test: self)
        let incoming = try RecordedAnalyses.recorded("soundhelix-song-2", as: "shSong00002", test: self)
        analyzer.analyses = ["shSong00001": outgoing, "shSong00002": incoming]

        var available = true
        var digestMatches = false
        let planner = AutomixTransitionPlanner(
            canAnalyzeModels: { AnalysisModelPolicy.canAnalyze(available: available, digestMatches: digestMatches) },
            analyzer: { analyzer }
        )
        let first = Song(videoId: "shSong00001", title: "Song 1", artist: "SoundHelix")
        let second = Song(videoId: "shSong00002", title: "Song 2", artist: "SoundHelix")

        // Corrupt/digest-mismatched asset: stays on plain crossfade, never spins up analyzer or smart preview.
        let fallback = try XCTUnwrap(
            planner.transitionSpec(
                for: context(
                    outgoing: first, incoming: second, position: 30, duration: outgoing.duration,
                    incomingDuration: incoming.duration
                )))
        XCTAssertFalse(planner.hasAnalyzer, "invalid assets must not lazily spin up the analyzer")
        XCTAssertTrue(analyzer.requested.isEmpty)
        XCTAssertFalse(fallback.isRealMix)
        XCTAssertFalse(fallback.markerVisible)
        XCTAssertEqual(fallback.overlap, 6, accuracy: 0.01)
        XCTAssertEqual(fallback.incomingCueTime, 0)
        XCTAssertEqual(fallback.incomingRate, 1)
        XCTAssertEqual(planner.pairStatus?.style, .equalPower)
        XCTAssertEqual(planner.pairStatus?.isRealMix, false)
        XCTAssertNil(planner.mixPreview)

        // Once assets validate, smart mix and memoized preview publishing resume normally.
        digestMatches = true
        let smart = try XCTUnwrap(
            planner.transitionSpec(
                for: context(
                    outgoing: first, incoming: second, position: 30, duration: outgoing.duration,
                    incomingDuration: incoming.duration
                )))
        XCTAssertTrue(smart.isRealMix)
        XCTAssertNotNil(planner.mixPreview)
        XCTAssertEqual(planner.previewBuildCount, 1)

        // If assets become unavailable later, plain crossfade returns and preview clears immediately.
        available = false
        let reverted = try XCTUnwrap(
            planner.transitionSpec(
                for: context(
                    outgoing: first, incoming: second, position: 35, duration: outgoing.duration,
                    incomingDuration: incoming.duration
                )))
        XCTAssertFalse(reverted.isRealMix)
        XCTAssertEqual(reverted.overlap, 6, accuracy: 0.01)
        XCTAssertNil(planner.mixPreview)
    }

    func testNothingIsMeasuredWhileStopped() {
        let analyzer = RecordedAnalyses()
        var stopped = true
        let planner = AutomixTransitionPlanner(isStopped: { stopped }, analyzer: { analyzer })
        let first = Song(videoId: "stopped0001", title: "One", artist: "A")
        let second = Song(videoId: "stopped0002", title: "Two", artist: "B")
        _ = planner.transitionSpec(
            for: context(outgoing: first, incoming: second, position: 10, duration: 200, incomingDuration: 180))
        XCTAssertTrue(analyzer.requested.isEmpty, "a party (or Automix off) measures nothing")
        stopped = false
        _ = planner.transitionSpec(
            for: context(outgoing: first, incoming: second, position: 10, duration: 200, incomingDuration: 180))
        XCTAssertEqual(analyzer.requested.count, 2)
    }

    func testASourceBackedRowIsAnalysedThroughItsYouTubeMatch() {
        let song = Song(videoId: "src:jiosaavn::abc", title: "Kesariya", artist: "Arijit Singh", durationText: "4:28")
        let uri = AutomixTransitionPlanner.analysisURI(for: song)
        XCTAssertEqual(uri.host, "source", "the analyzer resolves source URIs to YouTube's copy")
        let items = URLComponents(url: uri, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "title" }?.value, "Kesariya")
        XCTAssertEqual(items.first { $0.name == "d" }?.value, "268")
    }

    func testThePlannerIsWiredIntoTheEngineAndCarriesTheCueAndRate() async throws {
        // End to end through the real engine: Automix on, the planner answers with a cued,
        // stretched blend, and the incoming track opens at its cue.
        let settings = makeTestSettings()
        let harness = PlayerHarness(test: self, settings: settings)
        let first = try harness.song("automixEnd1", seconds: 8)
        let second = try harness.song("automixEnd2", seconds: 12)
        let planner = FixedPlanner(
            spec: TransitionSpec(
                startTime: 3, overlap: 2, incomingCueTime: 4, incomingRate: 1.02,
                filters: .ride(TransitionFilterRide(style: .djBlend, bassSwap: true)), markerVisible: true))
        harness.engine.transitionPlanner = planner
        settings.smartFadeEnabled = true
        await waitUntil("Automix on") { harness.engine.automixEnabled }

        harness.player.play([first, second], startAt: 0)
        await waitUntil("the blend hands over to the second track", timeout: 20) {
            harness.player.currentSong?.videoId == second.videoId
                && harness.engine.currentItem?.song?.videoId == second.videoId
        }
        XCTAssertGreaterThanOrEqual(harness.player.position, 4, "the incoming track entered at its cue, not 0:00")
        XCTAssertGreaterThan(planner.asked, 0)
    }
}

@MainActor
private final class FixedPlanner: TransitionPlanning {
    let spec: TransitionSpec
    var asked = 0
    init(spec: TransitionSpec) { self.spec = spec }
    func transitionSpec(for context: TransitionContext) -> TransitionSpec? {
        asked += 1
        return spec
    }
}

final class AudioCacheRenditionsTests: XCTestCase {
    func testACachedRenditionIsLinkedAsAnAudioFileTheAnalyzerCanDecode() async throws {
        let directory = makeTemporaryDirectory(self)
        let cache = try AudioStreamCache(
            configuration: .init(
                directory: directory.appending(path: "cache"), minimumFreeBytes: 0,
                availableCapacity: { _ in nil }))
        let tone = try TestAudio.tone(seconds: 6, in: directory, name: "rendition")
        let key = AudioCacheKey.youtube(videoId: "renditionA1")
        let filled = await cache.cacheCompletely(
            key, source: InMemoryAudioSource(data: try Data(contentsOf: tone), mimeType: "audio/mp4"))
        XCTAssertTrue(filled)
        let provider = AudioCacheRenditions(cache: cache, linkDirectory: directory.appending(path: "links"))
        let uri = URL(string: "bitchord://watch?v=renditionA1")!

        let renditions = await provider.refresh(trackID: "renditionA1")

        let rendition = try XCTUnwrap(renditions.first)
        XCTAssertEqual(rendition.key, "renditionA1", "YouTube's own copy: the key the analyzer treats as canonical")
        XCTAssertTrue(rendition.isComplete)
        XCTAssertEqual(rendition.fileURL.pathExtension, "m4a", "named so AVAssetReader picks the MP4 parser")
        let length = await AutomixAudioDecoder.containerDuration(of: rendition.fileURL)
        XCTAssertEqual(length ?? 0, 6, accuracy: 0.1, "the link decodes as the cached track")
        XCTAssertEqual(
            provider.renditions(of: uri).map(\.key), ["renditionA1"], "the synchronous answer is the snapshot")
        XCTAssertEqual(provider.cacheKey(of: uri), "renditionA1")

        // Evicted: the link goes with it, so the bytes aren't kept alive through it.
        await cache.discard(trackID: "renditionA1")
        let after = await provider.refresh(trackID: "renditionA1")
        XCTAssertTrue(after.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rendition.fileURL.path(percentEncoded: false)))
    }

    /// Refreshing one track touches only that track's links, not a directory listing: another
    /// track's dead link survives it. A track the cache evicted and nobody refreshes again still
    /// doesn't keep its bytes on disk through its link: the next refresh past the sweep interval
    /// sweeps it.
    func testADeadLinkNobodyRefreshesIsSweptOnceTheIntervalPasses() async throws {
        let directory = makeTemporaryDirectory(self)
        let cache = try AudioStreamCache(
            configuration: .init(
                directory: directory.appending(path: "cache"), minimumFreeBytes: 0,
                availableCapacity: { _ in nil }))
        let data = Data(repeating: 0xAB, count: 2048)
        _ = await cache.cacheCompletely(
            AudioCacheKey.youtube(videoId: "sweepA1"), source: InMemoryAudioSource(data: data, mimeType: "audio/mp4"))
        _ = await cache.cacheCompletely(
            AudioCacheKey.youtube(videoId: "sweepB1"), source: InMemoryAudioSource(data: data, mimeType: "audio/mp4"))
        // A dead link only the provider's startup sweep removes: once it's gone that sweep is over,
        // so it can't race the assertions below.
        let links = directory.appending(path: "links")
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        let sentinel = links.appending(path: "sentinel.m4a")
        XCTAssertTrue(FileManager.default.createFile(atPath: sentinel.path(percentEncoded: false), contents: Data([1])))
        let clock = SweepTestClock()
        let provider = AudioCacheRenditions(cache: cache, linkDirectory: links, now: { clock.date })
        await waitUntil("the startup sweep ran") {
            !FileManager.default.fileExists(atPath: sentinel.path(percentEncoded: false))
        }

        _ = await provider.refresh(trackID: "sweepA1")
        let renditionsB = await provider.refresh(trackID: "sweepB1")
        let linkB = try XCTUnwrap(renditionsB.first?.fileURL)

        await cache.discard(trackID: "sweepB1")
        _ = await provider.refresh(trackID: "sweepA1")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: linkB.path(percentEncoded: false)),
            "refreshing one track must not list the directory and prune another track's links")

        clock.date += AudioCacheRenditions.sweepInterval + 1
        _ = await provider.refresh(trackID: "sweepA1")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: linkB.path(percentEncoded: false)),
            "the evicted track's link went, though that track was never refreshed again")
    }

    func testSnapshotsStayBoundedAfterManyTracks() async throws {
        let directory = makeTemporaryDirectory(self)
        let cache = try AudioStreamCache(
            configuration: .init(
                directory: directory.appending(path: "cache"), minimumFreeBytes: 0,
                availableCapacity: { _ in nil }))
        let provider = AudioCacheRenditions(cache: cache, linkDirectory: directory.appending(path: "links"))

        let total = 80
        for index in 0..<total {
            let data = Data(repeating: UInt8(index % 251) + 1, count: 512)
            _ = await cache.cacheCompletely(
                AudioCacheKey.youtube(videoId: "bulk\(index)"),
                source: InMemoryAudioSource(data: data, mimeType: "audio/mp4"))
            _ = await provider.refresh(trackID: "bulk\(index)")
        }

        let recent = URL(string: "bitchord://watch?v=bulk\(total - 1)")!
        XCTAssertFalse(provider.renditions(of: recent).isEmpty, "the most recent track's snapshot is still served")
        let oldest = URL(string: "bitchord://watch?v=bulk0")!
        XCTAssertTrue(
            provider.renditions(of: oldest).isEmpty,
            "the oldest snapshots were evicted, so the map stays within its bound")
    }

    func testLinkExtensionsFollowTheCachedType() {
        XCTAssertEqual(AudioCacheRenditions.fileExtension(forMimeType: "audio/mp4"), "m4a")
        XCTAssertEqual(AudioCacheRenditions.fileExtension(forMimeType: "audio/flac"), "flac")
        XCTAssertEqual(AudioCacheRenditions.fileExtension(forMimeType: "audio/mpeg"), "mp3")
        XCTAssertEqual(AudioCacheRenditions.fileExtension(forMimeType: nil), "m4a")
    }
}

/// Bytes served from memory, as a network source would (a file source is never cached).
struct InMemoryAudioSource: AudioRangeDataSource {
    let data: Data
    let mimeType: String

    func contentInfo() async throws -> AudioContentInfo {
        AudioContentInfo(contentLength: Int64(data.count), mimeType: mimeType)
    }
    func read(_ range: Range<Int64>) async throws -> Data {
        data.subdata(in: Int(range.lowerBound)..<Int(min(range.upperBound, Int64(data.count))))
    }
    func stream(_ range: Range<Int64>) -> AsyncThrowingStream<Data, Error> {
        let chunk = data.subdata(in: Int(range.lowerBound)..<Int(min(range.upperBound, Int64(data.count))))
        return AsyncThrowingStream { continuation in
            continuation.yield(chunk)
            continuation.finish()
        }
    }
    var maxRangeBytes: Int64 { Int64.max }
    var requiresYouTubeDurationFix: Bool { false }
    var isCacheable: Bool { true }
}
