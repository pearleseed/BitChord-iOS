import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

extension AddonSourceTests {

    // MARK: Against what a real addon actually sends

    /// A Hi-Res FLAC over DASH whose only statement that it is a manifest is `format: "dash"` — no
    /// `manifest`, no codec, no `.mpd`. On iOS the MPD is fetched and becomes a local HLS playlist.
    func testARealTidalHiResAnswerIsConvertedFromDashToHLS() async throws {
        let url = "https://im-fa.manifest.tidal.com/1/manifests/Egk0MTc1OTQ2NzEYAigBMAJY3onUY2CHaGoIUExBWUJBQ0s"
        server.route("/manifest.json", manifest())
        server.route(
            "/stream/t1",
            .json(
                """
                {"url":"\(url)","format":"dash","quality":"Tidal · Hi-Res FLAC (DASH)",
                 "streamQuality":"[Tidal] HI_RES_LOSSLESS","provider":"Tidal","expiresAt":1788633325}
                """))
        server.route(
            "im-fa.manifest.tidal.com/1/manifests/Egk0MTc1OTQ2NzEYAigBMAJY3onUY2CHaGoIUExBWUJBQ0s",
            .data(try FixtureLoader(bundle: .module).data("dash_tidal_hires_timeline.mpd")))
        let stream = try await unwrapAsync(await source().stream(trackId: "t1", tier: .lossless))
        XCTAssertEqual(stream.format.codec, "flac")
        XCTAssertEqual(stream.format.isLossless, true)
        XCTAssertEqual(stream.format.sampleRateHz, 96_000)
        XCTAssertEqual(stream.mimeType, "application/x-mpegURL")
        XCTAssertTrue(SourcePlaylistLoader.handles(stream.url))
        let playlist = try XCTUnwrap(SourceManifestFiles(directory: manifestDirectory).playlistText(for: stream.url))
        XCTAssertEqual(playlist.components(separatedBy: "#EXTINF:").count - 1, 54)
    }

    /// `format: "mp4"` is a container in the field the Tidal answer used for a transport; it must not
    /// be opened as a manifest, and its codec must not come back unknown.
    func testAContainerInTheFormatFieldIsNotMistakenForATransport() async throws {
        let url = "https://aac.saavncdn.com/601/b81082b74fa06e4596b5b111b0115d1a_320.mp4"
        server.route("/manifest.json", manifest())
        server.route(
            "/stream/t1", .json(#"{"url":"\#(url)","format":"mp4","quality":"320kbps","provider":"JioSaavn"}"#))
        let stream = try await unwrapAsync(await source().stream(trackId: "t1", tier: .best))
        XCTAssertEqual(stream.url.absoluteString, url)
        XCTAssertFalse(stream.isHLS)
        XCTAssertEqual(stream.format.kbps, 320)
        XCTAssertEqual(stream.format.codec, "mp4")
        XCTAssertEqual(stream.format.isLossless, false)
    }

    func testA200CarryingAnErrorAndNoURLIsAMiss() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"error":"Deezer ARL required — set it in the setup page"}"#))
        let stream = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertNil(stream)
    }

    func testAGatewayErrorOnAnUnknownIdIsAMissRatherThanACrash() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/nope", .status(502))
        let stream = try await source().stream(trackId: "nope", tier: .lossless)
        XCTAssertNil(stream)
    }

    func testRealSearchRowsSurviveTheirProviderPrefixedIds() async throws {
        server.route("/manifest.json", manifest())
        server.route(
            "/search",
            .json(
                """
                {"tracks":[{"id":"tidal:417594671","sourceId":"417594671","title":"Daylight","artist":"David\
                 Kushner","album":"Daylight",
                  "albumId":"417594670","albumArtworkURL":"https://resources.tidal.com/images/x/1080x1080.jpg",\
                "trackNumber":1,"duration":212,
                  "format":"flac","isrc":"QZXDB2300005","audioQuality":"LOSSLESS","provider":"Tidal",\
                "audioModes":["STEREO"]}],
                 "albums":[],"artists":[],"playlists":[]}
                """))
        let songs = try await source().search("daylight", limit: 5)
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs[0].sourceQuality, .lossless)
        XCTAssertEqual(songs[0].durationText, "3:32")
        XCTAssertTrue(songs[0].videoId.hasSuffix("::tidal:417594671"))
        XCTAssertEqual(songs[0].thumbnailUrl, "https://resources.tidal.com/images/x/1080x1080.jpg")
    }

    func testBitDepthAndSampleRateAreReadOutOfAFreeTextQualityLabel() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a","quality":"FLAC 24-bit / 96 kHz"}"#))
        let format = try await unwrapAsync(await source().stream(trackId: "t1", tier: .lossless)).format
        XCTAssertEqual(format.bitDepth, 24)
        XCTAssertEqual(format.sampleRateHz, 96_000)
        XCTAssertEqual(format.codec, "flac")
    }

    // MARK: Registry flows

    /// The Sources screen's Test/Save: identify, refuse a duplicate, probe, store.
    @MainActor
    func testCheckIdentifiesProbesAndSavesAnAddon() async throws {
        server.route("/manifest.json", manifest())
        let registry = SourceRegistry(store: nil, environment: environment())
        let tested = await registry.check(FakeAddonServer.base + "/manifest.json", save: false)
        XCTAssertTrue(tested.isGood)
        XCTAssertEqual(tested.message, "Connected · Addon · Test Addon v2.1.0")
        XCTAssertFalse(registry.configs.contains { $0.kind == .addon })

        let saved = await registry.check(FakeAddonServer.base, save: true)
        XCTAssertTrue(saved.saved)
        XCTAssertEqual(registry.configs.first { $0.kind == .addon }?.label, "Test Addon")

        let again = await registry.check(FakeAddonServer.base + "/", save: true)
        XCTAssertFalse(again.isGood)
        XCTAssertEqual(again.message, "Test Addon is already added")
        XCTAssertEqual(registry.configs.filter { $0.kind == .addon }.count, 1)
    }
}

/// `XCTUnwrap` for an optional produced by an `await`.
func unwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
