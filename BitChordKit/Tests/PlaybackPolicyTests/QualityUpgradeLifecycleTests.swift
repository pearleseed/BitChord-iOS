import BitChordCore
import BitChordTestSupport
import XCTest

@testable import PlaybackPolicy

/// The second look end to end: becoming a candidate, the look itself, and what each outcome leaves
/// behind. None of this had a JVM test on Android (it needed a populated source registry); here the
/// source layer is a protocol and a fake stands in for it.
final class QualityUpgradeLifecycleTests: XCTestCase {
    let id = "AdEKgwUqPKI"
    let uri = "bitchord://watch?v=AdEKgwUqPKI&n=Bounce&a=Artist&d=143"
    let target = QualityUpgrade.Target(title: "Bounce", artist: "Artist", durationSec: 143)
    let opus = StreamFormat(codec: "opus", kbps: 141)

    var search: FakeUpgradeSearch!
    var stats: NerdStats!
    var upgrade: QualityUpgrade!

    override func setUp() {
        super.setUp()
        search = FakeUpgradeSearch()
        stats = NerdStats()
        upgrade = .testInstance(search: search, nerdStats: stats)
    }

}

extension QualityUpgradeLifecycleTests {

    func flac(duration: Int = 143, source: String = "addon-1") -> ResolvedStream {
        Streams.make("tidal.example", codec: "flac", durationSeconds: duration, sourceConfigId: source)
    }

    func aac320(duration: Int = 143, source: String = "jiosaavn") -> ResolvedStream {
        Streams.make("aac.saavncdn.com", codec: "aac", kbps: 320, durationSeconds: duration, sourceConfigId: source)
    }

    // MARK: Becoming a candidate

    func testSettlingForLessMarksTheTrackPendingAndLightsTheBadge() {
        XCTAssertTrue(upgrade.settledForLess(id, target: target, playing: opus))
        XCTAssertTrue(upgrade.isPending(id))
        XCTAssertTrue(stats.isRacing(id))
    }

    /// No such thing as an upgrade when nothing outranks YouTube, and a still-running lookup is
    /// cancelled rather than left to finish for nobody.
    func testNothingIsPendingWhenNoSourceOutranksYouTube() async {
        search.canSubstituteForYouTube = false
        let lookup = Task<ResolvedStream?, Never> {
            try? await AsyncSignal().wait(timeout: .seconds(30))
            return nil
        }

        XCTAssertFalse(upgrade.settledForLess(id, target: target, inFlight: lookup))

        _ = await lookup.value
        XCTAssertTrue(lookup.isCancelled)
        XCTAssertFalse(upgrade.isPending(id))
        XCTAssertFalse(stats.isRacing(id))
    }

    func testMusicVideosUntitledTracksAndRefusedTracksAreNotCandidates() {
        XCTAssertFalse(upgrade.settledForLess(id, target: QualityUpgrade.Target(title: "Bounce", isVideo: true)))
        XCTAssertFalse(upgrade.settledForLess(id, target: QualityUpgrade.Target(title: "  ")))
        upgrade.refuseUpgrades(id)
        XCTAssertFalse(upgrade.settledForLess(id, target: target))
        XCTAssertFalse(stats.isRacing(id))
    }

    func testCouldStillUpgradeReadsTheQueueEntry() {
        XCTAssertTrue(upgrade.couldStillUpgrade(id, uri: uri))
        XCTAssertFalse(upgrade.couldStillUpgrade(id, uri: nil))
        XCTAssertFalse(
            upgrade.couldStillUpgrade(id, uri: "bitchord://source?s=addon-1&t=1"), "no YouTube id to upgrade")
        XCTAssertFalse(upgrade.couldStillUpgrade(id, uri: uri + "&m=1"), "a music video plays its own audio")
        XCTAssertFalse(upgrade.couldStillUpgrade(id, uri: uri + "&q=hifi"), "this *is* the better copy")
        XCTAssertFalse(upgrade.couldStillUpgrade(id, uri: uri + "&direct_youtube=1&q=original"), "held on the original")
        search.canSubstituteForYouTube = false
        XCTAssertFalse(upgrade.couldStillUpgrade(id, uri: uri))
    }

    /// A cache entry written by a previous session's upgrade already holds the FLAC.
    func testATrackAlreadyPlayingLosslessFromCacheIsSettledWithoutASearch() {
        XCTAssertFalse(upgrade.adoptUnresolved(id, uri: uri, target: target, playingMime: "audio/flac", playing: nil))
        XCTAssertTrue(upgrade.hasAnswered(id))
        XCTAssertFalse(upgrade.couldStillUpgrade(id, uri: uri), "never offered again this play")
        XCTAssertFalse(stats.isRacing(id))
    }

