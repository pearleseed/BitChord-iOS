import BitChordTestSupport
import XCTest

@testable import StreamResolution

extension StreamResolverTests {

    // MARK: Coalescing

    func testConcurrentResolvesOfOneTrackShareOneWalk() async throws {
        let youtube = FakeYouTube()
        youtube.delayPlayerAnswers(0.2)
        let video = self.video
        let resolver = youtube.resolver()
        async let first = resolver.resolve(video)
        async let second = resolver.resolve(video)
        async let component = resolver.resolve(video)
        let streams = try await [first, second, component]
        XCTAssertEqual(Set(streams.map(\.url)).count, 1)
        XCTAssertEqual(youtube.playerRequests.count, 1)
    }

    /// A caller giving up cancels its own wait, never the walk another caller is waiting on.
    func testCancelledCallerDoesNotCancelTheSharedWalk() async throws {
        let youtube = FakeYouTube()
        youtube.delayPlayerAnswers(0.3)
        let video = self.video
        let resolver = youtube.resolver()
        let impatient = Task { try await resolver.resolve(video) }
        _ = await eventuallyOnMain { !youtube.playerRequests.isEmpty }
        let patient = Task { try await resolver.resolve(video) }
        impatient.cancel()
        do {
            _ = try await impatient.value
            XCTFail("the cancelled caller should stop waiting")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        let stream = try await patient.value
        XCTAssertEqual(stream.profileId, "visionos")
        XCTAssertEqual(youtube.playerRequests.count, 1)
    }

    /// Read-ahead the queue moved past still warms the cache for when the track is reached.
    func testAbandonedWalkStillWarmsTheCache() async throws {
        let youtube = FakeYouTube()
        youtube.delayPlayerAnswers(0.2)
        let video = self.video
        let resolver = youtube.resolver()
        let abandoned = Task { try await resolver.resolve(video) }
        _ = await eventuallyOnMain { !youtube.playerRequests.isEmpty }
        abandoned.cancel()
        _ = try? await abandoned.value
        let requestsBefore = youtube.server.requests.count
        _ = await eventuallyOnMain {
            youtube.server.requests.count > requestsBefore
        }
        let cachedRequestsBefore = youtube.server.requests.count
        let stream = try await resolver.resolve(video)
        XCTAssertEqual(stream.profileId, "visionos")
        XCTAssertEqual(youtube.server.requests.count, cachedRequestsBefore, "answered from the cache the walk filled")
        XCTAssertEqual(youtube.playerRequests.count, 1)
    }

    // MARK: Refusal feedback

    func testPlaybackRefusalForgetsTheURLAndBenchesItsClientForTheTrack() async throws {
        let youtube = FakeYouTube()
        let resolver = youtube.resolver()
        let first = try await resolver.resolve(video)
        await resolver.onPlaybackRefused(url: first.url, statusCode: 403)
        let second = try await resolver.resolve(video)
        XCTAssertEqual(second.profileId, "android_vr")
        XCTAssertNotEqual(first.url, second.url)
    }

    func testOnlyGooglevideoRefusalsCount() async throws {
        let youtube = FakeYouTube()
        let resolver = youtube.resolver()
        let first = try await resolver.resolve(video)
        await resolver.onPlaybackRefused(url: first.url, statusCode: 500)
        await resolver.onPlaybackRefused(url: URL(string: "https://aac.saavncdn.com/x.mp4")!, statusCode: 404)
        let again = try await resolver.resolve(video)
        XCTAssertEqual(again, first)
        XCTAssertEqual(youtube.playerRequests.count, 1)
    }

    func testMediaHeadersPreferTheMintingClientThenTheURL() async throws {
        let resolver = FakeYouTube().resolver()
        let stream = try await resolver.resolve(video)
        let minted = await resolver.mediaHeaders(for: stream.url)
        XCTAssertEqual(minted, stream.mediaHeaders)
        let foreign = await resolver.mediaHeaders(
            for: URL(string: "https://rr2.googlevideo.com/videoplayback?c=WEB_REMIX")!)
        XCTAssertEqual(foreign, StreamPlayerClient.webRemix.mediaHeaders)
    }

    // MARK: Download

    func testDownloadRequiringM4aTakesAAC() async throws {
        let stream = try await FakeYouTube().resolver().resolveForDownload(
            video, maxKbps: StreamDownloadQuality.high.maxKbps)
        XCTAssertEqual(stream.itag, 140)
        XCTAssertEqual(stream.downloadExtension, "m4a")
    }

    /// Standard's 128 kbps ceiling is under 140's 129 kbps, so the AAC ladder's lower rung wins.
    func testDownloadCeilingAppliesToTheAACLadder() async throws {
        let stream = try await FakeYouTube().resolver().resolveForDownload(
            video, maxKbps: StreamDownloadQuality.standard.maxKbps)
        XCTAssertEqual(stream.itag, 139)
    }

    func testDownloadWithoutM4aKeepsOpusInWebM() async throws {
        let youtube = FakeYouTube()
        youtube.media("VISIONOS", StreamStubResponse.audio(bytes: 64 * 1024, type: "audio/webm"))
        let stream = try await youtube.resolver().resolveForDownload(video, maxKbps: .max, requireM4a: false)
        XCTAssertEqual(stream.itag, 251)
        XCTAssertEqual(stream.downloadExtension, "webm")
    }

    /// The download path never touches the playback cache, in either direction.
    func testDownloadDoesNotSeedOrReadThePlaybackCache() async throws {
        let youtube = FakeYouTube()
        let resolver = youtube.resolver()
        _ = try await resolver.resolveForDownload(video, maxKbps: .max)
        _ = try await resolver.resolve(video)
        XCTAssertEqual(youtube.playerRequests.count, 2)
        _ = try await resolver.resolveForDownload(video, maxKbps: .max)
        XCTAssertEqual(youtube.playerRequests.count, 3)
    }

    func testDownloadFailureSaysWhetherTryingAgainCanHelp() async {
        let refused = FakeYouTube()
        for client in ["VISIONOS", "ANDROID_VR"] { refused.media(client, StreamStubResponse(status: 403)) }
        do {
            _ = try await refused.resolver(catalog: [.visionOS, .androidVR]).resolveForDownload(video, maxKbps: .max)
            XCTFail("Expected a refused download")
        } catch {
            XCTAssertEqual(
                error as? StreamResolutionError,
                .downloadUnavailable(message: "Couldn't reach a downloadable copy just now — try again"))
        }
        let none = ageGated()
        do {
            _ = try await none.resolver(catalog: [.visionOS, .androidVR]).resolveForDownload(video, maxKbps: .max)
            XCTFail("Expected no downloadable stream")
        } catch {
            XCTAssertEqual(
                error as? StreamResolutionError, .downloadUnavailable(message: "No downloadable audio for this track"))
        }
    }

    /// The cipher tier through the whole resolver: VISIONOS and ANDROID_VR refused, WEB_REMIX
    /// deciphered and probed.
    func testCipherTierResolvesWhenTheDirectClientsCannot() async throws {
        let youtube = FakeYouTube()
        youtube.answer("VISIONOS", status: "UNPLAYABLE", reason: "x")
        youtube.media("ANDROID_VR", StreamStubResponse(status: 403))
        let resolver = youtube.resolver(cipher: true)
        let stream = try await resolver.resolve(video)
        XCTAssertEqual(stream.profileId, "web_remix")
        XCTAssertEqual(stream.url.streamQueryValue("n"), "SnTjuvmGhHvpug")
        let sts = await resolver.signatureTimestamp()
        XCTAssertEqual(sts, 20717)
    }
}

/// Records warm-ups; mints nothing.
final class RecordingWarmProvider: StreamPoTokenProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var warmed: [String] = []
    var warmedFor: [String] { lock.withLock { warmed } }
    func poToken(videoId: String, visitorData: String) async throws -> StreamPoToken? { nil }
    func close() async {}
    func prewarm(visitorData: String) async { lock.withLock { warmed.append(visitorData) } }
}
