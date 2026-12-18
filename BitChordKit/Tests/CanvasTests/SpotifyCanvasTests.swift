import BitChordTestSupport
import XCTest

@testable import Canvas

/// Spotify Canvas against recorded search answers, plus the hand-rolled protobuf codec and the
/// token-harvest parsing (ported from `data/canvas/SpotifyCanvas.kt` and `SpotifyToken.kt`).
final class SpotifyCanvasTests: XCTestCase {

    static let canvasPath = "/pathfinder/v2/query"
    static let pathfinderClip = "https://example.com/spotify-canvas/pathfinder-v2.mp4"
    static let canvazClip = "https://example.com/spotify-canvas/canvaz.cnvs.mp4"
    static let newHash = String(repeating: "ab", count: 32)

}

extension SpotifyCanvasTests {
    func canvas(
        _ stub: URLProtocolStub, harvester: StubCanvasHarvester? = nil
    ) -> (SpotifyCanvas, CanvasSpotifyTokenStore) {
        let session = stub.makeSession()
        let tokens = CanvasSpotifyTokenStore(
            session: session, cookie: { "sp_dc=test-cookie" }, harvester: harvester)
        return (SpotifyCanvas(session: session, tokens: tokens), tokens)
    }

    func harvester() -> StubCanvasHarvester {
        StubCanvasHarvester(
            harvested: CanvasHarvestedToken(
                token: "test-access-token", expiresAt: .distantFuture, clientId: "test-client-id"))
    }

    /// Encodes a canvaz-cache response the way Spotify sends it: field 1 = canvas messages,
    /// each with id = 1, canvas_url = 2, track_uri = 5.
    static func canvazResponse(url: String, trackURI: String) -> Data {
        var canvas = Data()
        canvas.append(SpotifyCanvas.protobufField(field: 1, wireType: 2))
        canvas.append(SpotifyCanvas.protobufString("canvas-id-1"))
        canvas.append(SpotifyCanvas.protobufField(field: 2, wireType: 2))
        canvas.append(SpotifyCanvas.protobufString(url))
        canvas.append(SpotifyCanvas.protobufField(field: 5, wireType: 2))
        canvas.append(SpotifyCanvas.protobufString(trackURI))
        var response = Data()
        response.append(SpotifyCanvas.protobufField(field: 1, wireType: 2))
        response.append(SpotifyCanvas.protobufBytes(canvas))
        return response
    }