    func testALossyCachedTrackIsAdoptedWithItsMeasuredFloor() async {
        search.candidates = [aac320()]
        XCTAssertTrue(upgrade.adoptUnresolved(id, uri: uri, target: target, playingMime: "audio/opus", playing: opus))
        XCTAssertTrue(stats.isRacing(id))
        XCTAssertFalse(
            upgrade.couldStillUpgrade(id, uri: uri), "pending keeps the offer off while the question is open")

        let found = await upgrade.lookAgain(id, playingDurationSec: 143)

        // 320 − 141 clears the 96 kbps bar: the measured floor is what makes a lossy upgrade possible.
        XCTAssertEqual(found, aac320())
        XCTAssertTrue(stats.isRacing(id), "a yes leaves the badge up until the swap lands")
    }

    /// The bug the measured floor fixed: with no floor, nothing lossy clears the bar.
    func testAnUnmeasuredFloorRefusesEveryLossyCandidate() async {
        search.candidates = [aac320()]
        XCTAssertTrue(upgrade.adoptUnresolved(id, uri: uri, target: target, playingMime: "audio/opus", playing: nil))

        let found = await upgrade.lookAgain(id, playingDurationSec: 143)

        XCTAssertNil(found)
        XCTAssertEqual(search.refused, [aac320()])
        XCTAssertFalse(stats.isRacing(id), "a no ends the race")
        XCTAssertTrue(upgrade.hasAnswered(id))
    }

    // MARK: The late lookup

    func testTheLiveLookupThatLostTheRaceGetsFirstRefusal() async {
        let late = flac()
        let lookup = Task<ResolvedStream?, Never> { late }
        upgrade.settledForLess(id, target: target, inFlight: lookup, playing: opus, servedBy: nil)

        let found = await upgrade.lookAgain(id, playingDurationSec: 143)

        XCTAssertEqual(found, late)
        XCTAssertTrue(search.calls.isEmpty, "no second search when the first one's answer is good")
        XCTAssertFalse(upgrade.isPending(id))
    }

    /// Measured on Android: a 189-second cut swapped into a 163-second song.
    func testALateAnswerOfTheWrongLengthIsNotSwappedIn() async {
        let wrongFlac = flac(duration: 189)
        let lookup = Task<ResolvedStream?, Never> { wrongFlac }
        search.candidates = [flac(duration: 164)]
        upgrade.settledForLess(
            id, target: QualityUpgrade.Target(title: "Bounce", durationSec: 163), inFlight: lookup, playing: opus)

        let found = await upgrade.lookAgain(id, playingDurationSec: 163)

        XCTAssertEqual(found?.durationSeconds, 164, "the fresh search's same-length copy wins instead")
        XCTAssertEqual(search.calls.count, 1)
    }

    func testTheSearchSkipsTheSourceAlreadyServingTheTrack() async {
        search.candidates = [aac320(source: "jiosaavn"), flac(source: "addon-1")]
        upgrade.settledForLess(id, target: target, playing: StreamFormat(codec: "aac", kbps: 320), servedBy: "jiosaavn")

        let found = await upgrade.lookAgain(id, playingDurationSec: 143)

        XCTAssertEqual(search.calls.first?.servedBy, "jiosaavn")
        XCTAssertEqual(found?.sourceConfigId, "addon-1")
    }

    // MARK: Cancellation leaves the question open

    /// The single biggest hole in the Android feature: two seconds on another track recorded a
    /// search that never finished as "nothing better exists".
    func testACancelledSearchLeavesTheTrackPending() async throws {
        search.delay = .seconds(30)
        search.candidates = [flac()]
        upgrade.settledForLess(id, target: target, playing: opus)

        let id = self.id
        let upgrade = try XCTUnwrap(self.upgrade)
        let search = try XCTUnwrap(self.search)
        let look = Task { await upgrade.lookAgain(id, playingDurationSec: 143) }
        let reached = await eventually { !search.calls.isEmpty }
        XCTAssertTrue(reached)
        look.cancel()
        let found = await look.value

        XCTAssertNil(found)
        XCTAssertTrue(upgrade.isPending(id), "nothing was learned, so the track is still worth asking about")
        XCTAssertFalse(upgrade.hasAnswered(id))
        XCTAssertFalse(stats.isRacing(id), "the badge goes out with the search")
    }

    /// Waiting on the inherited lookup gives up with its caller, without cancelling the lookup.
    func testCancellingWhileWaitingOnTheLateLookupReturnsPromptly() async throws {
        let lookupStarted = AsyncSignal()
        let lookup = Task<ResolvedStream?, Never> {
            await lookupStarted.signal()
            try? await AsyncSignal().wait(timeout: .seconds(30))
            return nil
        }
        upgrade.settledForLess(id, target: target, inFlight: lookup, playing: opus)

        let id = self.id
        let upgrade = try XCTUnwrap(self.upgrade)
        let started = Date()
        let look = Task { await upgrade.lookAgain(id, playingDurationSec: 143) }
        try await lookupStarted.wait()
        for _ in 0..<4 { await Task.yield() }
        look.cancel()
        let found = await look.value

        XCTAssertNil(found)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertTrue(upgrade.isPending(id))
        XCTAssertFalse(lookup.isCancelled, "the lookup belongs to whoever started it")
        upgrade.forget(id)
        XCTAssertTrue(lookup.isCancelled, "…and forget is what tears it down")
    }

