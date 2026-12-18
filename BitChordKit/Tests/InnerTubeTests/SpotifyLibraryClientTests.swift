import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import InnerTube

final class SpotifyLibraryClientTests: XCTestCase {
    func testConfigurationGatesEmptyAndUnexpandedBuildSettings() {
        XCTAssertFalse(SpotifyLibraryConfiguration(clientId: "").isConfigured)
        XCTAssertFalse(SpotifyLibraryConfiguration(clientId: "  ").isConfigured)
        XCTAssertFalse(SpotifyLibraryConfiguration(clientId: "$(SPOTIFY_CLIENT_ID)").isConfigured)

        let configured = SpotifyLibraryConfiguration(
            clientId: "client-123",
            redirectURI: "bitchord://spotify-callback"
        )
        XCTAssertTrue(configured.isConfigured)
        XCTAssertEqual(configured.redirectCallbackScheme, "bitchord")

        let pkce = SpotifyLibraryConfiguration.generatePKCE()
        XCTAssertFalse(pkce.verifier.isEmpty)
        XCTAssertFalse(pkce.challenge.isEmpty)
        XCTAssertNotEqual(pkce.verifier, pkce.challenge)

        let url = configured.authorizeURL(codeChallenge: pkce.challenge, state: "state-1")
        XCTAssertEqual(url?.host, "accounts.spotify.com")
        XCTAssertEqual(
            try SpotifyLibraryConfiguration.parseCallbackURL(
                URL(string: "bitchord://spotify-callback?code=auth-code-1&state=state-1")!,
                expectedState: "state-1"
            ),
            "auth-code-1"
        )
        XCTAssertThrowsError(
            try SpotifyLibraryConfiguration.parseCallbackURL(
                URL(string: "bitchord://spotify-callback?code=auth-code-1&state=wrong")!,
                expectedState: "state-1"
            )
        )
    }

