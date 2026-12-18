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

    /// A late answer for the copy an upgrade replaced is still ignored, even though a stream for a
    /// not-yet-current row is now held rather than dropped.
    func testALateAnswerForAReplacedRenditionIsStillIgnored() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search)
        let song = try harness.song("staleRend01", seconds: 8)
        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying && harness.player.currentStream != nil }
        let playing = try XCTUnwrap(harness.player.currentStream)
        let queued = try XCTUnwrap(harness.player.songs.first { $0.videoId == song.videoId })
        let oldID = PlayerController.itemID(for: queued)

        // The row is reopened as an upgraded copy: its engine item id now carries a #hifi tag.
        harness.factory.setRendition("hifi", stream: nil, for: queued)
        // A late answer for the copy it replaced arrives under the old, untagged id.
        let late = try losslessCopy(harness, seconds: 8, name: "staleLate")
        harness.factory.noteResolved(itemID: oldID, videoId: song.videoId, stream: late)

        await settleAsyncTasks(ticks: 16)
        XCTAssertEqual(
            harness.player.currentStream?.url, playing.url, "the replaced copy's late answer never describes the row")
        XCTAssertNil(upgrades.status, "and it never starts an upgrade for the replaced copy")
        XCTAssertTrue(search.searchedTitles.isEmpty)
    }

    // MARK: Cached-track adoption (Android `adoptCachedTrack` / `QualityUpgrade.adoptUnresolved`)

    /// A fully cached YouTube track — started directly — is served from disk without ever being
    /// resolved, so nothing marks it for a second look. It must be adopted once the decoder reports
    /// it, and the same second look must run.
    func testAFullyCachedTrackIsAdoptedAndLookedAtOnceTheDecoderReportsIt() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache)
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search)
        let song = try harness.song("cachedTrk01", seconds: 8)
        let filled = await cache.fillFullyCachedYouTube(
            song.videoId, from: harness.directory.appending(path: "cachedTrk01.m4a"))
        XCTAssertTrue(filled)
        search.delay = .seconds(2)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 8, name: "cachedFlac"))

        harness.player.play([song], startAt: 0)

        await waitUntil("the cached track is adopted and the second look starts") {
            upgrades.status?.videoId == song.videoId && upgrades.status?.phase == .searching
        }
        XCTAssertTrue(harness.resolver.requestedIds.isEmpty, "a fully cached track never resolves a stream")
        XCTAssertEqual(search.searchedTitles, [song.title], "the second look was asked for the cached track")
        // And the swap lands exactly as it does on the resolved path.
        await waitUntil("the upgrade swaps in", timeout: 20) {
            harness.engine.currentItem?.id.hasSuffix("#hifi") == true
        }
        await waitUntil("stats describe the swapped-in copy") { harness.player.currentStream?.format.codec == "flac" }
    }

    /// "Upgrade quality" on a row played whole off the disk: nothing resolved it, so there is no
    /// stream to take a floor from. The press measures one as the automatic look does, so a 320 kbps
    /// copy can swap in over YouTube's 128; asked against no floor, only lossless passed.
    func testAPressOnACachedRowWeighsALossyCopyAgainstItsMeasuredFloor() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache)
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search)
        let song = try harness.song("pressCached", seconds: 10)
        let filled = await cache.fillFullyCachedYouTube(
            song.videoId, from: harness.directory.appending(path: "pressCached.m4a"))
        XCTAssertTrue(filled)

        harness.player.play([song], startAt: 0)
        await waitUntil("the automatic look finds nothing", timeout: 20) { upgrades.status?.phase == .unavailable }
        XCTAssertNil(harness.player.currentStream, "played off the disk: no stream to take a floor from")
        let lossy = ResolvedStream(
            url: try TestAudio.tone(seconds: 10, in: harness.directory, name: "press320"), origin: .addon,
            mimeType: "audio/mp4", format: StreamFormat(codec: "aac", kbps: 320), durationSeconds: 10,
            sourceConfigId: "lossy-addon")
        search.answer(song.title, with: lossy)

        // Count the automatic and manual searches before the lossy win can
        // trigger the controller's follow-up search for a lossless copy.
        search.hold()
        let playing = try XCTUnwrap(harness.player.currentSong)
        XCTAssertEqual(upgrades.requestByHand(for: playing, playing: harness.player.currentStream), .searching)
        await waitUntil("the press searches again") { search.searchedTitles.count >= 2 }
        XCTAssertEqual(search.searchedTitles, [song.title, song.title])
        search.release()

        await waitUntil("the 320 kbps copy swaps in", timeout: 20) { self.upgradeAsked(harness) }
        await waitUntil("the lossy win triggers a lossless search") { search.searchedTitles.count >= 3 }
        XCTAssertEqual(search.searchedTitles, [song.title, song.title, song.title])
    }

    /// The same track reached by advancing the queue: a gapless advance does not go through the
    /// resolver either, and the adoption must happen from the progress sample or the track change.
    func testAFullyCachedTrackReachedByAdvancingIsAdopted() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache)
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search)
        let first = try harness.song("advanceCach1", seconds: 8)
        let second = try harness.song("advanceCach2", seconds: 8)
        let filled = await cache.fillFullyCachedYouTube(
            second.videoId, from: harness.directory.appending(path: "advanceCach2.m4a"))
        XCTAssertTrue(filled)
        search.answer(second.title, with: try losslessCopy(harness, seconds: 8, name: "advanceFlac"))

        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first track plays") {
            harness.engine.isPlaying && harness.player.currentSong?.videoId == first.videoId
        }
        XCTAssertTrue(harness.player.next())
        await waitUntil("the cached second row is adopted") { upgrades.status?.videoId == second.videoId }
        // The status can name the song before the search is recorded: wait for it too.
        await waitUntil("the search ran for the second row") { search.searchedTitles == [second.title] }
    }

    /// A cached entry already holding lossless bytes gets no second look — and says so, because the
    /// line is the only way a correct verdict can be told from one reached on the wrong track.
    func testAFullyCachedLosslessTrackGetsNoSecondLook() async throws {
        try await TrackLog.$current.withValue(TrackLog(writesDiagnosticLog: false)) {
            let cache = try makeTestCache(in: makeTemporaryDirectory(self))
            let harness = PlayerHarness(test: self, cache: cache)
            let search = FakeUpgradeSearch()
            let upgrades = controller(harness, search: search)
            let song = try harness.song("cachedFlac1", seconds: 6)
            // A real raw-FLAC file (the PlaybackPolicy tests' fixture): the container AVFoundation
            // decodes as `flac` and reports as lossless. (FLAC/ALAC written into CAF are refused by the
            // simulator's AVFoundation through a resource-loaded asset.)
            let fixture = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appending(path: "BitChordKit/Tests/PlaybackPolicyTests/Fixtures/audio/flac_24_96.flac")
            let filled = await cache.fillFullyCachedYouTube(song.videoId, from: fixture, mimeType: "audio/flac")
            XCTAssertTrue(filled)

            harness.player.play([song], startAt: 0)
            let queued = try XCTUnwrap(harness.player.songs.first { $0.videoId == song.videoId })
            await waitUntil("the decoder reports and logs the cached lossless track", timeout: 20) {
                harness.engine.stats?.itemID == harness.player.sources.engineItemID(for: queued)
                    && harness.engine.stats?.codec != nil
                    && TrackLog.shared.heldLines.contains {
                        $0.track == song.videoId && $0.text.contains("from cache; no second look needed")
                    }
            }

            XCTAssertTrue(search.searchedTitles.isEmpty, "a track already playing lossless needs no second look")
            XCTAssertNil(upgrades.status, "and no \"Upgrading quality\" badge flashes")
            let lines = TrackLog.shared.heldLines.map(\.text)
            XCTAssertTrue(
                lines.contains { $0.contains("'\(song.title)'") && $0.contains("from cache; no second look needed") },
                "\(lines)")
        }
    }

    /// A downloaded track owns its bytes on this device; the cached-track path must not spend data
    /// replacing the file the listener saved. A control row proves the same harness upgrades a
    /// stream row, so the refusal is the download guard and not the path being asleep.
    func testADownloadedTrackGetsNoSecondLook() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache)
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search)
        let downloaded = try harness.song("downloadRow", seconds: 8)
        let saved = harness.directory.appending(path: "downloaded.m4a")
        try FileManager.default.copyItem(at: harness.directory.appending(path: "downloadRow.m4a"), to: saved)
        harness.factory.savedFile = {
            $0.videoId == downloaded.videoId ? SavedAudioFile(url: saved, isYouTubeOrigin: false) : nil
        }

        harness.player.play([downloaded], startAt: 0)
        await waitUntil("the download plays") { harness.engine.isPlaying }
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(search.searchedTitles.isEmpty, "a download is never replaced")
        XCTAssertNil(upgrades.status)

        // Control: a fully cached stream row in the same harness is adopted and searched.
        let cached = try harness.song("downloadCtl", seconds: 8)
        let filled = await cache.fillFullyCachedYouTube(
            cached.videoId, from: harness.directory.appending(path: "downloadCtl.m4a"))
        XCTAssertTrue(filled)
        search.answer(cached.title, with: try losslessCopy(harness, seconds: 8, name: "ctlFlac"))
        harness.player.play([cached], startAt: 0)
        await waitUntil("the cached control is adopted") { upgrades.status?.videoId == cached.videoId }
        XCTAssertEqual(search.searchedTitles, [cached.title])
    }

    /// A track that went through the resolver and is already pending is not adopted a second time,
    /// and the progress samples that go by while its look is in flight start no second job.
    func testAResolvedPendingTrackIsNotAdoptedAgainByAProgressSample() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search)
        let song = try harness.song("pendingOnce", seconds: 10)
        harness.resolver.markBelowRequest(song.videoId)
        search.delay = .seconds(2.5)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 10, name: "pendingFlac"))

        harness.player.play([song], startAt: 0)
        await waitUntil("the resolved stream starts the second look") {
            upgrades.status?.phase == .searching && !search.searchedTitles.isEmpty
        }
        // Several checkpoints (0.5 s each) go by while the look is in flight. Each one re-offers the
        // track; none may cancel the job and start a second look.
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(search.searchedTitles, [song.title], "one look, not one per progress sample")
        await waitUntil("the upgrade swaps in", timeout: 20) {
            harness.engine.currentItem?.id.hasSuffix("#hifi") == true
        }
        XCTAssertEqual(search.searchedTitles, [song.title])
    }

    /// The upgrade's header and the bytes at the swap point are on disk before the swap, and
    /// nothing else is. The copy replaces one already playing, so it is read from the playhead
    /// onward: after its header, the swap's first read lands at the byte the position maps to.
    /// Android warms a fixed megabyte from byte zero instead, which for a swap ten seconds into a
    /// lossless track holds nothing the cut reads. The proof runs after the warm-ups and before
    /// `reopenCurrent`, so what it sees is what the swap lands on.
    func testTheHeaderAndTheSwapPointAreWarmedBeforeTheSwap() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        // The second look answers after the playhead is parked at 10 s.
        search.delay = .seconds(3)
        let snapshot = UpgradeWarmSnapshot()
        _ = controller(
            harness, search: search,
            prove: { song, _, tag in
                snapshot.position = harness.engine.position
                snapshot.ranges = await cache.cachedRanges(of: AudioCacheKey(trackID: song.videoId, rendition: tag))
                return 20 // the copy's real length, so the lengths agree and the swap proceeds
            })
        let song = try harness.song("swapPoint1", seconds: 20, format: .wav)
        harness.resolver.markBelowRequest(song.videoId)
        // The better copy is remote: an upgrade is fetched over HTTP in production, and the swap
        // then reads the entry back through the same session.
        let body = try TestAudio.tone(seconds: 20, format: .wav, in: harness.directory, name: "swapPointBody")
        let remote = URL(string: "http://upgrade.test/swapPointBody.wav")!
        FileRangeProtocol.serve(remote, from: body)
        search.answer(
            song.title,
            with: ResolvedStream(
                url: remote, origin: .addon, mimeType: "audio/wav",
                format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16),
                durationSeconds: 20, sourceConfigId: "lossless-addon"))

        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }
        harness.player.seek(to: 10)
        await waitUntil("at 10 s") { harness.player.position >= 10 }
        // Paused, so the playhead is where the swap lands however long the warm-ups take.
        harness.player.pause()
        await waitUntil("the upgrade is swapped in", timeout: 30) {
            harness.engine.currentItem?.id.hasSuffix("#hifi") == true
        }

        // 16-bit stereo PCM at 44.1 kHz: 176,400 bytes a second after the header.
        let audioStart = try wavAudioStart(of: body)
        let bytesPerSecond: Int64 = 176_400
        let swapByte = audioStart + Int64(snapshot.position * Double(bytesPerSecond))
        XCTAssertGreaterThanOrEqual(snapshot.position, 10)
        XCTAssertTrue(
            snapshot.ranges.contains { $0.lowerBound == 0 && $0.upperBound >= audioStart },
            "the header was on disk before the swap: \(snapshot.ranges)")
        // Twelve seconds past the playhead, or to the end of the copy if that comes first.
        let audioEnd = audioStart + 20 * bytesPerSecond
        XCTAssertTrue(
            snapshot.ranges.contains {
                $0.contains(swapByte) && $0.upperBound >= min(swapByte + 12 * bytesPerSecond, audioEnd)
            },
            """
            twelve seconds of audio at the swap point (byte \(swapByte)) were on disk before the\
             swap: \(snapshot.ranges)
            """
        )
        let held = snapshot.ranges.reduce(Int64(0)) { $0 + ($1.upperBound - $1.lowerBound) }
        XCTAssertLessThanOrEqual(
            held, 256 * 1_024 + 13 * bytesPerSecond, "the header and a window, nothing else: \(snapshot.ranges)")
    }
}
