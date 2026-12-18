import BitChordCore
import InnerTube
import SwiftUI
import XCTest
import os

@testable import BitChord

@MainActor
final class SpotifyLibrarySessionTests: XCTestCase {
    // MARK: - Test Boundary (RED first)

    nonisolated func testDisconnectMidPage() {
        XCTAssertEqual(SpotifyLibrarySession.acceptPage(requestGeneration: 1, activeGeneration: 2), false)
        XCTAssertEqual(SpotifyLibrarySession.acceptPage(requestGeneration: 2, activeGeneration: 2), true)
    }

    func testDisconnectMidPageDiscardsDelayedPagesAndRetainsImportsAndCanvasToken() async throws {
        let settings = makeAccountTestSettings()
        settings.spotifySpdcToken = "canvas-spdc-secret"

        let importDir = makeTemporaryDirectory(self)
        let importedStore = ImportedCataloguePlaylistStore(directory: importDir)
        let retained = try XCTUnwrap(
            importedStore.savePlaylist(
                title: "Retained Public Import",
                tracks: [Song(videoId: "yt-retained", title: "Retained Song", artist: "Artist")]
            )
        )

        let fake = FakeSpotifyLibraryClient()
        fake.profile = SpotifyLibraryProfile(id: "sp-user-1", displayName: "Maya", imageURL: nil)
        fake.likedPages[0] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(position: 0, spotifyTrackId: "sp-1", title: "Song One", artist: "Artist A"),
                    isUnavailableOnSource: false
                )
            ],
            nextOffset: 1,
            total: 2
        )
        fake.holdLikedOffset = 1
        let enteredPage2 = expectation(description: "page 2 entered")
        fake.likedOffsetEntered = enteredPage2
        fake.likedPages[1] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(position: 1, spotifyTrackId: "sp-2", title: "Late Song", artist: "Artist B"),
                    isUnavailableOnSource: false
                )
            ],
            nextOffset: nil,
            total: 2
        )

        let session = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: "acct-a:p-personal",
            configuration: SpotifyLibraryConfiguration(
                clientId: "approved-client", redirectURI: "bitchord://spotify-callback"),
            client: fake,
            authorizer: StubSpotifyAuthorizer(result: .success(SpotifyLibraryCredential(accessToken: "sp-lib-token"))),
            searchCatalogue: { query in
                [Song(videoId: "yt-\(query)", title: query, artist: "Artist")]
            }
        )

        XCTAssertTrue(session.connectWithToken("sp-lib-token"))
        await session.loadLikedSongs(reset: true)
        XCTAssertEqual(session.likedRows.count, 1)
        XCTAssertEqual(session.likedNextOffset, 1)

        let generationBeforeDisconnect = session.activeGeneration
        let page2Task = Task { await session.loadLikedSongs() }
        await fulfillment(of: [enteredPage2], timeout: 3)

        // Disconnect while page 2 is still in flight.
        session.disconnect()

        XCTAssertEqual(session.activeGeneration, generationBeforeDisconnect + 1)
        XCTAssertFalse(session.isConnected)
        XCTAssertTrue(session.likedRows.isEmpty)
        XCTAssertTrue(session.playlists.isEmpty)
        XCTAssertNil(session.profile)
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-personal"), "")

        // Even if the delayed response arrives ignoring task cancellation, it must be discarded.
        fake.ignoreCancellationOnHeldReads = true
        fake.releaseHeldReads()
        await page2Task.value

        XCTAssertFalse(session.isConnected)
        XCTAssertTrue(session.likedRows.isEmpty, "delayed page must never repopulate private data after disconnect")
        XCTAssertEqual(settings.spotifySpdcToken, "canvas-spdc-secret", "Canvas token must remain untouched")
        XCTAssertEqual(
            importedStore.playlists.map(\.id), [retained.id], "T29 imported playlists must survive disconnect")
    }

    func testKeychainCredentialIsolationAcrossProfilesAndCanvasAndBackups() async {
        let suite = "bitchord.spotify.isolation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let credentials = InMemoryCredentialStore()
        let settings = AppSettings(defaults: defaults, credentials: credentials)
        settings.spotifySpdcToken = "canvas-spdc-only"

        let fake = FakeSpotifyLibraryClient()
        fake.likedPages[0] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(position: 0, spotifyTrackId: "sp-a", title: "Profile A Song", artist: "Artist"),
                    isUnavailableOnSource: false
                )
            ],
            nextOffset: nil,
            total: 1
        )
        fake.holdLikedOffset = 0
        let aEntered = expectation(description: "profile A read entered")
        fake.likedOffsetEntered = aEntered

        let session = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: "acct-a:p-personal",
            configuration: SpotifyLibraryConfiguration(
                clientId: "approved-client", redirectURI: "bitchord://spotify-callback"),
            client: fake,
            authorizer: StubSpotifyAuthorizer(result: .success(SpotifyLibraryCredential(accessToken: "tok-a"))),
            searchCatalogue: { query in [Song(videoId: "yt-\(query)", title: query, artist: "Artist")] }
        )

        XCTAssertTrue(session.connectWithToken("tok-a"))
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-personal"), "tok-a")
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-brand"), "")
        XCTAssertEqual(settings.spotifySpdcToken, "canvas-spdc-only")
        XCTAssertTrue(session.exportableSecretsAbsent(in: settings.exportPrefs()))

        let inFlightA = Task { await session.loadLikedSongs(reset: true) }
        await fulfillment(of: [aEntered], timeout: 3)

        // Switching to Profile B increments generation, purges A's private data, and isolates Keychain credentials.
        let genA = session.activeGeneration
        session.switchProfile(to: "acct-a:p-brand")
        XCTAssertEqual(session.activeGeneration, genA + 1)
        XCTAssertFalse(session.isConnected)
        XCTAssertTrue(session.likedRows.isEmpty)

        fake.ignoreCancellationOnHeldReads = true
        fake.releaseHeldReads()
        await inFlightA.value

        XCTAssertFalse(session.isConnected)
        XCTAssertTrue(session.likedRows.isEmpty, "profile A late response must not leak into profile B")
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-personal"), "tok-a")
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-brand"), "")
        XCTAssertEqual(settings.spotifySpdcToken, "canvas-spdc-only")
    }

    func testPaginationAndMatchingThroughT29MatcherSurfacesUnavailableRows() async {
        let settings = makeAccountTestSettings()
        let fake = FakeSpotifyLibraryClient()
        fake.profile = SpotifyLibraryProfile(id: "u1", displayName: "Maya", imageURL: nil)
        fake.likedPages[0] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(
                        position: 0, spotifyTrackId: "sp-1", title: "Instant Crush", artist: "Daft Punk",
                        album: "Random Access Memories", durationMillis: 337_000
                    ),
                    isUnavailableOnSource: false
                ),
                SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(position: 1, spotifyTrackId: "sp-local", title: "Local Demo", artist: "Local"),
                    isUnavailableOnSource: true,
                    unavailableReason: "Local or unavailable on Spotify"
                )
            ],
            nextOffset: 2,
            total: 3
        )
        fake.likedPages[2] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(
                        position: 2, spotifyTrackId: "sp-miss", title: "Missing Track", artist: "Nobody"),
                    isUnavailableOnSource: false
                )
            ],
            nextOffset: nil,
            total: 3
        )
        fake.playlistPages[0] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryPlaylist(
                    id: "pl-1",
                    title: "Night Mix",
                    ownerName: "Maya",
                    trackCount: 2,
                    thumbnailUrl: nil,
                    isLikedSongs: false,
                    sourceURL: URL(string: "https://open.spotify.com/playlist/pl-1")
                )
            ],
            nextOffset: 1,
            total: 2
        )
        fake.playlistPages[1] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryPlaylist(
                    id: "pl-2",
                    title: "Morning Focus",
                    ownerName: "Maya",
                    trackCount: 1,
                    thumbnailUrl: nil,
                    isLikedSongs: false,
                    sourceURL: URL(string: "https://open.spotify.com/playlist/pl-2")
                )
            ],
            nextOffset: nil,
            total: 2
        )
        fake.playlistTrackPages["pl-1"] = [
            0: SpotifyLibraryPage(
                items: [
                    SpotifyLibraryTrackEntry(
                        track: SpotifyTrack(
                            position: 0, spotifyTrackId: "sp-1", title: "Instant Crush", artist: "Daft Punk",
                            album: "Random Access Memories", durationMillis: 337_000
                        ),
                        isUnavailableOnSource: false
                    )
                ],
                nextOffset: 1,
                total: 2
            ),
            1: SpotifyLibraryPage(
                items: [
                    SpotifyLibraryTrackEntry(
                        track: SpotifyTrack(
                            position: 1, spotifyTrackId: "sp-miss", title: "Missing Track", artist: "Nobody"),
                        isUnavailableOnSource: false
                    )
                ],
                nextOffset: nil,
                total: 2
            )
        ]

        let session = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: "acct-a:p-personal",
            configuration: SpotifyLibraryConfiguration(
                clientId: "approved-client", redirectURI: "bitchord://spotify-callback"),
            client: fake,
            authorizer: StubSpotifyAuthorizer(result: .success(SpotifyLibraryCredential(accessToken: "tok"))),
            searchCatalogue: { query in
                if query.localizedCaseInsensitiveContains("Instant Crush") {
                    return [
                        Song(
                            videoId: "yt-ic",
                            title: "Instant Crush",
                            artist: "Daft Punk",
                            durationText: "5:37",
                            albumName: "Random Access Memories"
                        )
                    ]
                }
                return []
            }
        )

        XCTAssertTrue(session.connectWithToken("tok"))

        await session.loadLikedSongs(reset: true)
        XCTAssertEqual(session.likedRows.count, 2)
        XCTAssertEqual(session.likedNextOffset, 2)
        await session.loadLikedSongs()
        XCTAssertEqual(session.likedRows.count, 3)
        XCTAssertNil(session.likedNextOffset)
        XCTAssertEqual(session.likedRows[0].playableSong?.videoId, "yt-ic")
        XCTAssertTrue(session.likedRows[1].isUnavailable)
        XCTAssertNil(session.likedRows[1].playableSong)
        XCTAssertTrue(session.likedRows[2].isUnavailable)
        XCTAssertNil(session.likedRows[2].playableSong)

        await session.loadPlaylists(reset: true)
        XCTAssertEqual(session.playlists.map(\.id), ["pl-1"])
        await session.loadPlaylists()
        XCTAssertEqual(session.playlists.map(\.id), ["pl-1", "pl-2"])

        let pl1 = session.playlists[0]
        await session.loadPlaylistTracks(pl1, reset: true)
        await session.loadPlaylistTracks(pl1)
        let rows = session.rows(for: pl1.id)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].playableSong?.videoId, "yt-ic")
        XCTAssertTrue(rows[1].isUnavailable)
    }

    func testOAuthGatedWithoutApprovedCredentialsAndConnectsWithConfiguredCredentials() async {
        let settings = makeAccountTestSettings()
        let unconfiguredAuth = StubSpotifyAuthorizer(
            result: .success(SpotifyLibraryCredential(accessToken: "should-not-run"))
        )
        let gatedSession = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: "acct-a:p-personal",
            configuration: SpotifyLibraryConfiguration(clientId: "", redirectURI: "bitchord://spotify-callback"),
            client: FakeSpotifyLibraryClient(),
            authorizer: unconfiguredAuth,
            searchCatalogue: { _ in [] }
        )

        XCTAssertFalse(gatedSession.isOAuthConfigured)
        await gatedSession.connect()
        XCTAssertEqual(unconfiguredAuth.callCount, 0)
        XCTAssertFalse(gatedSession.isConnected)
        XCTAssertNotNil(gatedSession.authError)

        let configuredAuth = StubSpotifyAuthorizer(
            result: .success(SpotifyLibraryCredential(accessToken: "approved-tok"))
        )
        let configuredSession = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: "acct-a:p-personal",
            configuration: SpotifyLibraryConfiguration(
                clientId: "approved-id", redirectURI: "bitchord://spotify-callback"),
            client: FakeSpotifyLibraryClient(),
            authorizer: configuredAuth,
            searchCatalogue: { _ in [] }
        )

        XCTAssertTrue(configuredSession.isOAuthConfigured)
        await configuredSession.connect()
        XCTAssertEqual(configuredAuth.callCount, 1)
        XCTAssertTrue(configuredSession.isConnected)
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-personal"), "approved-tok")
    }

    func testAccountAndLibraryScreensReflectConnectionDisconnectAndRetainedImports() async throws {
        await enableAccessibilityTree()
        let settings = makeAccountTestSettings()
        let dir = makeTemporaryDirectory(self)
        let importedStore = ImportedCataloguePlaylistStore(directory: dir)
        _ = importedStore.savePlaylist(
            title: "Public Import Kept",
            tracks: [Song(videoId: "yt-kept", title: "Kept Track", artist: "Artist")]
        )

        let fake = FakeSpotifyLibraryClient()
        fake.profile = SpotifyLibraryProfile(id: "u1", displayName: "Maya Spotify", imageURL: nil)
        fake.playlistPages[0] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryPlaylist(
                    id: "pl-private",
                    title: "Private Spotify Mix",
                    ownerName: "Maya",
                    trackCount: 5,
                    thumbnailUrl: nil,
                    isLikedSongs: false,
                    sourceURL: nil
                )
            ],
            nextOffset: nil,
            total: 1
        )
        let session = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: nil,
            configuration: SpotifyLibraryConfiguration(clientId: "", redirectURI: "bitchord://spotify-callback"),
            client: fake,
            authorizer: StubSpotifyAuthorizer(result: .failure(SpotifyLibraryError.oauthNotConfigured)),
            searchCatalogue: { _ in [] }
        )
        XCTAssertTrue(session.connectWithToken("connected-tok"))
        await session.loadLibraryIfNeeded()

        let app = makeTestAppModel(
            settings: settings,
            importedCataloguePlaylists: importedStore,
            spotifyLibrary: session
        )

        let accountHost = await host(AccountScreen(), model: app, inScene: true, settle: 0.4)
        let disconnectButton = await accountHost.view.control(
            identifier: "account.spotify.disconnect",
            label: tr(.disconnectSpotify)
        )
        XCTAssertNotNil(disconnectButton)

        let libraryHost = await host(LibraryScreen(), model: app, inScene: true, settle: 0.4)
        XCTAssertTrue(libraryHost.view.renderedLabels.contains { $0.contains("Private Spotify Mix") })
        XCTAssertTrue(libraryHost.view.renderedLabels.contains { $0.contains("Public Import Kept") })

        // Render SpotifyLibraryScreen with matched, ambiguous, and unavailable rows, save to T29 store, then disconnect.
        await session.loadLikedSongs(reset: true)
        let spotifyHost = await host(
            SpotifyLibraryScreen(initialPlaylistId: SpotifyLibrarySession.likedSongsCollectionID),
            model: app,
            inScene: true,
            settle: 0.4
        )
        XCTAssertGreaterThan(spotifyHost.view.bounds.height, 0)

        session.disconnect()
        await waitUntil("private Spotify shelf disappears from Library") {
            !libraryHost.view.renderedLabels.contains { $0.contains("Private Spotify Mix") }
        }
        XCTAssertTrue(libraryHost.view.renderedLabels.contains { $0.contains("Public Import Kept") })

        // Disconnected AccountScreen shows gated connect row when OAuth client credentials are not configured.
        let gatedHost = await host(AccountScreen(), model: app, inScene: true, settle: 0.4)
        let connectElement = await gatedHost.view.control(
            identifier: "account.spotify.connect",
            label: tr(.connectSpotify)
        )
        let connectButton = try XCTUnwrap(connectElement, "missing connect control: \(gatedHost.view.renderedLabels)")
        XCTAssertTrue(connectButton.accessibilityTraits.contains(.notEnabled))
    }

    func testBundleConfigurationDefaultsToUnconfiguredAndAppModelTracksProfileSwitch() async throws {
        XCTAssertFalse(SpotifyLibraryConfiguration.resolved(bundle: .main).isConfigured)

        let settings = makeAccountTestSettings()
        settings.spotifySpdcToken = "canvas-cookie-preserved"
        let authStore = YouTubeAuthStore(credentials: InMemoryCredentialStore())
        authStore.replaceSessions(makeAccountTestSessions())
        authStore.select(accountId: "acct-a", profileId: "p-personal")

        let app = makeAccountTestApp(settings: settings, authStore: authStore)
        await app.restoreListener()
        XCTAssertEqual(app.accounts.listenerKey, "acct-a:p-personal")

        let spotify = app.spotifyLibrary
        XCTAssertEqual(spotify.activeProfileKey, "acct-a:p-personal")
        XCTAssertTrue(spotify.connectWithToken("personal-spotify-token"))
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-personal"), "personal-spotify-token")

        await app.accounts.selectProfile(accountId: "acct-a", profileId: "p-brand")
        XCTAssertEqual(spotify.activeProfileKey, "acct-a:p-brand")
        XCTAssertFalse(spotify.isConnected)
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-brand"), "")
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-personal"), "personal-spotify-token")

        // First signOut falls back to the second Google login (`acct-b:p-work`); second signs out completely.
        await app.accounts.signOut()
        XCTAssertEqual(spotify.activeProfileKey, "acct-b:p-work")
        XCTAssertFalse(spotify.isConnected)

        await app.accounts.signOut()
        XCTAssertNil(spotify.activeProfileKey)
        XCTAssertFalse(spotify.isConnected)
        XCTAssertEqual(settings.spotifySpdcToken, "canvas-cookie-preserved")
    }

    func testSavingFromConnectedPlaylistRetainsImportAcrossDisconnectAndDiscardsLatePlaylistPage() async throws {
        await enableAccessibilityTree()
        let settings = makeAccountTestSettings()
        let importDir = makeTemporaryDirectory(self)
        let importedStore = ImportedCataloguePlaylistStore(directory: importDir)

        let fake = FakeSpotifyLibraryClient()
        let playlist = SpotifyLibraryPlaylist(
            id: "pl-roadtrip",
            title: "Roadtrip",
            ownerName: "Maya",
            trackCount: 2,
            thumbnailUrl: nil,
            isLikedSongs: false,
            sourceURL: URL(string: "https://open.spotify.com/playlist/pl-roadtrip")
        )
        fake.playlistPages[0] = SpotifyLibraryPage(items: [playlist], nextOffset: nil, total: 1)
        fake.playlistTrackPages["pl-roadtrip"] = [
            0: SpotifyLibraryPage(
                items: [
                    SpotifyLibraryTrackEntry(
                        track: SpotifyTrack(
                            position: 0, spotifyTrackId: "sp-r1", title: "Veridis Quo", artist: "Daft Punk",
                            album: "Discovery", durationMillis: 345_000
                        ),
                        isUnavailableOnSource: false
                    )
                ],
                nextOffset: 1,
                total: 2
            ),
            1: SpotifyLibraryPage(
                items: [
                    SpotifyLibraryTrackEntry(
                        track: SpotifyTrack(position: 1, spotifyTrackId: "sp-r2", title: "Late Track", artist: "Other"),
                        isUnavailableOnSource: false
                    )
                ],
                nextOffset: nil,
                total: 2
            )
        ]

        let session = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: "acct-a:p-personal",
            configuration: SpotifyLibraryConfiguration(clientId: "", redirectURI: "bitchord://spotify-callback"),
            client: fake,
            authorizer: StubSpotifyAuthorizer(result: .failure(SpotifyLibraryError.oauthNotConfigured)),
            searchCatalogue: { query in
                if query.localizedCaseInsensitiveContains("Veridis Quo") {
                    return [
                        Song(
                            videoId: "yt-vq",
                            title: "Veridis Quo",
                            artist: "Daft Punk",
                            durationText: "5:45",
                            albumName: "Discovery"
                        )
                    ]
                }
                return []
            }
        )
        XCTAssertTrue(session.connectWithToken("tok-rt"))
        await session.loadPlaylists(reset: true)
        await session.loadPlaylistTracks(playlist, reset: true)

        let app = makeTestAppModel(
            settings: settings,
            importedCataloguePlaylists: importedStore,
            spotifyLibrary: session
        )
        let screenHost = await host(
            SpotifyLibraryScreen(initialPlaylistId: "pl-roadtrip"),
            model: app,
            inScene: true,
            settle: 0.4
        )
        let saveControl = await screenHost.view.control(
            identifier: "spotifyLibrary.saveImport",
            label: tr(.spotifySaveImportedPlaylist)
        )
        let saveButton = try XCTUnwrap(saveControl, "missing saveImport control: \(screenHost.view.renderedLabels)")
        XCTAssertTrue(saveButton.accessibilityActivate())
        await waitUntil("imported playlist persisted") { importedStore.playlists.count == 1 }

        // Start loading page 2 of playlist tracks and disconnect mid-flight.
        let enteredPlPage2 = expectation(description: "playlist page 2 entered")
        fake.holdPlaylistTrackOffset = ("pl-roadtrip", 1)
        fake.playlistTrackOffsetEntered = enteredPlPage2
        let page2Task = Task { await session.loadPlaylistTracks(playlist) }
        await fulfillment(of: [enteredPlPage2], timeout: 3)

        session.disconnect()
        fake.ignoreCancellationOnHeldReads = true
        fake.releaseHeldReads()
        await page2Task.value

        XCTAssertFalse(session.isConnected)
        XCTAssertTrue(session.rows(for: "pl-roadtrip").isEmpty)
        XCTAssertEqual(importedStore.playlists.first?.title, "Roadtrip")
        XCTAssertEqual(importedStore.playlists.first?.tracks.map(\.videoId), ["yt-vq"])
    }

    func testConcurrentLoadLibraryAndRefreshCoalesceSingleTokenRefresh() async throws {
        let settings = makeAccountTestSettings()
        let refreshCount = OSAllocatedUnfairLock(initialState: 0)
        let tokenStub = HTTPRecordingStub { request in
            guard request.path == "/api/token" else { return .status(404) }
            let form = request.form
            let attempt = refreshCount.withLock { count -> Int in
                count += 1
                return count
            }
            if attempt == 1, form["refresh_token"] == "rot-1" {
                return .json(#"{"access_token":"fresh-tok-1","refresh_token":"rot-2","expires_in":3600}"#)
            }
            if attempt == 2, form["refresh_token"] == "rot-2" {
                return .json(#"{"access_token":"fresh-tok-2","refresh_token":"rot-3","expires_in":3600}"#)
            }
            return .json(#"{"error":"invalid_grant"}"#, status: 400)
        }

        let fake = FakeSpotifyLibraryClient()
        fake.profile = SpotifyLibraryProfile(id: "u1", displayName: "Maya", imageURL: nil)
        fake.likedPages[0] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(
                        position: 0, spotifyTrackId: "sp-1", title: "Instant Crush", artist: "Daft Punk",
                        album: "Random Access Memories", durationMillis: 337_000
                    ),
                    isUnavailableOnSource: false
                )
            ],
            nextOffset: nil,
            total: 1
        )
        fake.playlistPages[0] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryPlaylist(
                    id: "pl-fresh",
                    title: "Fresh Mix",
                    ownerName: "Maya",
                    trackCount: 1,
                    thumbnailUrl: nil,
                    isLikedSongs: false,
                    sourceURL: nil
                )
            ],
            nextOffset: nil,
            total: 1
        )
        fake.requiredAccessToken = "fresh-tok-1"

        let session = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: "acct-a:p-personal",
            configuration: SpotifyLibraryConfiguration(
                clientId: "approved-client",
                redirectURI: "bitchord://spotify-callback"
            ),
            client: fake,
            authorizer: StubSpotifyAuthorizer(result: .failure(SpotifyLibraryError.oauthCancelled)),
            tokenSession: tokenStub.session,
            searchCatalogue: { _ in
                [
                    Song(
                        videoId: "yt-1",
                        title: "Instant Crush",
                        artist: "Daft Punk",
                        durationText: "5:37",
                        albumName: "Random Access Memories"
                    )
                ]
            }
        )

        // 1) Expired credential on concurrent `loadLibraryIfNeeded()` triggers exactly ONE refresh.
        XCTAssertTrue(
            session.connectWithCredential(
                SpotifyLibraryCredential(
                    accessToken: "expired-tok",
                    refreshToken: "rot-1",
                    expiresAt: Date.distantPast
                )
            )
        )
        await session.loadLibraryIfNeeded()

        XCTAssertEqual(tokenStub.requests(toPath: "/api/token").count, 1)
        XCTAssertEqual(session.profile?.displayName, "Maya")
        XCTAssertEqual(session.likedRows.count, 1)
        XCTAssertEqual(session.likedRows.first?.playableSong?.videoId, "yt-1")
        XCTAssertEqual(session.playlists.map(\.id), ["pl-fresh"])
        XCTAssertNil(session.likedError)
        XCTAssertNil(session.playlistsError)
        XCTAssertEqual(fake.recordedTokens, ["fresh-tok-1", "fresh-tok-1", "fresh-tok-1"])

        let storedAfterFirst = try XCTUnwrap(
            SpotifyLibraryCredential(rawStorageValue: settings.spotifyLibraryToken(for: "acct-a:p-personal"))
        )
        XCTAssertEqual(storedAfterFirst.accessToken, "fresh-tok-1")
        XCTAssertEqual(storedAfterFirst.refreshToken, "rot-2")

        // 2) Concurrent 401 across all 3 `refreshLibrary()` endpoints triggers exactly ONE refresh & retry.
        fake.recordedTokens.removeAll()
        fake.requiredAccessToken = "fresh-tok-2"
        await session.refreshLibrary()

        XCTAssertEqual(tokenStub.requests(toPath: "/api/token").count, 2)
        XCTAssertEqual(session.profile?.displayName, "Maya")
        XCTAssertEqual(session.likedRows.count, 1)
        XCTAssertEqual(session.playlists.map(\.id), ["pl-fresh"])
        XCTAssertNil(session.likedError)
        XCTAssertNil(session.playlistsError)
        XCTAssertTrue(fake.recordedTokens.contains("fresh-tok-2"))

        let storedAfterSecond = try XCTUnwrap(
            SpotifyLibraryCredential(rawStorageValue: settings.spotifyLibraryToken(for: "acct-a:p-personal"))
        )
        XCTAssertEqual(storedAfterSecond.accessToken, "fresh-tok-2")
        XCTAssertEqual(storedAfterSecond.refreshToken, "rot-3")
    }

    func testOAuthCallbackGateResumesOnlyOnceAndHandlesPreInstallCancel() async throws {
        // Simulates `start() == false` and completion/cancellation both trying to resume.
        let gate = OAuthCallbackGate<URL>()
        let firstURL = URL(string: "bitchord://spotify-callback?code=one&state=s")!
        let secondURL = URL(string: "bitchord://spotify-callback?code=two&state=s")!

        let resolved: URL = try await withCheckedThrowingContinuation { continuation in
            XCTAssertTrue(gate.install(continuation))
            XCTAssertTrue(gate.resume(with: .success(firstURL)))
            XCTAssertFalse(gate.resume(with: .success(secondURL)))
            XCTAssertFalse(gate.resume(with: .failure(SpotifyLibraryError.oauthCancelled)))
        }
        XCTAssertEqual(resolved, firstURL)

        // Simulates cancellation firing before `withCheckedThrowingContinuation` installs.
        let cancelledGate = OAuthCallbackGate<URL>()
        XCTAssertFalse(cancelledGate.resume(with: .failure(CancellationError())))
        do {
            let _: URL = try await withCheckedThrowingContinuation { continuation in
                XCTAssertFalse(cancelledGate.install(continuation))
            }
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected single-shot pre-install cancellation resume.
        }
    }

    func testConnectInterruptedBySwitchProfileAndDisconnectCancelsOAuthAndUnlocksNewProfile() async throws {
        let settings = makeAccountTestSettings()
        let firstEntered = expectation(description: "first OAuth entered")
        var attempt = 0
        let authorizer = StubSpotifyAuthorizer { gate in
            attempt += 1
            if attempt == 1 {
                firstEntered.fulfill()
                // Suspends until cancelAuthorization() resumes the one-shot gate.
                _ = gate
            } else {
                gate.resume(with: .success(SpotifyLibraryCredential(accessToken: "tok-next-\(attempt)")))
            }
        }
        let session = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: "acct-a:p-personal",
            configuration: SpotifyLibraryConfiguration(
                clientId: "approved-client", redirectURI: "bitchord://spotify-callback"),
            client: FakeSpotifyLibraryClient(),
            authorizer: authorizer,
            searchCatalogue: { _ in [] }
        )

        // 1) Profile switch during in-flight OAuth cancels session and immediately allows connect() on new profile.
        let firstConnect = Task { await session.connect() }
        await fulfillment(of: [firstEntered], timeout: 3)
        XCTAssertTrue(session.isAuthorizing)

        session.switchProfile(to: "acct-a:p-brand")
        XCTAssertEqual(authorizer.cancelCount, 1)
        XCTAssertEqual(authorizer.cancelledActiveCount, 1)
        XCTAssertFalse(session.isAuthorizing)
        XCTAssertFalse(session.isConnected)
        XCTAssertEqual(session.activeProfileKey, "acct-a:p-brand")

        await session.connect()
        await firstConnect.value
        XCTAssertTrue(session.isConnected)
        XCTAssertFalse(session.isAuthorizing)
        XCTAssertNil(session.authError)
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-personal"), "")
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-brand"), "tok-next-2")

        // 2) Disconnect during a held OAuth attempt cancels it and allows immediate reconnect.
        let secondEntered = expectation(description: "third OAuth entered")
        authorizer.handler = { gate in
            attempt += 1
            if attempt == 3 {
                secondEntered.fulfill()
                _ = gate
            } else {
                gate.resume(with: .success(SpotifyLibraryCredential(accessToken: "tok-reconnected")))
            }
        }
        session.disconnect()
        let interruptedConnect = Task { await session.connect() }
        await fulfillment(of: [secondEntered], timeout: 3)
        XCTAssertTrue(session.isAuthorizing)

        session.disconnect()
        XCTAssertEqual(authorizer.cancelledActiveCount, 2)
        XCTAssertFalse(session.isAuthorizing)
        XCTAssertFalse(session.isConnected)

        await session.connect()
        await interruptedConnect.value
        XCTAssertTrue(session.isConnected)
        XCTAssertFalse(session.isAuthorizing)
        XCTAssertEqual(settings.spotifyLibraryToken(for: "acct-a:p-brand"), "tok-reconnected")
    }

    func testTappingUncheckedOrDuplicateRowInSpotifyLibraryDoesNotJumpToTrackOne() async throws {
        await enableAccessibilityTree()
        let settings = makeAccountTestSettings()
        let importedStore = ImportedCataloguePlaylistStore(directory: makeTemporaryDirectory(self))

        let fake = FakeSpotifyLibraryClient()
        fake.likedPages[0] = SpotifyLibraryPage(
            items: [
                SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(position: 0, spotifyTrackId: "sp-0", title: "Alpha", artist: "Artist 0"),
                    isUnavailableOnSource: false
                ),
                SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(position: 1, spotifyTrackId: "sp-1", title: "Beta", artist: "Artist 1"),
                    isUnavailableOnSource: false
                ),
                SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(position: 2, spotifyTrackId: "sp-2", title: "Alpha", artist: "Artist 0"),
                    isUnavailableOnSource: false
                )
            ],
            nextOffset: nil,
            total: 3
        )

        let session = SpotifyLibrarySession(
            settings: settings,
            activeProfileKey: "acct-a:p-personal",
            configuration: SpotifyLibraryConfiguration(clientId: "", redirectURI: "bitchord://spotify-callback"),
            client: fake,
            authorizer: StubSpotifyAuthorizer(result: .failure(SpotifyLibraryError.oauthNotConfigured)),
            searchCatalogue: { query in
                if query.localizedCaseInsensitiveContains("Beta") {
                    return [Song(videoId: "yt-beta", title: "Beta", artist: "Artist 1")]
                }
                return [Song(videoId: "yt-alpha", title: "Alpha", artist: "Artist 0")]
            }
        )
        XCTAssertTrue(session.connectWithToken("tok-play"))
        await session.loadLikedSongs(reset: true)
        XCTAssertEqual(session.likedRows.count, 3)

        // Uncheck row 1 ("Beta").
        session.toggleMatchedRow(id: session.likedRows[1].id, in: SpotifyLibrarySession.likedSongsCollectionID)
        XCTAssertNil(session.likedRows[1].matched.selectedSong)

        let app = makeTestAppModel(
            settings: settings,
            importedCataloguePlaylists: importedStore,
            spotifyLibrary: session
        )
        let screenHost = await host(
            SpotifyLibraryScreen(initialPlaylistId: SpotifyLibrarySession.likedSongsCollectionID),
            model: app,
            inScene: true,
            settle: 0.5
        )

        // Tapping unchecked row 1 must NOT fall back to confirmedSongs[0] ("yt-alpha"); it auditions "yt-beta".
        let uncheckedPlayControl = await screenHost.view.control(
            identifier: "spotifyLibrary.play.1",
            label: "2. Beta"
        )
        let uncheckedPlay = try XCTUnwrap(
            uncheckedPlayControl, "missing play control for row 1: \(screenHost.view.renderedLabels)")
        XCTAssertTrue(uncheckedPlay.accessibilityActivate())
        await waitUntil("unchecked row plays yt-beta rather than track 1") {
            app.player.currentSong?.videoId == "yt-beta"
        }
        XCTAssertEqual(app.player.queue.state.songs.map(\.videoId), ["yt-beta"])

        // Tapping checked duplicate row 2 starts at confirmed index 1 (not index 0).
        let duplicatePlayControl = await screenHost.view.control(
            identifier: "spotifyLibrary.play.2",
            label: "3. Alpha"
        )
        let duplicatePlay = try XCTUnwrap(
            duplicatePlayControl, "missing play control for row 2: \(screenHost.view.renderedLabels)")
        XCTAssertTrue(duplicatePlay.accessibilityActivate())
        await waitUntil("duplicate row plays at index 1") {
            app.player.queue.state.songs.map(\.videoId) == ["yt-alpha", "yt-alpha"]
                && app.player.queue.state.currentIndex == 1
        }
    }
}

