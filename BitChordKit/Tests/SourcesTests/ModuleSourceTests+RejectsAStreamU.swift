import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

extension ModuleSourceTests {

    // MARK: Stream URLs a module should not be trusted with (Android SourcesTest)

    func testRejectsAStreamURLCarryingASecondCopyOfItsOwnOrigin() {
        let blob = "eyJhbGciOiJIUzI1NiJ9"
        XCTAssertTrue(
            ModuleSource.malformed(
                """
                https://sp-ad-fa.audio.tidal.com/mediatracks/\(blob)/https://sp-ad-fa.audio.tidal.com/\
                mediatracks/\(blob)/0.mp4?token=1756000000~c2ln
                """
            ))
        XCTAssertFalse(
            ModuleSource.malformed("https://sp-ad-fa.audio.tidal.com/mediatracks/\(blob)/0.mp4?token=1756000000~c2ln"))
    }

    func testAcceptsAURLThatPassesAnotherURLAlongToAProxy() {
        XCTAssertFalse(ModuleSource.malformed("https://cdn.example.com/get?url=https://real.host/f.flac"))
        XCTAssertFalse(ModuleSource.malformed("https://cdn.example.com/https://real.host/f.flac"))
    }

    func testRejectsAStreamURLThePlayersOwnParserWouldRefuse() {
        for url in [
            "/mediatracks/blob/0.mp4", "sp-ad-fa.audio.tidal.com/mediatracks/blob/0.mp4",
            "bitchord://watch?v=rpemDBaFK0c", "", "undefined", "null", "https://cdn.example.com/a b.flac"
        ] {
            XCTAssertTrue(ModuleSource.malformed(url), url)
        }
    }

    func testRefusesToLetAModulePointThePlayerAtAnythingButHTTP() {
        XCTAssertTrue(ModuleSource.malformed("file:///var/mobile/Containers/Data/x.flac"))
        XCTAssertTrue(ModuleSource.malformed("content://media/external/audio/media/42"))
        XCTAssertTrue(ModuleSource.malformed("ftp://cdn.example.com/f.mp3"))
    }

    func testAcceptsAnOriginWithNoPathOfItsOwn() {
        XCTAssertFalse(ModuleSource.malformed("https://sp-ad-fa.audio.tidal.com"))
    }

    // MARK: Quality tiers

    func testReadsATierOutOfWhateverAModuleCallsIt() {
        XCTAssertEqual(ModuleSource.qualityTier("LOSSLESS"), "LOSSLESS")
        XCTAssertEqual(ModuleSource.qualityTier("FLAC 16-bit / 44.1kHz"), "LOSSLESS")
        XCTAssertEqual(ModuleSource.qualityTier("hires-96"), "LOSSLESS")
        XCTAssertEqual(ModuleSource.qualityTier("HIGH"), "HIGH")
        XCTAssertEqual(ModuleSource.qualityTier("320kbps"), "HIGH")
        XCTAssertEqual(ModuleSource.qualityTier("128kbps"), "LOW")
        XCTAssertEqual(ModuleSource.qualityTier("LOW"), "LOW")
        XCTAssertNil(ModuleSource.qualityTier(""))
        XCTAssertNil(ModuleSource.qualityTier("Deadbeat"))
    }

    func testDoesNotMistakeABitDepthForABitrateTier() {
        XCTAssertEqual(ModuleSource.qualityTier("24-bit / 192 kHz"), "LOSSLESS")
        XCTAssertEqual(ModuleSource.qualityTier("FLAC 128"), "LOSSLESS")
    }

    func testOrdersTiersWorstToBest() {
        XCTAssertEqual(ModuleSource.tiers, ["LOW", "HIGH", "LOSSLESS"])
    }

    func testTheTierAskedForFollowsTheRequest() {
        XCTAssertEqual(ModuleSource.tierName(.lossless), "LOSSLESS")
        XCTAssertEqual(ModuleSource.tierName(.best), "HIGH")
        XCTAssertEqual(ModuleSource.tierName(.capped(kbps: 64)), "LOW")
        XCTAssertEqual(ModuleSource.tierName(.capped(kbps: 256)), "HIGH")
    }

    /// An Atmos-only answer (the Tidal module asks for MAX whatever it's told) is refused on a device
    /// or setting that won't play it, so another source can be heard.
    func testAnAtmosAnswerIsRefusedWhenAtmosIsNotWanted() async throws {
        stub.register(
            url: URL(string: "https://modules.example.com/echo.js")!,
            response: .text(
                """
                module.exports = {
                  searchTracks: async function () { return { tracks: [] }; },
                  getTrackStreamUrl: async function (id) { return { streamUrl: "https://cdn.example.com/" + id +\
                 ".m3u8", track: { audioQuality: "DOLBY_ATMOS EAC3_JOC" } }; }
                };
                """))
        let refused = try await source(atmos: false).stream(trackId: "echo::x", tier: .lossless)
        XCTAssertNil(refused)
        let played = try await source(atmos: true).stream(trackId: "echo::x", tier: .lossless)
        XCTAssertEqual(played?.format.codec, "eac3-joc")
        XCTAssertEqual(played?.isHLS, true)
    }
}
