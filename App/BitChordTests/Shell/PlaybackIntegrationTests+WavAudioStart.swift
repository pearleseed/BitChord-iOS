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

/// Where a WAV's audio starts: just past its `data` chunk header. Apple's writer pads the header,
/// so it isn't the textbook 44 bytes.
func wavAudioStart(of file: URL) throws -> Int64 {
    let bytes = try Data(contentsOf: file)
    let chunk = try XCTUnwrap(bytes.range(of: Data("data".utf8)), "no data chunk in \(file.lastPathComponent)")
    return Int64(chunk.upperBound - bytes.startIndex) + 4
}

@MainActor
final class QualityUpgradeWiringTests: XCTestCase {

    /// The proof's rules on a clock a test can wait out well inside its minute: a 6 s deadline
    /// instead of 20, checks every half second, and a 5 s stall, still longer than the 4.5 s a slow
    /// copy's segments take, so a copy arriving slower than it plays is caught by that rule and not
    /// by the stall. A whole run used to wait out two real 20 s deadlines and timed out the gate.
    static let shortProof = QualityUpgradeController.ProofClock(
        timeout: .seconds(6), check: .milliseconds(500),
        stall: .seconds(5), ceiling: .seconds(30))

}

extension QualityUpgradeWiringTests {
    /// - Parameters:
    ///   - minRemaining: how much track a swap needs left; none by default, as these tracks run seconds.
    ///   - ceiling: the ceiling followed, when a test lowers it; lossless throughout otherwise.
    func controller(
        _ harness: PlayerHarness, search: FakeUpgradeSearch, pinned: @escaping (String) -> Bool = { _ in false },
        minRemaining: TimeInterval = 0, ceiling: PlaybackQualityCeiling? = nil,
        proofClock: QualityUpgradeController.ProofClock? = nil,
        prove: (@MainActor (Song, ResolvedStream, String) async -> TimeInterval?)? = nil,
        crossfade: (@MainActor () -> QualityUpgradeController.CrossfadeReading)? = nil
    ) -> QualityUpgradeController {
        let stats = NerdStats()
        let request: @Sendable () -> StreamRequest
        if let ceiling { request = { ceiling.currentRequest } } else { request = { .playback(.lossless) } }
        let upgrades = QualityUpgradeController(
            upgrade: QualityUpgrade(
                search: search, requestForNow: request, streamChoice: StreamChoice(), nerdStats: stats),
            nerdStats: stats,
            settings: harness.settings,
            isPinned: pinned,
            minRemaining: minRemaining,
            proofClock: proofClock,
            prove: prove,
            crossfade: crossfade
        )
        harness.player.qualityUpgrades = upgrades
        if let ceiling { upgrades.follow(ceiling) }
        return upgrades
    }

    /// Whether the swap has been asked of the engine: the playing row (the queue's own entry of the
    /// song, which carries its slot id) is reopened as the `hifi` copy.
    func upgradeAsked(_ harness: PlayerHarness) -> Bool {
        harness.player.currentSong.map { harness.factory.renditionTag(for: $0) } == "hifi"
    }

