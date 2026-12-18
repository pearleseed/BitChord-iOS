import BitChordCore
import Foundation
import InnerTube
import Observation
import os

/// Injectable OAuth presenter boundary for Spotify PKCE sign-in.
@MainActor
protocol SpotifyOAuthAuthorizing {
    func authorize(configuration: SpotifyLibraryConfiguration) async throws -> SpotifyLibraryCredential
    func cancelAuthorization()
}

/// Live `ASWebAuthenticationSession` OAuth PKCE flow for Spotify library access.
@MainActor
final class SystemSpotifyOAuthAuthorizer: SpotifyOAuthAuthorizing {
    private let session: URLSession
    private let authorizer = SystemOAuthAuthorizer()

    init(session: URLSession = BitChordHTTP.session) {
        self.session = session
    }

    func authorize(configuration: SpotifyLibraryConfiguration) async throws -> SpotifyLibraryCredential {
        guard configuration.isConfigured,
            let callbackScheme = configuration.redirectCallbackScheme
        else {
            throw SpotifyLibraryError.oauthNotConfigured
        }

        let pkce = SpotifyLibraryConfiguration.generatePKCE()
        let state = SpotifyLibraryConfiguration.generateState()
        guard let authorizeURL = configuration.authorizeURL(codeChallenge: pkce.challenge, state: state) else {
            throw SpotifyLibraryError.oauthNotConfigured
        }

        let callbackURL: URL
        do {
            callbackURL = try await authorizer.authorize(
                url: authorizeURL,
                callbackScheme: callbackScheme,
                prefersEphemeralWebBrowserSession: true
            )
        } catch SystemOAuthAuthorizer.Failure.cancelled {
            throw SpotifyLibraryError.oauthCancelled
        } catch SystemOAuthAuthorizer.Failure.failed(let message) {
            throw SpotifyLibraryError.oauthFailed(message)
        }

        let code = try SpotifyLibraryConfiguration.parseCallbackURL(callbackURL, expectedState: state)
        return try await configuration.exchangeCode(code, codeVerifier: pkce.verifier, session: session)
    }

    func cancelAuthorization() {
        authorizer.cancelAuthorization()
    }
}

/// One row in a connected Spotify Liked Songs or playlist view after T29 YouTube Music matching.
struct SpotifyLibraryTrackRow: Hashable, Sendable, Identifiable {
    var id: String { matched.id }
    let sourceEntry: SpotifyLibraryTrackEntry
    var matched: SpotifyMatchedTrack

    var track: SpotifyTrack { sourceEntry.track }
    var playableSong: Song? { sourceEntry.isUnavailableOnSource ? nil : matched.selectedSong }

    var isUnavailable: Bool {
        if sourceEntry.isUnavailableOnSource { return true }
        if case .unmatched = matched.status { return true }
        return false
    }

    var isAmbiguous: Bool {
        guard !sourceEntry.isUnavailableOnSource else { return false }
        if case .ambiguous = matched.status { return true }
        return false
    }
}

/// Which connected Spotify collection is currently being browsed.
enum SpotifyLibraryCollection: Hashable, Sendable {
    case likedSongs
    case playlist(SpotifyLibraryPlaylist)

    var id: String {
        switch self {
        case .likedSongs: return SpotifyLibrarySession.likedSongsCollectionID
        case .playlist(let playlist): return playlist.id
        }
    }

    var title: String {
        switch self {
        case .likedSongs: return tr(.spotifyLikedSongs)
        case .playlist(let playlist): return playlist.title
        }
    }
}

/// Coordinates connected Spotify library authorization, profile-scoped Keychain credentials,
/// paginated Liked Songs / playlist loading, T29 track matching, and atomic disconnect purge.
@MainActor
@Observable
final class SpotifyLibrarySession {
    nonisolated static let likedSongsCollectionID = "__spotify_liked_songs__"
    nonisolated static let defaultPageSize = 50

    nonisolated static func acceptPage(requestGeneration: Int, activeGeneration: Int) -> Bool {
        requestGeneration == activeGeneration
    }

    var activeGeneration: Int = 0
    var activeProfileKey: String?
    var isConnected: Bool = false
    var profile: SpotifyLibraryProfile?
    var configuration: SpotifyLibraryConfiguration
    var isAuthorizing: Bool = false
    var authError: String?

    var likedRows: [SpotifyLibraryTrackRow] = []
    var likedNextOffset: Int?
    var likedTotal: Int?
    var isLoadingLiked: Bool = false
    var likedError: String?

    var playlists: [SpotifyLibraryPlaylist] = []
    var playlistsNextOffset: Int?
    var playlistsTotal: Int?
    var isLoadingPlaylists: Bool = false
    var playlistsError: String?

    var playlistRowsById: [String: [SpotifyLibraryTrackRow]] = [:]
    var playlistNextOffsetById: [String: Int] = [:]
    var playlistTotalById: [String: Int] = [:]
    var loadingPlaylistIds: Set<String> = []
    var playlistErrorsById: [String: String] = [:]

