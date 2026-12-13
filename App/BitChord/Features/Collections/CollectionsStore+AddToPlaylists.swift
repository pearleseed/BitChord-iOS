import BitChordCore
import Downloads
import Foundation
import InnerTube
import Observation
import PlaybackQueue
import Replay

extension CollectionsStore {

    /// Adds `songs` to every playlist in `playlists` — the picker's ticked rows — and reports how
    /// each went, once, when they all have (MainViewModel's `addToPlaylists`).
    ///
    /// One at a time rather than all at once: each check reads the playlist it is about, and a
    /// burst of parallel edits is exactly what YouTube answers with a rate limit. The duplicate
    /// check is per playlist, so a track already in one of them is skipped there and still added
    /// to the rest. Nil when there is nothing to add or nobody signed in, which is also when
    /// Android leaves no notice.
    func addToPlaylists(_ playlists: [UserPlaylist], songs: [Song]) async -> PlaylistAddSummary? {
        guard service.isSignedIn, !songs.isEmpty, !playlists.isEmpty else { return nil }
        var summary = PlaylistAddSummary()
        for playlist in playlists {
            switch await addToPlaylist(playlist, songs: songs) {
            case true?: summary.alreadyThere += 1
            case false?: summary.added += 1
            case nil: summary.failed += 1
            }
        }
        return summary
    }

    /// Adds compatible songs from `songs` in queue order to each ticked online playlist, returning
    /// cumulative track counts (`added`, `skipped`, `failed`).
    func addQueueSongs(_ songs: [Song], to playlists: [UserPlaylist]) async -> QueueSelection.DestinationCounts? {
        guard !playlists.isEmpty else { return nil }
        guard service.isSignedIn else {
            let plan = QueueSelection.planOnlineAdd(songs: songs, existingVideoIDs: [])
            return QueueSelection.DestinationCounts(
                added: 0,
                skipped: plan.skippedCount * playlists.count,
                failed: plan.toAdd.count * playlists.count
            )
        }
        var total = QueueSelection.DestinationCounts()
        for playlist in playlists {
            guard !Task.isCancelled else { return total }
            let known: [Song]
            do {
                known = try await allPlaylistSongs(for: playlist.browseId)
            } catch is CancellationError {
                return total
            } catch {
                let fallbackPlan = QueueSelection.planOnlineAdd(songs: songs, existingVideoIDs: [])
                total.skipped += fallbackPlan.skippedCount
                total.failed += fallbackPlan.toAdd.count
                continue
            }
            guard !Task.isCancelled else { return total }
            let knownIds = Set(known.map(\.videoId))
            let plan = QueueSelection.planOnlineAdd(songs: songs, existingVideoIDs: knownIds)
            if plan.toAdd.isEmpty {
                total.skipped += plan.skippedCount
                continue
            }
            do {
                let added = try await service.addToPlaylist(
                    playlistId: playlist.playlistId, videoIds: plan.toAdd.map(\.videoId))
                libraryStale = true
                for song in plan.toAdd {
                    appendToOpenPlaylist(playlist.browseId, song: song, setVideoId: added[song.videoId])
                }
                total.added += plan.toAdd.count
                total.skipped += plan.skippedCount
            } catch is CancellationError {
                return total
            } catch {
                total.skipped += plan.skippedCount
                total.failed += plan.toAdd.count
            }
        }
        return total
    }

    /// Reuses an open playlist's tracks only once every continuation page has finished loading;
    /// otherwise fetches the complete listing and treats `InnerTubeError.missingData` (an empty
    /// playlist) as `[]` while propagating real network/auth errors.
    func allPlaylistSongs(for browseId: String) async throws -> [Song] {
        if areAllPlaylistPagesLoaded(browseId), let loaded = pages[browseId]?.songs.value {
            return loaded
        }
        do {
            return try await service.allSongs(browseId)
        } catch InnerTubeError.missingData {
            return []
        }
    }