    func losslessCopy(_ harness: PlayerHarness, seconds: Double, name: String) throws -> ResolvedStream {
        let url = try TestAudio.tone(seconds: seconds, format: .wav, in: harness.directory, name: name)
        return ResolvedStream(
            url: url, origin: .addon, mimeType: "audio/wav",
            format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16),
            durationSeconds: Int(seconds), sourceConfigId: "lossless-addon")
    }

    func testABelowRequestStreamIsSwappedForTheBetterCopyOnce() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        _ = controller(harness, search: search)
        let song = try harness.song("upgradeSng1", seconds: 10)
        harness.resolver.markBelowRequest(song.videoId)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 10, name: "upgradeFlac"))
        search.delay = .seconds(2.5)

        harness.player.play([song], startAt: 0)
        await waitUntil("the upgrade is swapped in", timeout: 20) {
            if case .upgraded? = harness.player.qualityUpgrade?.phase {
                return harness.engine.currentItem?.id.hasSuffix("#hifi") == true && harness.engine.isPlaying
            }
            return false
        }
        XCTAssertEqual(harness.player.currentStream?.format.codec, "flac", "stats describe the copy now playing")
        guard case .upgraded(_, let destination)? = harness.player.qualityUpgrade?.phase else {
            return XCTFail("the badge says upgraded")
        }
        XCTAssertEqual(destination.codec, "flac")
        XCTAssertGreaterThan(
            harness.player.position, 1.0, "the swap carried on from where the track was, not from 0:00")

        // Once: the upgraded copy is not looked at again, and nothing else is swapped in.
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(search.searchedTitles, [song.title])
        XCTAssertTrue(harness.engine.currentItem?.id.hasSuffix("#hifi") == true)
        XCTAssertEqual(harness.player.currentSong?.videoId, song.videoId)
    }

    func testATrackPinnedToTheOriginalIsNeverUpgraded() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        _ = controller(harness, search: search, pinned: { _ in true })
        let song = try harness.song("upgradePin1", seconds: 8)
        harness.resolver.markBelowRequest(song.videoId)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 8, name: "pinnedFlac"))

        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }
        try await Task.sleep(for: .seconds(1.5))

        XCTAssertTrue(search.searchedTitles.isEmpty, "a pinned track is not a candidate for anything")
        XCTAssertFalse(harness.engine.currentItem?.id.contains("#") ?? true)
        XCTAssertNil(harness.player.qualityUpgrade)
    }

    func testACopyOfAnotherLengthIsNotSwappedIn() async throws {
        let harness = PlayerHarness(test: self)
        harness.settings.upgradeLengthSlackSeconds = 1
        let search = FakeUpgradeSearch()
        _ = controller(harness, search: search)
        let song = try harness.song("upgradeLen1", seconds: 8)
        harness.resolver.markBelowRequest(song.videoId)
        // Claims the right length but decodes to 14 s: the silent proof catches it.
        var wrongCut = try losslessCopy(harness, seconds: 14, name: "longerCut")
        wrongCut.durationSeconds = 8
        search.answer(song.title, with: wrongCut)

        harness.player.play([song], startAt: 0)
        await waitUntil("the upgrade gives up", timeout: 20) { harness.player.qualityUpgrade?.phase == .unavailable }
        XCTAssertFalse(harness.engine.currentItem?.id.contains("#") ?? true, "the playing stream was never touched")
        XCTAssertEqual(search.searchedTitles.count, 1)
        // The proof is silent: stats still describe the copy that plays, not the one refused.
        XCTAssertNotEqual(
            harness.player.currentStream?.format.codec, "flac", "a refused copy never reaches stats for nerds")
        let playingID = try XCTUnwrap(harness.engine.currentItem?.id)
        XCTAssertNotEqual(harness.player.sources.facts.stream(for: playingID)?.format.codec, "flac")
    }

    func testTheLengthCheckReadsTheDecodersLengthNotTheCatalogues() async throws {
        // The catalogue says 0:30 but the stream playing decodes to 10 s, as does the better
        // copy: the same recording, so it swaps. Measured against the catalogue it would not.
        let harness = PlayerHarness(test: self)
        harness.settings.upgradeLengthSlackSeconds = 1
        let search = FakeUpgradeSearch()
        _ = controller(harness, search: search)
        var song = try harness.song("upgradeCat1", seconds: 10)
        song.durationText = "0:30"
        harness.resolver.markBelowRequest(song.videoId)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 10, name: "catalogueFlac"))

        harness.player.play([song], startAt: 0)
        await waitUntil("the upgrade is swapped in", timeout: 20) {
            if case .upgraded? = harness.player.qualityUpgrade?.phase {
                return harness.engine.currentItem?.id.hasSuffix("#hifi") == true
            }
            return false
        }
        guard case .upgraded? = harness.player.qualityUpgrade?.phase else {
            return XCTFail("upgraded, got \(String(describing: harness.player.qualityUpgrade?.phase))")
        }
    }

    func testUpgradeQualityWithoutASearchReopensTheTrackForReal() async throws {
        // No upgrade controller (or nothing outranks YouTube): the track is resolved again. The
        // reopen needs a new engine identity, or the engine would reuse the asset it already has.
        let harness = PlayerHarness(test: self)
        let song = try harness.song("reopenSong1", seconds: 8)
        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }
        XCTAssertEqual(harness.resolver.requestedIds, [song.videoId])

        harness.player.upgradeQuality()

        await waitUntil("resolved again") { harness.resolver.requestedIds.count == 2 }
        // Playing, the reopened copy is crossed over to once it's buffered ahead of the playhead.
        await waitUntil("the reopened copy plays on") {
            harness.engine.currentItem?.id.hasSuffix("#reopen-1") == true && harness.engine.isPlaying
        }
        XCTAssertEqual(harness.player.currentSong?.videoId, song.videoId)
    }

    /// A press on a row playing `hifi-2` (left whole on disk by an earlier session) looks into
    /// `hifi`, not the slot it plays from, which would empty and warm the very entry being read.
    func testAnUpgradeTargetsTheSlotTheRowIsNotPlayingFrom() {
        XCTAssertEqual(QualityUpgradeController.generation(playing: nil), 1)
        XCTAssertEqual(QualityUpgradeController.generation(playing: "original"), 1)
        XCTAssertEqual(QualityUpgradeController.generation(playing: "hifi"), 2)
        XCTAssertEqual(QualityUpgradeController.generation(playing: "hifi-2"), 1)
    }

    func testOpeningAnUpgradeDoesNotPublishTheCandidateBeforeCommit() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache)
        let song = Song(videoId: "standby", title: "Standby", artist: "Test")
        let original = AudioCacheKey.youtube(videoId: song.videoId)
        harness.factory.playingKeys.set(
            original.rawValue, for: song.videoId, item: PlaybackSourceFactory.itemID(for: song))
        let candidate = ResolvedStream(
            url: URL(string: "https://source.test/track.flac")!, origin: .addon,
            format: StreamFormat(codec: "flac"))
        let upgrade = harness.factory.prepareUpgrade(for: song, tag: "hifi", stream: candidate)
        guard case .asset(let open) = upgrade.item.source else { return XCTFail("missing standby asset") }

        _ = try await open()

        XCTAssertEqual(harness.factory.playingCacheKey(for: song.videoId), original)
        XCTAssertNil(harness.factory.facts.stream(for: upgrade.item.id))
        XCTAssertNil(harness.factory.renditionTag(for: song))

        upgrade.commit()

        XCTAssertEqual(harness.factory.playingCacheKey(for: song.videoId)?.rendition, "hifi")
        XCTAssertEqual(harness.factory.facts.stream(for: upgrade.item.id)?.url, candidate.url)
        XCTAssertEqual(harness.factory.renditionTag(for: song), "hifi")
    }

    func testAManualUpgradeIsThrottled() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search)
        let song = try harness.song("upgradeMan1", seconds: 8)
        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }

        let playing = try XCTUnwrap(harness.player.currentSong)
        let first = upgrades.requestByHand(for: playing, playing: harness.player.currentStream)
        XCTAssertEqual(first, .searching)
        await waitUntil("the look finishes") { harness.player.qualityUpgrade?.phase == .unavailable }
        let second = upgrades.requestByHand(for: playing, playing: harness.player.currentStream)
        guard case .coolingDown(let remaining) = second else {
            return XCTFail("a second press inside 30 s is refused, got \(second)")
        }
        XCTAssertGreaterThan(remaining, 25_000)
    }

    /// A track reached by advancing through the queue still gets its automatic second look.
    ///
    /// The engine preloads the next item for gapless, so the second row's stream resolves while the
    /// first is still current. That answer used to be dropped (`currentSong` was the guard), and the
    /// automatic upgrade never ran for a track that was advanced to rather than started directly.
    func testATrackReachedByAdvancingStillGetsItsAutomaticUpgrade() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search)
        search.delay = .seconds(4)
        let first = try harness.song("advanceFirst", seconds: 8)
        let second = try harness.song("advanceSecnd", seconds: 8)
        harness.resolver.markBelowRequest(second.videoId)

        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first track plays") {
            harness.engine.isPlaying && harness.player.currentSong?.videoId == first.videoId
        }
        await waitUntil("the next item is preloaded") { harness.engine.upcomingItem?.song?.videoId == second.videoId }
        // The queue assigns each row its own queue entry id, so the id the engine knows the row by
        // is the queued copy's, not the bare Song this test built.
        let queuedSecond = try XCTUnwrap(harness.player.songs.first { $0.videoId == second.videoId })
        let secondID = PlayerController.itemID(for: queuedSecond)
        await waitUntil("the preload resolved the next row's stream") {
            harness.player.sources.facts.stream(for: secondID) != nil
        }
        XCTAssertEqual(
            harness.player.currentSong?.videoId, first.videoId, "still on the first while the next is only preloaded")
        XCTAssertNotEqual(
            harness.player.currentStream?.url, harness.player.sources.facts.stream(for: secondID)?.url,
            "the preload's stream does not describe the first track while it plays")

        XCTAssertTrue(harness.player.next())

        XCTAssertEqual(harness.player.currentSong?.videoId, second.videoId)
        await waitUntil("the second track plays") { harness.engine.currentItem?.song?.videoId == second.videoId }
        let preloaded = try XCTUnwrap(harness.player.sources.facts.stream(for: secondID))
        await waitUntil("the held stream describes the second track") { harness.player.currentStream == preloaded }
        await waitUntil("the automatic upgrade starts for the second track") {
            upgrades.status?.videoId == second.videoId
        }
        XCTAssertEqual(upgrades.status?.phase, .searching, "the below-request stream started the second look")
    }
}
