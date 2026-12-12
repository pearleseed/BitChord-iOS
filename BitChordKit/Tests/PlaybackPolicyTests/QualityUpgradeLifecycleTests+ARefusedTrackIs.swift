import BitChordCore
import XCTest

@testable import PlaybackPolicy

extension QualityUpgradeLifecycleTests {

    // MARK: Hand requests, refusals, sessions

    func testARefusedTrackIsNotOfferedAgainUntilTheListenerAsks() {
        upgrade.refuseUpgrades(id)
        XCTAssertFalse(upgrade.couldStillUpgrade(id, uri: uri))
        upgrade.askByHand(id)
        XCTAssertTrue(upgrade.couldStillUpgrade(id, uri: uri))
    }

    /// The hand request's exemption lasts as long as the listener stays on the track.
    func testForgettingATrackEndsItsHandRequest() {
        let reverted = uri + "&direct_youtube=1&q=original"
        upgrade.askByHand(id)
        XCTAssertTrue(upgrade.couldStillUpgrade(id, uri: reverted))
        upgrade.forget(id)
        XCTAssertFalse(upgrade.couldStillUpgrade(id, uri: reverted))
    }

    /// Measured on Android with the process surviving: last session's successful upgrade left the
    /// track in `asked`, and the next session's cached play of it was refused a second look.
    func testForgettingTheLastSessionMakesAWarmRestartBehaveLikeAColdOne() {
        upgrade.markAnsweredForTest(id)
        upgrade.refuseUpgrades("broken")
        upgrade.settledForLess("pending", target: target, playing: opus)
        upgrade.force("forced", stream: flac())
        upgrade.beginAudition("auditioning")

        upgrade.forgetLastSession()

        XCTAssertFalse(upgrade.hasAnswered(id))
        XCTAssertTrue(upgrade.couldStillUpgrade(id, uri: uri))
        XCTAssertTrue(upgrade.couldStillUpgrade("broken", uri: "bitchord://watch?v=broken"))
        XCTAssertFalse(upgrade.isPending("pending"))
        XCTAssertFalse(stats.isRacing("pending"), "the badge goes out with the lookup")
        XCTAssertNil(upgrade.forcedStream("bitchord://watch?v=forced&q=hifi"))
        XCTAssertFalse(upgrade.isAuditioning("auditioning"))
    }

    // MARK: Auditions and the shelf

    func testAuditionsAreTrackedPerTrack() {
        XCTAssertFalse(upgrade.isAuditioning(id))
        upgrade.beginAudition(id)
        XCTAssertTrue(upgrade.isAuditioning(id))
        XCTAssertFalse(upgrade.isAuditioning(nil))
        upgrade.endAudition(id)
        XCTAssertFalse(upgrade.isAuditioning(id))
    }

    /// A proved upgrade that ran out of track is kept for a return visit, and its "yes" is not left
    /// recorded as a settled question.
    func testAShelvedUpgradeWaitsForTheListenerToComeBack() {
        upgrade.markAnsweredForTest(id)
        upgrade.shelve(id, stream: flac())
        XCTAssertEqual(upgrade.shelved(id), flac())
        XCTAssertFalse(upgrade.hasAnswered(id))

        upgrade.unshelve(id)
        XCTAssertNil(upgrade.shelved(id))
    }

    // MARK: The ceiling

    /// Wi-Fi's lossless ceiling, then High on cellular: High pays for JioSaavn but not an add-on.
    func testTheCeilingInForceDecidesWhichSourcesAStreamMayComeFrom() {
        let high = QualityUpgrade(
            search: search, requestForNow: { .playback(.high) }, streamChoice: StreamChoice(), nerdStats: stats)
        XCTAssertFalse(high.permitsForPlayback(flac()), "an add-on's FLAC")
        XCTAssertTrue(
            high.permitsForPlayback(Streams.make("aac.saavncdn.com", codec: "aac", kbps: 320, origin: .jioSaavn)))
        XCTAssertTrue(high.permitsForPlayback(Streams.youTubeOpus), "YouTube is permitted on every rung")
        XCTAssertTrue(upgrade.permitsForPlayback(flac()), "lossless pays for everything")
    }

    /// Android `onCeilingLowered`: a shelved copy the new ceiling skips is dropped, one it allows is
    /// kept, and the lossless follow-up is let go.
    func testALoweredCeilingDropsWhatItNoLongerPaysFor() async {
        search.candidates = [aac320()]
        upgrade.settledForLess(id, target: target, playing: opus)
        _ = await upgrade.lookAgain(id, playingDurationSec: 143)
        upgrade.shelve("lossless", stream: flac())
        upgrade.shelve("lossy", stream: aac320())

        upgrade.onCeilingLowered(keep: [id]) { $0.format.isLossless != true }

        XCTAssertNil(upgrade.shelved("lossless"))
        XCTAssertEqual(upgrade.shelved("lossy"), aac320())
        XCTAssertFalse(
            upgrade.continueAfterLossySwap(id), "no lossless pass is chased under a ceiling that doesn't ask for one")
    }

