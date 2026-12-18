import BitChordCore
import Foundation
import InnerTube

extension SpotifyLibrarySession {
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

    func rows(for collectionID: String) -> [SpotifyLibraryTrackRow] {
        collectionID == Self.likedSongsCollectionID ? likedRows : (playlistRowsById[collectionID] ?? [])
    }

    func nextOffset(for collectionID: String) -> Int? {
        collectionID == Self.likedSongsCollectionID ? likedNextOffset : playlistNextOffsetById[collectionID]
    }

    func isLoading(collectionID: String) -> Bool {
        collectionID == Self.likedSongsCollectionID ? isLoadingLiked : loadingPlaylistIds.contains(collectionID)
    }

    func errorMessage(for collectionID: String) -> String? {
        collectionID == Self.likedSongsCollectionID ? likedError : playlistErrorsById[collectionID]
    }

    func confirmedSongs(for collectionID: String) -> [Song] {
        rows(for: collectionID).compactMap(\.playableSong)
    }

    func playbackQueue(forRowID rowID: String, in collectionID: String) -> (songs: [Song], startAt: Int)? {
        let collectionRows = rows(for: collectionID)
        guard let targetRow = collectionRows.first(where: { $0.id == rowID }),
            !targetRow.sourceEntry.isUnavailableOnSource
        else { return nil }
        guard targetRow.matched.selectedSong != nil else {
            if case .matched(let song, _) = targetRow.matched.status { return ([song], 0) }
            return nil
        }
        var confirmed: [Song] = []
        var targetIndex: Int?
        for candidate in collectionRows {
            guard let playable = candidate.playableSong else { continue }
            if candidate.id == rowID { targetIndex = confirmed.count }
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

    private func updateRows(in collectionID: String, _ mutate: (inout [SpotifyLibraryTrackRow]) -> Void) {
        if collectionID == Self.likedSongsCollectionID {
            mutate(&likedRows)
        } else {
            var current = playlistRowsById[collectionID] ?? []
            mutate(&current)
            playlistRowsById[collectionID] = current
        }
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
            if let matchedRow = rowsByIndex[index] { return matchedRow }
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
}
