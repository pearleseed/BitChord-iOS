import BitChordCore
import Foundation
import InnerTube

extension CollectionsStore {
    func isOwnedPlaylist(_ browseId: String?) -> Bool {
        guard let browseId,
            service.isSignedIn,
            !LocalBrowseID.isLocal(browseId),
            browseId.hasPrefix("VL"),
            browseId != YTMusicRepository.likedMusicBrowseId,
            !browseId.hasPrefix("VLRD"),
            !browseId.hasPrefix("VLOLAK"),
            playlistsListener == service.listenerKey,
            playlistOwned[browseId] == true
        else { return false }
        return true
    }

    func areAllPlaylistPagesLoaded(_ browseId: String) -> Bool {
        guard let state = pageContinuations[browseId],
            state.generation == pageGeneration[browseId],
            state.isExhausted,
            state.nextToken == nil,
            state.inFlight == nil
        else { return false }
        return true
    }

    func currentPlaylistRevision(for browseId: String) -> PlaylistRevisionToken? {
        guard isOwnedPlaylist(browseId),
            areAllPlaylistPagesLoaded(browseId),
            case .success(let songs) = pages[browseId]?.songs,
            songs.count >= 2,
            let setVideoIds = Self.validSetVideoIds(for: songs)
        else { return nil }
        return PlaylistRevisionToken(
            listenerKey: service.listenerKey,
            generation: pageGeneration[browseId] ?? 0,
            revision: pageRevisions[browseId] ?? 0,
            setVideoIds: setVideoIds
        )
    }

    func canBeginPlaylistReorder(_ browseId: String) -> Bool {
        currentPlaylistRevision(for: browseId) != nil
    }

    func reorderUnavailableReason(_ browseId: String) -> String? {
        areAllPlaylistPagesLoaded(browseId) ? nil : tr(.playlistOrderLoadingAll)
    }

    func reorderSession(for browseId: String) -> PlaylistReorderSession? {
        playlistReorders[browseId]
    }

    func isReordering(_ browseId: String) -> Bool {
        playlistReorders[browseId] != nil
    }

    func isReorderSessionStale(_ browseId: String) -> Bool {
        guard let session = playlistReorders[browseId] else { return false }
        return session.refetchFailed || currentPlaylistRevision(for: browseId) != session.snapshot
    }

    func canSavePlaylistReorder(_ browseId: String) -> Bool {
        guard let session = playlistReorders[browseId],
            !session.isSaving,
            !session.refetchFailed,
            let current = currentPlaylistRevision(for: browseId),
            current == session.snapshot,
            let desired = Self.validSetVideoIds(for: session.draftSongs),
            Set(desired) == Set(session.snapshot.setVideoIds)
        else { return false }
        return PlaylistMoves.moveCount(original: session.snapshot.setVideoIds, desired: desired) > 0
    }

    @discardableResult
    func beginPlaylistReorder(_ browseId: String) -> Bool {
        guard let snapshot = currentPlaylistRevision(for: browseId),
            let songs = pages[browseId]?.songs.value
        else { return false }
        playlistReorders[browseId] = PlaylistReorderSession(
            browseId: browseId, snapshot: snapshot, draftSongs: songs)
        return true
    }

    func cancelPlaylistReorder(_ browseId: String) {
        guard playlistReorders[browseId]?.isSaving != true else { return }
        playlistReorders[browseId] = nil
    }

    func movePlaylistReorderRow(_ browseId: String, from offsets: IndexSet, to destination: Int) {
        guard var session = playlistReorders[browseId], !session.isSaving else { return }
        session.draftSongs.move(fromOffsets: offsets, toOffset: destination)
        session.errorMessage = nil
        playlistReorders[browseId] = session
    }

