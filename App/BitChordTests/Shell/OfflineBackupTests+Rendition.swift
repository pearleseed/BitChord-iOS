import AudioCache
import BitChordCore
import Playback
import XCTest

@testable import BitChord

extension OfflineBackupTests {

    // MARK: Which whole copy plays

    func rendition(_ key: AudioCacheKey, whole: Bool = true, bytes: Int64 = 1_000) -> AudioCacheRendition {
        AudioCacheRendition(key: key, contentLength: bytes, cachedPrefix: whole ? bytes : bytes / 2)
    }

    func testAnUpgradesCopyOnDiskIsPlayedInsteadOfUpgradingAgain() {
        let known = [
            rendition(.youtube(videoId: "v")), rendition(AudioCacheKey(trackID: "v", rendition: "hifi"), bytes: 9_000)
        ]
        XCTAssertEqual(
            PlaybackSourceFactory.cachedCopy(
                among: known, videoId: "v", pinned: false, wantsLossless: true, atmosAllowed: true, offline: false),
            AudioCacheKey(trackID: "v", rendition: "hifi"))
        XCTAssertEqual(
            PlaybackSourceFactory.cachedCopy(
                among: known, videoId: "v", pinned: true, wantsLossless: true, atmosAllowed: true, offline: false),
            .youtube(videoId: "v"), "pinned to the original: YouTube's own")
        XCTAssertEqual(
            PlaybackSourceFactory.cachedCopy(
                among: known, videoId: "v", pinned: false, wantsLossless: false, atmosAllowed: true, offline: false),
            .youtube(videoId: "v"), "lossless not asked for: YouTube's own")
    }

    func testAHalfCachedUpgradeIsNotPlayedFromDisk() {
        let known = [rendition(AudioCacheKey(trackID: "v", rendition: "hifi"), whole: false)]
        XCTAssertNil(
            PlaybackSourceFactory.cachedCopy(
                among: known, videoId: "v", pinned: false, wantsLossless: true, atmosAllowed: true, offline: true))
    }

    func testWithNoConnectionAPinnedRowNeverBorrowsASubstitute() {
        let substitute = AudioCacheKey.substitute(videoId: "v", atmosAllowed: true)
        let known = [
            rendition(AudioCacheKey(trackID: "v", rendition: "original"), bytes: 500),
            rendition(substitute, bytes: 9_000)
        ]
        XCTAssertEqual(
            PlaybackSourceFactory.cachedCopy(
                among: known, videoId: "v", pinned: true, wantsLossless: true, atmosAllowed: true, offline: true),
            AudioCacheKey(trackID: "v", rendition: "original"),
            "the smaller copy, not the substitute it was pinned away from")
        XCTAssertNil(
            PlaybackSourceFactory.cachedCopy(
                among: [rendition(substitute)], videoId: "v", pinned: true, wantsLossless: true,
                atmosAllowed: true, offline: true))
        // Unsorted input: the largest is picked by size, not by position.
        let unsorted = [
            rendition(AudioCacheKey(trackID: "v", rendition: "big"), bytes: 9_000),
            rendition(AudioCacheKey(trackID: "v", rendition: "small"), bytes: 500)
        ]
        XCTAssertEqual(
            PlaybackSourceFactory.cachedCopy(
                among: unsorted, videoId: "v", pinned: false, wantsLossless: false, atmosAllowed: true, offline: true),
            AudioCacheKey(trackID: "v", rendition: "big"))
    }

    func testWithNoConnectionAnyWholeCopyPlays() {
        // Online this row would resolve (the request doesn't pick an upgrade's copy); offline it can't.
        let known = [rendition(AudioCacheKey(trackID: "v", rendition: "hifi"), bytes: 9_000)]
        XCTAssertNil(
            PlaybackSourceFactory.cachedCopy(
                among: known, videoId: "v", pinned: false, wantsLossless: false, atmosAllowed: true, offline: false))
        XCTAssertEqual(
            PlaybackSourceFactory.cachedCopy(
                among: known, videoId: "v", pinned: false, wantsLossless: false, atmosAllowed: true, offline: true),
            AudioCacheKey(trackID: "v", rendition: "hifi"))
    }

    /// An upgrade's copy is a ranked source's, like a substitute: a row pinned to YouTube's own
    /// ("Revert to original") doesn't play it with no connection either, but YouTube's smaller one.
    func testWithNoConnectionAPinnedRowNeverPlaysAnUpgradesCopy() {
        let original = AudioCacheKey(trackID: "v", rendition: "original")
        for tag in ["hifi", "hifi-2"] {
            let known = [
                rendition(original, bytes: 500), rendition(AudioCacheKey(trackID: "v", rendition: tag), bytes: 9_000)
            ]
            XCTAssertEqual(
                PlaybackSourceFactory.cachedCopy(
                    among: known, videoId: "v", pinned: true, wantsLossless: true, atmosAllowed: true, offline: true),
                original, tag)
            XCTAssertNil(
                PlaybackSourceFactory.cachedCopy(
                    among: [rendition(AudioCacheKey(trackID: "v", rendition: tag))], videoId: "v", pinned: true,
                    wantsLossless: true, atmosAllowed: true, offline: true), tag)
        }
    }

    /// An upgrade's entry doesn't record its format, so with Atmos off (the switch, or a device that
    /// can't decode it) it never plays off the disk: it may be the add-on's Atmos mix. Nor does the
    /// substitute fetched while Atmos was on.
    func testWithAtmosOffAnUpgradesCopyIsNotPlayedFromDisk() {
        for tag in ["hifi", "hifi-2"] {
            let upgrade = rendition(AudioCacheKey(trackID: "v", rendition: tag), bytes: 9_000)
            XCTAssertEqual(
                PlaybackSourceFactory.cachedCopy(
                    among: [rendition(.youtube(videoId: "v")), upgrade], videoId: "v", pinned: false,
                    wantsLossless: true, atmosAllowed: false, offline: false),
                .youtube(videoId: "v"), "\(tag): YouTube's own instead")
            XCTAssertNil(
                PlaybackSourceFactory.cachedCopy(
                    among: [upgrade], videoId: "v", pinned: false, wantsLossless: true, atmosAllowed: false,
                    offline: false),
                "\(tag): online, the row resolves under the switch")
            XCTAssertNil(
                PlaybackSourceFactory.cachedCopy(
                    among: [upgrade], videoId: "v", pinned: false, wantsLossless: true, atmosAllowed: false,
                    offline: true),
                "\(tag): offline too")
        }
        // The substitute's entry is split by the switch: the copy fetched with Atmos on doesn't play
        // even offline, the Atmos-free one does.
        let free = AudioCacheKey.substitute(videoId: "v", atmosAllowed: false)
        let fetchedWithAtmos = rendition(.substitute(videoId: "v", atmosAllowed: true), bytes: 9_000)
        XCTAssertNil(
            PlaybackSourceFactory.cachedCopy(
                among: [fetchedWithAtmos], videoId: "v", pinned: false, wantsLossless: false, atmosAllowed: false,
                offline: true))
        XCTAssertEqual(
            PlaybackSourceFactory.cachedCopy(
                among: [fetchedWithAtmos, rendition(free)], videoId: "v", pinned: false, wantsLossless: true,
                atmosAllowed: false, offline: true),
            free)
    }
}
