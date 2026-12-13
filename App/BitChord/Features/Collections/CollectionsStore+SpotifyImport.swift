import BitChordCore
import Foundation
import InnerTube
import Observation

extension CollectionsStore {
    var importedCataloguePlaylists: [ImportedCataloguePlaylist] {
        _ = importedPlaylistsRevision
        return service.importedCataloguePlaylists
    }

    func importedCataloguePlaylist(_ browseId: String) -> ImportedCataloguePlaylist? {
        service.importedCataloguePlaylist(browseId: browseId)
    }

    /// Saves confirmed YouTube Music catalogue tracks into the local catalogue playlist store
    /// without touching T26 offline downloads or requiring YouTube sign-in.
    @discardableResult
    func saveImportedCataloguePlaylist(
        from preview: SpotifyImportPreview,
        title: String? = nil
    ) -> ImportedCataloguePlaylist? {
        let songs = preview.confirmedSongs
        let rawTitle = (title ?? preview.playlist.title).trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = rawTitle.isEmpty ? preview.playlist.title : rawTitle
        return saveImportedPlaylist(
            title: resolvedTitle,
            subtitle: preview.playlist.subtitle,
            sourceURL: preview.playlist.sourceURL.absoluteString,
            sourcePlaylistId: preview.playlist.id,
            thumbnailUrl: preview.playlist.thumbnailUrl,
            songs: songs
        )
    }

    /// Saves confirmed YouTube Music catalogue songs into the local catalogue playlist store.
    @discardableResult
    func saveImportedPlaylist(
        title: String,
        subtitle: String = "",
        sourceURL: String? = nil,
        sourcePlaylistId: String? = nil,
        thumbnailUrl: String? = nil,
        songs: [Song]
    ) -> ImportedCataloguePlaylist? {
        guard !songs.isEmpty else { return nil }
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !resolvedTitle.isEmpty else { return nil }
        let resolvedSubtitle =
            subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? L10n.songCountPlural(songs.count)
            : subtitle
        guard
            let saved = service.saveImportedCataloguePlaylist(
                title: resolvedTitle,
                subtitle: resolvedSubtitle,
                sourceURL: sourceURL,
                sourcePlaylistId: sourcePlaylistId,
                thumbnailUrl: thumbnailUrl ?? songs.first?.thumbnailUrl,
                tracks: songs
            )
        else { return nil }
        importedPlaylistsRevision += 1
        notify(L10n.spotifyImportedNotice(saved.title, saved.tracks.count), AppSymbol.playlistAdd)
        return saved
    }

    func renameImportedCataloguePlaylist(_ playlist: ImportedCataloguePlaylist, to title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != playlist.title else { return }
        guard service.renameImportedCataloguePlaylist(id: playlist.id, to: name) else { return }
        importedPlaylistsRevision += 1
        updatePage(playlist.browseId) { $0.title = name }
    }

    func deleteImportedCataloguePlaylist(_ playlist: ImportedCataloguePlaylist) {
        guard service.deleteImportedCataloguePlaylist(id: playlist.id) else { return }
        importedPlaylistsRevision += 1
        pages[playlist.browseId] = nil
        pageRevisions[playlist.browseId] = nil
        pageContinuations[playlist.browseId] = nil
        closePages(playlist.browseId)
    }

    /// Loads library playlists and resolves ownership so import targets only offer owned YouTube playlists.
    func loadOwnedPlaylists() async -> [UserPlaylist] {
        guard service.isSignedIn else { return [] }
        await loadPlaylists()
        let unresolved = playlists.map(\.browseId).filter { playlistOwned[$0] == nil }
        for browseId in unresolved {
            guard !Task.isCancelled else { break }
            await resolvePlaylistOwnership(browseId)
        }
        return playlists.filter { editablePlaylist($0.browseId) != nil }
    }
}

/// Coordinates public Spotify playlist link validation, loading, track review, and confirmed saving.
@MainActor
@Observable
final class SpotifyImportModel {
    enum LoadingStage: Equatable, Sendable {
        case fetchingPlaylist
        case matchingTracks(count: Int)
    }

    enum Phase: Equatable {
        case input
        case loading(LoadingStage)
        case preview(SpotifyImportPreview)
    }

    enum DestinationChoice: Hashable, Sendable {
        case local
        case newYouTubePlaylist
        case existingYouTubePlaylist
    }

    enum SaveOutcome: Equatable {
        case local(ImportedCataloguePlaylist)
        case youtubeNew(UserPlaylist)
        case youtubeExisting(UserPlaylist, QueueSelection.DestinationCounts)
    }

    @ObservationIgnored let store: CollectionsStore
    @ObservationIgnored private var previewTask: Task<Void, Never>?

    var linkInput = ""
    var phase: Phase = .input
    var playlistTitle = ""
    var destination: DestinationChoice = .local
    var newPlaylistPrivacy: PlaylistPrivacy = .private
    var selectedOwnedPlaylistId: String?
    var isLoadingOwnedPlaylists = false
    var isSaving = false
    var errorMessage: String?

    init(store: CollectionsStore) {
        self.store = store
    }

    var preview: SpotifyImportPreview? {
        if case .preview(let current) = phase { return current }
        return nil
    }

