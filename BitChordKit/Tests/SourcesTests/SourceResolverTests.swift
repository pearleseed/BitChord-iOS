import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

/// Ranking two copies of a recording, deciding whether an upgrade earns a seam, racing the sources,
/// and the resolver's entry points. Ported from Android's SourcesTest (the resolver half) with
/// tests added for the iOS entry points (the StreamResolving race, downloads, pins).
final class SourceResolverTests: XCTestCase {

    // MARK: Racing the sources

    let raceTitle = "Paniyon Sa"
    let raceArtist = "Atif Aslam"

    /// Every fake source's stream URL, answering its first bytes at once as a healthy server does:
    /// a source's answer only wins a start once its server is sending audio.
    let media: URLProtocolStub = {
        let stub = URLProtocolStub()
        stub.register(matching: { _ in true }, { _ in .data(Data(repeating: 0, count: 64), status: 206) })
        return stub
    }()

    // MARK: A song row's length at the start

    let bangBang = "Bang Bang (My Baby Shot Me Down)"

}

extension SourceResolverTests {

    // MARK: Format reporting (Core's StreamFormat, as the resolver reads it)

    func testLosslessIsDecidedByCodecNotBitrate() {
        XCTAssertEqual(StreamFormat(codec: "flac", kbps: 900).isLossless, true)
        XCTAssertEqual(StreamFormat(codec: "alac").isLossless, true)
        XCTAssertEqual(StreamFormat(codec: "opus", sampleRateHz: 192_000).isLossless, false)
        XCTAssertNil(StreamFormat().isLossless)
    }

    func testSummaryStatesDepthAndRateAndDropsBitrateWhenLossless() {
        XCTAssertEqual(
            StreamFormat(codec: "flac", kbps: 4608, sampleRateHz: 192_000, bitDepth: 24).summary,
            "FLAC · 24-bit · 192 kHz")
        XCTAssertEqual(StreamFormat(codec: "mp3", kbps: 320, sampleRateHz: 44_100).summary, "MP3 · 44.1 kHz · 320 kbps")
        XCTAssertEqual(StreamFormat().summary, "Unknown format")
    }

    func testDolbyAtmosIsADistinctPremiumCodec() {
        let atmos = StreamFormat(codec: "eac3-joc")
        XCTAssertTrue(atmos.isDolbyAtmos)
        XCTAssertEqual(atmos.isLossless, false)
        XCTAssertEqual(atmos.summary, "Dolby Atmos")
        XCTAssertTrue(SourceResolver.worthSwapping(atmos, playing: StreamFormat(codec: "aac", kbps: 332)))
    }

