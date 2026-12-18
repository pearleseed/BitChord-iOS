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

    /// Skipped away before its second look answered, then straight back: the engine reuses the
    /// row's opened audio, so nothing resolves again, and the question left open is asked again.
    func testComingBackBeforeTheUpgradeLandedStillUpgradesTheTrack() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search)
        let first = try harness.song("returnFirst", seconds: 12)
        let second = try harness.song("returnSecnd", seconds: 12)
        harness.resolver.markBelowRequest(first.videoId)
        search.answer(first.title, with: try losslessCopy(harness, seconds: 12, name: "returnFlac"))
        search.delay = .seconds(30)

        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first track's second look is searching") {
            upgrades.status?.videoId == first.videoId && upgrades.status?.isUpgrading == true
        }
        XCTAssertTrue(harness.player.next())
        await waitUntil("the second track plays") {
            harness.engine.currentItem?.song?.videoId == second.videoId && harness.engine.isPlaying
        }
        search.delay = .zero
        XCTAssertTrue(harness.player.previous())

        await waitUntil("the first track is upgraded on its return", timeout: 20) {
            harness.player.currentSong?.videoId == first.videoId
                && harness.engine.currentItem?.id.hasSuffix("#hifi") == true
        }
    }

    /// Upgraded, skipped away from, then come back to: the row plays its ordinary copy again, and
    /// the copy found last time is proved back in without searching again.
    func testComingBackToAnUpgradedTrackPutsTheBetterCopyBackWithoutSearching() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        _ = controller(harness, search: search)
        let first = try harness.song("shelfFirst1", seconds: 12)
        let second = try harness.song("shelfSecnd1", seconds: 12)
        harness.resolver.markBelowRequest(first.videoId)
        search.answer(first.title, with: try losslessCopy(harness, seconds: 12, name: "shelfFlac"))

        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first track is upgraded", timeout: 20) {
            harness.engine.currentItem?.id.hasSuffix("#hifi") == true
        }
        XCTAssertTrue(harness.player.next())
        await waitUntil("the second track plays") {
            harness.engine.currentItem?.song?.videoId == second.videoId && harness.engine.isPlaying
        }
        XCTAssertTrue(harness.player.previous())

        await waitUntil("the better copy is back on the return", timeout: 20) {
            harness.player.currentSong?.videoId == first.videoId
                && harness.engine.currentItem?.id.hasSuffix("#hifi") == true
        }
        XCTAssertEqual(
            search.searchedTitles, [first.title], "the return re-proved the shelved copy instead of searching again")
    }

    /// The same return with the copy going through the cache: the shelved copy is proved back into
    /// the slot its bytes already fill. Proved into "the slot the row isn't playing" instead (the
    /// row's key still named `#hifi`, the copy swapped in before the skip), it was fetched again,
    /// whole, into `hifi-2` and swapped in for itself.
    func testComingBackToAnUpgradedTrackReadsItsCopyFromTheSlotItFills() async throws {
        let (harness, first, _, search) = try await upgradedAndSkippedPast("slotReturn1")
        XCTAssertTrue(harness.player.previous())

        await waitUntil("the better copy is back on the return", timeout: 20) {
            harness.player.currentSong?.videoId == first.videoId
                && harness.engine.currentItem?.id.contains("#hifi") == true
        }
        XCTAssertEqual(harness.engine.currentItem?.id.hasSuffix("#hifi"), true, "back in its own slot, not hifi-2")
        let cache = try XCTUnwrap(harness.cache)
        let other = await cache.cachedRanges(of: AudioCacheKey(trackID: first.videoId, rendition: "hifi-2"))
        XCTAssertEqual(other, [], "nothing of the copy fetched again")
        XCTAssertEqual(search.searchedTitles, [first.title])
    }

    /// Back on an upgraded row whose copy is now whole on disk: the fresh open plays it straight off
    /// the disk (`cachedCopy` picks a whole `#hifi`), so the row already plays the upgrade. Taken for
    /// a row "returning" to its ordinary copy, the shelved copy was downloaded again into `hifi-2`
    /// and crossed over to: the same audio, a second time over the network.
    func testAnUpgradedRowOpenedWholeOffTheDiskIsNotUpgradedAgain() async throws {
        let (harness, first, _, search) = try await upgradedAndSkippedPast("slotFresh01")
        let cache = try XCTUnwrap(harness.cache)
        let found = try XCTUnwrap(search.answer(for: first.title))
        // As a segmented copy's proof leaves it, or its completion once played.
        let filled = await cache.cacheCompletely(
            AudioCacheKey(trackID: first.videoId, rendition: "hifi"),
            source: HTTPAudioSource(stream: found, session: FileRangeProtocol.session()))
        XCTAssertTrue(filled)

        harness.player.play([first], startAt: 0)
        await waitUntil("the row says it plays its upgrade", timeout: 20) {
            guard case .upgraded? = harness.player.qualityUpgrade?.phase else { return false }
            return harness.player.currentSong?.videoId == first.videoId
        }
        // Long enough for a proof and a swap from disk, were one under way.
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(harness.engine.currentItem?.id.contains("#"), false, "still the copy it opened off the disk")
        let other = await cache.cachedRanges(of: AudioCacheKey(trackID: first.videoId, rendition: "hifi-2"))
        XCTAssertEqual(other, [], "nothing of the copy fetched again")
        XCTAssertEqual(search.searchedTitles, [first.title])
    }

    /// Two rows; the first played below the request and upgraded to a lossless copy served over
    /// HTTP, so its bytes land in the cache's `#hifi` slot; then the queue moves on to the second.
    private func upgradedAndSkippedPast(_ id: String) async throws -> (PlayerHarness, Song, Song, FakeUpgradeSearch) {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        _ = controller(harness, search: search)
        let first = try harness.song(id, seconds: 12)
        let second = try harness.song("\(id)b", seconds: 12)
        harness.resolver.markBelowRequest(first.videoId)
        let remote = URL(string: "http://upgrade.test/\(id).wav")!
        FileRangeProtocol.serve(
            remote, from: try TestAudio.tone(seconds: 12, format: .wav, in: harness.directory, name: "\(id)Flac"))
        search.answer(
            first.title,
            with: ResolvedStream(
                url: remote, origin: .addon, mimeType: "audio/wav",
                format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16),
                durationSeconds: 12, sourceConfigId: "lossless-addon"))

        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first track is upgraded", timeout: 20) {
            harness.engine.currentItem?.id.hasSuffix("#hifi") == true
        }
        XCTAssertTrue(harness.player.next())
        await waitUntil("the second track plays") {
            harness.engine.currentItem?.song?.videoId == second.videoId && harness.engine.isPlaying
        }
        return (harness, first, second, search)
    }

    /// A gapless advance reaches the next row before its stream has resolved. The track before it
    /// must not keep describing the new one — the stats line and the quality badge read
    /// ``PlayerController/currentStream`` for the copy playing and it must be nil until it resolves.
    func testAdvancingNeverLeavesThePreviousTracksStreamShowing() async throws {
        let harness = PlayerHarness(test: self)
        let first = try harness.song("prevStreamA", seconds: 2)
        let second = try harness.song("prevStreamB", seconds: 8)
        // Longer than the first track: the advance happens well before the second row resolves, so
        // there is a real window in which nothing is known for it.
        harness.resolver.delay(second.videoId, by: .seconds(4))

        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first track's stream is current") {
            harness.engine.isPlaying && harness.player.currentSong?.videoId == first.videoId
                && harness.player.currentStream != nil
        }
        let firstStream = try XCTUnwrap(harness.player.currentStream)
        await waitUntil("the next item is preloaded") { harness.engine.upcomingItem?.song?.videoId == second.videoId }

        // Let the first track run out: a gapless advance the queue follows, not a skip.
        harness.player.seek(to: 1.8)
        await waitUntil("the second track is current") { harness.engine.currentItem?.song?.videoId == second.videoId }

        XCTAssertNotEqual(
            harness.player.currentStream?.url, firstStream.url,
            "the previous track's stream never describes the new one")
        XCTAssertNil(harness.player.currentStream, "nothing has resolved for the second row yet")
        await waitUntil("the second row's stream arrives") { harness.player.currentStream != nil }
        let currentID = try XCTUnwrap(harness.engine.currentItem?.id)
        XCTAssertEqual(harness.player.currentStream?.url, harness.player.sources.facts.stream(for: currentID)?.url)
    }

    /// The engine moved on by itself onto an item the queue no longer names next (the queue changed
    /// under the preload). The queue's row is loaded and reported; the stale item must never be
    /// reported as started, or scrobbling and history would log a song that never played.
    func testAnAdvanceOntoAStalePreloadReportsOnlyTheQueuesRow() async throws {
        let harness = PlayerHarness(test: self)
        let starts = StartCounter()
        harness.player.addObserver(starts)
        let first = try harness.song("staleAdvA01", seconds: 10)
        let second = try harness.song("staleAdvB01", seconds: 10)
        let third = try harness.song("staleAdvC01", seconds: 10)
        harness.player.play([first, second, third], startAt: 0)
        await waitUntil("the first track plays") { harness.engine.isPlaying && starts.videoIds == [first.videoId] }
        let stale = harness.player.sources.item(for: harness.player.songs[2])

        // The engine reports it advanced onto the third row, while the queue's next is the second.
        harness.player.audioPlayerEngine(harness.engine, didChangeItemTo: stale, reason: .ended)

        XCTAssertEqual(harness.player.currentSong?.videoId, second.videoId)
        XCTAssertEqual(harness.engine.currentItem?.song?.videoId, second.videoId, "what the queue says wins")
        XCTAssertEqual(starts.videoIds, [first.videoId, second.videoId], "the stale item is never reported as started")
    }

    /// A track the engine had to open itself (nothing preloaded) has its position reset before the
    /// start is announced; scrobbling and history must still get where the track before it stopped.
    func testAStartWithNothingPreloadedReportsTheTrackBeforeItsRealPosition() async throws {
        let harness = PlayerHarness(test: self)
        let recorder = PreviousPositionRecorder()
        harness.player.addObserver(recorder)
        let first = try harness.song("prevPosA0001", seconds: 30)
        let second = try harness.song("prevPosB0001", seconds: 30)
        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first track plays") { harness.engine.isPlaying && recorder.previousPositionsMs.count == 1 }
        let firstItem = try XCTUnwrap(harness.engine.currentItem)

        // The engine's own checkpoint, then a skip in the same turn so no tick lands in between.
        harness.player.audioPlayerEngine(
            harness.engine, checkpoint: PlaybackCheckpoint(itemID: firstItem.id, position: 7, isPlaying: true))
        XCTAssertTrue(harness.player.next())
        await waitUntil("the second track starts") { recorder.previousPositionsMs.count == 2 }

        XCTAssertEqual(recorder.previousPositionsMs.last, 7_000)
    }

    /// What read-ahead fetches depends on the connection and on Direct source stream; a change in
    /// either must plan it again, not wait for the queue or play/pause to move.
    func testReadAheadPlansAgainWhenTheConnectionOrDirectSourceChanges() async throws {
        let counter = RequestCounter()
        let connection = FlippableConnection()
        let directory = makeTemporaryDirectory(self)
        let harness = PlayerHarness(
            test: self, cache: try makeTestCache(in: directory),
            request: {
                counter.bump()
                return .playback(.lossless)
            })
        harness.factory.isUnmetered = { connection.unmetered }
        let first = try harness.song("replanA00001", seconds: 30)
        let second = try harness.song("replanB00001", seconds: 30)
        harness.player.play([first, second], startAt: 0)
        await waitUntil("playing, with the plan made") { harness.engine.isPlaying && counter.value > 0 }
        await settleAsyncTasks(ticks: 16)

        let seenBeforeCellular = counter.value
        connection.unmetered = false
        await waitUntil("going onto cellular plans again") { counter.value > seenBeforeCellular }

        await settleAsyncTasks(ticks: 16)
        let seenBeforeStreamChange = counter.value
        harness.settings.directSourceStream = .queueOnly
        await waitUntil("changing Direct source stream plans again") { counter.value > seenBeforeStreamChange }
    }

    /// Repeat one replays the same row in place, so nothing is held for it and starting it clears
    /// the stream. The engine callback must then put it back from the facts the first resolve
    /// recorded: the quality badge, Stats for Nerds and the upgrade controller all read
    /// ``PlayerController/currentStream`` for the copy playing.
    func testARepeatOnePlayKeepsItsResolvedStream() async throws {
        let harness = PlayerHarness(test: self)
        let starts = StartCounter()
        harness.player.addObserver(starts)
        let song = try harness.song("repeatOne01", seconds: 2)

        harness.player.play([song], startAt: 0)
        await waitUntil("the track plays with its stream") {
            harness.engine.isPlaying && harness.player.currentStream != nil
        }
        let resolved = try XCTUnwrap(harness.player.currentStream)
        harness.player.setRepeatMode(.one)
        await waitUntil("the same track is preloaded to repeat") {
            harness.engine.upcomingItem?.song?.videoId == song.videoId
        }

        let before = starts.count
        // Let the track run out: the engine loops it and the queue follows.
        harness.player.seek(to: 1.8)
        await waitUntil("the track starts again") { starts.count > before }

        XCTAssertEqual(harness.player.currentStream, resolved, "the repeated play lost its stream")
    }
}
