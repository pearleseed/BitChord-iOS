import AuthenticationServices
import BitChordCore
import Foundation
import InnerTube
import Observation
import UIKit

/// Injectable OAuth presenter boundary for Spotify PKCE sign-in.
@MainActor
protocol SpotifyOAuthAuthorizing {
    func authorize(configuration: SpotifyLibraryConfiguration) async throws -> SpotifyLibraryCredential
    func cancelAuthorization()
}

/// Thread-safe one-shot gate preventing `CheckedContinuation` double-resume across
/// `ASWebAuthenticationSession` callbacks, `start() == false`, and task cancellation.
final class OAuthCallbackGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var pendingResult: Result<Value, Error>?
    private var resumed = false

    func install(_ continuation: CheckedContinuation<Value, Error>) -> Bool {
        let immediate: Result<Value, Error>? = lock.withLock {
            if let pendingResult {
                resumed = true
                return pendingResult
            }
            self.continuation = continuation
            return nil
        }
        if let immediate {
            continuation.resume(with: immediate)
            return false
        }
        return true
    }

    @discardableResult
    func resume(with result: Result<Value, Error>) -> Bool {
        let target: CheckedContinuation<Value, Error>? = lock.withLock {
            guard !resumed, pendingResult == nil else { return nil }
            if let continuation {
                resumed = true
                self.continuation = nil
                return continuation
            }
            pendingResult = result
            return nil
        }
        guard let target else { return false }
        target.resume(with: result)
        return true
    }
}

/// Live `ASWebAuthenticationSession` OAuth PKCE flow for Spotify library access.
///
/// Only invoked when ``SpotifyLibraryConfiguration/isConfigured`` is true with approved provider
/// client credentials.
@MainActor
final class SystemSpotifyOAuthAuthorizer: NSObject, SpotifyOAuthAuthorizing,
    ASWebAuthenticationPresentationContextProviding
{
    private let session: URLSession
    private var activeSession: (id: UUID, session: ASWebAuthenticationSession)?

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

        try Task.checkCancellation()
        let attemptID = UUID()
        let gate = OAuthCallbackGate<URL>()

        let callbackURL: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard gate.install(continuation) else { return }
                cancelActiveSession()

                let webSession = ASWebAuthenticationSession(
                    url: authorizeURL,
                    callbackURLScheme: callbackScheme
                ) { [weak self] url, error in
                    Task { @MainActor [weak self] in
                        self?.clearActiveSession(attemptID: attemptID)
                    }
                    if let error {
                        let nsError = error as NSError
                        if nsError.domain == ASWebAuthenticationSessionErrorDomain,
                            nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
                        {
                            gate.resume(with: .failure(SpotifyLibraryError.oauthCancelled))
                        } else {
                            gate.resume(with: .failure(SpotifyLibraryError.oauthFailed(error.localizedDescription)))
                        }
                        return
                    }
                    guard let url else {
                        gate.resume(with: .failure(SpotifyLibraryError.oauthCancelled))
                        return
                    }
                    gate.resume(with: .success(url))
                }

                webSession.presentationContextProvider = self
                webSession.prefersEphemeralWebBrowserSession = true
                activeSession = (id: attemptID, session: webSession)

                if !webSession.start() {
                    clearActiveSession(attemptID: attemptID)
                    gate.resume(with: .failure(SpotifyLibraryError.oauthFailed("Could not start sign-in session")))
                }
            }
        } onCancel: {
            gate.resume(with: .failure(CancellationError()))
            Task { @MainActor [weak self] in
                self?.cancelActiveSession(attemptID: attemptID)
            }
        }

        let code = try SpotifyLibraryConfiguration.parseCallbackURL(callbackURL, expectedState: state)
        return try await configuration.exchangeCode(code, codeVerifier: pkce.verifier, session: session)
    }

    func cancelAuthorization() {
        cancelActiveSession()
    }

    private func clearActiveSession(attemptID: UUID) {
        if activeSession?.id == attemptID {
            activeSession = nil
        }
    }

    private func cancelActiveSession(attemptID: UUID? = nil) {
        guard let current = activeSession else { return }
        if let attemptID, current.id != attemptID { return }
        activeSession = nil
        current.session.cancel()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let keyWindow = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first {
            return keyWindow
        }
        return ASPresentationAnchor()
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
        case .likedSongs: return L10n.spotifyLikedSongs
        case .playlist(let playlist): return playlist.title
        }
    }
}

