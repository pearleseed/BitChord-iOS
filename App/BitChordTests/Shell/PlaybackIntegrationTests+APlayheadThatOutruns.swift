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

    /// The window is warmed around the playhead as it is once the header is in: four seconds on.
    /// A slow fetch or a long proof leaves the playhead past it, and the cut would then read its
    /// first seconds off the network. So the playhead is looked at again just before the swap and
    /// the window warmed from there. The request log is read at the last look at the pin before
    /// the swap, which is after the proof and the second warm.
    func testAPlayheadThatOutrunsTheSwapWindowIsWarmedAgainBeforeTheSwap() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        search.delay = .seconds(3)
        let song = try harness.song("driftWarm1", seconds: 30, format: .wav)
        harness.resolver.markBelowRequest(song.videoId)
        let body = try TestAudio.tone(seconds: 30, format: .wav, in: harness.directory, name: "driftWarmBody")
        let remote = URL(string: "http://upgrade.test/driftWarmBody.wav")!
        FileRangeProtocol.serve(remote, from: body)
        let snapshot = UpgradeWarmSnapshot()
        _ = controller(
            harness, search: search,
            pinned: { _ in
                MainActor.assumeIsolated {
                    if harness.factory.renditionTag(for: song) == nil {
                        snapshot.requested = FileRangeProtocol.requests(for: remote)
                    }
                }
                return false
            },
            prove: { _, _, _ in
                // The playhead has moved well past the four seconds the window held.
                harness.player.seek(to: 20)
                await self.waitUntil("at 20 s") { harness.player.position >= 20 }
                return 30
            })
        search.answer(
            song.title,
            with: ResolvedStream(
                url: remote, origin: .addon, mimeType: "audio/wav",
                format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16),
                durationSeconds: 30, sourceConfigId: "lossless-addon"))

        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }
        harness.player.seek(to: 10)
        await waitUntil("at 10 s") { harness.player.position >= 10 }
        harness.player.pause()
        await waitUntil("the upgrade is swapped in", timeout: 30) {
            harness.engine.currentItem?.id.hasSuffix("#hifi") == true
        }

        // 16-bit stereo PCM at 44.1 kHz: 176,400 bytes a second after the header.
        let audioStart = try wavAudioStart(of: body)
        let bytesPerSecond: Int64 = 176_400
        // The window can arrive as several requests, so each second is looked for on its own.
        for second in 20...23 {
            let byte = audioStart + Int64(second) * bytesPerSecond
            XCTAssertTrue(
                snapshot.requested.contains { $0.contains(byte) },
                "the audio \(second) s in was fetched before the swap: \(snapshot.requested)")
        }
    }

    /// The swap to a better copy carries on from the point the track had reached, to within a few
    /// tens of milliseconds: nothing heard twice, nothing skipped. The playing copy is lossy
    /// and runs through the DSP tap, the better one is lossless with none, so the two decks take
    /// different times to sound once told to play. A crossover timed off an assumed start latency
    /// put the copy off the playhead by the difference (behind it on a Bluetooth route,
    /// so a moment repeated).
    func testTheSwapToABetterCopyCarriesOnFromTheSamePoint() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        search.delay = .seconds(1)
        _ = controller(harness, search: search)
        let song = try harness.song("seamSwap01", seconds: 20)
        harness.resolver.markBelowRequest(song.videoId)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 20, name: "seamSwapFlac"))

        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }
        // The playhead less the wall clock, at every position update, until a second past the swap:
        // constant while one copy plays, and it moves by however far the swap lands off the point.
        let start = ContinuousClock.now
        var before: [Double] = []
        var after: [Double] = []
        var last = -1.0
        var swappedAt: ContinuousClock.Instant?
        while ContinuousClock.now - start < .seconds(25) {
            let swapped = harness.engine.currentItem?.id.hasSuffix("#hifi") == true
            if swapped, swappedAt == nil { swappedAt = ContinuousClock.now }
            if let swappedAt, ContinuousClock.now - swappedAt > .seconds(1) { break }
            let position = harness.engine.position
            if position != last, harness.engine.isPlaying {
                last = position
                let offset = position - (ContinuousClock.now - start) / .seconds(1)
                if swapped { after.append(offset) } else { before.append(offset) }
            }
            await Task.yield()
        }

        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        XCTAssertNotNil(swappedAt, "the better copy swapped in")
        XCTAssertGreaterThan(before.count, 5)
        XCTAssertGreaterThan(after.count, 5)
        guard before.count > 5, after.count > 5 else { return }
        let landed = median(Array(after.dropFirst())) - median(Array(before.suffix(10)))
        XCTAssertLessThan(
            abs(landed), 0.06, "the swap landed \(Int(landed * 1_000)) ms off the playhead (negative: a repeat)")
    }

    /// The swap to a better copy isn't heard as a gap. The copy's server answers every
    /// request half a second late and the proof takes five seconds, so by the swap the playhead is
    /// past the window warmed for it: cutting first would leave the reads at the playhead in
    /// silence. The copy has to be buffered ahead of the playhead while the old one plays on, and
    /// the engine never stops playing across the swap.
    func testTheSwapToABetterCopyLeavesNoGap() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        search.delay = .seconds(1)
        let proof = SyncSignal()
        _ = controller(
            harness, search: search,
            prove: { _, _, _ in
                try? await proof.wait()
                return 30
            })
        let song = try harness.song("gaplessSwap1", seconds: 30, format: .wav)
        harness.resolver.markBelowRequest(song.videoId)
        let body = try TestAudio.tone(seconds: 30, format: .wav, in: harness.directory, name: "gaplessSwapBody")
        let remote = URL(string: "http://upgrade.test/gaplessSwapBody.wav")!
        FileRangeProtocol.serve(remote, from: body, after: 0.5)
        search.answer(
            song.title,
            with: ResolvedStream(
                url: remote, origin: .addon, mimeType: "audio/wav",
                format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16),
                durationSeconds: 30, sourceConfigId: "lossless-addon"))

        harness.player.play([song], startAt: 0)
        await waitUntil("playing") { harness.engine.isPlaying }
        await waitUntil("original audio is advancing during proof") {
            guard case .proving? = harness.player.qualityUpgrade?.phase else { return false }
            return harness.engine.position > 0
        }
        proof.signal()
        // Sampled every 10 ms until the better copy is the one playing: the longest the engine wasn't.
        var longest: Duration = .zero
        var silentSince: ContinuousClock.Instant?
        let deadline = ContinuousClock.now + .seconds(25)
        while !(harness.engine.currentItem?.id.hasSuffix("#hifi") == true && harness.engine.isPlaying),
            ContinuousClock.now < deadline
        {
            if harness.engine.isPlaying {
                silentSince = nil
            } else {
                let since = silentSince ?? ContinuousClock.now
                silentSince = since
                longest = max(longest, ContinuousClock.now - since)
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(harness.engine.currentItem?.id.hasSuffix("#hifi"), true, "the better copy swapped in")
        XCTAssertLessThan(longest, .milliseconds(100), "the swap was heard as a gap")
    }

    /// A proved copy waits while a crossfade is in flight: the engine's swap falls back to a
    /// cut when a blend is running, and the cut bails the blend. The swap is asked for only once the
    /// blend is over.
    func testTheSwapWaitsOutACrossfadeInFlight() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let blend = CrossfadeStandIn()
        blend.isRunning = true
        _ = controller(
            harness, search: search,
            prove: { _, _, _ in
                blend.provedAt = .now
                return 30 // the copy's real length, so the lengths agree and the swap proceeds
            }, crossfade: { blend.reading })
        let song = try harness.song("blendHold01", seconds: 30)
        harness.resolver.markBelowRequest(song.videoId)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 30, name: "blendHoldFlac"))

        harness.player.play([song], startAt: 0)
        await waitUntil("the copy is proved", timeout: 15) { blend.provedAt != nil }
        try await Task.sleep(for: .seconds(3))
        XCTAssertFalse(upgradeAsked(harness), "the swap was asked for in the middle of a crossfade")

        blend.isRunning = false
        await waitUntil("the swap is asked for once the blend is over", timeout: 15) { self.upgradeAsked(harness) }
    }

    /// A blend that has just ended is given a few seconds to settle before the swap cuts into the
    /// track it handed to: the mix lands and the music doesn't stop for the swap. The hold
    /// is what is left of the grace, so a blend that ended four seconds ago holds for one more.
    func testTheSwapWaitsOutTheSettlingAfterACrossfade() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let blend = CrossfadeStandIn()
        _ = controller(
            harness, search: search,
            prove: { _, _, _ in
                // A blend ended four seconds before the proof finishes.
                blend.endedSecondsAgo(QualityUpgradeController.afterCrossfade - 1)
                blend.provedAt = .now
                return 30 // the copy's real length, so the lengths agree and the swap proceeds
            }, crossfade: { blend.reading })
        let song = try harness.song("blendHold02", seconds: 30)
        harness.resolver.markBelowRequest(song.videoId)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 30, name: "blendSettleFlac"))

        harness.player.play([song], startAt: 0)
        await waitUntil("the swap is asked for", timeout: 15) { self.upgradeAsked(harness) }
        let proved = try XCTUnwrap(blend.provedAt)
        XCTAssertGreaterThanOrEqual(
            ContinuousClock.now - proved, .milliseconds(900), "the swap did not wait for the blend to settle")
    }

    /// A blend that starts during the hold finds the swap not made: the proved copy is shelved
    /// for the next look, not cut into the blend.
    func testACrossfadeThatBeginsDuringTheHoldShelvesTheSwap() async throws {
        let harness = PlayerHarness(test: self)
        let search = FakeUpgradeSearch()
        let blend = CrossfadeStandIn()
        let upgrades = controller(
            harness, search: search,
            prove: { _, _, _ in
                blend.endedSecondsAgo(QualityUpgradeController.afterCrossfade - 2)
                blend.provedAt = .now
                return 30 // the copy's real length, so the lengths agree and the swap proceeds
            }, crossfade: { blend.reading })
        let song = try harness.song("blendHold03", seconds: 30)
        harness.resolver.markBelowRequest(song.videoId)
        search.answer(song.title, with: try losslessCopy(harness, seconds: 30, name: "blendShelveFlac"))

        harness.player.play([song], startAt: 0)
        await waitUntil("the copy is proved", timeout: 15) { blend.provedAt != nil }
        // Inside the two-second hold, a blend begins.
        try await Task.sleep(for: .milliseconds(500))
        blend.isRunning = true
        try await Task.sleep(for: .seconds(4))
        XCTAssertFalse(upgradeAsked(harness), "the swap cut into a crossfade")
        XCTAssertNotNil(upgrades.upgrade.shelved(song.videoId), "the proved copy is kept for the next look")
    }

    /// The second look doesn't wait on a slow start: a below-request track whose copy takes
    /// seconds to open is searched for within a couple of seconds, not once it sounds or the
    /// ten-second wait for the decoder's length runs out.
    func testTheSecondLookDoesNotWaitForASlowStart() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache, session: FileRangeProtocol.session())
        let search = FakeUpgradeSearch()
        _ = controller(harness, search: search)
        let remote = URL(string: "http://slow.test/slowStart1.m4a")!
        FileRangeProtocol.serve(
            remote, from: try TestAudio.tone(seconds: 20, in: harness.directory, name: "slowStart1"), after: 6)
        harness.resolver.serve("slowStart1", from: remote)
        harness.resolver.markBelowRequest("slowStart1")
        let song = Song(videoId: "slowStart1", title: "Slow Start", artist: "Artist", durationText: "0:20")

        let tapped = ContinuousClock.now
        harness.player.play([song], startAt: 0)
        await waitUntil("the second look searches", timeout: 15) { !search.searchedTitles.isEmpty }
        guard !search.searchedTitles.isEmpty else { return }
        XCTAssertLessThan(
            ContinuousClock.now - tapped, QualityUpgradeController.decoderGrace + .seconds(2),
            "the search waited for the slow copy to sound")
    }
}