    /// Creates a playlist, seeded with the tracks that opened the picker in the same request, so it
    /// can't half-succeed into an empty playlist (MainViewModel's `createPlaylist`).
    func createPlaylist(title: String, privacy: PlaylistPrivacy, songs: [Song]) async {
        _ = await createPlaylistWithResult(title: title, privacy: privacy, songs: songs)
    }

    @discardableResult
    func createPlaylistWithResult(title: String, privacy: PlaylistPrivacy, songs: [Song]) async -> UserPlaylist? {
        guard service.isSignedIn, !Task.isCancelled else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? L10n.newPlaylist : trimmed
        let listener = service.listenerKey
        guard
            let playlistId = try? await service.createPlaylist(
                title: name, privacy: privacy, videoIds: songs.map(\.videoId)),
            listener == service.listenerKey
        else { return nil }
        let created = UserPlaylist(
            playlistId: playlistId,
            title: name,
            subtitle: songs.isEmpty ? "" : L10n.songCountPlural(songs.count),
            thumbnailUrl: songs.first?.thumbnailUrl
        )
        // The owner by construction, so its card is editable the moment it appears.
        setPlaylistOwned(created.browseId, true, askedBy: listener)
        libraryStale = true
        playlists = [created] + playlists.filter { $0.playlistId != created.playlistId }
        editPlaylistShelf { items in
            [
                ShelfItem(
                    title: created.title, subtitle: created.subtitle, thumbnailUrl: created.thumbnailUrl, videoId: nil,
                    browseId: created.browseId)
            ]
                + items.filter { $0.browseId != created.browseId }
        }
        return created
    }

    /// Drops `song` from the playlist page it is being read on, taking the row out from under the
    /// reader rather than waiting for a re-fetch.
    func removeFromPlaylist(_ browseId: String, song: Song) async {
        guard let setVideoId = song.setVideoId, service.isSignedIn else { return }
        let playlistId = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
        do {
            try await service.removeFromPlaylist(
                playlistId: playlistId, entries: [PlaylistEntryRef(setVideoId: setVideoId, videoId: song.videoId)])
            libraryStale = true
            updatePage(browseId) { page in
                guard let songs = page.songs.value else { return }
                page.songs = .success(songs.filter { $0.setVideoId != setVideoId })
            }
        } catch {}
    }

    /// Adds one of a playlist's suggestions to it: out of the Suggested section and into the
    /// track list, per-entry id included so "Remove from this playlist" works on it at once.
    func addSuggestedSong(_ browseId: String, song: Song) async {
        guard service.isSignedIn else { return }
        let playlistId = browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : browseId
        guard let added = try? await service.addToPlaylist(playlistId: playlistId, videoIds: [song.videoId]) else {
            return
        }
        libraryStale = true
        updatePage(browseId) { page in
            page.suggestedSongs.removeAll { $0.videoId == song.videoId }
        }
        appendToOpenPlaylist(browseId, song: song, setVideoId: added[song.videoId])
    }

    /// Puts `song` at the end of the open playlist page — where YouTube puts it. An empty playlist
    /// counts as open (its "No tracks here" is replaced); a failed or loading page is left alone.
    func appendToOpenPlaylist(_ browseId: String, song: Song, setVideoId: String?) {
        updatePage(browseId) { page in
            let songs: [Song]
            switch page.songs {
            case .success(let loaded): songs = loaded
            case .error(let message) where message == L10n.noTracksHere: songs = []
            default: return
            }
            guard !songs.contains(where: { $0.videoId == song.videoId }) else { return }
            var row = song
            row.setVideoId = setVideoId
            if row.thumbnailUrl == nil { row.thumbnailUrl = page.thumbnailUrl }
            page.songs = .success(songs + [row])
        }
    }

