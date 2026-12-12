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

    // MARK: The ceiling

    /// The listener leaves Wi-Fi (lossless) for cellular (High) while the look is searching: the
    /// look is asked again under the new ceiling, and the add-on's FLAC it finds, which High
    /// doesn't pay for, is never warmed, proved or swapped in.
    func testALoweredCeilingAsksAgainAndRefusesACopyItNoLongerPaysFor() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let network = FakeNetworkStatusProvider(.wifi)
        let ceiling = PlaybackQualityCeiling(network: network, wifi: .lossless, cellular: .high)
        let proved = AtomicFlag(false)
        let upgrades = controller(
            harness, search: search, ceiling: ceiling,
            prove: { _, _, _ in
                proved.value = true
                return 10
            })
        let song = try harness.song("ceilingLow01", seconds: 10)
        harness.resolver.markBelowRequest(song.videoId)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 10, name: "ceilingLowFlac"))
        search.hold()

        harness.player.play([song], startAt: 0)
        await waitUntil("the second look searches", timeout: 15) { search.searchedTitles.count == 1 }
        network.send(.cellular)
        await waitUntil("the look is asked again under the new ceiling") { search.searchedTitles.count == 2 }
        search.release()

        await waitUntil("the upgrade ends", timeout: 15) { upgrades.status?.phase == .unavailable }
        XCTAssertFalse(proved.value, "a copy the ceiling doesn't pay for is never proved")
        XCTAssertFalse(upgradeAsked(harness))
    }

    func testSkippingTwentyTimesDuringSourceLookupsKeepsTheLastTrackPlaying() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        _ = controller(harness, search: search)
        let track = try harness.song("rapidUpgrade", seconds: 30)
        let next = try harness.song("rapidUpgradeNext", seconds: 30)
        let last = try harness.song("rapidUpgradeLast", seconds: 30)
        harness.resolver.markBelowRequest(track.videoId)
        search.answer(track.title, with: try losslessCopy(harness, seconds: 30, name: "rapidUpgradeCopy"))
        search.hold()

        harness.player.play([track, next, last], startAt: 0)
        for attempt in 0..<9 {
            await waitUntil("lookup \(attempt + 1) starts") { search.searchedTitles.count >= attempt + 1 }
            XCTAssertTrue(harness.player.next())
            await waitUntil("the other track is playing") { harness.player.currentSong?.videoId == next.videoId }
            XCTAssertTrue(harness.player.previous())
        }
        await waitUntil("the final lookup starts") { search.searchedTitles.count >= 10 }
        XCTAssertTrue(harness.player.next())
        XCTAssertTrue(harness.player.next())
        search.release()

        await waitUntil("the last track is still playing") {
            harness.player.currentSong?.videoId == last.videoId && harness.engine.isPlaying
                && harness.engine.position > 0.25
        }
        XCTAssertNil(harness.player.qualityUpgrade)
        XCTAssertFalse(upgradeAsked(harness))
    }

    /// A copy shelved under lossless isn't proved back in once the listener lowers the ceiling in
    /// Settings: it leaves the shelf with the change, as Android's `onCeilingLowered` drops it.
    func testALoweredCeilingLetsGoOfAShelvedCopyItNoLongerPaysFor() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let ceiling = PlaybackQualityCeiling(
            network: FakeNetworkStatusProvider(.wifi), wifi: .lossless, cellular: .lossless)
        let upgrades = controller(harness, search: search, ceiling: ceiling)
        let first = try harness.song("ceilingShf01", seconds: 12)
        let second = try harness.song("ceilingShf02", seconds: 12)
        harness.resolver.markBelowRequest(first.videoId)
        search.answer(first.title, with: try losslessCopy(harness, seconds: 12, name: "ceilingShelfFlac"))

        harness.player.play([first, second], startAt: 0)
        await waitUntil("the first track is upgraded", timeout: 20) {
            harness.engine.currentItem?.id.hasSuffix("#hifi") == true
        }
        XCTAssertTrue(harness.player.next())
        await waitUntil("the better copy is shelved for a return") { upgrades.upgrade.shelved(first.videoId) != nil }

        ceiling.setCeilings(wifi: .high, cellular: .high)

        await waitUntil("the shelved copy is let go") { upgrades.upgrade.shelved(first.videoId) == nil }
    }

    // MARK: The proof

    /// A copy that promises FLAC and decodes as AAC is refused by the proof: the swap would buy a
    /// break in the audio for nothing, and the badge would read "Lossless" over AAC.
    func testACopyThatPromisesLosslessAndDecodesLossyIsRefused() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search)
        let song = try harness.song("codecLie001", seconds: 10)
        harness.resolver.markBelowRequest(song.videoId)
        let aac = try TestAudio.tone(seconds: 10, in: harness.directory, name: "codecLieBody")
        search.answer(
            song.title,
            with: ResolvedStream(
                url: aac, origin: .addon, mimeType: "audio/mp4",
                format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16),
                durationSeconds: 10, sourceConfigId: "lossless-addon"))

        harness.player.play([song], startAt: 0)

        await waitUntil("the upgrade gives up", timeout: 20) { upgrades.status?.phase == .unavailable }
        XCTAssertFalse(upgradeAsked(harness), "a copy that isn't what it promised is never swapped in")
    }

    /// The swap waits for twelve seconds past the playhead on disk, as Android's audition buffers
    /// before its verdict: a copy whose server stops after its opening is let go unheard, not cut
    /// over to mid-song and stalled on.
    func testACopyWhoseSwapWindowNeverArrivesIsNotSwappedIn() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        let upgrades = controller(harness, search: search, prove: { _, _, _ in 30 })
        let song = try harness.song("windowGone1", seconds: 30, format: .wav)
        harness.resolver.markBelowRequest(song.videoId)
        let body = try TestAudio.tone(seconds: 30, format: .wav, in: harness.directory, name: "windowGoneBody")
        let remote = URL(string: "http://upgrade.test/windowGoneBody.wav")!
        // The header and the first second and a half; nothing past them.
        FileRangeProtocol.serve(remote, from: body, refusingPast: HTTPAudioSource.probeBytes)
        search.answer(
            song.title,
            with: ResolvedStream(
                url: remote, origin: .addon, mimeType: "audio/wav",
                format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16),
                durationSeconds: 30, sourceConfigId: "lossless-addon"))

        harness.player.play([song], startAt: 0)

        // Watched throughout: a copy swapped in and then put back when its reads fail ends on
        // "unavailable" too.
        let swapped = AtomicFlag(false)
        await waitUntil("the upgrade gives up", timeout: 30) {
            if self.upgradeAsked(harness) { swapped.value = true }
            return upgrades.status?.phase == .unavailable
        }
        XCTAssertFalse(swapped.value, "a copy not on disk ahead of the playhead is never swapped in")
    }

    // MARK: The end of the track, and a press

    /// Under twenty seconds left (Android's `UPGRADE_MIN_REMAINING_MS`): the copy found isn't
    /// fetched for the last seconds or swapped in over the track's end, but kept for a replay.
    func testACopyFoundTooNearTheEndIsShelvedNotSwappedIn() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let proved = AtomicFlag(false)
        let upgrades = controller(
            harness, search: search, minRemaining: QualityUpgradeController.minRemaining,
            prove: { _, _, _ in
                proved.value = true
                return 12
            })
        let song = try harness.song("nearEnd0001", seconds: 12)
        harness.resolver.markBelowRequest(song.videoId)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 12, name: "nearEndFlac"))

        harness.player.play([song], startAt: 0)

        await waitUntil("the copy is kept for a replay", timeout: 15) { upgrades.upgrade.shelved(song.videoId) != nil }
        XCTAssertFalse(proved.value, "nothing is fetched for a swap that has no room")
        XCTAssertFalse(upgradeAsked(harness))
        XCTAssertNotEqual(upgrades.status?.isUpgrading, true, "the badge doesn't stay on upgrading")
    }

    /// A press of "Upgrade quality" asks the sources afresh: their completed answers are dropped
    /// before the search (Android `clearCompletedAddonTrackCalls`), so an add-on's "nothing" from a
    /// minute ago isn't served again. The automatic look keeps them.
    func testAPressAsksTheSourcesAfreshWhereTheAutomaticLookDoesNot() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch() // no answer: nothing better, both times
        let upgrades = controller(harness, search: search)
        let song = try harness.song("pressFresh1", seconds: 10)
        harness.resolver.markBelowRequest(song.videoId)

        harness.player.play([song], startAt: 0)
        await waitUntil("the automatic look finds nothing", timeout: 15) { upgrades.status?.phase == .unavailable }
        XCTAssertEqual(search.trail, ["search"], "the automatic look keeps the sources' answers")

        let playing = try XCTUnwrap(harness.player.currentSong)
        XCTAssertEqual(upgrades.requestByHand(for: playing, playing: harness.player.currentStream), .searching)

        await waitUntil("the press searches") { search.trail.count == 3 }
        XCTAssertEqual(search.trail, ["search", "clear", "search"])
    }
}
