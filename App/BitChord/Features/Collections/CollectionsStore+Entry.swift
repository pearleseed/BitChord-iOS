import BitChordCore
import Downloads
import Foundation
import InnerTube
import Observation
import Replay

extension CollectionsStore {

    // MARK: - Registry

    /// Each store beside the model it was made for, held weakly: an identifier is only an address,
    /// and a model made where a released one used to live must not inherit its store (whose service
    /// reaches back into that model unowned).
    struct Entry {
        weak var model: AppModel?
        let store: CollectionsStore
    }

    /// The store for the running app. One per AppModel, made on first use and wired to its player,
    /// router and downloads.
    static func shared(for model: AppModel) -> CollectionsStore {
        let key = ObjectIdentifier(model)
        if let entry = stores[key], entry.model === model { return entry.store }
        stores = stores.filter { $0.value.model != nil }
        let live = LiveCollectionsService(
            repository: model.repository, accounts: model.accounts,
            downloadLibrary: { [unowned model] in model.downloadLibrary },
            downloads: { [unowned model] in model.downloads },
            replayStats: { [unowned model] in model.replayStats },
            canvas: { [unowned model] in model.canvas },
            importedPlaylists: { [unowned model] in model.importedCataloguePlaylists })
        var service: CollectionsService = live
        #if DEBUG
            if CollectionsDemoService.isRequested {
                service = CollectionsDemoService(live: live, repository: model.repository)
            }
        #endif
        let store = CollectionsStore(service: service, likeState: model.likeState)
        store.notify = { [weak model] message, symbol in
            model?.player.notice = QueueNotice(message: message, symbol: symbol)
        }
        // The store itself is weak here: a closure held by the store that captured the store back
        // would outlive every model.
        store.enqueueDownloads = { [weak model, weak store] songs, target in
            guard let model, let store else { return }
            // The queue reports its own progress (the top bar's download button, the manager
            // sheet, each row's badge); the outcome is only what those already show. What they
            // can't show is the hold or batch the tap needs said once, above the mini player
            // (MainActivity's `startDownload` toasts), through the store's own notice seam.
            // The queue this tap lands in is read before it: a hold it's in is the tap's story.
            var scopedTarget = target
            if scopedTarget != nil, scopedTarget?.profileKey == nil {
                scopedTarget?.profileKey = model.accounts.listenerKey
            }
            let holding = model.downloads.isWaitingForWiFi
            let outcome = model.downloads.download(songs, as: scopedTarget)
            if let line = DownloadNotice.make(for: outcome, requested: songs.count, queueHoldingForWiFi: holding) {
                store.notify(line.message, line.symbol)
            }
        }
        store.closePages = { [weak model] browseId in
            guard let router = model?.router else { return }
            for tab in AppTab.allCases {
                let path = router.path(for: tab)
                let kept = path.filter { $0.browseId != browseId }
                if kept.count != path.count { router.setPath(kept, for: tab) }
            }
        }
        stores[key] = Entry(model: model, store: store)
        return store
    }

    /// Puts `store` in place for `model` (tests and the screenshot fixtures).
    static func install(_ store: CollectionsStore, for model: AppModel) {
        stores[ObjectIdentifier(model)] = Entry(model: model, store: store)
    }

    /// Loads the library if it has never been loaded for the listener signed in now.
    func loadLibraryIfNeeded() async {
        guard service.isSignedIn else {
            clearLibrarySnapshots()
            return
        }
        let listener = service.listenerKey
        if libraryFetched, libraryListener == listener, !library.isLoading { return }
        cacheCurrentListener()
        // No `libraryListener != listener` here: after switching away while the other listener's
        // first fetch is still out, `libraryListener` is still this listener but the page on screen
        // is that fetch's spinner. The early return above already covers a loaded page.
        if let listener, let snapshot = librarySnapshots[listener] {
            // Android's `clearListenerState(restoreCached = true)`: the listener's own page is up
            // at once; the fetch below refreshes it behind the reader.
            library = .success(snapshot)
            libraryListener = listener
            libraryFetched = true
            await fetchLibrary()
            return
        }
        await loadLibrary()
    }