extension SpotifyLibrarySession {
    fileprivate func exportableSecretsAbsent(in exported: [String: SettingValue]) -> Bool {
        exported[AppSettings.spotifyLibraryCredentialKey(for: nil)] == nil
            && exported["spotify_spdc_token"] == nil
    }
}

@MainActor
private func makeTestAppModel(
    settings: AppSettings,
    importedCataloguePlaylists: ImportedCataloguePlaylistStore,
    spotifyLibrary: SpotifyLibrarySession
) -> AppModel {
    var launch = AppLaunchOptions()
    launch.restoresQueue = false
    launch.integratesWithSystem = false
    launch.isUITest = true
    return AppModel(
        settings: settings,
        likeState: LikeState(),
        searchHistory: SearchHistory(defaults: UserDefaults(suiteName: "bitchord.spotify.lib.\(UUID().uuidString)")!),
        network: NetworkMonitor(),
        innerTube: InnerTubeClient(session: makeAccountOfflineSession()),
        audioCache: nil,
        launch: launch,
        importedCataloguePlaylists: importedCataloguePlaylists,
        spotifyLibrary: spotifyLibrary
    )
}

@MainActor
private final class StubSpotifyAuthorizer: SpotifyOAuthAuthorizing {
    let result: Result<SpotifyLibraryCredential, Error>
    var handler: (@MainActor (OAuthCallbackGate<SpotifyLibraryCredential>) -> Void)?
    private(set) var callCount = 0
    private(set) var cancelCount = 0
    private(set) var cancelledActiveCount = 0
    private var activeGate: OAuthCallbackGate<SpotifyLibraryCredential>?

