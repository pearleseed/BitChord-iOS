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

extension QualityUpgradeWiringTests {

    /// A row with no catalogue length is still searched when its copy is slow to open: with
    /// neither length the search can't run, so it waits for the open.
    func testTheSecondLookOfARowWithNoLengthWaitsForTheOpen() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        _ = controller(harness, search: search)
        let remote = URL(string: "http://slow.test/slowStart2.m4a")!
        FileRangeProtocol.serve(
            remote, from: try TestAudio.tone(seconds: 20, in: harness.directory, name: "slowStart2"), after: 4)
        harness.resolver.serve("slowStart2", from: remote)
        harness.resolver.markBelowRequest("slowStart2")
        let song = Song(videoId: "slowStart2", title: "No Length", artist: "Artist")

        harness.player.play([song], startAt: 0)
        await waitUntil("the second look searches", timeout: 15) { !search.searchedTitles.isEmpty }
    }

    /// A segmented copy still arriving at ``QualityUpgradeController/proveTimeout``, but arriving
    /// faster than it plays, is waited for and swapped in.
    func testASegmentedCopyArrivingFasterThanItPlaysOutlastsTheProofsDeadline() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        let clock = Self.shortProof
        _ = controller(harness, search: search, proofClock: clock)
        let song = try harness.song("slowCopy1", seconds: 120)
        harness.resolver.markBelowRequest(song.videoId)
        // The proof sees committed ranges. Finish the first MiB before the six-second
        // check and keep the remaining four-second segments arriving beyond it.
        try await answerWithSegmentedCopy(harness, search, of: song, seconds: 120) { name in
            guard let index = Int(name.dropFirst(3).prefix(while: { $0.isNumber })) else { return .zero }
            return index < 22 ? .milliseconds(190) : .milliseconds(400)
        }

        harness.player.play([song], startAt: 0)
        await waitUntil("the segmented copy starts proving") {
            if case .proving? = harness.player.qualityUpgrade?.phase { return true }
            return false
        }
        let proving = ContinuousClock.now
        try await Task.sleep(for: clock.timeout + clock.check)
        guard case .proving? = harness.player.qualityUpgrade?.phase else {
            return XCTFail("the faster copy must still be proving beyond the deadline")
        }
        let slot = AudioCacheKey(trackID: song.videoId, rendition: "hifi")
        let length = await cache.contentLength(of: slot)
        let received = await cache.cachedRanges(of: slot).reduce(Int64(0)) { $0 + ($1.upperBound - $1.lowerBound) }
        XCTAssertGreaterThan(received, 0)
        XCTAssertLessThan(received, length, "the proof must extend while the copy is still arriving")
        XCTAssertFalse(upgradeAsked(harness))
        await waitUntil("the copy is swapped in once it has arrived", timeout: 50) {
            harness.engine.currentItem?.id.hasSuffix("#hifi") == true && harness.engine.isPlaying
        }
        XCTAssertLessThan(ContinuousClock.now - proving, clock.ceiling, "the swap must finish within the proof budget")
    }

    /// A copy arriving slower than it plays (a Dolby Atmos copy at 85 KB/s of the 96 it
    /// needs) is given up on at the proof's deadline, and isn't looked for again on its own; a
    /// press of Upgrade quality that finds it again ends the same way. The press proves the
    /// same URL into the slot the first proof part-filled, and counted as arriving, those bytes
    /// held it on "proving" for minutes.
    func testACopyArrivingSlowerThanItPlaysIsGivenUpOnAtTheProofsDeadlineAutomaticallyAndByHand() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search, proofClock: Self.shortProof)
        let song = try harness.song("slowCopy2", seconds: 120)
        harness.resolver.markBelowRequest(song.videoId)
        // Four seconds of audio every four and a half: 0.89 of the rate it plays.
        try await answerWithSegmentedCopy(harness, search, of: song, seconds: 120) { name in
            name.hasPrefix("seg") ? .milliseconds(4_500) : .zero
        }

        harness.player.play([song], startAt: 0)
        await expectGivenUpAtTheProofsDeadline(harness, "the automatic upgrade", clock: Self.shortProof)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(search.searchedTitles.count, 1, "a copy given up on isn't looked for again on its own")

        let playing = try XCTUnwrap(harness.player.currentSong)
        XCTAssertEqual(upgrades.requestByHand(for: playing, playing: harness.player.currentStream), .searching)
        await expectGivenUpAtTheProofsDeadline(harness, "the press", clock: Self.shortProof)
        XCTAssertEqual(search.searchedTitles.count, 2)
    }

    /// A copy whose fetch stops part-way (the connection dropped and the cache's retry never
    /// lands) is given up on once nothing has arrived for a while, not waited on for as long as
    /// what did arrive would have played.
    func testACopyThatStopsArrivingIsGivenUpOnAtTheProofsDeadline() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        _ = controller(harness, search: search, proofClock: Self.shortProof)
        let song = try harness.song("stuckCopy1", seconds: 120)
        harness.resolver.markBelowRequest(song.videoId)
        // The first forty seconds at once, then a segment that never comes.
        try await answerWithSegmentedCopy(harness, search, of: song, seconds: 120) { name in
            name == "seg10.m4s" ? .seconds(3_600) : .zero
        }

        harness.player.play([song], startAt: 0)
        await expectGivenUpAtTheProofsDeadline(harness, "the upgrade", clock: Self.shortProof)
    }

    /// Waits for the copy to be proved, then for the proof to give up within its deadline (and a
    /// margin), without the copy ever being swapped in.
    private func expectGivenUpAtTheProofsDeadline(
        _ harness: PlayerHarness, _ what: String, clock: QualityUpgradeController.ProofClock
    ) async {
        await waitUntil("\(what) proves its copy", timeout: 15) {
            if case .proving? = harness.player.qualityUpgrade?.phase { return true }
            return false
        }
        let proving = ContinuousClock.now
        let budget = clock.timeout + .seconds(4)
        await waitUntil("\(what) is given up on within the proof's deadline", timeout: budget / .seconds(1)) {
            harness.player.qualityUpgrade?.phase == .unavailable
        }
        XCTAssertLessThan(ContinuousClock.now - proving, budget, "\(what) stayed on proving")
        XCTAssertFalse(upgradeAsked(harness), "a copy that can't keep up is never swapped in")
    }

    /// Answers the second look for `song` with a segmented copy of it (an add-on's fMP4 playlist,
    /// through the cache), each segment's audio arriving `delay(name)` late; the layout's head
    /// reads aren't held.
    private func answerWithSegmentedCopy(
        _ harness: PlayerHarness, _ search: FakeUpgradeSearch, of song: Song, seconds: Double,
        delay: @escaping @Sendable (String) -> Duration
    ) async throws {
        let copy = try await fragmentedHLS(
            of: TestAudio.tone(seconds: seconds, in: harness.directory, name: "\(song.videoId)Body"), every: 4)
        let playlist = copy.playlist
        let bodies = copy.bodies
        harness.factory.segmented = SegmentedSources(
            playlistText: { _, _ in playlist },
            fetch: { url, _, range in
                guard let body = bodies[url.lastPathComponent] else { throw URLError(.fileDoesNotExist) }
                if (range?.count ?? .max) > SegmentedAudioSource.headBytes {
                    try await Task.sleep(for: delay(url.lastPathComponent))
                }
                let slice = (range ?? 0..<Int64(body.count)).clamped(to: 0..<Int64(body.count))
                return (body.subdata(in: Int(slice.lowerBound)..<Int(slice.upperBound)), Int64(body.count))
            })
        // Claimed as what it is: its segments are AAC, and a copy promising FLAC that decodes as AAC
        // is refused by the proof.
        search.answer(
            song.title,
            with: ResolvedStream(
                url: URL(string: "bitchord-hls://playlist/\(song.videoId).m3u8")!, origin: .addon,
                mimeType: "application/x-mpegURL",
                format: StreamFormat(codec: "aac", kbps: 256),
                durationSeconds: Int(seconds), sourceConfigId: "lossless-addon"))
    }

    /// The upgrade's cache slot is emptied before its copy is warmed, as Android's audition
    /// does. `<id>#hifi` names a slot, not a file, and the cache outlives the launch while the
    /// generation tag restarts at `hifi`: another file of the same length left there by an earlier
    /// session passes the length check and would be read as the new copy.
    func testTheUpgradeSlotIsEmptiedBeforeItsCopyIsWarmed() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        // The second look answers only once the slot has been seeded and the playhead parked at 10 s.
        search.hold()
        let snapshot = UpgradeWarmSnapshot()
        _ = controller(
            harness, search: search,
            prove: { _, _, _ in
                snapshot.position = harness.engine.position
                return 20
            })
        let song = try harness.song("staleSlot01", seconds: 20, format: .wav)
        harness.resolver.markBelowRequest(song.videoId)
        // Two files of one length that differ from the first second on: what an earlier session
        // left in the slot, and the copy found now.
        let stale = try Data(contentsOf: TestAudio.pattern(seconds: 20, in: harness.directory, name: "staleSlotOld"))
        let freshFile = try TestAudio.pattern(
            seconds: 19, leadingSilence: 1, in: harness.directory, name: "staleSlotNew")
        let fresh = try Data(contentsOf: freshFile)
        XCTAssertEqual(stale.count, fresh.count, "same length: the cache's length check cannot tell them apart")
        let remote = URL(string: "http://upgrade.test/staleSlotNew.wav")!
        FileRangeProtocol.serve(remote, from: freshFile)
        search.answer(
            song.title,
            with: ResolvedStream(
                url: remote, origin: .addon, mimeType: "audio/wav",
                format: StreamFormat(codec: "flac", sampleRateHz: 22_050, bitDepth: 16),
                durationSeconds: 20, sourceConfigId: "lossless-addon"))

        harness.player.play([song], startAt: 0)
        // The look is under way and held: the slot is seeded while it waits.
        await waitUntil("the second look searches", timeout: 15) { !search.searchedTitles.isEmpty }
        let slot = AudioCacheKey(trackID: song.videoId, rendition: "hifi")
        let seeded = await cache.cacheCompletely(slot, source: InMemoryAudioSource(data: stale, mimeType: "audio/wav"))
        XCTAssertTrue(seeded, "the earlier session's bytes are in the slot")
        await waitUntil("playing") { harness.engine.isPlaying }
        harness.player.seek(to: 10)
        await waitUntil("at 10 s") { harness.player.position >= 10 }
        // Paused, so the playhead is where the swap lands however long the warm-ups take.
        harness.player.pause()
        search.release()
        await waitUntil("the upgrade is swapped in", timeout: 30) {
            harness.engine.currentItem?.id.hasSuffix("#hifi") == true
        }

        // 16-bit mono PCM at 22.05 kHz: 44,100 bytes a second after the header.
        let swapByte = try wavAudioStart(of: freshFile) + Int64(snapshot.position * 44_100)
        let region = Int(swapByte)..<(Int(swapByte) + 4_096)
        XCTAssertNotEqual(
            stale.subdata(in: region), fresh.subdata(in: region), "the two files differ where the swap lands")
        let opened = await cache.reader(for: slot, requireComplete: false)
        let reader = try XCTUnwrap(opened)
        let held = await reader.read(at: swapByte, count: region.count)
        XCTAssertEqual(
            held, fresh.subdata(in: region),
            "the slot holds the copy that was swapped in, not the earlier session's file")
    }

    /// No upgrade pending, nothing warmed: the rendition entry the swap would read stays empty
    /// when the second look finds nothing better — the head warm is spent only on a copy that is
    /// about to be proven and swapped in.
    func testNothingIsWarmedWhenNoUpgradeIsPending() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch() // no answer: the second look finds nothing better
        _ = controller(harness, search: search)
        let song = try harness.song("noUpgradeHead", seconds: 8)
        harness.resolver.markBelowRequest(song.videoId)

        harness.player.play([song], startAt: 0)
        await waitUntil("the second look finishes without a copy", timeout: 20) {
            harness.player.qualityUpgrade?.phase == .unavailable
        }
        try await Task.sleep(for: .milliseconds(500))

        let warmed = await cache.cachedRanges(of: AudioCacheKey(trackID: song.videoId, rendition: "hifi"))
        XCTAssertTrue(warmed.isEmpty, "nothing is warmed when no upgrade is pending: \(warmed)")
    }
}