/// Coordinates connected Spotify library authorization, profile-scoped Keychain credentials,
/// paginated Liked Songs / playlist loading, T29 track matching, and atomic disconnect purge.
///
/// Completely isolated from Spotify Canvas (`AppSettings.spotifySpdcToken`) and T29 public
/// playlist imports (`ImportedCataloguePlaylistStore`).
@MainActor
@Observable
final class SpotifyLibrarySession {
    nonisolated static let likedSongsCollectionID = "__spotify_liked_songs__"
    nonisolated static let defaultPageSize = 50

    // MARK: - Test boundary interface

    /// Returns true only when `requestGeneration` still matches `activeGeneration`.
    nonisolated static func acceptPage(requestGeneration: Int, activeGeneration: Int) -> Bool {
        requestGeneration == activeGeneration
    }

    // MARK: - Observable state

    private(set) var activeGeneration: Int = 0
    private(set) var activeProfileKey: String?
    private(set) var isConnected: Bool = false
    private(set) var profile: SpotifyLibraryProfile?
    private(set) var configuration: SpotifyLibraryConfiguration
    private(set) var isAuthorizing: Bool = false
    private(set) var authError: String?

    private(set) var likedRows: [SpotifyLibraryTrackRow] = []
    private(set) var likedNextOffset: Int?
    private(set) var likedTotal: Int?
    private(set) var isLoadingLiked: Bool = false
    private(set) var likedError: String?

    private(set) var playlists: [SpotifyLibraryPlaylist] = []
    private(set) var playlistsNextOffset: Int?
    private(set) var playlistsTotal: Int?
    private(set) var isLoadingPlaylists: Bool = false
    private(set) var playlistsError: String?

    private(set) var playlistRowsById: [String: [SpotifyLibraryTrackRow]] = [:]
    private(set) var playlistNextOffsetById: [String: Int] = [:]
    private(set) var playlistTotalById: [String: Int] = [:]
    private(set) var loadingPlaylistIds: Set<String> = []
    private(set) var playlistErrorsById: [String: String] = [:]

    var isOAuthConfigured: Bool { configuration.isConfigured }

    // MARK: - Dependencies & in-flight tasks

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let client: any SpotifyLibraryProviding
    @ObservationIgnored private let authorizer: any SpotifyOAuthAuthorizing
    @ObservationIgnored private let searchCatalogue: @Sendable (String) async throws -> [Song]
    @ObservationIgnored private let tokenSession: URLSession
    @ObservationIgnored private let pageSize: Int

    private struct InFlightRefresh {
        let id: UUID
        let generation: Int
        let refreshToken: String
        let task: Task<SpotifyLibraryCredential, Error>
    }

    @ObservationIgnored private var credential: SpotifyLibraryCredential?
    @ObservationIgnored private var inFlightRefresh: InFlightRefresh?
    @ObservationIgnored private var inFlightTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var connectAttemptID: UUID?
    @ObservationIgnored private var likedTaskID: UUID?
    @ObservationIgnored private var playlistsTaskID: UUID?
    @ObservationIgnored private var playlistTrackTaskIDs: [String: UUID] = [:]
    @ObservationIgnored private var profileLoaded = false
    @ObservationIgnored private var likedLoaded = false
    @ObservationIgnored private var playlistsLoaded = false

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

    // MARK: - Connection & Profile Isolation

    /// Starts live OAuth PKCE sign-in only when approved provider credentials are configured.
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

    /// Installs a verified credential into the active profile's isolated Keychain slot.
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

    /// Cancels all in-flight reads, advances generation so delayed pages are discarded, purges all
    /// private Spotify responses, and removes only `spotifyLibraryToken` from Keychain.
    ///
    /// Leaves Canvas's `spotifySpdcToken` and T29 confirmed `ImportedCataloguePlaylistStore` untouched.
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

