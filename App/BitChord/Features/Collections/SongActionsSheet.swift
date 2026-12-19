import BitChordCore
import Downloads
import InnerTube
import Playback
import PlaybackPolicy
import SwiftUI
import Theming
import UniformTypeIdentifiers

/// The song menu (ports ui/components/SongActionsSheet.kt, with the callbacks MainActivity.kt wires
/// into it).
///
/// Painted in the track's own colours. From the top: the track; the player's version and Best Part
/// rows (revert / upgrade quality, song ↔ video, jump to Best Part — only for the playing track
/// opened from the player); the account rows (like, dislike, add to playlist, remove from this
/// playlist on an editable playlist page) — hidden signed out and for a file on the device, which
/// has no YouTube identity to rate; the download row carrying the download's whole life; start
/// radio, play next, add to queue; open album and open artist when the track knows them (resolved on
/// the fly from the player); the player's sleep timer and lyrics offset; share; and the player's
/// copy-log row.
struct SongActionsSheet: View {
    let song: Song
    var historyEntryID: UUID?
    var nowPlaying: NowPlayingModel?

    @Environment(AppModel.self) var model
    @Environment(PlayerController.self) var player
    @Environment(\.dismiss) private var dismiss
    @State private var pickingSleepTimer = false
    @State private var pickingLocalPlaylists = false
    @State private var showingSongInfo = false
    @State private var localPlaylistID: String?
    @State private var links: Song?
    @State private var resolvingLinks = false
    @State private var exportDocument: ExportedAudioDocument?
    @State private var showingFileExporter = false
    @AccessibilityFocusState private var sheetAccessibilityFocused: Bool

}

extension SongActionsSheet {

    var store: CollectionsStore { model.collectionsStore }
    private var downloads: DownloadsContext { model.downloadsContext }

    /// "Opened from the player": the player is up and this is its track. Only that copy of the menu
    /// carries the player's rows (sleep timer, lyrics offset, versions, Best Part, the log).
    var fromPlayer: Bool {
        model.router.nowPlaying.isPresented && player.currentSong?.videoId == song.videoId
    }

    /// A local file or a finished download has no YouTube identity to rate, save, fetch again or
    /// share a link for.
    var isOffline: Bool { song.localUri != nil }

    /// An on-device file or downloaded track eligible for Local Favorites and offline playlists.
    private var isLocalTrack: Bool {
        let isFileURL = song.localUri.flatMap(URL.init(string:))?.isFileURL == true
        return isFileURL || downloads.service.isDownloaded(song.videoId)
    }

    private var albumId: String? { nonEmpty(song.albumId) ?? nonEmpty(links?.albumId) }
    private var artistId: String? { nonEmpty(song.artistId) ?? nonEmpty(links?.artistId) }

