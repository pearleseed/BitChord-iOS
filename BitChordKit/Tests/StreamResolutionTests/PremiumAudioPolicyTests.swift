import XCTest

@testable import StreamResolution

final class PremiumAudioPolicyTests: XCTestCase {
    private let video = "dQw4w9WgXcQ"

    private func youtube() -> FakeYouTube {
        let youtube = FakeYouTube()
        let response = #"""
            {"playabilityStatus":{"status":"OK"},"streamingData":{"adaptiveFormats":[
              {"itag":774,"mimeType":"audio/webm; codecs=\"opus\"","bitrate":310000,"url":"https://r.googlevideo.com/?c=OPUS"},
              {"itag":141,"mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","bitrate":257000,"url":"https://r.googlevideo.com/?c=HIGH"},
              {"itag":140,"mimeType":"audio/mp4; codecs=\"mp4a.40.2\"","bitrate":128000,"url":"https://r.googlevideo.com/?c=AAC"}
            ]}}
            """#
        youtube.answer("WEB_REMIX", .json(Data(response.utf8)))
        return youtube
    }

    func testUndecodableOpus() {
        XCTAssertFalse(
            PremiumAudioPolicy.shouldRequest(optedIn: true, signedIn: true, canDecode: false, ceilingKbps: 320))
    }

    func testHigherAACRequiresOptInAndAnAuthenticatedResponseWithinBudget() async throws {
        for (optIn, ceiling, expected) in [(true, 320, 141), (false, 320, 140), (true, 256, 140)] {
            let auth = FixedAuthProvider(session: StreamAuthSession(cookie: "SAPISID=x", premiumAudioEnabled: optIn))
            let resolver = youtube().resolver(catalog: [.webRemix], cipher: true, auth: auth, ceiling: ceiling)
            let stream = try await resolver.resolve(video)
            XCTAssertEqual(stream.itag, expected)
        }
        let signedOut = youtube().resolver(catalog: [.webRemix], cipher: true)
        let stream = try await signedOut.resolve(video)
        XCTAssertEqual(stream.itag, 140)
    }

    func testOverBudgetOrUnsupportedPremiumCannotBeTheCheapestFallback() throws {
        var high = try XCTUnwrap(
            StreamFixture.playerResponse("player_visionos_ok.json").audioFormats.first { $0.itag == 140 })
        high.itag = 141
        high.averageBitrate = 257_000
        XCTAssertNil(StreamSelection.playback(maxKbps: 256, premium: true).pick(from: [high]))
        high.mimeType = #"audio/mp4; codecs="opus""#
        XCTAssertNil(StreamSelection.playback(maxKbps: 320, premium: true).pick(from: [high]))
    }

    func testAnUnsignedResponseCannotGrantPremium() async throws {
        let auth = FixedAuthProvider(session: StreamAuthSession(cookie: "SID=missing", premiumAudioEnabled: true))
        let resolver = youtube().resolver(catalog: [.webRemix], cipher: true, auth: auth)
        let stream = try await resolver.resolve(video)
        XCTAssertEqual(stream.itag, 140)
    }

    func testRejectedDuringPlaybackReopensAtStandardQuality() async throws {
        let auth = FixedAuthProvider(session: StreamAuthSession(cookie: "SAPISID=x", premiumAudioEnabled: true))
        let source = youtube()
        let resolver = source.resolver(catalog: [.webRemix], cipher: true, auth: auth)
        let first = try await resolver.resolve(video)
        XCTAssertEqual(first.itag, 141)
        await resolver.onPlaybackRefused(url: first.url, statusCode: 403)
        let reopened = try await resolver.resolve(video)
        XCTAssertEqual(reopened.itag, 140)
    }

    func testEligibleSessionTriesSignedInClientBeforeAnonymous() async throws {
        let auth = FixedAuthProvider(session: StreamAuthSession(cookie: "SAPISID=x", premiumAudioEnabled: true))
        let source = youtube()
        let stream = try await source.resolver(cipher: true, auth: auth).resolve(video)
        XCTAssertEqual(stream.kbps, 257)
        XCTAssertEqual(source.playerRequests.map(\.client), ["WEB_REMIX"])
    }

    func testRejectedPremiumFallsBackOnceEvenWithOnlyOneClient() async throws {
        let auth = FixedAuthProvider(session: StreamAuthSession(cookie: "SAPISID=x", premiumAudioEnabled: true))
        let source = youtube()
        source.media("HIGH", StreamStubResponse(status: 403))
        let resolver = source.resolver(catalog: [.webRemix], cipher: true, auth: auth)
        let stream = try await resolver.resolve(video)
        XCTAssertEqual(stream.kbps, 128)
        XCTAssertEqual(source.mediaRequests.map { $0.url.streamQueryValue("c") }, ["HIGH", "AAC"])
    }
}
