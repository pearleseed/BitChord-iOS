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

    /// Creates a playlist, seeded with the tracks that opened the picker in the same request, so it
    /// can't half-succeed into an empty playlist (MainViewModel's `createPlaylist`).
    func createPlaylist(title: String, privacy: PlaylistPrivacy, songs: [Song]) async {
        guard service.isSignedIn else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? L10n.newPlaylist : trimmed
        let listener = service.listenerKey
        guard
            let playlistId = try? await service.createPlaylist(
                title: name, privacy: privacy, videoIds: songs.map(\.videoId)),
            listener == service.listenerKey
        else { return }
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
        pageContinuations[playlist.browseId] = nil
        closePages(playlist.browseId)
        libraryStale = true
    }

    func page(_ browseId: String) -> DetailPage? { pages[browseId] }

    func updatePage(_ browseId: String, _ change: (inout DetailPage) -> Void) {
        guard var page = pages[browseId] else { return }
        change(&page)
        pages[browseId] = page
    }

    /// Opens a page: drawn at once from what the card or row knew, then filled in (MainViewModel's
    /// `openDetail`), and a long track list followed to its end behind the reader (`fillIn`).
    func openPage(_ browseId: String, seed: BrowseItem?, type fallback: BrowseType) async {
        let type = BrowseType.of(browseId: browseId, fallback: seed?.type ?? fallback)
        let generation = (pageGeneration[browseId] ?? 0) + 1
        pageGeneration[browseId] = generation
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
        var known = Set(existing.map(\.videoId))
        let added = fetched.songs.filter { known.insert($0.videoId).inserted }.withArtwork(page.thumbnailUrl)
        var knownSuggested = Set(page.suggestedSongs.map(\.videoId))
        let addedSuggested = fetched.suggested
            .filter { !known.contains($0.videoId) && knownSuggested.insert($0.videoId).inserted }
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
}