    /// Files the outgoing listener's page under their own key as the identity changes
    /// (Android's `cacheCurrentListener()`). The key is `libraryListener` — who the page was
    /// fetched for — so a page in flight for one listener is never filed under another's.
    private func cacheCurrentListener() {
        guard let leaving = libraryListener, leaving != service.listenerKey, let page = library.value else { return }
        librarySnapshots[leaving] = page
    }

    /// Signing out drops every snapshot: nothing that was on screen survives a
    /// sign-out, and whoever signs in next starts from their own fetch.
    private func clearLibrarySnapshots() {
        librarySnapshots.removeAll()
        libraryListener = nil
        libraryFetched = false
        // A write's pending refresh belongs to the listener who left.
        libraryStale = false
        library = .loading
    }

    /// MainViewModel's `loadLibrary`: the spinner, then the feed.
    func loadLibrary() async {
        guard service.isSignedIn else { return }
        library = .loading
        await fetchLibrary()
    }

    /// Pull to refresh: the page stays up while the feed is fetched again.
    func refreshLibrary() async {
        guard service.isSignedIn else { return }
        libraryRefreshing = true
        defer { libraryRefreshing = false }
        await fetchLibrary()
    }

    /// MainViewModel's `onLibraryShown`: the picker's list is refreshed every visit, and a library a
    /// write has made stale is fetched again.
    func libraryShown() async {
        await loadPlaylists()
        guard libraryStale else { return }
        libraryStale = false
        if library.value != nil { await refreshLibrary() }
    }

    private func fetchLibrary() async {
        let listener = service.listenerKey
        let next: LoadState<LibraryPage>
        do {
            var page = try await service.library()
            if let token = page.likedContinuation {
                likedSync?.cancel()
                likedSync = Task { [service] in
                    // Stops rather than seeding one account's likes into the next one's session.
                    guard service.listenerKey == listener else { return }
                    await service.syncLikedMusic(from: token)
                }
            }
            page.likedContinuation = nil
            next = page.isEmpty ? .error(L10n.libraryEmpty) : .success(page)
        } catch is CancellationError {
            return
        } catch {
            next = .error(error.localizedDescription)
        }
        guard listener == service.listenerKey else { return }
        library = next
        libraryListener = listener
        libraryFetched = true
    }

    /// The library feed's Playlists shelf, rewritten by `edit` (MainViewModel's
    /// `editPlaylistShelf`). YouTube's playlist feed is eventually consistent — a fetch fired the
    /// moment an edit returns answers with the state from before it — so every edit restates the
    /// shelf by hand, and the re-fetch waits for `libraryStale`.
    func editPlaylistShelf(_ edit: ([ShelfItem]) -> [ShelfItem]) {
        guard var page = library.value else { return }
        let title = YTMusicRepository.playlistsShelfTitle
        let index = page.shelves.firstIndex { $0.title == title }
        let existing = index.map { page.shelves[$0].items } ?? []
        let items = edit(existing)
        if let index {
            if items == existing { return }
            if items.isEmpty {
                // Emptied by deleting the last playlist: the heading goes, the create tile stays.
                page.shelves.remove(at: index)
            } else {
                page.shelves[index].items = items
            }
        } else {
            guard !items.isEmpty else { return }
            // The account's first playlist: the feed never had a shelf to send, and it leads.
            page.shelves.insert(HomeShelf(title: title, items: items), at: 0)
        }
        library = .success(page)
    }

    /// Android's `clearListenerState`: the playlists and who made them answer "who is asking", so
    /// another listener's are dropped before this one's are read or written. A load still out for
    /// the listener who left never clears `playlistsLoading`, so that goes too.
    private func dropAnotherListenersPlaylists() {
        let listener = service.listenerKey
        guard listener != playlistsListener else { return }
        playlistsListener = listener
        playlistsGeneration += 1
        playlists = []
        playlistsLoading = false
        playlistsLoad = nil
        playlistOwned = [:]
        ownershipInFlight = []
    }