    var resolvedTitle: String {
        let trimmed = playlistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return preview?.playlist.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var ownedPlaylists: [UserPlaylist] {
        guard store.service.isSignedIn else { return [] }
        return store.playlists.filter { store.editablePlaylist($0.browseId) != nil }
    }

    var selectedOwnedPlaylist: UserPlaylist? {
        guard let selectedOwnedPlaylistId else { return nil }
        return ownedPlaylists.first { $0.playlistId == selectedOwnedPlaylistId }
    }

    var canSave: Bool {
        guard let preview, !preview.confirmedSongs.isEmpty, !resolvedTitle.isEmpty, !isSaving else {
            return false
        }
        switch destination {
        case .local:
            return true
        case .newYouTubePlaylist:
            return store.service.isSignedIn
        case .existingYouTubePlaylist:
            return store.service.isSignedIn && selectedOwnedPlaylist != nil
        }
    }

    func startPreview() {
        previewTask?.cancel()
        let link = linkInput
        previewTask = Task { @MainActor [weak self] in
            await self?.loadPreview(from: link)
        }
    }

    func loadPreview(from link: String) async {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SpotifyImport.parsePlaylistLink(trimmed) != nil else {
            errorMessage = SpotifyImportError.invalidURL.localizedDescription
            phase = .input
            return
        }

        errorMessage = nil
        phase = .loading(.fetchingPlaylist)
        do {
            let playlist = try await store.service.fetchPublicSpotifyPlaylist(from: trimmed)
            guard !Task.isCancelled else {
                phase = .input
                return
            }
            phase = .loading(.matchingTracks(count: playlist.tracks.count))
            let matchedPreview = try await store.service.spotifyImportPreview(for: playlist)
            guard !Task.isCancelled else {
                phase = .input
                return
            }
            playlistTitle = matchedPreview.playlist.title
            phase = .preview(matchedPreview)
            if store.service.isSignedIn {
                await refreshOwnedPlaylists()
            }
        } catch is CancellationError {
            if case .loading = phase { phase = .input }
        } catch {
            errorMessage = error.localizedDescription
            phase = .input
        }
    }

    func refreshOwnedPlaylists() async {
        guard store.service.isSignedIn else { return }
        isLoadingOwnedPlaylists = true
        defer { isLoadingOwnedPlaylists = false }
        let owned = await store.loadOwnedPlaylists()
        if selectedOwnedPlaylistId == nil || !owned.contains(where: { $0.playlistId == selectedOwnedPlaylistId }) {
            selectedOwnedPlaylistId = owned.first?.playlistId
        }
    }

    func toggleMatchedRow(id: String) {
        guard var current = preview, let index = current.rows.firstIndex(where: { $0.id == id }) else { return }
        if case .matched(let song, _) = current.rows[index].status {
            current.rows[index].selectedSong = current.rows[index].selectedSong == nil ? song : nil
            phase = .preview(current)
            errorMessage = nil
        }
    }

    func selectCandidate(_ song: Song?, forRowID id: String) {
        guard var current = preview, let index = current.rows.firstIndex(where: { $0.id == id }) else { return }
        current.rows[index].selectedSong = song
        phase = .preview(current)
        errorMessage = nil
    }

    /// Cancels any in-flight preview work without writing to local or YouTube stores.
    func cancel() {
        previewTask?.cancel()
        previewTask = nil
        if case .loading = phase { phase = .input }
    }

    func resetToInput() {
        previewTask?.cancel()
        previewTask = nil
        errorMessage = nil
        phase = .input
    }

    @discardableResult
    func confirmSave() async -> SaveOutcome? {
        guard let current = preview else { return nil }
        let confirmed = current.confirmedSongs
        guard !confirmed.isEmpty else {
            errorMessage = L10n.spotifyNoConfirmedTracks
            return nil
        }
        guard !isSaving, !Task.isCancelled else { return nil }

        let title = resolvedTitle
        guard !title.isEmpty else { return nil }
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }

        switch destination {
        case .local:
            guard let saved = store.saveImportedCataloguePlaylist(from: current, title: title) else {
                errorMessage = L10n.spotifyImportFailed
                return nil
            }
            return .local(saved)

        case .newYouTubePlaylist:
            guard store.service.isSignedIn,
                let created = await store.createPlaylistWithResult(
                    title: title, privacy: newPlaylistPrivacy, songs: confirmed)
            else {
                errorMessage = L10n.spotifyImportFailed
                return nil
            }
            store.notify(L10n.spotifyImportedNotice(created.title, confirmed.count), AppSymbol.playlistAdd)
            return .youtubeNew(created)

        case .existingYouTubePlaylist:
            guard store.service.isSignedIn,
                let target = selectedOwnedPlaylist,
                store.editablePlaylist(target.browseId) != nil,
                let counts = await store.addQueueSongs(confirmed, to: [target])
            else {
                errorMessage = L10n.spotifyImportFailed
                return nil
            }
            if counts.added > 0 {
                store.notify(L10n.spotifyImportedNotice(target.title, counts.added), AppSymbol.playlistAdd)
                return .youtubeExisting(target, counts)
            }
            if counts.failed > 0 {
                errorMessage = L10n.spotifyImportFailed
                return nil
            }
            store.notify(L10n.playlistSaveCounts(counts.added, counts.skipped, counts.failed), AppSymbol.playlistAdd)
            return .youtubeExisting(target, counts)
        }
    }
}