    /// Renames a playlist and restates the name everywhere it is drawn: the picker, the library
    /// card, and its open page.
    func renamePlaylist(_ playlist: UserPlaylist, to title: String) async {
        guard service.isSignedIn else { return }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != playlist.title else { return }
        guard (try? await service.renamePlaylist(playlistId: playlist.playlistId, title: name)) != nil else { return }
        playlists = playlists.map { entry in
            guard entry.playlistId == playlist.playlistId else { return entry }
            var renamed = entry
            renamed.title = name
            return renamed
        }
        editPlaylistShelf { items in
            items.map { item in
                guard item.browseId == playlist.browseId else { return item }
                var renamed = item
                renamed.title = name
                return renamed
            }
        }
        updatePage(playlist.browseId) { $0.title = name }
        libraryStale = true
    }

    func deletePlaylist(_ playlist: UserPlaylist) async {
        guard service.isSignedIn else { return }
        guard (try? await service.deletePlaylist(playlistId: playlist.playlistId)) != nil else { return }
        playlists.removeAll { $0.playlistId == playlist.playlistId }
        editPlaylistShelf { items in items.filter { $0.browseId != playlist.browseId } }
        // Its page may be the one open; a deleted playlist has nothing left to show.
        pages[playlist.browseId] = nil
        pageRevisions[playlist.browseId] = nil
        playlistReorders[playlist.browseId] = nil
        pageContinuations[playlist.browseId] = nil
        closePages(playlist.browseId)
        libraryStale = true
    }

    func page(_ browseId: String) -> DetailPage? { pages[browseId] }

    func updatePage(_ browseId: String, _ change: (inout DetailPage) -> Void) {
        guard var page = pages[browseId] else { return }
        let previousSongs = page.songs
        change(&page)
        pages[browseId] = page
        if page.songs != previousSongs {
            pageRevisions[browseId, default: 0] += 1
        }
    }