    init(result: Result<SpotifyLibraryCredential, Error>) {
        self.result = result
    }

    init(handler: @escaping @MainActor (OAuthCallbackGate<SpotifyLibraryCredential>) -> Void) {
        self.result = .failure(SpotifyLibraryError.oauthCancelled)
        self.handler = handler
    }

    func authorize(configuration: SpotifyLibraryConfiguration) async throws -> SpotifyLibraryCredential {
        callCount += 1
        if let handler {
            let gate = OAuthCallbackGate<SpotifyLibraryCredential>()
            activeGate = gate
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    guard gate.install(continuation) else { return }
                    handler(gate)
                }
            } onCancel: {
                gate.resume(with: .failure(CancellationError()))
            }
        }
        return try result.get()
    }

    func cancelAuthorization() {
        cancelCount += 1
        let gate = activeGate
        activeGate = nil
        if gate?.resume(with: .failure(CancellationError())) == true {
            cancelledActiveCount += 1
        }
    }
}

@MainActor
private final class FakeSpotifyLibraryClient: SpotifyLibraryProviding, @unchecked Sendable {
    var profile = SpotifyLibraryProfile(id: "user-1", displayName: "Spotify Listener", imageURL: nil)
    var likedPages: [Int: SpotifyLibraryPage<SpotifyLibraryTrackEntry>] = [:]
    var playlistPages: [Int: SpotifyLibraryPage<SpotifyLibraryPlaylist>] = [:]
    var playlistTrackPages: [String: [Int: SpotifyLibraryPage<SpotifyLibraryTrackEntry>]] = [:]