    /// Re-fetched rather than cached for the session: playlists are edited here.
    /// A call while a load is out waits for that load, so whoever reads `playlists` next sees it.
    func loadPlaylists() async {
        dropAnotherListenersPlaylists()
        guard service.isSignedIn else { return }
        if let playlistsLoad { return await playlistsLoad.value }
        let listener = service.listenerKey
        let generation = playlistsGeneration
        playlistsLoading = true
        let load = Task {
            let loaded = try? await service.userPlaylists()
            // A switch while this was out has already dropped it, and may have started the next
            // listener's load.
            guard listener == service.listenerKey, generation == playlistsGeneration else { return }
            if let loaded { playlists = loaded }
            playlistsLoading = false
            playlistsLoad = nil
        }
        playlistsLoad = load
        await load.value
    }

    /// Loads the playlists unless this listener's are already here.
    func loadPlaylistsIfNeeded() async {
        dropAnotherListenersPlaylists()
        if playlists.isEmpty { await loadPlaylists() }
    }

    /// Whether `browseId` is a playlist this account can edit — only ever yes for one confirmed
    /// as the account's own (MainViewModel's `editablePlaylist`). Saved-from-someone-else
    /// playlists are listed exactly like owned ones, so membership alone would offer Rename and
    /// Delete on a stranger's playlist.
    func editablePlaylist(_ browseId: String?) -> UserPlaylist? {
        guard let browseId, playlistsListener == service.listenerKey, playlistOwned[browseId] == true else {
            return nil
        }
        return playlists.first { $0.browseId == browseId }
    }

    /// Finds out who made the playlist at `browseId` if nobody has asked yet — only for playlists
    /// in this library, the only ones that could turn out editable.
    func resolvePlaylistOwnership(_ browseId: String?) async {
        dropAnotherListenersPlaylists()
        guard service.isSignedIn, let browseId else { return }
        guard playlistOwned[browseId] == nil, !ownershipInFlight.contains(browseId) else { return }
        guard playlists.contains(where: { $0.browseId == browseId }) else { return }
        let listener = service.listenerKey
        ownershipInFlight.insert(browseId)
        defer { if listener == service.listenerKey { ownershipInFlight.remove(browseId) } }
        // `try?` flattens: nil is a failed lookup or a page that didn't say, both "ask again later".
        if let owned = try? await service.playlistOwned(browseId), listener == service.listenerKey {
            playlistOwned[browseId] = owned
        }
    }

    /// `listener` is who asked: a verdict that lands after a switch is the last listener's, not this one's.
    func setPlaylistOwned(_ browseId: String, _ owned: Bool, askedBy listener: String?) {
        guard listener == service.listenerKey else { return }
        dropAnotherListenersPlaylists()
        playlistOwned[browseId] = owned
    }

    /// Adds `songs` to `playlist` from the picker. Not optimistic: YouTube has no objection to a
    /// duplicate, so the playlist is checked first (its open page, or a fresh fetch) and a track
    /// already in it is never sent. Returns whether everything was already there, for the notice;
    /// nil when the write failed.
    @discardableResult
    func addToPlaylist(_ playlist: UserPlaylist, songs: [Song]) async -> Bool? {
        guard service.isSignedIn, !songs.isEmpty else { return nil }
        let known: [Song]
        do {
            known = try await allPlaylistSongs(for: playlist.browseId)
        } catch {
            return nil
        }
        let knownIds = Set(known.map(\.videoId))
        let fresh = songs.filter { !knownIds.contains($0.videoId) }
        if fresh.isEmpty { return true }
        do {
            let added = try await service.addToPlaylist(playlistId: playlist.playlistId, videoIds: fresh.map(\.videoId))
            libraryStale = true
            for song in fresh { appendToOpenPlaylist(playlist.browseId, song: song, setVideoId: added[song.videoId]) }
            return false
        } catch {
            return nil
        }
    }
}
