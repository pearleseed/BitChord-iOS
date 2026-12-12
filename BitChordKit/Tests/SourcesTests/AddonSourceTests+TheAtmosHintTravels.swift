import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

extension AddonSourceTests {

    // MARK: Immersive audio

    /// Exactly `auto`: `1`/`true` select strict mode, which would turn every ordinary track into a miss.
    func testTheAtmosHintTravelsOnSearchAndStreamWhenTheDeviceAndTheUserBothWantIt() async throws {
        server.route("/manifest.json", manifest())
        server.route("/search", .json(#"{"tracks":[]}"#))
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.flac","codec":"flac"}"#))
        let source = source()
        _ = try await source.search("x", limit: 5)
        _ = try await source.stream(trackId: "t1", tier: .lossless)
        XCTAssertEqual(server.query("atmos", of: "/search"), "auto")
        XCTAssertEqual(server.query("atmos", of: "/stream/t1"), "auto")
    }

    /// The derived parameters are reused for a second, but the hint follows the setting at once.
    func testTheAtmosHintFollowsTheSettingWithinTheSecondTheOtherParametersAreReused() async throws {
        server.route("/manifest.json", manifest())
        server.route("/search", .json(#"{"tracks":[]}"#))
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.flac","codec":"flac"}"#))
        let source = source()
        _ = try await source.search("x", limit: 5)
        atmosSetting.value = false
        _ = try await source.stream(trackId: "t1", tier: .lossless)
        XCTAssertEqual(server.query("atmos", of: "/search"), "auto")
        XCTAssertNil(server.query("atmos", of: "/stream/t1"))
    }

    func testNoAtmosHintIsSentWhenTheSettingIsOff() async throws {
        atmosSetting.value = false
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.flac","codec":"flac"}"#))
        _ = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertNil(server.query("atmos", of: "/stream/t1"))
    }

    func testNoAtmosHintIsSentWhenTheDeviceCannotDecodeIt() async throws {
        codecs.force(false)
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.flac","codec":"flac"}"#))
        _ = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertNil(server.query("atmos", of: "/stream/t1"))
    }

    func testADeclaredAtmosDefaultIsNotOverriddenByTheHint() async throws {
        server.route(
            "/manifest.json",
            .json(
                """
                {"id":"a","name":"A","resources":["search","stream","settings"],
                 "settings":[{"key":"atmos","type":"select","default":"only","options":[{"value":"only"},\
                {"value":"auto"},{"value":"off"}]}]}
                """))
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.flac","codec":"flac"}"#))
        _ = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertEqual(server.query("atmos", of: "/stream/t1"), "only")
    }

    /// A server answering `?atmos=auto` the way the spec describes: the immersive mix when asked,
    /// the stereo ladder otherwise. The Atmos answer is verbatim (underscore codec and all) and
    /// points at a DASH manifest, which iOS converts.
    private func routeAtmosAddon() throws {
        server.route("/manifest.json", manifest())
        let mpd = try FixtureLoader(bundle: .module).data("dash_atmos_and_flac.mpd")
        server.route("cdn.example.com/dash/tidal-atmos", .data(mpd, headers: ["Content-Type": "application/dash+xml"]))
        server.route("/stream/t1") { request in
            let atmos = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first {
                $0.name == "atmos"
            }?.value
            if atmos == "auto" {
                return .json(
                    """
                    {"url":"https://cdn.example.com/dash/tidal-atmos","format":"dash","quality":"Tidal · Dolby Atmos",
                     "streamQuality":"[Tidal] DOLBY_ATMOS","codec":"eac3_joc","container":"mp4",
                     "manifest":"dash","sampleRate":48000,"atmos":true,"encrypted":false}
                    """)
            }
            return .json(#"{"url":"https://cdn.example.com/a.flac","codec":"flac","container":"flac"}"#)
        }
    }

    func testAskingForAtmosGetsAnImmersiveAnswerThePlayerCanOpen() async throws {
        try routeAtmosAddon()
        let stream = try await unwrapAsync(await source().stream(trackId: "t1", tier: .lossless))
        XCTAssertEqual(stream.format.codec, "eac3-joc")
        XCTAssertTrue(stream.format.isDolbyAtmos)
        XCTAssertEqual(stream.format.summary, "Dolby Atmos")
        XCTAssertEqual(stream.format.isLossless, false)
        // DASH → an HLS playlist over the E-AC-3 representation, served by SourcePlaylistLoader.
        XCTAssertEqual(stream.url.scheme, "bitchord-hls")
        XCTAssertTrue(stream.isHLS)
        let playlist = try XCTUnwrap(SourceManifestFiles(directory: manifestDirectory).playlistText(for: stream.url))
        XCTAssertTrue(playlist.contains("https://cdn.example.com/tidal/527739156/eac3/init.mp4"), playlist)
        XCTAssertTrue(playlist.contains("eac3/seg-00000.m4s"), playlist)
    }

    func testWithoutTheHintTheSameAddonAnswersWithTheStereoLadder() async throws {
        atmosSetting.value = false
        try routeAtmosAddon()
        let stream = try await unwrapAsync(await source().stream(trackId: "t1", tier: .lossless))
        XCTAssertEqual(stream.format.codec, "flac")
        XCTAssertEqual(stream.format.isLossless, true)
        XCTAssertFalse(stream.format.isDolbyAtmos)
    }

    /// The two rows a real Tidal-backed addon returns for one song, verbatim: the immersive one is a
    /// different id filed under LOW.
    func testATidalImmersiveRowIsTaggedAsAtmosAndNotAsItsLowBitrateLabel() async throws {
        guard let immersive = SourceQuality.immersive else {
            throw XCTSkip("needs Core's SourceQuality.dolby (requested change)")
        }
        server.route("/manifest.json", manifest())
        server.route(
            "/search",
            .json(
                """
                {"tracks":[
                  {"id":"tidal:479222720","title":"Gehra Hua","artist":"Shashwat Sachdev","album":"Dhurandhar",\
                "duration":362,"format":"flac",
                   "audioQuality":"LOSSLESS","audioModes":["STEREO"],"provider":"Tidal"},
                  {"id":"tidal:527739156","title":"Gehra Hua (From \\"Dhurandhar\\")","artist":"Shashwat\
                 Sachdev","album":"Dhurandhar","duration":362,
                   "format":"dash","audioQuality":"LOW","audioModes":["DOLBY_ATMOS"],"atmos":true,"provider":"Tidal"}
                ]}
                """))
        let songs = try await source().search("gehra hua", limit: 10)
        XCTAssertEqual(songs.map(\.sourceQuality), [.lossless, immersive])
    }

    func testAnImmersiveRowIsRecognisedFromAudioModesWithNoAtmosFlag() async throws {
        guard let immersive = SourceQuality.immersive else {
            throw XCTSkip("needs Core's SourceQuality.dolby (requested change)")
        }
        server.route("/manifest.json", manifest())
        server.route(
            "/search",
            .json(
                #"""
                {"tracks":[{"id":"t1","title":"S","artist":"A","duration":200,"audioQuality":"LOW",\#
                "audioModes":["DOLBY_ATMOS"]}]}
                """#
            ))
        let songs = try await source().search("s", limit: 5)
        XCTAssertEqual(songs.first?.sourceQuality, immersive)
    }

    func testAStereoRowKeepsTheTierItsLabelStates() async throws {
        server.route("/manifest.json", manifest())
        server.route(
            "/search",
            .json(
                #"""
                {"tracks":[{"id":"t1","title":"S","artist":"A","duration":200,"audioQuality":"LOW",\#
                "audioModes":["STEREO"],"format":"mp3"}]}
                """#
            ))
        let songs = try await source().search("s", limit: 5)
        XCTAssertEqual(songs.first?.sourceQuality, .low)
    }

    /// An id is a path segment, not string concatenation.
    func testATrackIdContainingASlashStaysOnePathSegment() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/a%2Fb%3Fc", .json(#"{"url":"https://cdn.test/a.flac"}"#))
        let stream = try await source().stream(trackId: "a/b?c", tier: .lossless)
        XCTAssertNotNil(stream, "the id was not encoded into a single segment")
    }
}

extension AddonSourceTests {

    // MARK: Stream

    func testTheRoutingFieldsBecomeTheFormatThePlayerIsToldAbout() async throws {
        server.route("/manifest.json", manifest())
        server.route(
            "/stream/t1",
            .json(
                """
                {"url":"https://cdn.example.com/a.flac","format":"flac","quality":"lossless","codec":"flac",\
                "container":"flac",
                 "manifest":"none","encrypted":false,"sampleRate":96000,"bitDepth":24}
                """))
        let stream = try await unwrapAsync(await source().stream(trackId: "t1", tier: .lossless))
        XCTAssertEqual(stream.url.absoluteString, "https://cdn.example.com/a.flac")
        XCTAssertEqual(stream.origin, .addon)
        XCTAssertEqual(stream.format.codec, "flac")
        XCTAssertEqual(stream.format.sampleRateHz, 96_000)
        XCTAssertEqual(stream.format.bitDepth, 24)
        XCTAssertEqual(stream.format.isLossless, true)
        XCTAssertFalse(stream.isHLS)
    }

    /// An HLS playlist served from a path with no extension, reporting `format: "flac"`: declared,
    /// so AVPlayer opens it as HLS rather than sniffing a FLAC file.
    func testAnExtensionlessHLSPlaylistIsDeclaredToThePlayerRatherThanSniffed() async throws {
        server.route("/manifest.json", manifest())
        server.route(
            "/stream/t1",
            .json(#"{"url":"https://cdn.example.com/dash/t1","format":"flac","codec":"flac","manifest":"hls"}"#))
        let stream = try await unwrapAsync(await source().stream(trackId: "t1", tier: .lossless))
        XCTAssertEqual(stream.url.absoluteString, "https://cdn.example.com/dash/t1")
        XCTAssertEqual(stream.mimeType, "application/x-mpegURL")
        XCTAssertTrue(stream.isHLS)
    }

    /// A declared DASH transport whose representation is one file plays that file progressively.
    func testADeclaredDashTransportWithASingleFileIsPlayedProgressively() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t2", .json(#"{"url":"https://cdn.example.com/play/t2","manifest":"dash"}"#))
        server.route("cdn.example.com/play/t2", .data(try FixtureLoader(bundle: .module).data("dash_segment_base.mpd")))
        let stream = try await unwrapAsync(await source().stream(trackId: "t2", tier: .lossless))
        XCTAssertEqual(
            stream.url.absoluteString, "https://files.example.com/hi.mp4", "the highest-bandwidth audio representation")
        XCTAssertEqual(stream.mimeType, "audio/mp4")
        XCTAssertEqual(stream.format.codec, "flac")
        XCTAssertEqual(stream.format.sampleRateHz, 96_000)
    }

    /// A DASH manifest that can't be read is a miss for this source, so another can be heard.
    func testAnUnreadableDashManifestIsAMiss() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t3", .json(#"{"url":"https://cdn.example.com/play/t3","manifest":"dash"}"#))
        server.route("cdn.example.com/play/t3", .text("<html>expired</html>"))
        let stream = try await source().stream(trackId: "t3", tier: .lossless)
        XCTAssertNil(stream)
    }

    func testAnEncryptedRenditionIsRefused() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.mpd","encrypted":"widevine","manifest":"dash"}"#))
        let stream = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertNil(stream)
    }

    func testEncryptedFalseIsNotTreatedAsEncrypted() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.flac","encrypted":false}"#))
        let stream = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertNotNil(stream)
    }

    func testAMalformedStreamURLIsRefusedBeforeThePlayerSeesIt() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"/relative/path.flac"}"#))
        let stream = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertNil(stream)
    }

    func testAStream404IsAMissNotACrash() async throws {
        server.route("/manifest.json", manifest())
        let stream = try await source().stream(trackId: "nope", tier: .lossless)
        XCTAssertNil(stream)
    }

    /// An addon serving permanent direct links may treat `/stream` as optional.
    func testTheSearchRowsOwnURLIsUsedWhenTheStreamEndpointHasNothing() async throws {
        server.route("/manifest.json", manifest())
        server.route(
            "/search",
            .json(
                #"""
                {"tracks":[{"id":"t1","title":"S","artist":"A","duration":180,"streamURL":"https://\#
                cdn.example.com/direct.mp3","format":"mp3"}]}
                """#
            ))
        let source = source()
        _ = try await source.search("s", limit: 5)
        let stream = try await unwrapAsync(await source.stream(trackId: "t1", tier: .best))
        XCTAssertEqual(stream.url.absoluteString, "https://cdn.example.com/direct.mp3")
        XCTAssertEqual(stream.format.codec, "mp3")
        XCTAssertEqual(stream.durationSeconds, 180)
    }

    func testWithNoRowRememberedAndNoStreamAnswerThereIsNothingToPlay() async throws {
        server.route("/manifest.json", manifest())
        let stream = try await source().stream(trackId: "unknown", tier: .best)
        XCTAssertNil(stream)
    }

    func testASearchedRowsDurationReachesTheStreamItProduces() async throws {
        server.route("/manifest.json", manifest())
        server.route("/search", .json(#"{"tracks":[{"id":"t1","title":"S","artist":"A","duration":242}]}"#))
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.flac","codec":"flac"}"#))
        let source = source()
        _ = try await source.search("s", limit: 5)
        let stream = try await source.stream(trackId: "t1", tier: .lossless)
        XCTAssertEqual(stream?.durationSeconds, 242)
    }

    // MARK: Rate limiting

    /// A 429 must not read as "this addon doesn't have the track".
    func testARateLimitedRequestIsWaitedOutAndRetried() async throws {
        server.route("/manifest.json", manifest())
        let answers = LockedBox<[URLProtocolStub.Response]>([
            .init(statusCode: 429, headers: ["Retry-After": "0"]),
            .json(#"{"url":"https://cdn.test/a.flac","codec":"flac"}"#)
        ])
        server.route("/stream/t1") { _ in
            var queue = answers.value
            let next = queue.removeFirst()
            answers.value = queue
            return next
        }
        let stream = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertNotNil(stream, "a 429 should be retried, not reported as a miss")
        XCTAssertTrue(answers.value.isEmpty)
    }

    func testRetryAfterIsBelievedAndBackoffIsCapped() {
        XCTAssertEqual(AddonClient.retryAfter("2", attempt: 0), 2)
        XCTAssertEqual(AddonClient.retryAfter(nil, attempt: 0), 0.5)
        XCTAssertEqual(AddonClient.retryAfter(nil, attempt: 1), 1)
        XCTAssertEqual(AddonClient.retryAfter("600", attempt: 0), 8)
    }

    // MARK: Fallback quality inference

    func testABareAnswerStillYieldsWhatCanBeInferredFromTheURL() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"https://cdn.example.com/track.128.mp3"}"#))
        let format = try await unwrapAsync(await source().stream(trackId: "t1", tier: .best)).format
        XCTAssertEqual(format.codec, "mp3")
        XCTAssertEqual(format.isLossless, false)
    }

    func testABitrateInBitsPerSecondIsReadAsKbps() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.mp3","codec":"mp3","bitrate":320000}"#))
        let stream = try await source().stream(trackId: "t1", tier: .best)
        XCTAssertEqual(stream?.format.kbps, 320)
    }

    func testABitrateAlreadyInKbpsIsLeftAlone() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.flac","codec":"flac","bitrate":1411}"#))
        let stream = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertEqual(stream?.format.kbps, 1411)
    }

    func testAnAtmosRenditionIsRefusedOnADeviceThatCannotDecodeIt() async throws {
        codecs.force(false)
        server.route("/manifest.json", manifest())
        server.route(
            "/stream/t1", .json(#"{"url":"https://cdn.test/a.mp4","codec":"eac3_joc","quality":"Dolby Atmos"}"#))
        let stream = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertNil(stream)
    }

    func testAnAtmosRenditionPlaysOnADeviceThatCanDecodeIt() async throws {
        server.route("/manifest.json", manifest())
        server.route(
            "/stream/t1", .json(#"{"url":"https://cdn.test/a.mp4","codec":"eac3-joc","quality":"Dolby Atmos"}"#))
        let stream = try await unwrapAsync(await source().stream(trackId: "t1", tier: .lossless))
        XCTAssertTrue(stream.format.isDolbyAtmos)
    }
}