    /// Refusing for taste (the setting) and for hardware (no decoder) leave the resolver in the
    /// same state; nothing else is affected either way.
    func testAnAtmosRenditionIsRefusedWhenItIsNotAllowedToPlay() {
        let atmos = StreamFormat(codec: "eac3-joc")
        XCTAssertTrue(ModuleSource.unplayable(atmos, atmosAllowed: false))
        XCTAssertFalse(ModuleSource.unplayable(atmos, atmosAllowed: true))
        XCTAssertFalse(
            ModuleSource.unplayable(
                StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16), atmosAllowed: false))
        XCTAssertFalse(ModuleSource.unplayable(StreamFormat(), atmosAllowed: false))
    }

    // MARK: Row order

    func song(
        _ title: String, _ artist: String, _ duration: String? = nil, quality: SourceQuality? = nil, id: String = "x"
    ) -> Song {
        Song(videoId: id, title: title, artist: artist, durationText: duration, sourceQuality: quality)
    }

    /// A declared tier is a reason to prefer one copy over another, not to play a different
    /// recording: the DJ edit claims lossless, and only its runtime gives it away.
    func testRefusesToLetALosslessLabelOutrankTheRightRuntime() {
        let target = TrackMatcher.Target("Sakhiyaan", "Maninder Buttar", durationSec: 180)
        var djEdit = song("Sakhiyaan", "Maninder Buttar", "3:05", quality: .lossless)
        djEdit.albumName = "Punjabi Dj Holi songs"
        var albumCut = song("Sakhiyaan", "Maninder Buttar", "3:00")
        albumCut.albumName = "Sakhiyaan"
        XCTAssertTrue(TrackMatcher.matches(djEdit, title: target.title, artist: target.artist))
        XCTAssertEqual(TrackMatcher.best([djEdit, albumCut], target), albumCut)
        XCTAssertEqual(
            SourceResolver.preferred([djEdit, albumCut], target: target, wantsLossless: true, atmosWanted: false),
            [albumCut])
    }

    func testPrefersTheLosslessCopyWhenNothingSeparatesTheRecordings() {
        let target = TrackMatcher.Target("Sakhiyaan", "Maninder Buttar", durationSec: 180)
        let plain = song("Sakhiyaan", "Maninder Buttar", "3:00", id: "plain")
        let lossless = song("Sakhiyaan", "Maninder Buttar", "3:00", quality: .lossless, id: "lossless")
        XCTAssertEqual(
            SourceResolver.preferred([plain, lossless], target: target, wantsLossless: true, atmosWanted: false),
            [lossless, plain])
    }

    /// Tidal publishes the immersive mix as its own row filed under LOW. Scored on that label it
    /// sorts last and is never asked for; picking the row is the only way to hear it.
    func testPrefersTheImmersiveRowOverALosslessOneWhenAtmosIsWanted() throws {
        guard let immersive = SourceQuality.immersive else {
            throw XCTSkip("needs Core's SourceQuality.dolby (requested change)")
        }
        let target = TrackMatcher.Target("Gehra Hua", "Shashwat Sachdev", durationSec: 362)
        let stereo = song("Gehra Hua", "Shashwat Sachdev", "6:02", quality: .lossless, id: "stereo")
        let atmos = song("Gehra Hua", "Shashwat Sachdev", "6:02", quality: immersive, id: "atmos")
        XCTAssertEqual(
            SourceResolver.preferred([stereo, atmos], target: target, wantsLossless: true, atmosWanted: true),
            [atmos, stereo])
    }

    func testIgnoresTheImmersiveRowWhenAtmosIsNotWanted() throws {
        guard let immersive = SourceQuality.immersive else {
            throw XCTSkip("needs Core's SourceQuality.dolby (requested change)")
        }
        let target = TrackMatcher.Target("Gehra Hua", "Shashwat Sachdev", durationSec: 362)
        let stereo = song("Gehra Hua", "Shashwat Sachdev", "6:02", quality: .lossless, id: "stereo")
        let atmos = song("Gehra Hua", "Shashwat Sachdev", "6:02", quality: immersive, id: "atmos")
        XCTAssertEqual(
            SourceResolver.preferred([stereo, atmos], target: target, wantsLossless: true, atmosWanted: false),
            [stereo, atmos])
    }

    // MARK: Whether an upgrade is worth the seam

    func testAlwaysSwapsToLossless() {
        XCTAssertTrue(
            SourceResolver.worthSwapping(StreamFormat(codec: "flac"), playing: StreamFormat(codec: "opus", kbps: 160)))
        XCTAssertTrue(
            SourceResolver.worthSwapping(StreamFormat(codec: "flac"), playing: StreamFormat(codec: "aac", kbps: 320)))
    }

    /// The Shaayraana case: a 320 kbps AAC sat unused because the only question asked was "is this
    /// lossless".
    func testSwapsToALossyStreamThatIsClearlyBetterThanWhatIsPlaying() {
        XCTAssertTrue(
            SourceResolver.worthSwapping(
                StreamFormat(codec: "aac", kbps: 320), playing: StreamFormat(codec: "opus", kbps: 160)))
    }

    func testRefusesALossySwapThatGainsLittle() {
        XCTAssertFalse(
            SourceResolver.worthSwapping(
                StreamFormat(codec: "mp3", kbps: 192), playing: StreamFormat(codec: "aac", kbps: 128)))
        XCTAssertFalse(
            SourceResolver.worthSwapping(
                StreamFormat(codec: "mp3", kbps: 128), playing: StreamFormat(codec: "opus", kbps: 160)))
    }

    func testRefusesALossySwapItCannotMeasure() {
        let playing = StreamFormat(codec: "opus", kbps: 160)
        XCTAssertFalse(SourceResolver.worthSwapping(StreamFormat(codec: "aac"), playing: playing))
        XCTAssertFalse(SourceResolver.worthSwapping(StreamFormat(codec: "aac", kbps: 320), playing: nil))
        XCTAssertFalse(
            SourceResolver.worthSwapping(StreamFormat(codec: "aac", kbps: 320), playing: StreamFormat(codec: "opus")))
    }

    func testNeverSwapsAwayFromAnImmersiveMixThatIsAlreadyPlaying() {
        XCTAssertFalse(
            SourceResolver.worthSwapping(
                StreamFormat(codec: "flac", bitDepth: 24), playing: StreamFormat(codec: "eac3-joc")))
        XCTAssertTrue(
            SourceResolver.worthSwapping(
                StreamFormat(codec: "eac3-joc"), playing: StreamFormat(codec: "flac", bitDepth: 24)))
    }

    // MARK: Ranking two copies of the same recording

    func testRanksAHigherBitrateLossyStreamAboveALowerOne() {
        XCTAssertTrue(
            SourceResolver.isBetter(StreamFormat(codec: "mp4", kbps: 320), than: StreamFormat(codec: "mp3", kbps: 128)))
        XCTAssertFalse(
            SourceResolver.isBetter(StreamFormat(codec: "mp3", kbps: 128), than: StreamFormat(codec: "mp4", kbps: 320)))
    }

    func testRanksLosslessAboveAnyLossyBitrate() {
        XCTAssertTrue(SourceResolver.isBetter(StreamFormat(codec: "flac"), than: StreamFormat(codec: "mp4", kbps: 320)))
        XCTAssertFalse(
            SourceResolver.isBetter(StreamFormat(codec: "mp4", kbps: 320), than: StreamFormat(codec: "flac")))
    }

    /// Immersive outranks bit-exact; with the lossless test first the Atmos rule was unreachable.
    func testRanksAnImmersiveMixAboveALosslessCopy() {
        let atmos = StreamFormat(codec: "eac3-joc", sampleRateHz: 48_000)
        let flac = StreamFormat(codec: "flac", sampleRateHz: 96_000, bitDepth: 24)
        XCTAssertTrue(SourceResolver.isBetter(atmos, than: flac))
        XCTAssertFalse(SourceResolver.isBetter(flac, than: atmos))
    }

    func testAnythingBeatsNoStreamAtAll() {
        XCTAssertTrue(SourceResolver.isBetter(StreamFormat(codec: "mp3", kbps: 128), than: nil))
    }

    func testAnEqualStreamDoesNotDisplaceTheOneAlreadyHeld() {
        XCTAssertFalse(
            SourceResolver.isBetter(StreamFormat(codec: "mp4", kbps: 320), than: StreamFormat(codec: "aac", kbps: 320)))
        XCTAssertFalse(SourceResolver.isBetter(StreamFormat(codec: "flac"), than: StreamFormat(codec: "alac")))
    }

    func testAnUndescribedLossyStreamDoesNotOutrankAStatedOne() {
        XCTAssertFalse(SourceResolver.isBetter(StreamFormat(codec: "aac"), than: StreamFormat(codec: "mp4", kbps: 320)))
        XCTAssertTrue(SourceResolver.isBetter(StreamFormat(codec: "mp4", kbps: 320), than: StreamFormat(codec: "aac")))
    }
}