    /// Switches to a T14 profile key (`accountId:profileId`, or nil when signed out).
    ///
    /// Cancels in-flight reads, advances generation, purges in-memory private state for the outgoing
    /// profile, and restores only the credential scoped to `profileKey` (if any).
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

    // MARK: - Loading & Pagination

    @ObservationIgnored private var playlistTracksLoadedIds: Set<String> = []

    func loadLibraryIfNeeded() async {
        guard isConnected else { return }
        async let profileWork: Void = loadProfileIfNeeded()
        async let likedWork: Void = loadLikedSongsIfNeeded()
        async let playlistsWork: Void = loadPlaylistsIfNeeded()
        _ = await (profileWork, likedWork, playlistsWork)
    }

    private func loadProfileIfNeeded() async {
        guard !profileLoaded else { return }
        await loadProfile()
    }

    private func loadLikedSongsIfNeeded() async {
        guard !likedLoaded, !isLoadingLiked else { return }
        await loadLikedSongs(reset: true)
    }

    private func loadPlaylistsIfNeeded() async {
        guard !playlistsLoaded, !isLoadingPlaylists else { return }
        await loadPlaylists(reset: true)
    }

    func refreshLibrary() async {
        guard isConnected else { return }
        async let profileWork: Void = loadProfile()
        async let likedWork: Void = loadLikedSongs(reset: true)
        async let playlistsWork: Void = loadPlaylists(reset: true)
        _ = await (profileWork, likedWork, playlistsWork)
    }

