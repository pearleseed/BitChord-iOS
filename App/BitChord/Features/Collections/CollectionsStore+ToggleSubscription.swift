import BitChordCore
import Downloads
import Foundation
import InnerTube
import Observation
import Replay

extension CollectionsStore {

    /// Subscribes to the artist or unsubscribes, the same way. Surviving a refresh is YouTube's:
    /// the page read afterwards states the new answer.
    func toggleSubscription(_ browseId: String) async {
        guard service.isSignedIn, let current = pages[browseId]?.subscription else { return }
        let target = !current.subscribed
        updatePage(browseId) { $0.subscription?.subscribed = target }
        do {
            try await service.setSubscribed(channelId: current.channelId, subscribed: target)
            libraryStale = true
        } catch {
            updatePage(browseId) { $0.subscription?.subscribed = current.subscribed }
        }
    }

    /// Loads the account state behind an opening track menu. A stated LIKE or DISLIKE is taken; the
    /// watch queue's silence is not read as "not liked" (MainViewModel's `loadSongMenu`).
    func loadSongMenu(_ videoId: String) async {
        songMenu = nil
        let generation = likeState.generation
        guard service.isSignedIn, let listener = service.listenerKey,
            let menu = try? await service.songMenu(videoId: videoId),
            listener == service.listenerKey, generation == likeState.generation
        else { return }
        songMenu = menu
        likeState.rememberStated(menu.likeStatus, for: videoId)
    }

    /// What a rating change does beyond the rating (MainViewModel's `setLike`): Liked Music is out of
    /// date; a song no longer liked leaves the lists that exist because it was; and clearing the
    /// heart also takes the song out of the library, since liking and saving are two flags on
    /// YouTube's side and clearing one would leave it saved with no way left to reach it.
    func ratingChanged(_ videoId: String, from previous: LikeStatus, to status: LikeStatus) async {
        guard service.isSignedIn, previous != status else { return }
        libraryStale = true
        if status != .like { dropFromLikedLists(videoId) }
        if previous == .like && status == .indifferent { await forgetFromLibrary(videoId) }
    }

    private func dropFromLikedLists(_ videoId: String) {
        if var page = library.value, page.likedSongs.contains(where: { $0.videoId == videoId }) {
            page.likedSongs.removeAll { $0.videoId == videoId }
            library = .success(page)
        }
        updatePage(YTMusicRepository.likedMusicBrowseId) { page in
            guard let songs = page.songs.value else { return }
            page.songs = .success(songs.filter { $0.videoId != videoId })
        }
    }

    @discardableResult
    private func forgetFromLibrary(_ videoId: String) async -> Bool {
        guard let menu = try? await service.songMenu(videoId: videoId), menu.inLibrary,
            let token = menu.removeFromLibraryToken
        else { return false }
        guard (try? await service.setLibraryStatus(token: token)) != nil else { return false }
        if songMenu != nil { songMenu?.inLibrary = false }
        return true
    }

    func loadReplay() async {
        let loaded = await service.replayCards()
        replayCards = loaded.cards
        replayMemberSince = loaded.memberSince
    }

    /// Loaded on each visit: a page whose subject is what happened most recently must not open on
    /// the state it was in last time.
    func loadHistory() async {
        let listener = service.listenerKey
        if historyListener == listener && historyRemovalPending { return }
        historyListener = listener
        historyRemovalPending = false
        historyGeneration += 1
        let generation = historyGeneration
        guard service.isSignedIn, listener != nil else {
            history = .error(tr(.historySignInRequired))
            return
        }
        history = .loading
        do {
            let entries = try await service.history()
            guard listener == service.listenerKey, generation == historyGeneration else { return }
            showHistory(entries)
        } catch is CancellationError {
            return
        } catch {
            guard listener == service.listenerKey, generation == historyGeneration else { return }
            history = .error(error.localizedDescription)
        }
    }

    private func showHistory(_ entries: [HistoryEntry]) {
        history = entries.isEmpty ? .error(tr(.historyEmpty)) : .success(entries)
    }

    func removableHistoryEntry(_ id: UUID) -> HistoryEntry? {
        guard !historyRemovalPending, service.isSignedIn, let listener = historyListener,
            listener == service.listenerKey
        else { return nil }
        return history.value?.first { $0.id == id && $0.canRemove }
    }

    func removeFromHistory(_ id: UUID) async {
        guard let entry = removableHistoryEntry(id), let entries = history.value else { return }
        let generation = historyGeneration
        historyRemovalPending = true
        defer { if generation == historyGeneration { historyRemovalPending = false } }
        // Keep the exact order until YouTube confirms. A failed refresh must not undo a confirmed deletion.
        do {
            try await service.removeFromHistory(entry)
        } catch {
            guard generation == historyGeneration, historyListener == service.listenerKey else { return }
            notify(tr(.removeFromHistoryFailed), nil)
            return
        }
        guard generation == historyGeneration, historyListener == service.listenerKey else { return }
        showHistory(entries.filter { $0.id != id })
        if let fresh = try? await service.history(), generation == historyGeneration,
            historyListener == service.listenerKey
        {
            showHistory(fresh)
        }
    }

    /// Hands `action` the release's whole track list (MainActivity's `withBrowseSongs`): the rows
    /// already in hand, or the full listing fetched for a card whose page was never opened. Album
    /// rows are stamped with the album's name and every row with where it was queued from.
    func songs(for item: BrowseItem, known: [Song]) async -> Result<[Song], BrowseSongsError> {
        let songs: [Song]
        if !known.isEmpty {
            songs = known
        } else if let local = service.localSongs(item.browseId) {
            guard !local.isEmpty else { return .failure(.message(tr(.noTracksHere))) }
            songs = local
        } else if LocalBrowseID.isLocal(item.browseId) {
            return .failure(.message(tr(.noTracksHere)))
        } else {
            do {
                songs = try await service.allSongs(item.browseId).withArtwork(item.thumbnailUrl)
            } catch {
                let message = error.localizedDescription
                return .failure(.message(message.isEmpty ? tr(.couldntLoadTracks) : message))
            }
        }
        return .success(
            songs.map { song in
                var stamped = song
                if item.type == .album, stamped.albumName == nil { stamped.albumName = item.title }
                stamped.playbackSource = item.title
                stamped.playbackSourceType = .browse
                stamped.playbackSourceId = item.browseId
                return stamped
            })
    }

    enum BrowseSongsError: Error, Equatable {
        case message(String)

        var text: String {
            switch self {
            case .message(let text): return text
            }
        }
    }

    /// Queues a whole release for download, filed under the release (MainActivity's
    /// `startDownload` with a `DownloadTarget`). The release's cover is stamped onto any row that
    /// has none: an album bills its artwork once, in the header, and a row saved without one is a
    /// file with no cover forever.
    func downloadAll(_ songs: [Song], item: BrowseItem) {
        let rows = songs.withArtwork(item.thumbnailUrl)
        let target =
            item.type == .artist
            ? nil
            : DownloadTarget(
                id: item.browseId, title: item.title, subtitle: item.subtitle,
                thumbnailUrl: item.thumbnailUrl, playlist: item.type == .playlist
            )
        enqueueDownloads(rows, target)
    }

    /// One track (the song menu's Download row).
    func download(_ song: Song) {
        enqueueDownloads([song], nil)
    }
}

extension AppRoute {
    /// The browse id a page route shows, for closing a deleted playlist's page.
    var browseId: String? {
        switch self {
        case .album(let id, _), .playlist(let id, _), .artist(let id, _): return id
        default: return nil
        }
    }
}
