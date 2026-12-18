import BitChordCore
import Foundation
import InnerTube
import PlaybackQueue

extension CollectionsStore {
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
            loaded.songs = downloaded.isEmpty ? .error(tr(.downloadedPlaylistEmpty)) : .success(downloaded)
        } else if LocalBrowseID.isCataloguePlaylist(browseId) {
            if let imported = service.importedCataloguePlaylist(browseId: browseId) {
                if title.isEmpty { loaded.title = imported.title }
                if subtitle.isEmpty { loaded.subtitle = imported.subtitle }
                if loaded.thumbnailUrl == nil { loaded.thumbnailUrl = imported.thumbnailUrl }
                loaded.songs =
                    imported.tracks.isEmpty
                    ? .error(tr(.noTracksHere)) : .success(imported.tracks.withArtwork(loaded.thumbnailUrl))
            } else {
                loaded.songs = .error(tr(.noTracksHere))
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
                    ? .error(tr(.noTracksHere)) : .success(artist.songs.withArtwork(thumbnail ?? artist.thumbnailUrl))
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
                    if type == .album, !header.subtitle.isEmpty {
                        loaded.subtitle = header.subtitle
                    } else if subtitle.isEmpty {
                        loaded.subtitle = header.subtitle
                    }
                    if thumbnail == nil { loaded.thumbnailUrl = header.thumbnailUrl }
                }
                loaded.description = first.description
                if first.songs.isEmpty {
                    loaded.songs = .error(tr(.noTracksHere))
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

struct PlaylistEntryDeduplicator {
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
