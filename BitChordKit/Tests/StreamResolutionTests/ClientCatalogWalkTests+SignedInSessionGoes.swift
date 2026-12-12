import XCTest

@testable import StreamResolution

extension ClientCatalogWalkTests {

    /// Only web identities take the session; device clients are sent none.
    func testSignedInSessionGoesOnlyToWebIdentities() async throws {
        let youtube = FakeYouTube()
        youtube.answer("VISIONOS", status: "LOGIN_REQUIRED", reason: "Sign in to confirm your age")
        youtube.answer("ANDROID_VR", status: "LOGIN_REQUIRED", reason: "Sign in to confirm your age")
        let auth = FixedAuthProvider(
            session: StreamAuthSession(
                cookie: "SAPISID=secret; SID=x", authUser: "1", pageId: "PAGE", dataSyncId: "SYNC",
                visitorData: "CgSESSIONBOUND",
                webRemixClientVersion: "1.20260930.01.00"
            ))
        let stream = try found(
            await youtube.extractor(cipher: true, auth: auth).extract(
                videoId: video, selection: .playback(maxKbps: .max), skip: []))
        XCTAssertEqual(stream.profileId, "web_remix")
        for client in ["VISIONOS", "ANDROID_VR"] {
            let request = try XCTUnwrap(youtube.playerRequests(client).first)
            XCTAssertNil(request.header("Cookie"), client)
            XCTAssertNil(request.header("Authorization"), client)
        }
        let remix = try XCTUnwrap(youtube.playerRequests("WEB_REMIX").first)
        XCTAssertEqual(remix.header("Cookie"), "SAPISID=secret; SID=x")
        XCTAssertTrue(remix.header("Authorization")?.hasPrefix("SAPISIDHASH ") == true)
        XCTAssertEqual(remix.header("X-Goog-AuthUser"), "1")
        XCTAssertEqual(remix.header("X-Goog-PageId"), "PAGE")
        XCTAssertEqual(remix.header("X-Goog-Visitor-Id"), "CgSESSIONBOUND")
        XCTAssertEqual(remix.header("X-YouTube-Client-Version"), "1.20260930.01.00")
        let user = try XCTUnwrap((remix.jsonBody?["context"] as? [String: Any])?["user"] as? [String: Any])
        XCTAssertEqual(user["onBehalfOfUser"] as? String, "SYNC")
    }

    func testPoTokensAreAttachedToWebIdentitiesOnly() async throws {
        let youtube = FakeYouTube()
        youtube.answer("VISIONOS", status: "UNPLAYABLE", reason: "x")
        youtube.answer("ANDROID_VR", status: "UNPLAYABLE", reason: "x")
        let tokens = FakePoTokenProvider()
        let stream = try found(
            await youtube.extractor(cipher: true, poTokens: tokens).extract(
                videoId: video, selection: .playback(maxKbps: .max), skip: []))
        XCTAssertEqual(stream.url.streamQueryValue("pot"), "STREAMING_TOKEN")
        let body = try XCTUnwrap(youtube.playerRequests("WEB_REMIX").first?.jsonBody)
        XCTAssertEqual((body["serviceIntegrityDimensions"] as? [String: Any])?["poToken"] as? String, "PLAYER_TOKEN")
        XCTAssertEqual(tokens.requested.map(\.videoId), [video], "asked once, for WEB_REMIX only")
        XCTAssertNil(youtube.playerRequests("VISIONOS").first?.jsonBody?["serviceIntegrityDimensions"])
    }

    /// Walking on without a token beats blocking the play path on one.
    func testFailingPoTokenProviderDoesNotBlockTheWalk() async throws {
        let youtube = FakeYouTube()
        youtube.answer("VISIONOS", status: "UNPLAYABLE", reason: "x")
        youtube.answer("ANDROID_VR", status: "UNPLAYABLE", reason: "x")
        let tokens = FakePoTokenProvider(error: StreamPoTokenError.failed("boom"))
        let stream = try found(
            await youtube.extractor(cipher: true, poTokens: tokens).extract(
                videoId: video, selection: .playback(maxKbps: .max), skip: []))
        XCTAssertEqual(stream.profileId, "web_remix")
        XCTAssertNil(stream.url.streamQueryValue("pot"))
    }

    func testSkipSetIsHonoured() async throws {
        let youtube = FakeYouTube()
        let stream = try found(
            await youtube.extractor().extract(videoId: video, selection: .playback(maxKbps: .max), skip: ["visionos"]))
        XCTAssertEqual(stream.profileId, "android_vr")
        XCTAssertTrue(youtube.playerRequests("VISIONOS").isEmpty)
    }

