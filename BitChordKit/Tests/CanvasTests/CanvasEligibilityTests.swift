import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Canvas

final class CanvasEligibilityTests: XCTestCase {
    private actor Switch {
        var enabled = true
        func disable() { enabled = false }
        func enable() { enabled = true }
    }

    func testTogglingOffDuringCookieReadSkipsHarvestAndDoesNotCacheAMiss() async throws {
        let stub = URLProtocolStub()
        let session = stub.makeSession()
        let toggle = Switch()
        let harvester = StubCanvasHarvester()
        let tokens = CanvasSpotifyTokenStore(
            session: session,
            cookie: {
                await toggle.disable()
                return "test"
            }, harvester: harvester, enabled: { await toggle.enabled })
        let repository = CanvasRepository(session: session, tokens: tokens, spotifyEnabled: { await toggle.enabled })
        let song = Song(videoId: "track", title: "Track", artist: "Artist", albumName: "Album")
        _ = await repository.canvasFor(song, spotifyFirst: true)
        XCTAssertEqual(harvester.calls, 0)
        await toggle.enable()
        _ = await repository.canvasFor(song, spotifyFirst: true)
        let stillEnabled = await toggle.enabled
        XCTAssertFalse(stillEnabled, "A fresh lookup should reach the cookie callback again")
    }

    func testDisablingSpotifyKeepsSettledAppleArtwork() async throws {
        let stub = URLProtocolStub()
        let session = stub.makeSession()
        let apple = CanvasAppleTokenStore(session: session)
        await apple.seed(token: "test", expiresAt: .distantFuture)
        stub.register(
            host: "amp-api.music.apple.com", response: .text(try CanvasFixture.text("apple-search-inline.json")))
        let toggle = Switch()
        let repository = CanvasRepository(
            session: session, appleTokens: apple, spotifyEnabled: { await toggle.enabled })
        let song = Song(videoId: "track", title: "Blinding Lights", artist: "The Weeknd", albumName: "After Hours")
        let hit = await repository.canvasFor(song)
        XCTAssertNotNil(hit)
        let count = stub.requests.count
        await toggle.disable()
        let cached = await repository.cached(song)
        let next = await repository.canvasFor(song)
        XCTAssertEqual(cached, hit)
        XCTAssertEqual(next, hit)
        XCTAssertEqual(stub.requests.count, count)
    }

    func testDisabledBeatsPriority() async throws {
        let stub = URLProtocolStub()
        let session = stub.makeSession()
        let apple = CanvasAppleTokenStore(session: session)
        await apple.seed(token: "test", expiresAt: .distantFuture)
        stub.register(
            host: "amp-api.music.apple.com", response: .text(try CanvasFixture.text("apple-search-inline.json")))
        let spotify = CanvasSpotifyTokenStore(
            session: session,
            cookie: {
                XCTFail("Disabled Spotify touched credentials")
                return ""
            })
        let repository = CanvasRepository(
            session: session, tokens: spotify, appleTokens: apple, spotifyEnabled: { false })
        let song = Song(videoId: "track", title: "Blinding Lights", artist: "The Weeknd", albumName: "After Hours")
        let hit = await repository.canvasFor(song, spotifyFirst: true)
        XCTAssertTrue(hit?.url.contains("blinding-lights-square") == true)
        let cached = await repository.cached(song, spotifyFirst: true)
        XCTAssertEqual(cached, hit)
        _ = await repository.canvasForAlbum("After Hours", artist: "The Weeknd", spotifyFirst: true)
        XCTAssertFalse(stub.requests.contains { $0.url?.host?.contains("spotify") == true })
    }
}