    func testWebClientPaginatesLikedSongsAndPlaylistsAndSurfacesUnavailableRows() async throws {
        let stub = URLProtocolStub()
        stub.register(host: "api.spotify.com") { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sp-oauth-token")
            switch url.path {
            case "/v1/me":
                return .json(#"{"id":"sp1","display_name":"Maya","images":[{"url":"https://img/u.jpg","width":300}]}"#)
            case "/v1/me/tracks":
                let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "offset" })?.value
                if offset == "0" {
                    return .json(
                        #"""
                        {
                          "items": [
                            {
                              "is_local": false,
                              "track": {
                                "id": "t1",
                                "name": "Instant Crush",
                                "duration_ms": 337000,
                                "explicit": false,
                                "is_playable": true,
                                "artists": [{"name": "Daft Punk"}],
                                "album": {"name": "Random Access Memories", "images": [{"url": "https://img/a.jpg", "width": 640}]}
                              }
                            },
                            {
                              "is_local": true,
                              "track": {
                                "id": null,
                                "name": "Local Track",
                                "duration_ms": 120000,
                                "artists": [{"name": "Home"}]
                              }
                            },
                            {
                              "is_local": false,
                              "track": {
                                "id": "t3",
                                "name": "Blocked Track",
                                "is_playable": false,
                                "artists": [{"name": "Artist"}]
                              }
                            }
                          ],
                          "total": 4,
                          "next": "https://api.spotify.com/v1/me/tracks?offset=3&limit=3"
                        }
                        """#
                    )
                }
                return .json(
                    #"""
                    {
                      "items": [
                        {
                          "is_local": false,
                          "track": null
                        }
                      ],
                      "total": 4,
                      "next": null
                    }
                    """#
                )
            case "/v1/me/playlists":
                return .json(
                    #"""
                    {
                      "items": [
                        {
                          "id": "pl-private",
                          "name": "Late Night",
                          "owner": {"display_name": "Maya"},
                          "tracks": {"total": 12},
                          "images": [{"url": "https://img/pl.jpg", "width": 300}]
                        }
                      ],
                      "total": 1,
                      "next": null
                    }
                    """#
                )
            case "/v1/playlists/pl-private/tracks":
                return .json(
                    #"""
                    {
                      "items": [
                        {
                          "is_local": false,
                          "track": {
                            "id": "t9",
                            "name": "Veridis Quo",
                            "duration_ms": 345000,
                            "is_playable": true,
                            "artists": [{"name": "Daft Punk"}],
                            "album": {"name": "Discovery"}
                          }
                        }
                      ],
                      "total": 1,
                      "next": null
                    }
                    """#
                )
            default:
                return .status(404)
            }
        }

        let client = SpotifyWebLibraryClient(session: stub.makeSession())
        let user = try await client.fetchCurrentUser(accessToken: "sp-oauth-token")
        XCTAssertEqual(user.displayName, "Maya")

        let page1 = try await client.fetchLikedSongs(accessToken: "sp-oauth-token", offset: 0, limit: 3)
        XCTAssertEqual(page1.items.count, 3)
        XCTAssertEqual(page1.nextOffset, 3)
        XCTAssertFalse(page1.items[0].isUnavailableOnSource)
        XCTAssertTrue(page1.items[1].isUnavailableOnSource)
        XCTAssertTrue(page1.items[2].isUnavailableOnSource)

        let page2 = try await client.fetchLikedSongs(accessToken: "sp-oauth-token", offset: 3, limit: 3)
        XCTAssertEqual(page2.items.count, 1)
        XCTAssertNil(page2.nextOffset)
        XCTAssertTrue(page2.items[0].isUnavailableOnSource)

        let playlists = try await client.fetchUserPlaylists(accessToken: "sp-oauth-token", offset: 0, limit: 20)
        XCTAssertEqual(playlists.items.map(\.id), ["pl-private"])
        XCTAssertEqual(playlists.items.first?.trackCount, 12)

        let tracks = try await client.fetchPlaylistTracks(
            playlistId: "pl-private",
            accessToken: "sp-oauth-token",
            offset: 0,
            limit: 50
        )
        XCTAssertEqual(tracks.items.map(\.track.title), ["Veridis Quo"])
    }

    func testWebClientMapsUnauthorizedAndRateLimitErrors() async {
        let unauthorizedStub = URLProtocolStub()
        unauthorizedStub.register(host: "api.spotify.com", response: .status(401))
        let unauthorizedClient = SpotifyWebLibraryClient(session: unauthorizedStub.makeSession())
        do {
            _ = try await unauthorizedClient.fetchCurrentUser(accessToken: "expired")
            XCTFail("Expected unauthorized error")
        } catch let error as SpotifyLibraryError {
            XCTAssertEqual(error, .unauthorized)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let rateLimitStub = URLProtocolStub()
        rateLimitStub.register(
            host: "api.spotify.com",
            response: .json("{}", status: 429, headers: ["Retry-After": "12"])
        )
        let rateLimitClient = SpotifyWebLibraryClient(session: rateLimitStub.makeSession())
        do {
            _ = try await rateLimitClient.fetchUserPlaylists(accessToken: "tok", offset: 0, limit: 20)
            XCTFail("Expected rate limited error")
        } catch let error as SpotifyLibraryError {
            XCTAssertEqual(error, .rateLimited(retryAfterSeconds: 12))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testWebClientRejectsUnsafePlaylistIdsWithoutSendingRequests() async {
        let stub = URLProtocolStub()
        let client = SpotifyWebLibraryClient(session: stub.makeSession())
        for badId in ["", "   ", "../me", "abc/tracks", "abc?fields=all", "abc#frag", "bad id"] {
            do {
                _ = try await client.fetchPlaylistTracks(playlistId: badId, accessToken: "tok")
                XCTFail("Expected invalid playlistId failure for '\(badId)'")
            } catch let error as SpotifyLibraryError {
                XCTAssertEqual(error, .unparseableResponse)
            } catch {
                XCTFail("Unexpected error for '\(badId)': \(error)")
            }
        }
        XCTAssertTrue(stub.requests.isEmpty)
    }
}
