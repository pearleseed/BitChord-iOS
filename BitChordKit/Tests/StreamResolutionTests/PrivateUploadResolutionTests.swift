import XCTest

@testable import StreamResolution

final class PrivateUploadResolutionTests: XCTestCase {
    actor Listener: StreamAuthProvider {
        var owner: String? = "A"
        func select(_ name: String?) { owner = name }
        func streamAuthSession() -> StreamAuthSession? {
            owner.map { StreamAuthSession(cookie: "SAPISID=secret", uploadOwner: $0) }
        }
    }

    func testOwnerOnlyEvenWithWarmURL() async throws {
        let youtube = FakeYouTube()
        let auth = Listener()
        let resolver = youtube.resolver(cipher: true, auth: auth)
        let video = "dQw4w9WgXcQ"
        let first = try await resolver.resolve(video, privateUploadOwner: "A")
        XCTAssertEqual(first.profileId, "web_remix")
        XCTAssertTrue(youtube.playerRequests("VISIONOS").isEmpty)
        XCTAssertEqual(youtube.playerRequests("WEB_REMIX").first?.header("Cookie"), "SAPISID=secret")
        for listener in ["B", nil] {
            await auth.select(listener)
            do {
                _ = try await resolver.resolve(video, privateUploadOwner: "A")
                XCTFail("wrong listener")
            } catch is StreamResolutionError {}
        }
        await resolver.onSessionChanged()
        let cached = await resolver.recent
        XCTAssertTrue(cached.isEmpty)
        let standard = try await resolver.resolve(video)
        XCTAssertEqual(standard.profileId, "visionos")
    }
}