    /// Opens a page: drawn at once from what the card or row knew, then filled in (MainViewModel's
    /// `openDetail`), and a long track list followed to its end behind the reader (`fillIn`).
    func openPage(_ browseId: String, seed: BrowseItem?, type fallback: BrowseType) async {
        let type = BrowseType.of(browseId: browseId, fallback: seed?.type ?? fallback)
        let generation = (pageGeneration[browseId] ?? 0) + 1
        pageGeneration[browseId] = generation
        pageRevisions[browseId, default: 0] += 1
        pageContinuations[browseId] = nil
        let title = seed?.title ?? pages[browseId]?.title ?? ""
        let subtitle = seed?.subtitle ?? pages[browseId]?.subtitle ?? ""
        let thumbnail = seed?.thumbnailUrl ?? pages[browseId]?.thumbnailUrl
        pages[browseId] = DetailPage(
            browseId: browseId, title: title, subtitle: subtitle, thumbnailUrl: thumbnail, songs: .loading, type: type)

        var loaded = DetailPage(
            browseId: browseId, title: title, subtitle: subtitle, thumbnailUrl: thumbnail, songs: .loading, type: type)
        var more: String?
        if let downloaded = service.downloadedPlaylistSongs(browseId) {
            loaded.songs = downloaded.isEmpty ? .error(L10n.downloadedPlaylistEmpty) : .success(downloaded)
        } else if LocalBrowseID.isCataloguePlaylist(browseId) {
            if let imported = service.importedCataloguePlaylist(browseId: browseId) {
                if title.isEmpty { loaded.title = imported.title }
                if subtitle.isEmpty { loaded.subtitle = imported.subtitle }
                if loaded.thumbnailUrl == nil { loaded.thumbnailUrl = imported.thumbnailUrl }
                loaded.songs =
                    imported.tracks.isEmpty
                    ? .error(L10n.noTracksHere) : .success(imported.tracks.withArtwork(loaded.thumbnailUrl))
            } else {
                loaded.songs = .error(L10n.noTracksHere)
            }
        } else if type == .artist {
            do {
                let artist = try await service.artistPage(browseId)
                loaded.sections = artist.sections
                if let art = artist.thumbnailUrl { loaded.thumbnailUrl = art }
                if let name = artist.name, !name.isEmpty { loaded.title = name }
                loaded.description = artist.description
                loaded.subscriberCountText = artist.subscriberCountText
                loaded.monthlyListenerCount = artist.monthlyListenerCount
                loaded.subscription = artist.subscription
                loaded.songs =
                    artist.songs.isEmpty
                    ? .error(L10n.noTracksHere) : .success(artist.songs.withArtwork(thumbnail ?? artist.thumbnailUrl))
            } catch is CancellationError {
                return
            } catch {
                loaded.songs = .error(error.localizedDescription)
            }
        } else {
            do {
                let listener = service.listenerKey
                let first = try await service.browseSongs(browseId)
                if let owned = first.owned { setPlaylistOwned(browseId, owned, askedBy: listener) }
                if let header = first.header {
                    if title.isEmpty { loaded.title = header.title }
                    // Album cards often carry only the artist; the header adds the year.
                    if type == .album, !header.subtitle.isEmpty {
                        loaded.subtitle = header.subtitle
                    } else if subtitle.isEmpty {
                        loaded.subtitle = header.subtitle
                    }
                    if thumbnail == nil { loaded.thumbnailUrl = header.thumbnailUrl }
                }
                loaded.description = first.description
                if first.songs.isEmpty {
                    loaded.songs = .error(L10n.noTracksHere)
                } else {
                    more = first.continuation
                    loaded.suggestedSongs = first.suggested.withArtwork(loaded.thumbnailUrl)
                    loaded.library = first.library
                    loaded.songs = .success(first.songs.withArtwork(loaded.thumbnailUrl))
                }
            } catch is CancellationError {
                return
            } catch {
                loaded.songs = .error(error.localizedDescription)
            }
        }
        guard pageGeneration[browseId] == generation else { return }
        let normalizedMore = more.flatMap { token -> String? in
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if type != .artist, case .success = loaded.songs {
            pageContinuations[browseId] = PageContinuationState(
                generation: generation,
                nextToken: normalizedMore,
                isExhausted: normalizedMore == nil
            )
        }
        pages[browseId] = loaded
        pageRevisions[browseId, default: 0] += 1
        if let normalizedMore { await fillIn(browseId, token: normalizedMore, generation: generation) }
    }

    /// Hands the active continuation token and coalesced page loader to ``PlaybackQueueController``
    /// when starting playback from a partially paged release.
    func playbackContinuation(for browseId: String) -> QueueContinuation.Source? {
        guard let state = pageContinuations[browseId],
            state.generation == pageGeneration[browseId],
            !state.isExhausted,
            let nextToken = state.nextToken
        else { return nil }
        let generation = state.generation
        return QueueContinuation.Source(
            browseId: browseId,
            nextToken: nextToken,
            seenTokens: state.seenTokens,
            loadPage: { [weak self] token in
                guard let self else { throw CancellationError() }
                return try await self.loadContinuationPage(browseId: browseId, token: token, generation: generation)
            }
        )
    }

    /// Follows a page's continuations, appending each to what is already on screen; stops when the
    /// page is reopened, a token fails, or a page adds nothing new (a feed looping back on itself).
    private func fillIn(_ browseId: String, token: String, generation: Int) async {
        var next: String? = token
        while let current = next {
            guard !Task.isCancelled, pageGeneration[browseId] == generation else { return }
            guard
                let resolved = try? await fetchContinuationPage(
                    browseId: browseId, token: current, generation: generation)
            else { return }
            guard !Task.isCancelled, pageGeneration[browseId] == generation else { return }
            next = resolved.continuation
        }
    }

    private func loadContinuationPage(
        browseId: String, token: String, generation: Int
    ) async throws -> QueueContinuation.Page {
        try await fetchContinuationPage(browseId: browseId, token: token, generation: generation)
    }

    private func fetchContinuationPage(
        browseId: String, token: String, generation: Int
    ) async throws -> QueueContinuation.Page {
        guard pageGeneration[browseId] == generation, var state = pageContinuations[browseId],
            state.generation == generation
        else {
            let fetched = try await service.moreSongs(token)
            return QueueContinuation.Page(songs: fetched.songs, continuation: fetched.continuation)
        }
        if let cached = state.resolvedPages[token] {
            return cached
        }
        if let running = state.inFlight, running.token == token {
            return try await awaitContinuationTask(
                running.task, token: token, browseId: browseId, generation: generation)
        }
        if state.seenTokens.contains(token) {
            state.nextToken = nil
            state.isExhausted = true
            pageContinuations[browseId] = state
            return QueueContinuation.Page(songs: [], continuation: nil)
        }

        let service = self.service
        let task = Task { @MainActor in
            try await service.moreSongs(token)
        }
        state.inFlight = (token, task)
        pageContinuations[browseId] = state
        return try await awaitContinuationTask(task, token: token, browseId: browseId, generation: generation)
    }

    private func awaitContinuationTask(
        _ task: Task<YTMusicRepository.SongPage, Error>,
        token: String,
        browseId: String,
        generation: Int
    ) async throws -> QueueContinuation.Page {
        let fetched: YTMusicRepository.SongPage
        do {
            fetched = try await task.value
        } catch {
            if pageContinuations[browseId]?.generation == generation,
                pageContinuations[browseId]?.inFlight?.token == token
            {
                pageContinuations[browseId]?.inFlight = nil
            }
            throw error
        }

        guard pageGeneration[browseId] == generation else {
            return QueueContinuation.Page(songs: fetched.songs, continuation: fetched.continuation)
        }
        if pageContinuations[browseId]?.inFlight?.token == token {
            pageContinuations[browseId]?.inFlight = nil
        }
        return applyContinuationPage(fetched, token: token, browseId: browseId, generation: generation)
    }

    private func applyContinuationPage(
        _ fetched: YTMusicRepository.SongPage, token: String, browseId: String, generation: Int
    ) -> QueueContinuation.Page {
        guard pageGeneration[browseId] == generation,
            var state = pageContinuations[browseId],
            state.generation == generation
        else {
            return QueueContinuation.Page(songs: fetched.songs, continuation: fetched.continuation)
        }
        if let alreadyResolved = state.resolvedPages[token] {
            return alreadyResolved
        }
        guard state.seenTokens.insert(token).inserted else {
            state.nextToken = nil
            state.isExhausted = true
            pageContinuations[browseId] = state
            return QueueContinuation.Page(songs: [], continuation: nil)
        }

        guard let page = pages[browseId], let existing = page.songs.value else {
            let empty = QueueContinuation.Page(songs: fetched.songs, continuation: nil)
            state.resolvedPages[token] = empty
            state.nextToken = nil
            state.isExhausted = true
            pageContinuations[browseId] = state
            return empty
        }
        var seenEntries = PlaylistEntryDeduplicator(existing: existing)
        let added = fetched.songs.filter { seenEntries.accept($0) }.withArtwork(page.thumbnailUrl)
        var knownSuggested = Set(page.suggestedSongs.map(\.videoId))
        let addedSuggested = fetched.suggested
            .filter { !seenEntries.containsVideoId($0.videoId) && knownSuggested.insert($0.videoId).inserted }
            .withArtwork(page.thumbnailUrl)
        if added.isEmpty && addedSuggested.isEmpty {
            let loopEnd = QueueContinuation.Page(songs: fetched.songs.withArtwork(page.thumbnailUrl), continuation: nil)
            state.resolvedPages[token] = loopEnd
            state.nextToken = nil
            state.isExhausted = true
            pageContinuations[browseId] = state
            return loopEnd
        }
        updatePage(browseId) { page in
            page.songs = .success(existing + added)
            page.suggestedSongs += addedSuggested
        }
        let next = fetched.continuation.flatMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let effectiveNext: String?
        if let next, !state.seenTokens.contains(next) {
            effectiveNext = next
            state.nextToken = next
            state.isExhausted = false
        } else {
            effectiveNext = nil
            state.nextToken = nil
            state.isExhausted = true
        }
        let resolved = QueueContinuation.Page(
            songs: fetched.songs.withArtwork(page.thumbnailUrl),
            continuation: effectiveNext
        )
        state.resolvedPages[token] = resolved
        pageContinuations[browseId] = state
        return resolved
    }

    /// Saves the release to the library or takes it out — optimistic, rolled back if YouTube
    /// refuses; a page YouTube never offered to save has no control and this is a no-op.
    func toggleLibrary(_ browseId: String) async {
        guard service.isSignedIn, let current = pages[browseId]?.library else { return }
        let target = !current.saved
        updatePage(browseId) { $0.library?.saved = target }
        do {
            try await service.setSaved(playlistId: current.playlistId, saved: target)
            libraryStale = true
        } catch {
            updatePage(browseId) { $0.library?.saved = current.saved }
        }
    }

    // MARK: - Playlist reordering

    /// True only when the signed-in listener is confirmed to own a remote user playlist at `browseId`.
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

    /// True once all continuation pages of the active generation have finished loading.
    func areAllPlaylistPagesLoaded(_ browseId: String) -> Bool {
        guard let state = pageContinuations[browseId],
            state.generation == pageGeneration[browseId],
            state.isExhausted,
            state.nextToken == nil,
            state.inFlight == nil
        else { return false }
        return true
    }

    /// Current owner + revision + canonical `setVideoId` snapshot for `browseId`, or nil when the
    /// playlist is not editable (unowned, incomplete pages, fewer than 2 rows, or missing/duplicate `setVideoId`s).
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
        areAllPlaylistPagesLoaded(browseId) ? nil : L10n.playlistOrderLoadingAll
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

    /// Starts owner-only reorder editing from the canonical server track list (independent of display `SongSort`).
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

    /// Sends the minimal LIS move plan sequentially. If any move fails (including partial server saves),
    /// automatically refetches the authoritative server playlist order across all pages and surfaces the error.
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
                playlistReorders[browseId]?.errorMessage = L10n.playlistOrderChanged
                notify(L10n.playlistOrderChanged, AppSymbol.error)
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
                    error.localizedDescription.isEmpty ? L10n.playlistOrderSaveFailed : error.localizedDescription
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
            playlistReorders[browseId]?.errorMessage = L10n.playlistOrderChanged
            notify(L10n.playlistOrderChanged, AppSymbol.error)
            return false
        }

        updatePage(browseId) { $0.songs = .success(session.draftSongs) }
        libraryStale = true
        playlistReorders[browseId] = nil
        notify(L10n.playlistOrderSaved, AppSymbol.check)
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
            updated.songs = authoredSongs.isEmpty ? .error(L10n.noTracksHere) : .success(authoredSongs)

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

/// Deduplicates playlist rows across continuation boundaries by unique `setVideoId`, falling back to
/// `videoId` only when a row has no `setVideoId`.
private struct PlaylistEntryDeduplicator {
    private var videoIds: Set<String> = []
    private var setVideoIds: Set<String> = []

    init(existing: [Song] = []) {
        for song in existing { _ = accept(song) }
    }

    mutating func accept(_ song: Song) -> Bool {
        if let raw = song.setVideoId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard setVideoIds.insert(raw).inserted else { return false }
            videoIds.insert(song.videoId)
            return true
        }
        return videoIds.insert(song.videoId).inserted
    }

    func containsVideoId(_ videoId: String) -> Bool {
        videoIds.contains(videoId)
    }
}