    /// A refusal mid-play benches that client for that track, for ten minutes.
    func testRefusedURLExcludesItsClientForThatTrackOnly() async throws {
        let youtube = FakeYouTube()
        let clock = StreamTestClock()
        let extractor = youtube.extractor(clock: clock)
        let first = try found(await extractor.extract(videoId: video, selection: .playback(maxKbps: .max), skip: []))
        let refusedVideo = await extractor.onRefused(first.url)
        XCTAssertEqual(refusedVideo, video)
        let again = try found(await extractor.extract(videoId: video, selection: .playback(maxKbps: .max), skip: []))
        XCTAssertEqual(again.profileId, "android_vr")
        let other = try found(
            await extractor.extract(videoId: "kJQP7kiw5Fk", selection: .playback(maxKbps: .max), skip: []))
        XCTAssertEqual(other.profileId, "visionos", "other tracks are unaffected")
        clock.advance(10 * 60 + 1)
        let later = try found(await extractor.extract(videoId: video, selection: .playback(maxKbps: .max), skip: []))
        XCTAssertEqual(later.profileId, "visionos")
    }

    /// A full book gives up its oldest refusal, not every one of them: a track refused a moment ago
    /// keeps its client benched when the sixty-fifth arrives.
    func testAFullRefusalBookDropsItsOldestEntryOnly() async throws {
        let youtube = FakeYouTube()
        let clock = StreamTestClock()
        let extractor = youtube.extractor(clock: clock)
        let ids = (0...InnerTubeStreamExtractor.maxRemembered).map { "t" + String(format: "%010d", $0) }
        for id in ids {
            await extractor.exclude(videoId: id, profileId: "visionos")
            clock.advance(1)
        }
        let recent = try found(
            await extractor.extract(videoId: ids[ids.count - 2], selection: .playback(maxKbps: .max), skip: []))
        XCTAssertEqual(recent.profileId, "android_vr", "a recent refusal still stands")
        let oldest = try found(await extractor.extract(videoId: ids[0], selection: .playback(maxKbps: .max), skip: []))
        XCTAssertEqual(oldest.profileId, "visionos", "the oldest made room")
    }

    func testRefusalsOfURLsItDidNotMintAreNotItsBusiness() async {
        let extractor = FakeYouTube().extractor()
        let videoId = await extractor.onRefused(URL(string: "https://rr1.googlevideo.com/videoplayback?c=IOS")!)
        XCTAssertNil(videoId)
    }

    func testMintedURLsRememberTheirHeaders() async throws {
        let extractor = FakeYouTube().extractor()
        let stream = try found(await extractor.extract(videoId: video, selection: .playback(maxKbps: .max), skip: []))
        let headers = await extractor.headers(for: stream.url)
        XCTAssertEqual(headers, stream.headers)
        await extractor.onSessionChanged()
        let forgotten = await extractor.headers(for: stream.url)
        XCTAssertNil(forgotten)
    }

    /// Three refused URLs in a row on different tracks bench a client for ten minutes; one good
    /// URL clears the count.
    func testRepeatedProbeFailuresBenchAClient() async throws {
        let youtube = FakeYouTube()
        let clock = StreamTestClock()
        let extractor = youtube.extractor(clock: clock)
        for _ in 0..<2 { await extractor.noteProbe(profileId: "visionos", ok: false) }
        await extractor.noteProbe(profileId: "visionos", ok: true)
        for _ in 0..<2 { await extractor.noteProbe(profileId: "visionos", ok: false) }
        var benched = await extractor.isBenched("visionos")
        XCTAssertFalse(benched)
        await extractor.noteProbe(profileId: "visionos", ok: false)
        benched = await extractor.isBenched("visionos")
        XCTAssertTrue(benched)
        let stream = try found(await extractor.extract(videoId: video, selection: .playback(maxKbps: .max), skip: []))
        XCTAssertEqual(stream.profileId, "android_vr")
        clock.advance(10 * 60 + 1)
        benched = await extractor.isBenched("visionos")
        XCTAssertFalse(benched)
    }

    /// Better to ask a benched client than nobody.
    func testEverythingBenchedStillAsksSomeone() async throws {
        let youtube = FakeYouTube()
        let extractor = youtube.extractor(catalog: [.visionOS])
        for _ in 0..<3 { await extractor.noteProbe(profileId: "visionos", ok: false) }
        let stream = try found(await extractor.extract(videoId: video, selection: .playback(maxKbps: .max), skip: []))
        XCTAssertEqual(stream.profileId, "visionos")
    }

    func testNoncesAreSixteenURLSafeCharacters() {
        let cpn = InnerTubeStreamExtractor.newCpn()
        XCTAssertEqual(cpn.count, 16)
        XCTAssertNotNil(cpn.range(of: #"^[A-Za-z0-9_-]{16}$"#, options: .regularExpression))
        XCTAssertNotEqual(InnerTubeStreamExtractor.newCpn(), InnerTubeStreamExtractor.newCpn())
    }
}