    var holdLikedOffset: Int?
    var likedOffsetEntered: XCTestExpectation?
    var holdPlaylistTrackOffset: (String, Int)?
    var playlistTrackOffsetEntered: XCTestExpectation?
    var ignoreCancellationOnHeldReads = false
    var requiredAccessToken: String?
    var recordedTokens: [String] = []
    private var heldContinuations: [CheckedContinuation<Void, Never>] = []

    func releaseHeldReads() {
        holdLikedOffset = nil
        holdPlaylistTrackOffset = nil
        let waiting = heldContinuations
        heldContinuations = []
        for continuation in waiting {
            continuation.resume()
        }
    }

    private func authorizeToken(_ accessToken: String) throws {
        recordedTokens.append(accessToken)
        if let requiredAccessToken, accessToken != requiredAccessToken {
            throw SpotifyLibraryError.unauthorized
        }
    }

    func fetchCurrentUser(accessToken: String) async throws -> SpotifyLibraryProfile {
        try authorizeToken(accessToken)
        return profile
    }

    func fetchLikedSongs(
        accessToken: String,
        offset: Int,
        limit: Int
    ) async throws -> SpotifyLibraryPage<SpotifyLibraryTrackEntry> {
        try authorizeToken(accessToken)
        if holdLikedOffset == offset {
            likedOffsetEntered?.fulfill()
            await withCheckedContinuation { heldContinuations.append($0) }
            if !ignoreCancellationOnHeldReads {
                try Task.checkCancellation()
            }
        }
        return likedPages[offset] ?? SpotifyLibraryPage(items: [], nextOffset: nil, total: 0)
    }

    func fetchUserPlaylists(
        accessToken: String,
        offset: Int,
        limit: Int
    ) async throws -> SpotifyLibraryPage<SpotifyLibraryPlaylist> {
        try authorizeToken(accessToken)
        return playlistPages[offset] ?? SpotifyLibraryPage(items: [], nextOffset: nil, total: 0)
    }

    func fetchPlaylistTracks(
        playlistId: String,
        accessToken: String,
        offset: Int,
        limit: Int
    ) async throws -> SpotifyLibraryPage<SpotifyLibraryTrackEntry> {
        try authorizeToken(accessToken)
        if let hold = holdPlaylistTrackOffset, hold.0 == playlistId, hold.1 == offset {
            playlistTrackOffsetEntered?.fulfill()
            await withCheckedContinuation { heldContinuations.append($0) }
            if !ignoreCancellationOnHeldReads {
                try Task.checkCancellation()
            }
        }
        return playlistTrackPages[playlistId]?[offset] ?? SpotifyLibraryPage(items: [], nextOffset: nil, total: 0)
    }
}