    @ViewBuilder
    var body: some View {
        ArtworkPaletteReader(artwork: song.thumbnailUrl, artPixels: ArtworkSize.row) { palette in
            ScrollView {
                VStack(spacing: 0) {
                    if pickingSleepTimer {
                        SleepTimerPicker(accent: palette.accentColor, divider: palette.dividerColor) {
                            pickingSleepTimer = false
                        }
                    } else if pickingLocalPlaylists {
                        LocalPlaylistPickerPanel(
                            song: song, accent: palette.accentColor, divider: palette.dividerColor
                        ) {
                            pickingLocalPlaylists = false
                        }
                    } else if showingSongInfo {
                        SongInfoPanel(
                            song: song, accent: palette.accentColor, divider: palette.dividerColor
                        ) {
                            showingSongInfo = false
                        }
                    } else {
                        rows(palette: palette)
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .adaptiveScrollEdgeEffect(.top)
            .adaptiveSheetBackground {
                TintedSheetBackground(artwork: song.thumbnailUrl, palette: palette)
            }
            .presentationDragIndicator(.visible)
            .tint(palette.accentColor)
        }
        .task(id: song.videoId) {
            // The rating the menu shows is refreshed from YouTube as it opens.
            if !isOffline { await store.loadSongMenu(song.videoId) }
        }
        .task(id: song.videoId) { await resolveLinksIfNeeded() }
        .onAppear {
            if localPlaylistID == nil { localPlaylistID = downloads.activeLocalPlaylistID }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                sheetAccessibilityFocused = true
            }
        }
        .onDisappear {
            downloads.activeLocalPlaylistID = nil
            sheetAccessibilityFocused = false
            // A failure is worth stating once, not again next week.
            if fromPlayer, case .failed = store.service.downloadState(song.videoId) {
                store.service.dismissDownloadFailure(song.videoId)
            }
            AccessibilityNotification.ScreenChanged(nil).post()
        }
        .accessibilityElement(children: .contain)
        .accessibilityFocused($sheetAccessibilityFocused)
        .accessibilityIdentifier("sheet.songActions")
        .inAppLayoutDirection()
        .fileExporter(
            isPresented: $showingFileExporter,
            document: exportDocument,
            contentType: exportDocument?.contentType ?? .audio,
            defaultFilename: exportDocument?.suggestedFileName
        ) { result in
            Self.handleExportCompletion(result, notify: downloads.notify, close: close)
            exportDocument = nil
        }
    }

    @ViewBuilder
    private func rows(palette: ArtworkPalette) -> some View {
        SheetTrackHeader(song: song, subtitleColor: palette.onBackgroundVariantColor)
        SheetDivider(color: palette.dividerColor)

        versionRows(palette: palette)

        if store.service.isSignedIn && !isOffline {
            let status = player.likeStatus(of: song)
            let liked = status == .like
            let disliked = status == .dislike
            SheetActionRow(
                symbol: liked ? AppSymbol.heartFilled : AppSymbol.heart,
                label: liked ? tr(.removeFromLiked) : tr(.like),
                tint: liked ? palette.accentColor : nil, accent: palette.accentColor, identifier: "songActions.like"
            ) {
                // The sheet stays up for a rating: it shows the new state in place.
                Haptics.shared.play(liked ? .toggleOff : .toggleOn)
                let next = player.toggleLike(song)
                Task { await store.ratingChanged(song.videoId, from: status, to: next) }
            }
            SheetActionRow(
                symbol: disliked ? AppSymbol.dislikeFilled : AppSymbol.dislike,
                label: disliked ? tr(.undoDislike) : tr(.dislike),
                tint: disliked ? palette.accentColor : nil, accent: palette.accentColor,
                identifier: "songActions.dislike"
            ) {
                Haptics.shared.play(disliked ? .toggleOff : .toggleOn)
                // Disliking the song that is playing skips it (the player's DislikeSkipPolicy).
                let next = player.toggleDislike(song)
                Task { await store.ratingChanged(song.videoId, from: status, to: next) }
            }
            SheetActionRow(
                symbol: AppSymbol.playlistAdd, label: tr(.addToPlaylist), accent: palette.accentColor,
                identifier: "songActions.addToPlaylist"
            ) {
                // The picker is the next step, replacing this sheet rather than stacking on it.
                model.router.present(.playlistPicker([song]))
            }
            if let id = historyEntryID, store.removableHistoryEntry(id) != nil {
                SheetActionRow(
                    symbol: "clock.badge.xmark", label: tr(.removeFromHistory), accent: palette.accentColor,
                    identifier: "songActions.removeFromHistory"
                ) {
                    close()
                    Task { await store.removeFromHistory(id) }
                }
            }
            if let editable = editablePlaylist {
                SheetActionRow(
                    symbol: "text.badge.minus", label: tr(.removeFromPlaylist), accent: palette.accentColor,
                    identifier: "songActions.removeFromPlaylist"
                ) {
                    close()
                    Task { await store.removeFromPlaylist(editable.browseId, song: song) }
                }
            }
            SheetDivider(color: palette.dividerColor, vertical: 6)
        }

        if isLocalTrack {
            let favorite = downloads.isLocalFavorite(song)
            SheetActionRow(
                symbol: favorite ? AppSymbol.heartFilled : AppSymbol.heart,
                label: favorite ? tr(.removeFromLocalFavorites) : tr(.addToLocalFavorites),
                tint: favorite ? palette.accentColor : nil,
                accent: palette.accentColor,
                identifier: "songActions.localFavorite"
            ) {
                Haptics.shared.play(favorite ? .toggleOff : .toggleOn)
                _ = downloads.toggleLocalFavorite(song)
            }
            SheetActionRow(
                symbol: AppSymbol.playlistAdd,
                label: tr(.addToOfflinePlaylist),
                accent: palette.accentColor,
                identifier: "songActions.localPlaylists"
            ) {
                pickingLocalPlaylists = true
            }
            if let playlistID = localPlaylistID,
                playlistID != LocalPlaylist.favoritesID,
                downloads.contains(song, inLocalPlaylist: playlistID)
            {
                SheetActionRow(
                    symbol: "text.badge.minus",
                    label: tr(.removeFromPlaylist),
                    accent: palette.accentColor,
                    identifier: "songActions.removeFromLocalPlaylist"
                ) {
                    close()
                    downloads.remove(song, fromLocalPlaylist: playlistID)
                }
            }
            let exportEligibility = downloads.service.exportEligibility(for: song)
            SheetActionRow(
                symbol: "square.and.arrow.up",
                label: DownloadsText.exportToFiles,
                value: exportEligibility.isAllowed ? nil : DownloadsText.exportUnavailable,
                accent: palette.accentColor,
                enabled: exportEligibility.isAllowed,
                identifier: "songActions.exportToFiles"
            ) {
                guard case .allowed(let fileURL, let fileName) = downloads.service.exportEligibility(for: song) else {
                    downloads.notify(DownloadsText.exportUnavailable, AppSymbol.error)
                    return
                }
                exportDocument = ExportedAudioDocument(sourceURL: fileURL, suggestedFileName: fileName)
                showingFileExporter = true
            }
            SheetDivider(color: palette.dividerColor, vertical: 6)
        }

        SongDownloadRow(song: song, isOffline: isOffline, accent: palette.accentColor, onStart: closeIfNotFromPlayer)
        SheetActionRow(
            symbol: AppSymbol.radio, label: tr(.startRadio), accent: palette.accentColor,
            identifier: "songActions.radio"
        ) {
            close()
            Task { await player.startRadio(from: song) }
        }
        SheetActionRow(
            symbol: AppSymbol.playNext, label: tr(.playNext), accent: palette.accentColor,
            identifier: "songActions.playNext"
        ) {
            close()
            player.playNext([song])
        }
        SheetActionRow(
            symbol: AppSymbol.addToQueue, label: tr(.addToQueue), accent: palette.accentColor,
            identifier: "songActions.addToQueue"
        ) {
            close()
            player.addToQueue([song])
        }
        if let albumId {
            SheetActionRow(
                symbol: AppSymbol.album, label: tr(.openAlbum), accent: palette.accentColor,
                identifier: "songActions.openAlbum"
            ) {
                // The track's cover stands in for the album's until the page loads its own.
                openPage(
                    .album(
                        browseId: albumId,
                        seed: BrowseItem(
                            browseId: albumId, title: song.albumName ?? song.title,
                            subtitle: song.artist, thumbnailUrl: song.thumbnailUrl, type: .album)))
            }
        } else if resolvingLinks {
            loadingRow(symbol: AppSymbol.album, label: tr(.openAlbum), palette: palette)
        }
        if let artistId {
            SheetActionRow(
                symbol: "person", label: tr(.openArtist), accent: palette.accentColor,
                identifier: "songActions.openArtist"
            ) {
                // Never the track's cover for an artist: that page loads its own picture.
                openPage(
                    .artist(
                        browseId: artistId,
                        seed: BrowseItem(
                            browseId: artistId, title: song.artist, subtitle: tr(.artist),
                            thumbnailUrl: nil, type: .artist)))
            }
        } else if resolvingLinks {
            loadingRow(symbol: "person", label: tr(.openArtist), palette: palette)
        }
        if fromPlayer {
            SheetActionRow(
                symbol: AppSymbol.sleepTimer, label: tr(.sleepTimer), value: sleepTimerStatus,
                accent: palette.accentColor, identifier: "songActions.sleepTimer"
            ) {
                pickingSleepTimer = true
            }
            // Local files use the same lyric clock, so this sits outside the online-only rows.
            SheetActionRow(
                symbol: "slider.horizontal.3", label: tr(.lyricsOffset), accent: palette.accentColor,
                identifier: "songActions.lyricsOffset"
            ) {
                model.router.present(.lyricsOffset)
            }
        }
        if !isOffline, !song.videoId.isEmpty {
            SheetActionRow(
                symbol: "info.circle", label: tr(.songInfo), accent: palette.accentColor,
                identifier: "songActions.songInfo"
            ) {
                showingSongInfo = true
            }
        }
        if !isOffline, !song.videoId.isEmpty, let url = DetailText.shareURL(videoId: song.videoId) {
            ShareLink(item: url, subject: Text(song.title)) {
                SheetActionRowLabel(symbol: AppSymbol.share, label: tr(.share), accent: palette.accentColor)
            }
            .buttonStyle(SheetRowButtonStyle())
            .accessibilityIdentifier("songActions.share")
        }
        if fromPlayer {
            // Last, and only from the player: it is about the track playing now.
            SheetActionRow(
                symbol: "ladybug", label: tr(.copyLog), accent: palette.accentColor, identifier: "songActions.copyLog"
            ) {
                let text = TrackLog.shared.forTrack(song)
                UIPasteboard.general.string = text
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
                player.notice = QueueNotice(message: tr(.logCopiedLineCount(lines)), symbol: nil)
                close()
            }
        }
    }
}

extension SongActionsSheet {

    /// Only the player's copy of a track is ever missing its album and artist ids and backfills them
    /// — a row opened from a list already has whatever it will ever have.
    private func resolveLinksIfNeeded() async {
        guard fromPlayer, !isOffline, song.albumId == nil || song.artistId == nil else { return }
        resolvingLinks = true
        links = try? await model.repository.trackLinks(videoId: song.videoId)
        resolvingLinks = false
    }

    private func closeIfNotFromPlayer() {
        if !fromPlayer { close() }
    }

    func close() {
        model.router.dismissSheet()
        dismiss()
    }
}