    func loadProfile() async {
        guard isConnected else { return }
        let requestGeneration = activeGeneration
        let requestProfile = activeProfileKey
        let taskID = UUID()

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.inFlightTasks.removeValue(forKey: taskID) }
            do {
                let fetched = try await self.performAuthorized(
                    requestGeneration: requestGeneration,
                    requestProfile: requestProfile
                ) { token in
                    try await self.client.fetchCurrentUser(accessToken: token)
                }
                guard !Task.isCancelled,
                    Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.isConnected,
                    self.activeProfileKey == requestProfile
                else { return }
                self.profile = fetched
                self.profileLoaded = true
            } catch {
                return
            }
        }
        inFlightTasks[taskID] = task
        await task.value
    }

    func loadLikedSongs(reset: Bool = false) async {
        guard isConnected else { return }
        if reset {
            if let existing = likedTaskID {
                inFlightTasks[existing]?.cancel()
                inFlightTasks.removeValue(forKey: existing)
                likedTaskID = nil
            }
        } else {
            if isLoadingLiked { return }
            if likedLoaded, likedNextOffset == nil { return }
        }

        let offset = reset ? 0 : (likedNextOffset ?? 0)
        let requestGeneration = activeGeneration
        let requestProfile = activeProfileKey
        let taskID = UUID()
        likedTaskID = taskID
        isLoadingLiked = true
        likedError = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.inFlightTasks.removeValue(forKey: taskID)
                if Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.activeProfileKey == requestProfile,
                    self.likedTaskID == taskID
                {
                    self.isLoadingLiked = false
                    self.likedTaskID = nil
                }
            }

            do {
                let page = try await self.performAuthorized(
                    requestGeneration: requestGeneration,
                    requestProfile: requestProfile
                ) { token in
                    try await self.client.fetchLikedSongs(
                        accessToken: token,
                        offset: offset,
                        limit: self.pageSize
                    )
                }
                try Task.checkCancellation()
                guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.isConnected,
                    self.activeProfileKey == requestProfile
                else { return }

                let matchedRows = try await self.matchEntries(page.items, startingAt: offset)
                try Task.checkCancellation()
                guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.isConnected,
                    self.activeProfileKey == requestProfile
                else { return }

                if reset {
                    self.likedRows = matchedRows
                } else {
                    self.likedRows = Self.mergingRows(existing: self.likedRows, incoming: matchedRows)
                }
                self.likedNextOffset = page.nextOffset
                self.likedTotal = page.total ?? self.likedRows.count
                self.likedLoaded = true
            } catch is CancellationError {
                return
            } catch {
                guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.isConnected,
                    self.activeProfileKey == requestProfile
                else { return }
                self.likedError = error.localizedDescription
            }
        }
        inFlightTasks[taskID] = task
        await task.value
    }

    func loadPlaylists(reset: Bool = false) async {
        guard isConnected else { return }
        if reset {
            if let existing = playlistsTaskID {
                inFlightTasks[existing]?.cancel()
                inFlightTasks.removeValue(forKey: existing)
                playlistsTaskID = nil
            }
        } else {
            if isLoadingPlaylists { return }
            if playlistsLoaded, playlistsNextOffset == nil { return }
        }

        let offset = reset ? 0 : (playlistsNextOffset ?? 0)
        let requestGeneration = activeGeneration
        let requestProfile = activeProfileKey
        let taskID = UUID()
        playlistsTaskID = taskID
        isLoadingPlaylists = true
        playlistsError = nil

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.inFlightTasks.removeValue(forKey: taskID)
                if Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.activeProfileKey == requestProfile,
                    self.playlistsTaskID == taskID
                {
                    self.isLoadingPlaylists = false
                    self.playlistsTaskID = nil
                }
            }

            do {
                let page = try await self.performAuthorized(
                    requestGeneration: requestGeneration,
                    requestProfile: requestProfile
                ) { token in
                    try await self.client.fetchUserPlaylists(
                        accessToken: token,
                        offset: offset,
                        limit: self.pageSize
                    )
                }
                try Task.checkCancellation()
                guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.isConnected,
                    self.activeProfileKey == requestProfile
                else { return }

                if reset {
                    self.playlists = page.items
                } else {
                    let seen = Set(self.playlists.map(\.id))
                    let appended = page.items.filter { !seen.contains($0.id) }
                    self.playlists.append(contentsOf: appended)
                }
                self.playlistsNextOffset = page.nextOffset
                self.playlistsTotal = page.total ?? self.playlists.count
                self.playlistsLoaded = true
            } catch is CancellationError {
                return
            } catch {
                guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.isConnected,
                    self.activeProfileKey == requestProfile
                else { return }
                self.playlistsError = error.localizedDescription
            }
        }
        inFlightTasks[taskID] = task
        await task.value
    }

    func loadPlaylistTracks(_ playlist: SpotifyLibraryPlaylist, reset: Bool = false) async {
        guard isConnected else { return }
        let playlistId = playlist.id
        if reset {
            if let existing = playlistTrackTaskIDs[playlistId] {
                inFlightTasks[existing]?.cancel()
                inFlightTasks.removeValue(forKey: existing)
                playlistTrackTaskIDs.removeValue(forKey: playlistId)
            }
        } else {
            if loadingPlaylistIds.contains(playlistId) { return }
            if playlistTracksLoadedIds.contains(playlistId), playlistNextOffsetById[playlistId] == nil { return }
        }

        let offset = reset ? 0 : (playlistNextOffsetById[playlistId] ?? 0)
        let requestGeneration = activeGeneration
        let requestProfile = activeProfileKey
        let taskID = UUID()
        playlistTrackTaskIDs[playlistId] = taskID
        loadingPlaylistIds.insert(playlistId)
        playlistErrorsById.removeValue(forKey: playlistId)

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.inFlightTasks.removeValue(forKey: taskID)
                if Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.activeProfileKey == requestProfile,
                    self.playlistTrackTaskIDs[playlistId] == taskID
                {
                    self.loadingPlaylistIds.remove(playlistId)
                    self.playlistTrackTaskIDs.removeValue(forKey: playlistId)
                }
            }

            do {
                let page = try await self.performAuthorized(
                    requestGeneration: requestGeneration,
                    requestProfile: requestProfile
                ) { token in
                    try await self.client.fetchPlaylistTracks(
                        playlistId: playlistId,
                        accessToken: token,
                        offset: offset,
                        limit: self.pageSize
                    )
                }
                try Task.checkCancellation()
                guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.isConnected,
                    self.activeProfileKey == requestProfile
                else { return }

                let matchedRows = try await self.matchEntries(page.items, startingAt: offset)
                try Task.checkCancellation()
                guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.isConnected,
                    self.activeProfileKey == requestProfile
                else { return }

                if reset {
                    self.playlistRowsById[playlistId] = matchedRows
                } else {
                    let existing = self.playlistRowsById[playlistId] ?? []
                    self.playlistRowsById[playlistId] = Self.mergingRows(existing: existing, incoming: matchedRows)
                }
                self.playlistNextOffsetById[playlistId] = page.nextOffset
                self.playlistTotalById[playlistId] = page.total ?? (self.playlistRowsById[playlistId]?.count ?? 0)
                self.playlistTracksLoadedIds.insert(playlistId)
            } catch is CancellationError {
                return
            } catch {
                guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                    self.isConnected,
                    self.activeProfileKey == requestProfile
                else { return }
                self.playlistErrorsById[playlistId] = error.localizedDescription
            }
        }
        inFlightTasks[taskID] = task
        await task.value
    }

    // MARK: - Collection helpers & track selection

    func rows(for collectionID: String) -> [SpotifyLibraryTrackRow] {
        if collectionID == Self.likedSongsCollectionID {
            return likedRows
        }
        return playlistRowsById[collectionID] ?? []
    }

    func nextOffset(for collectionID: String) -> Int? {
        if collectionID == Self.likedSongsCollectionID {
            return likedNextOffset
        }
        return playlistNextOffsetById[collectionID]
    }

    func isLoading(collectionID: String) -> Bool {
        if collectionID == Self.likedSongsCollectionID {
            return isLoadingLiked
        }
        return loadingPlaylistIds.contains(collectionID)
    }

    func errorMessage(for collectionID: String) -> String? {
        if collectionID == Self.likedSongsCollectionID {
            return likedError
        }
        return playlistErrorsById[collectionID]
    }

    func confirmedSongs(for collectionID: String) -> [Song] {
        rows(for: collectionID).compactMap(\.playableSong)
    }

    /// Resolves the playback queue and starting index when tapping a matched track row.
    ///
    /// Included rows play within `confirmedSongs(for:)` at that exact row's occurrence (preserving
    /// index when duplicate `videoId`s exist). Unchecked rows audition standalone instead of
    /// falling back to index `0` of the confirmed queue.
    func playbackQueue(forRowID rowID: String, in collectionID: String) -> (songs: [Song], startAt: Int)? {
        let collectionRows = rows(for: collectionID)
        guard let targetRow = collectionRows.first(where: { $0.id == rowID }),
            !targetRow.sourceEntry.isUnavailableOnSource
        else { return nil }
        guard targetRow.matched.selectedSong != nil else {
            if case .matched(let song, _) = targetRow.matched.status {
                return ([song], 0)
            }
            return nil
        }
        var confirmed: [Song] = []
        var targetIndex: Int?
        for candidate in collectionRows {
            guard let playable = candidate.playableSong else { continue }
            if candidate.id == rowID {
                targetIndex = confirmed.count
            }
            confirmed.append(playable)
        }
        guard let targetIndex else { return nil }
        return (confirmed, targetIndex)
    }

    func toggleMatchedRow(id rowID: String, in collectionID: String) {
        updateRows(in: collectionID) { rows in
            guard let index = rows.firstIndex(where: { $0.id == rowID }),
                !rows[index].sourceEntry.isUnavailableOnSource,
                case .matched(let song, _) = rows[index].matched.status
            else { return }
            rows[index].matched.selectedSong = rows[index].matched.selectedSong == nil ? song : nil
        }
    }

    func selectCandidate(_ song: Song?, forRowID rowID: String, in collectionID: String) {
        updateRows(in: collectionID) { rows in
            guard let index = rows.firstIndex(where: { $0.id == rowID }),
                !rows[index].sourceEntry.isUnavailableOnSource
            else { return }
            rows[index].matched.selectedSong = song
        }
    }

    // MARK: - Private helpers

    private func updateRows(in collectionID: String, _ mutate: (inout [SpotifyLibraryTrackRow]) -> Void) {
        if collectionID == Self.likedSongsCollectionID {
            mutate(&likedRows)
        } else {
            var current = playlistRowsById[collectionID] ?? []
            mutate(&current)
            playlistRowsById[collectionID] = current
        }
    }

    private func performAuthorized<T>(
        requestGeneration: Int,
        requestProfile: String?,
        operation: (String) async throws -> T
    ) async throws -> T {
        guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: activeGeneration),
            isConnected,
            activeProfileKey == requestProfile,
            var current = credential
        else {
            throw SpotifyLibraryError.notConnected
        }

        if current.isExpired(), let refreshToken = current.refreshToken, configuration.isConfigured {
            current = try await refreshCredentialIfNeeded(
                refreshToken,
                requestGeneration: requestGeneration,
                requestProfile: requestProfile
            )
        }

        do {
            return try await operation(current.accessToken)
        } catch SpotifyLibraryError.unauthorized {
            try Task.checkCancellation()
            guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: activeGeneration),
                isConnected,
                activeProfileKey == requestProfile
            else {
                throw CancellationError()
            }
            // Another concurrent read may have already rotated the credential while this 401 was in flight.
            if let latest = credential, latest.accessToken != current.accessToken, !latest.isExpired() {
                return try await operation(latest.accessToken)
            }
            guard let refreshToken = (credential?.refreshToken ?? current.refreshToken),
                configuration.isConfigured
            else {
                throw SpotifyLibraryError.unauthorized
            }
            let refreshed = try await refreshCredentialIfNeeded(
                refreshToken,
                requestGeneration: requestGeneration,
                requestProfile: requestProfile
            )
            return try await operation(refreshed.accessToken)
        }
    }

    private func refreshCredentialIfNeeded(
        _ refreshToken: String,
        requestGeneration: Int,
        requestProfile: String?
    ) async throws -> SpotifyLibraryCredential {
        try Task.checkCancellation()
        guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: activeGeneration),
            isConnected,
            activeProfileKey == requestProfile
        else {
            throw CancellationError()
        }

        if let existing = inFlightRefresh,
            existing.generation == requestGeneration,
            existing.refreshToken == refreshToken
        {
            let refreshed = try await existing.task.value
            try Task.checkCancellation()
            guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: activeGeneration),
                isConnected,
                activeProfileKey == requestProfile
            else {
                throw CancellationError()
            }
            return refreshed
        }

        inFlightRefresh?.task.cancel()
        let refreshID = UUID()
        let configuration = self.configuration
        let tokenSession = self.tokenSession
        let task = Task<SpotifyLibraryCredential, Error> { @MainActor [weak self] in
            defer {
                if self?.inFlightRefresh?.id == refreshID {
                    self?.inFlightRefresh = nil
                }
            }
            let refreshed = try await configuration.refreshCredential(refreshToken, session: tokenSession)
            try Task.checkCancellation()
            guard let self,
                Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: self.activeGeneration),
                self.isConnected,
                self.activeProfileKey == requestProfile
            else {
                throw CancellationError()
            }
            self.credential = refreshed
            self.settings.setSpotifyLibraryToken(refreshed.encodedStorageValue(), for: requestProfile)
            return refreshed
        }
        inFlightRefresh = InFlightRefresh(
            id: refreshID,
            generation: requestGeneration,
            refreshToken: refreshToken,
            task: task
        )

        let refreshed = try await task.value
        try Task.checkCancellation()
        guard Self.acceptPage(requestGeneration: requestGeneration, activeGeneration: activeGeneration),
            isConnected,
            activeProfileKey == requestProfile
        else {
            throw CancellationError()
        }
        return refreshed
    }

    private func matchEntries(
        _ entries: [SpotifyLibraryTrackEntry],
        startingAt offset: Int
    ) async throws -> [SpotifyLibraryTrackRow] {
        let normalizedEntries: [SpotifyLibraryTrackEntry] = entries.enumerated().map { idx, entry in
            var track = entry.track
            if track.position < offset { track.position = offset + idx }
            return SpotifyLibraryTrackEntry(
                track: track,
                isUnavailableOnSource: entry.isUnavailableOnSource,
                unavailableReason: entry.unavailableReason
            )
        }

        var playableIndices: [Int] = []
        var playableTracks: [SpotifyTrack] = []
        for (index, entry) in normalizedEntries.enumerated() where !entry.isUnavailableOnSource {
            playableIndices.append(index)
            playableTracks.append(entry.track)
        }

        let matched = try await SpotifyImport.matchTracks(playableTracks, search: searchCatalogue)
        var rowsByIndex = [Int: SpotifyLibraryTrackRow]()
        for (matchOffset, entryIndex) in playableIndices.enumerated() where matchOffset < matched.count {
            let entry = normalizedEntries[entryIndex]
            let row = matched[matchOffset]
            rowsByIndex[entryIndex] = SpotifyLibraryTrackRow(
                sourceEntry: entry,
                matched: SpotifyMatchedTrack(
                    index: entry.track.position,
                    source: entry.track,
                    status: row.status,
                    selectedSong: row.selectedSong
                )
            )
        }

        return normalizedEntries.enumerated().map { index, entry in
            if let matchedRow = rowsByIndex[index] {
                return matchedRow
            }
            return SpotifyLibraryTrackRow(
                sourceEntry: entry,
                matched: SpotifyMatchedTrack(
                    index: entry.track.position,
                    source: entry.track,
                    status: .unmatched(.noResults),
                    selectedSong: nil
                )
            )
        }
    }

    private func restoreCredentialForActiveProfile() {
        let raw = settings.spotifyLibraryToken(for: activeProfileKey)
        if let restored = SpotifyLibraryCredential(rawStorageValue: raw) {
            credential = restored
            isConnected = true
        } else {
            credential = nil
            isConnected = false
        }
    }

    private func cancelConnectAttempt(_ attemptID: UUID) {
        guard connectAttemptID == attemptID else { return }
        connectAttemptID = nil
        isAuthorizing = false
        authorizer.cancelAuthorization()
    }

    private func cancelAllInFlightTasks(except excludedTaskID: UUID? = nil, cancelAuth: Bool = true) {
        if cancelAuth {
            authorizer.cancelAuthorization()
            connectAttemptID = nil
            isAuthorizing = false
        }
        inFlightRefresh?.task.cancel()
        inFlightRefresh = nil
        var preservedTask: Task<Void, Never>?
        for (id, task) in inFlightTasks {
            if id == excludedTaskID {
                preservedTask = task
            } else {
                task.cancel()
            }
        }
        inFlightTasks.removeAll()
        if let excludedTaskID, let preservedTask {
            inFlightTasks[excludedTaskID] = preservedTask
        }
        likedTaskID = nil
        playlistsTaskID = nil
        playlistTrackTaskIDs.removeAll()
    }

    private func purgePrivateState() {
        profile = nil
        profileLoaded = false
        likedRows = []
        likedNextOffset = nil
        likedTotal = nil
        likedLoaded = false
        isLoadingLiked = false
        likedError = nil
        playlists = []
        playlistsNextOffset = nil
        playlistsTotal = nil
        playlistsLoaded = false
        isLoadingPlaylists = false
        playlistsError = nil
        playlistRowsById = [:]
        playlistNextOffsetById = [:]
        playlistTotalById = [:]
        playlistTracksLoadedIds = []
        loadingPlaylistIds = []
        playlistErrorsById = [:]
    }

    private static func mergingRows(
        existing: [SpotifyLibraryTrackRow],
        incoming: [SpotifyLibraryTrackRow]
    ) -> [SpotifyLibraryTrackRow] {
        var seen = Set(existing.map(\.id))
        var combined = existing
        for row in incoming where seen.insert(row.id).inserted {
            combined.append(row)
        }
        return combined
    }

    private static func normalizedProfileKey(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