    var isOAuthConfigured: Bool { configuration.isConfigured }

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let client: any SpotifyLibraryProviding
    @ObservationIgnored let authorizer: any SpotifyOAuthAuthorizing
    @ObservationIgnored let searchCatalogue: @Sendable (String) async throws -> [Song]
    @ObservationIgnored let tokenSession: URLSession
    @ObservationIgnored let pageSize: Int

    struct InFlightRefresh {
        let id: UUID
        let generation: Int
        let refreshToken: String
        let task: Task<SpotifyLibraryCredential, Error>
    }

    @ObservationIgnored var credential: SpotifyLibraryCredential?
    @ObservationIgnored var inFlightRefresh: InFlightRefresh?
    @ObservationIgnored var inFlightTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var connectAttemptID: UUID?
    @ObservationIgnored var likedTaskID: UUID?
    @ObservationIgnored var playlistsTaskID: UUID?
    @ObservationIgnored var playlistTrackTaskIDs: [String: UUID] = [:]
    @ObservationIgnored var profileLoaded = false
    @ObservationIgnored var likedLoaded = false
    @ObservationIgnored var playlistsLoaded = false
    @ObservationIgnored var playlistTracksLoadedIds: Set<String> = []

    init(
        settings: AppSettings,
        activeProfileKey: String? = nil,
        configuration: SpotifyLibraryConfiguration = .resolved(),
        client: any SpotifyLibraryProviding = SpotifyWebLibraryClient(),
        authorizer: (any SpotifyOAuthAuthorizing)? = nil,
        tokenSession: URLSession = BitChordHTTP.session,
        pageSize: Int = SpotifyLibrarySession.defaultPageSize,
        searchCatalogue: @escaping @Sendable (String) async throws -> [Song]
    ) {
        self.settings = settings
        self.activeProfileKey = Self.normalizedProfileKey(activeProfileKey)
        self.configuration = configuration
        self.client = client
        self.authorizer = authorizer ?? SystemSpotifyOAuthAuthorizer(session: tokenSession)
        self.tokenSession = tokenSession
        self.pageSize = max(1, pageSize)
        self.searchCatalogue = searchCatalogue
        restoreCredentialForActiveProfile()
    }

    func connect() async {
        guard configuration.isConfigured else {
            authError = SpotifyLibraryError.oauthNotConfigured.localizedDescription
            return
        }
        guard !isAuthorizing else { return }

        let requestGeneration = activeGeneration
        let requestProfile = activeProfileKey
        let attemptID = UUID()
        isAuthorizing = true
        connectAttemptID = attemptID
        authError = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.inFlightTasks.removeValue(forKey: attemptID)
                if self.connectAttemptID == attemptID {
                    self.connectAttemptID = nil
                    self.isAuthorizing = false
                }
            }

            do {
                let newCredential = try await self.authorizer.authorize(configuration: self.configuration)
                try Task.checkCancellation()
                guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.activeProfileKey == requestProfile
                else { return }
                if self.connectAttemptID == attemptID {
                    self.connectAttemptID = nil
                    self.isAuthorizing = false
                }
                _ = self.connectWithCredential(newCredential, preservingTaskID: attemptID)
                await self.loadLibraryIfNeeded()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                    Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.activeProfileKey == requestProfile
                else { return }
                self.authError = error.localizedDescription
            }
        }
        inFlightTasks[attemptID] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor [weak self] in
                self?.cancelConnectAttempt(attemptID)
            }
        }
    }

    @discardableResult
    func connectWithToken(_ token: String) -> Bool {
        connectWithCredential(SpotifyLibraryCredential(accessToken: token))
    }

    @discardableResult
    func connectWithCredential(_ newCredential: SpotifyLibraryCredential) -> Bool {
        connectWithCredential(newCredential, preservingTaskID: nil)
    }

    @discardableResult
    private func connectWithCredential(
        _ newCredential: SpotifyLibraryCredential,
        preservingTaskID: UUID?
    ) -> Bool {
        let trimmed = newCredential.accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let normalized = SpotifyLibraryCredential(
            accessToken: trimmed,
            refreshToken: newCredential.refreshToken,
            expiresAt: newCredential.expiresAt
        )
        cancelAllInFlightTasks(except: preservingTaskID, cancelAuth: preservingTaskID == nil)
        purgePrivateState()
        activeGeneration += 1
        credential = normalized
        isConnected = true
        authError = nil
        settings.setSpotifyLibraryToken(normalized.encodedStorageValue(), for: activeProfileKey)
        return true
    }

    func disconnect() {
        activeGeneration += 1
        cancelAllInFlightTasks()
        let keyToClear = activeProfileKey
        credential = nil
        isConnected = false
        authError = nil
        purgePrivateState()
        settings.setSpotifyLibraryToken("", for: keyToClear)
    }

    func switchProfile(to profileKey: String?) {
        let normalized = Self.normalizedProfileKey(profileKey)
        guard normalized != activeProfileKey else { return }
        activeGeneration += 1
        cancelAllInFlightTasks()
        purgePrivateState()
        authError = nil
        activeProfileKey = normalized
        restoreCredentialForActiveProfile()
    }
}