    // MARK: Handing the stream to the player

    func testAForcedStreamIsFoundOnlyThroughAnUpgradeMarker() {
        upgrade.force(id, stream: flac())
        XCTAssertEqual(upgrade.forcedStream(QualityUpgrade.upgradedURI(uri)), flac())
        XCTAssertEqual(upgrade.forcedStream(uri + "&q=hifi-3"), flac())
        XCTAssertNil(upgrade.forcedStream(uri), "the unmarked item reads the base stream")
        XCTAssertNil(upgrade.forcedStream(uri + "&direct_youtube=1&q=original"))
        // Read rather than consumed: every reopen arrives at the same bytes.
        XCTAssertEqual(upgrade.forcedStream(uri + "&q=hifi"), flac())
    }

    func testUpgradeMarkersCountGenerations() {
        let first = QualityUpgrade.upgradedURI(uri)
        XCTAssertEqual(first, uri + "&q=hifi")
        let second = QualityUpgrade.upgradedURI(first)
        XCTAssertEqual(second, uri + "&q=hifi-2", "replaced, not duplicated")
        XCTAssertEqual(QualityUpgrade.upgradedURI(second), uri + "&q=hifi-3")
    }

    /// A revert's rendition is not a generation to count from, and its `direct_youtube` would hand
    /// the upgrade back the very copy it replaces.
    func testUpgradingARevertedItemDropsTheDirectYouTubeMarker() {
        XCTAssertEqual(QualityUpgrade.upgradedURI(uri + "&direct_youtube=1&q=original"), uri + "&q=hifi")
    }

    // MARK: Worth the seam

    func testLosslessAlwaysClearsTheBar() {
        XCTAssertTrue(QualityUpgrade.worthSwapping(StreamFormat(codec: "flac"), over: nil))
        XCTAssertTrue(
            QualityUpgrade.worthSwapping(StreamFormat(codec: "alac"), over: StreamFormat(codec: "aac", kbps: 320)))
    }

    /// Bitrate compares poorly across codecs, so the gap is wide: 160 to 320 clears it, 128 to 192
    /// does not.
    func testALossyCandidateNeedsA96KbpsGain() {
        XCTAssertTrue(
            QualityUpgrade.worthSwapping(
                StreamFormat(codec: "aac", kbps: 320), over: StreamFormat(codec: "opus", kbps: 160)))
        XCTAssertFalse(
            QualityUpgrade.worthSwapping(
                StreamFormat(codec: "aac", kbps: 192), over: StreamFormat(codec: "aac", kbps: 128)))
        XCTAssertTrue(
            QualityUpgrade.worthSwapping(
                StreamFormat(codec: "aac", kbps: 224), over: StreamFormat(codec: "aac", kbps: 128)))
        XCTAssertFalse(
            QualityUpgrade.worthSwapping(
                StreamFormat(codec: "aac", kbps: 223), over: StreamFormat(codec: "aac", kbps: 128)))
        XCTAssertFalse(
            QualityUpgrade.worthSwapping(StreamFormat(codec: "aac"), over: StreamFormat(codec: "opus", kbps: 64)))
    }

    /// A FLAC is a better copy and a worse mix once Atmos is what is playing.
    func testNothingSwapsAwayFromAnImmersiveMix() {
        let atmos = StreamFormat(codec: "eac3-joc", kbps: 768)
        XCTAssertFalse(QualityUpgrade.worthSwapping(StreamFormat(codec: "flac"), over: atmos))
        XCTAssertTrue(QualityUpgrade.worthSwapping(atmos, over: atmos))
        XCTAssertTrue(QualityUpgrade.worthSwapping(atmos, over: StreamFormat(codec: "opus", kbps: 160)))
    }

    func testSameRecordingAllowsTwoSecondsOfRounding() {
        XCTAssertTrue(QualityUpgrade.sameRecording(candidateSec: 165, playingSec: 163))
        XCTAssertFalse(QualityUpgrade.sameRecording(candidateSec: 166, playingSec: 163))
        XCTAssertFalse(
            QualityUpgrade.sameRecording(candidateSec: nil, playingSec: 163),
            "an unverifiable length is not one that agrees")
    }
}
