import BitChordCore
import Downloads
import Foundation
import InnerTube
import Observation
import PlaybackQueue
import Replay

extension CollectionsStore {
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

    func createPlaylist(title: String, privacy: PlaylistPrivacy, songs: [Song]) async {
        _ = await createPlaylistWithResult(title: title, privacy: privacy, songs: songs)
    }

    @discardableResult
    func createPlaylistWithResult(title: String, privacy: PlaylistPrivacy, songs: [Song]) async -> UserPlaylist? {
        guard service.isSignedIn, !Task.isCancelled else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? tr(.newPlaylist) : trimmed
        let listener = service.listenerKey
        guard
            let playlistId = try? await service.createPlaylist(
                title: name, privacy: privacy, videoIds: songs.map(\.videoId)),
            listener == service.listenerKey
        else { return nil }
        let created = UserPlaylist(
            playlistId: playlistId,
            title: name,
            subtitle: songs.isEmpty ? "" : tr(.songCountPlural(songs.count)),
            thumbnailUrl: songs.first?.thumbnailUrl
        )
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

    func appendToOpenPlaylist(_ browseId: String, song: Song, setVideoId: String?) {
        updatePage(browseId) { page in
            let songs: [Song]
            switch page.songs {
            case .success(let loaded): songs = loaded
            case .error(let message) where message == tr(.noTracksHere): songs = []
            default: return
            }
            guard !songs.contains(where: { $0.videoId == song.videoId }) else { return }
            var row = song
            row.setVideoId = setVideoId
            if row.thumbnailUrl == nil { row.thumbnailUrl = page.thumbnailUrl }
            page.songs = .success(songs + [row])
        }
    }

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
        pages[playlist.browseId] = nil
        pageRevisions[playlist.browseId] = nil
        playlistReorders[playlist.browseId] = nil
        pageContinuations[playlist.browseId] = nil
        closePages(playlist.browseId)
        libraryStale = true
    }
}