    @discardableResult
    func savePlaylistReorder(_ browseId: String) async -> Bool {
        guard canSavePlaylistReorder(browseId),
            var session = playlistReorders[browseId],
            let desired = Self.validSetVideoIds(for: session.draftSongs)
        else { return false }

        let moves = PlaylistMoves.plan(original: session.snapshot.setVideoIds, desired: desired)
        guard !moves.isEmpty else {
            playlistReorders[browseId] = nil
            return true
        }

        session.isSaving = true
        session.errorMessage = nil
        playlistReorders[browseId] = session

        let playlistId = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
        for (completedCount, move) in moves.enumerated() {
            guard currentPlaylistRevision(for: browseId) == session.snapshot else {
                if completedCount > 0 {
                    _ = await refetchAuthoritativePlaylistOrder(
                        browseId, expectedGeneration: session.snapshot.generation)
                }
                playlistReorders[browseId]?.isSaving = false
                playlistReorders[browseId]?.errorMessage = tr(.playlistOrderChanged)
                notify(tr(.playlistOrderChanged), AppSymbol.error)
                return false
            }

            do {
                try await service.movePlaylistItem(
                    playlistId: playlistId,
                    setVideoId: move.setVideoId,
                    beforeSetVideoId: move.movedSetVideoIdSuccessor)
            } catch is CancellationError {
                if completedCount > 0 {
                    _ = await refetchAuthoritativePlaylistOrder(
                        browseId, expectedGeneration: session.snapshot.generation)
                }
                playlistReorders[browseId]?.isSaving = false
                return false
            } catch {
                let refetched = await refetchAuthoritativePlaylistOrder(
                    browseId, expectedGeneration: session.snapshot.generation)
                let message =
                    error.localizedDescription.isEmpty ? tr(.playlistOrderSaveFailed) : error.localizedDescription
                if let refetched, let nextSnapshot = currentPlaylistRevision(for: browseId) {
                    playlistReorders[browseId] = PlaylistReorderSession(
                        browseId: browseId,
                        snapshot: nextSnapshot,
                        draftSongs: refetched,
                        isSaving: false,
                        errorMessage: message
                    )
                } else {
                    pageRevisions[browseId, default: 0] += 1
                    playlistReorders[browseId]?.isSaving = false
                    playlistReorders[browseId]?.refetchFailed = true
                    playlistReorders[browseId]?.errorMessage = message
                }
                notify(message, AppSymbol.error)
                return false
            }
        }

        guard currentPlaylistRevision(for: browseId) == session.snapshot else {
            _ = await refetchAuthoritativePlaylistOrder(
                browseId, expectedGeneration: session.snapshot.generation)
            playlistReorders[browseId]?.isSaving = false
            playlistReorders[browseId]?.errorMessage = tr(.playlistOrderChanged)
            notify(tr(.playlistOrderChanged), AppSymbol.error)
            return false
        }

        updatePage(browseId) { $0.songs = .success(session.draftSongs) }
        libraryStale = true
        playlistReorders[browseId] = nil
        notify(tr(.playlistOrderSaved), AppSymbol.check)
        return true
    }

    @discardableResult
    private func refetchAuthoritativePlaylistOrder(
        _ browseId: String, expectedGeneration: Int
    ) async -> [Song]? {
        guard pageGeneration[browseId] == expectedGeneration else { return nil }
        let listener = service.listenerKey
        do {
            let first = try await service.browseSongs(browseId)
            guard pageGeneration[browseId] == expectedGeneration else { return nil }
            if let owned = first.owned { setPlaylistOwned(browseId, owned, askedBy: listener) }

            let fallbackArtwork = first.header?.thumbnailUrl ?? pages[browseId]?.thumbnailUrl
            var seenEntries = PlaylistEntryDeduplicator()
            var collectedSongs: [Song] = []
            for song in first.songs where seenEntries.accept(song) {
                collectedSongs.append(song)
            }
            var suggested = first.suggested
            var seenSuggested = Set(suggested.map(\.videoId))
            var seenTokens = Set<String>()
            var nextToken = Self.normalizedContinuationToken(first.continuation)

            while let token = nextToken, seenTokens.insert(token).inserted {
                let page = try await service.moreSongs(token)
                guard pageGeneration[browseId] == expectedGeneration else { return nil }
                for song in page.songs where seenEntries.accept(song) {
                    collectedSongs.append(song)
                }
                for item in page.suggested where seenSuggested.insert(item.videoId).inserted {
                    suggested.append(item)
                }
                nextToken = Self.normalizedContinuationToken(page.continuation)
            }

            let authoredSongs = collectedSongs.withArtwork(fallbackArtwork)
            var updated =
                pages[browseId]
                ?? DetailPage(
                    browseId: browseId,
                    title: first.header?.title ?? "",
                    subtitle: first.header?.subtitle ?? "",
                    thumbnailUrl: fallbackArtwork,
                    songs: .loading,
                    type: .playlist)
            if let header = first.header {
                if updated.title.isEmpty { updated.title = header.title }
                if updated.subtitle.isEmpty { updated.subtitle = header.subtitle }
                if updated.thumbnailUrl == nil { updated.thumbnailUrl = header.thumbnailUrl }
            }
            if let library = first.library { updated.library = library }
            updated.suggestedSongs = suggested.withArtwork(updated.thumbnailUrl)
            updated.songs = authoredSongs.isEmpty ? .error(tr(.noTracksHere)) : .success(authoredSongs)

            pages[browseId] = updated
            pageRevisions[browseId, default: 0] += 1
            pageContinuations[browseId] = PageContinuationState(
                generation: expectedGeneration,
                nextToken: nil,
                seenTokens: seenTokens,
                isExhausted: true
            )
            return authoredSongs
        } catch {
            return nil
        }
    }

    private static func normalizedContinuationToken(_ token: String?) -> String? {
        guard let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func validSetVideoIds(for songs: [Song]) -> [String]? {
        var ids: [String] = []
        ids.reserveCapacity(songs.count)
        var seen = Set<String>()
        for song in songs {
            guard let trimmed = song.setVideoId?.trimmingCharacters(in: .whitespacesAndNewlines),
                !trimmed.isEmpty,
                seen.insert(trimmed).inserted
            else { return nil }
            ids.append(trimmed)
        }
        return ids
    }
}