    func testAFailedSearchIsNotAVerdict() async {
        search.error = URLError(.notConnectedToInternet)
        upgrade.settledForLess(id, target: target, playing: opus)

        let found = await upgrade.lookAgain(id, playingDurationSec: 143)

        XCTAssertNil(found)
        XCTAssertTrue(upgrade.isPending(id))
        XCTAssertFalse(upgrade.hasAnswered(id))
    }

    func testForgottenLookupCannotSettleANewerPlaybackOfTheSameTrack() async throws {
        search.delay = .milliseconds(200)
        search.candidates = [flac()]
        upgrade.settledForLess(id, target: target, playing: opus)
        let id = self.id
        let upgrade = try XCTUnwrap(self.upgrade)
        let first = Task { await upgrade.lookAgain(id, playingDurationSec: 143) }
        let search = try XCTUnwrap(self.search)
        let reached = await eventually { !search.calls.isEmpty }
        XCTAssertTrue(reached)
        XCTAssertFalse(search.calls.isEmpty)

        upgrade.forget(id)
        upgrade.settledForLess(id, target: target, playing: opus)
        let late = await first.value

        XCTAssertNil(late)
        XCTAssertTrue(upgrade.isPending(id))
        XCTAssertFalse(upgrade.hasAnswered(id))
        XCTAssertTrue(stats.isRacing(id))
    }

    /// `upgradeFor`'s preconditions: without a length there is nothing to check a candidate against.
    func testNoSearchWithoutALengthToCheckAgainst() async {
        upgrade.settledForLess(id, target: QualityUpgrade.Target(title: "Bounce"), playing: opus)

        let found = await upgrade.lookAgain(id, playingDurationSec: nil)

        XCTAssertNil(found)
        XCTAssertTrue(search.calls.isEmpty)
        XCTAssertTrue(upgrade.hasAnswered(id))
    }

    func testLookingAgainAtATrackThatIsNotPendingDoesNothing() async {
        let found = await upgrade.lookAgain(id, playingDurationSec: 143)
        XCTAssertNil(found)
        XCTAssertTrue(search.calls.isEmpty)
    }

    // MARK: Lossless follow-up

    /// With lossless requested, JioSaavn's 320 can win the first pass while a slower FLAC source is
    /// still searching; once it has swapped in, the question is asked again with 320 as the floor.
    func testALossyUpgradeIsFollowedByALosslessPassOnlyAfterItSwapsIn() async {
        search.candidates = [aac320()]
        upgrade.settledForLess(id, target: target, playing: opus)
        let first = await upgrade.lookAgain(id, playingDurationSec: 143)
        XCTAssertEqual(first, aac320())
        stats.onLosslessRaceEnd(id) // the swap landed

        XCTAssertTrue(upgrade.continueAfterLossySwap(id))
        XCTAssertTrue(upgrade.isPending(id))
        XCTAssertTrue(stats.isRacing(id))
        XCTAssertFalse(upgrade.continueAfterLossySwap(id), "re-armed once")

        search.candidates = [aac320(), flac()]
        let second = await upgrade.lookAgain(id, playingDurationSec: 143)

        XCTAssertEqual(second, flac(), "JioSaavn is now unchanged against its own floor and the FLAC wins")
        XCTAssertEqual(search.calls.last?.servedBy, "jiosaavn")
        // The sources weigh candidates against the same floor: the swapped-in 320, not the Opus.
        XCTAssertEqual(search.calls.map(\.playing), [opus, aac320().format] as [StreamFormat?])
    }

    func testNoFollowUpWhenLosslessWasNotAskedFor() async {
        let highUpgrade = QualityUpgrade.testInstance(search: search, tier: .best, nerdStats: stats)
        search.candidates = [aac320()]
        highUpgrade.settledForLess(id, target: target, playing: opus)
        _ = await highUpgrade.lookAgain(id, playingDurationSec: 143)
        XCTAssertFalse(highUpgrade.continueAfterLossySwap(id))
    }

    /// Dolby Atmos is lossy by codec and final by definition: the completed immersive tier.
    func testNoFollowUpAfterDolbyAtmos() async {
        let atmos = Streams.make(
            "tidal.example", codec: "eac3-joc", kbps: 768, durationSeconds: 143, sourceConfigId: "addon-1")
        search.candidates = [atmos]
        upgrade.settledForLess(id, target: target, playing: opus)
        _ = await upgrade.lookAgain(id, playingDurationSec: 143)
        XCTAssertFalse(upgrade.continueAfterLossySwap(id))
    }

    /// A failed audition must leave the original search as the last word.
    func testForgettingDropsTheFollowUp() async {
        search.candidates = [aac320()]
        upgrade.settledForLess(id, target: target, playing: opus)
        _ = await upgrade.lookAgain(id, playingDurationSec: 143)
        upgrade.forget(id)
        XCTAssertFalse(upgrade.continueAfterLossySwap(id))
    }
}