    func testRestSearchSkipsTheWrongArtistThenFetchesTheCanvas() async throws {
        let stub = URLProtocolStub()
        try canvasRoute(
            stub, host: "api.spotify.com", path: "/v1/search",
            fixture: "spotify-search-tracks.json")
        stub.register(host: "clienttoken.spotify.com", response: .status(400))
        let canvasURL = "https://example.com/spotify-canvas/abc.cnvs.mp4"
        stub.register(host: "spclient.wg.spotify.com", path: "/canvaz-cache/v0/canvases") { _ in
            .data(Self.canvazResponse(url: canvasURL, trackURI: "spotify:track:0VjIjW4GlUZAMYd2vXMi3b"))
        }
        let (canvas, _) = self.canvas(stub, harvester: harvester())

        let found = await canvas.search(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours")
        let artwork = try XCTUnwrap(found)
        XCTAssertEqual(artwork.url, canvasURL)
        XCTAssertEqual(artwork.title, "Blinding Lights")
        XCTAssertEqual(artwork.artist, "The Weeknd")
        XCTAssertEqual(artwork.source, .spotify)
    }

    func testPathfinderHitIsTrustedWithoutReChecking() async throws {
        let stub = URLProtocolStub()
        let config = Data("{\"clientVersion\":\"1.2.3\"}".utf8).base64EncodedString()
        stub.register(host: "open.spotify.com") { _ in
            .text("<html><script id=\"appServerConfig\" type=\"text/plain\">\(config)</script></html>")
        }
        stub.register(
            host: "api-partner.spotify.com", response: .text(try CanvasFixture.text("spotify-pathfinder.json")))
        stub.register(host: "clienttoken.spotify.com") { _ in
            .text(
                """
                {"response_type":"RESPONSE_GRANTED_TOKEN_RESPONSE",\
                "granted_token":{"token":"test-client-token","expires_after_seconds":3600}}
                """)
        }
        stub.register(host: "api.spotify.com") { _ in .status(429) }
        let canvasURL = "https://example.com/spotify-canvas/pathfinder.cnvs.mp4"
        stub.register(host: "spclient.wg.spotify.com", path: "/canvaz-cache/v0/canvases") { _ in
            .data(Self.canvazResponse(url: canvasURL, trackURI: "spotify:track:0VjIjW4GlUZAMYd2vXMi3b"))
        }
        let (canvas, _) = self.canvas(stub, harvester: harvester())

        let found = await canvas.search(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours")
        XCTAssertEqual((try XCTUnwrap(found)).url, canvasURL)
    }

    /// Answers the web-player page, the client token and Pathfinder with `body`; REST search 429s,
    /// so only Pathfinder can supply a hit.
    private func registerPathfinder(_ stub: URLProtocolStub, body: String) {
        let config = Data("{\"clientVersion\":\"1.2.3\"}".utf8).base64EncodedString()
        stub.register(host: "open.spotify.com") { _ in
            .text("<html><script id=\"appServerConfig\" type=\"text/plain\">\(config)</script></html>")
        }
        stub.register(host: "api-partner.spotify.com") { _ in .text(body) }
        stub.register(host: "clienttoken.spotify.com") { _ in
            .text(
                """
                {"response_type":"RESPONSE_GRANTED_TOKEN_RESPONSE",\
                "granted_token":{"token":"test-client-token","expires_after_seconds":3600}}
                """)
        }
        stub.register(host: "api.spotify.com") { _ in .status(429) }
        stub.register(host: "spclient.wg.spotify.com", path: "/canvaz-cache/v0/canvases") { _ in
            .data(
                Self.canvazResponse(
                    url: "https://example.com/spotify-canvas/pathfinder.cnvs.mp4",
                    trackURI: "spotify:track:0VjIjW4GlUZAMYd2vXMi3b"))
        }
    }

    static func pathfinderBody(name: String, artist: String) -> String {
        """
        {"data":{"searchV2":{"tracksV2":{"items":[{"item":{"data":{"__typename":"Track",\
        "uri":"spotify:track:0VjIjW4GlUZAMYd2vXMi3b","name":"\(name)",\
        "artists":{"items":[{"profile":{"name":"\(artist)"}}]}}}}]}}}}
        """
    }

    func testPathfinderHitForADifferentTrackIsRejected() async {
        let stub = URLProtocolStub()
        registerPathfinder(stub, body: Self.pathfinderBody(name: "Blinding Lights Karaoke", artist: "Cover Band"))
        let (canvas, _) = self.canvas(stub, harvester: harvester())

        let found = await canvas.search(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours")
        XCTAssertNil(found, "Spotify's top result for the query isn't the playing track")
        XCTAssertTrue(stub.requests(toPath: "/canvaz-cache/v0/canvases").isEmpty)
    }

    func testPathfinderHitForTheRightTrackIsKept() async throws {
        let stub = URLProtocolStub()
        registerPathfinder(stub, body: Self.pathfinderBody(name: "Blinding Lights", artist: "The Weeknd"))
        let (canvas, _) = self.canvas(stub, harvester: harvester())

        let found = await canvas.search(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours")
        XCTAssertEqual(try XCTUnwrap(found).artist, "The Weeknd")
    }

    func testAClipBundledForAnotherTrackIsNotBorrowed() async throws {
        let stub = URLProtocolStub()
        try canvasRoute(
            stub, host: "api.spotify.com", path: "/v1/search",
            fixture: "spotify-search-tracks.json")
        stub.register(host: "clienttoken.spotify.com", response: .status(400))
        stub.register(host: "spclient.wg.spotify.com", path: "/canvaz-cache/v0/canvases") { _ in
            .data(
                Self.canvazResponse(
                    url: "https://example.com/spotify-canvas/other.cnvs.mp4",
                    trackURI: "spotify:track:someOtherTrack"))
        }
        let (canvas, _) = self.canvas(stub, harvester: harvester())

        let found = await canvas.search(title: "Blinding Lights", artist: "The Weeknd", album: "After Hours")
        XCTAssertNil(found)
    }

    func testAlbumLookupReadsTheCanvasOffTheFirstTrack() async throws {
        let stub = URLProtocolStub()
        try canvasRoute(
            stub, host: "api.spotify.com", path: "/v1/search",
            fixture: "spotify-search-albums.json")
        try canvasRoute(
            stub, host: "api.spotify.com", path: "/v1/albums/4yP0hdKOZPNshxUOjY0cZj/tracks",
            fixture: "spotify-album-tracks.json")
        stub.register(host: "clienttoken.spotify.com", response: .status(400))
        let canvasURL = "https://example.com/spotify-canvas/album.cnvs.mp4"
        stub.register(host: "spclient.wg.spotify.com", path: "/canvaz-cache/v0/canvases") { _ in
            .data(Self.canvazResponse(url: canvasURL, trackURI: "spotify:track:0VjIjW4GlUZAMYd2vXMi3b"))
        }
        let (canvas, _) = self.canvas(stub, harvester: harvester())

        let found = await canvas.searchAlbum(album: "After Hours", artist: "The Weeknd")
        let artwork = try XCTUnwrap(found)
        XCTAssertEqual(artwork.url, canvasURL)
        XCTAssertEqual(artwork.album, "After Hours")
        XCTAssertEqual(artwork.source, .spotify)
    }
}
