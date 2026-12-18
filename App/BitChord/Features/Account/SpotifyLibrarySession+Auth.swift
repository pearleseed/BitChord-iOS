import BitChordCore
import Foundation
import InnerTube

extension SpotifyLibrarySession {
    func performAuthorized<T>(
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

    func restoreCredentialForActiveProfile() {
        let raw = settings.spotifyLibraryToken(for: activeProfileKey)
        if let restored = SpotifyLibraryCredential(rawStorageValue: raw) {
            credential = restored
            isConnected = true
        } else {
            credential = nil
            isConnected = false
        }
    }

    func cancelConnectAttempt(_ attemptID: UUID) {
        guard connectAttemptID == attemptID else { return }
        connectAttemptID = nil
        isAuthorizing = false
        authorizer.cancelAuthorization()
    }

    func cancelAllInFlightTasks(except excludedTaskID: UUID? = nil, cancelAuth: Bool = true) {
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

    func purgePrivateState() {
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

    static func normalizedProfileKey(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
