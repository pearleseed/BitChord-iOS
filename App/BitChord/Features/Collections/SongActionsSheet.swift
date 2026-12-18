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
/// Painted in the track's own colours. From the top: the track; the player's version rows (revert /
/// upgrade quality, song ↔ video — only for the playing track opened from the player); the account
/// rows (like, dislike, add to playlist, remove from this playlist on an editable playlist page) —
/// hidden signed out and for a file on the device, which has no YouTube identity to rate; the
/// download row carrying the download's whole life; start radio, play next, add to queue; open
/// album and open artist when the track knows them (resolved on the fly from the player); the
/// player's sleep timer and lyrics offset; share; and the player's copy-log row.
struct SongActionsSheet: View {
    let song: Song
    var historyEntryID: UUID?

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
    /// carries the player's rows (sleep timer, lyrics offset, versions, the log).
    private var fromPlayer: Bool {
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
            if case .failed = store.service.downloadState(song.videoId) {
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

        SongDownloadRow(song: song, isOffline: isOffline, accent: palette.accentColor)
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

    /// The version rows: which recording is playing, answered before anything else on the menu.
    @ViewBuilder
    private func versionRows(palette: ArtworkPalette) -> some View {
        let quality = PlayerQualityMenu.row(
            for: song, openedFromPlayer: fromPlayer,
            currentItem: player.currentSong.map { PlayerQualityMenu.CurrentItem(mediaId: $0.videoId, playbackURI: nil) }
        )
        // Offered from the player outside a party (every member plays the same cut). Android showed
        // it only once the other cut was known to exist; the iOS player looks for it when asked and
        // says so if there is none.
        let offersVersion = fromPlayer && !player.isInParty && !isOffline
        if quality != nil || offersVersion {
            switch quality {
            case .revertToOriginal:
                SheetActionRow(
                    symbol: "arrow.uturn.backward", label: tr(.revertToOriginal), accent: palette.accentColor
                ) {
                    player.revertToOriginal()
                    close()
                }
            case .upgradeQuality(let enabled):
                SheetActionRow(
                    symbol: "sparkles", label: tr(.upgradeQuality), accent: palette.accentColor, enabled: enabled
                ) {
                    player.upgradeQuality()
                    close()
                }
            case nil:
                EmptyView()
            }
            if offersVersion {
                SheetActionRow(
                    symbol: song.isVideo ? AppSymbol.musicNote : "video",
                    label: song.isVideo ? tr(.convertToAudio) : tr(.convertToVideo), accent: palette.accentColor
                ) {
                    close()
                    Task { await player.switchVersion() }
                }
            }
            SheetDivider(color: palette.dividerColor, vertical: 6)
        }
    }

    private func loadingRow(symbol: String, label: String, palette: ArtworkPalette) -> some View {
        SheetActionRowLabel(
            symbol: symbol, label: label, enabled: false, trailing: AnyView(ProgressView().controlSize(.small)))
    }
}

extension SongActionsSheet {

    /// "Remove from this playlist": only on a playlist page the account can edit, for a row that
    /// carries the per-entry id a removal is expressed in, and never from the player.
    private var editablePlaylist: UserPlaylist? {
        guard !fromPlayer, song.setVideoId != nil else { return nil }
        guard let top = model.router.path(for: model.router.selectedTab).last, case .playlist(let browseId, _) = top
        else { return nil }
        return store.editablePlaylist(browseId)
    }

    private var sleepTimerStatus: String? {
        guard let timer = player.sleepTimer else { return nil }
        if timer.afterTrack { return tr(.afterThisSong) }
        guard let remaining = player.sleepTimerRemaining else { return nil }
        let seconds = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Only the player's copy of a track is ever missing its album and artist ids and backfills them
    /// — a row opened from a list already has whatever it will ever have.
    private func resolveLinksIfNeeded() async {
        guard fromPlayer, !isOffline, song.albumId == nil || song.artistId == nil else { return }
        resolvingLinks = true
        links = try? await model.repository.trackLinks(videoId: song.videoId)
        resolvingLinks = false
    }

    static func handleExportCompletion(
        _ result: Result<URL, Error>,
        notify: (String, String?) -> Void,
        close: () -> Void
    ) {
        switch result {
        case .success(let exportedURL):
            notify(DownloadsText.exportedToFiles(exportedURL.lastPathComponent), "checkmark.circle")
            close()
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled && !(error is CancellationError) {
                notify(tr(.exportFailed(error.localizedDescription)), AppSymbol.error)
                close()
            }
        }
    }

    func close() {
        model.router.dismissSheet()
        dismiss()
    }

    /// Navigating takes the player down with the sheet, or the page lands behind a still-covering
    /// player.
    private func openPage(_ route: AppRoute) {
        close()
        model.router.nowPlaying.close()
        model.router.open(route)
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

private struct LocalPlaylistPickerPanel: View {
    let song: Song
    let accent: Color
    let divider: Color
    let onBack: () -> Void

    @Environment(AppModel.self) private var model
    @State private var creating = false
    @State private var newName = ""
    @FocusState private var focused: Bool

    private var downloads: DownloadsContext { DownloadsContext.shared(for: model) }

    var body: some View {
        VStack(spacing: 0) {
            if creating {
                VStack(spacing: 0) {
                    SheetPanelHeader(title: tr(.newPlaylist), subtitle: tr(.savedOnThisDevice)) {
                        creating = false
                    }
                    SheetDivider(color: divider)
                    PillNameField(
                        placeholder: tr(.playlistName), text: $newName, focused: $focused, onSubmit: createPlaylist)
                    Button(action: createPlaylist) {
                        Text(tr(.createPlaylist))
                            .font(CollectionsType.title)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .buttonBorderShape(.capsule)
                    .tint(accent)
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .padding(.horizontal, 22)
                    .accessibilityIdentifier("localPicker.create")
                    Spacer(minLength: 24)
                }
                .onAppear { focused = true }
            } else {
                SheetPanelHeader(title: tr(.offlinePlaylists), subtitle: tr(.savedOnThisDevice), onBack: onBack)
                SheetDivider(color: divider)
                SheetActionRow(
                    symbol: AppSymbol.plus, label: tr(.newPlaylist), accent: accent,
                    identifier: "localPicker.newPlaylist"
                ) {
                    creating = true
                    focused = true
                }
                let named = downloads.service.localPlaylists.namedPlaylists
                if named.isEmpty {
                    Text(tr(.noPlaylistsYet))
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 18)
                } else {
                    SheetDivider(color: divider, vertical: 6)
                    let present = downloads.service.presentTrackIDs
                    ForEach(named) { playlist in
                        let selected = downloads.contains(song, inLocalPlaylist: playlist.id)
                        let visibleCount =
                            present.isEmpty
                            ? playlist.trackIDs.count
                            : LocalPlaylistIndex.visibleIDs(saved: playlist.trackIDs, present: Array(present)).count
                        Button {
                            Haptics.shared.play(.select)
                            _ = downloads.toggle(song, inLocalPlaylist: playlist.id)
                        } label: {
                            HStack(spacing: 16) {
                                LocalPlaylistArtwork(isFavorites: false, artworkUrl: nil)
                                    .frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(playlist.title)
                                        .font(CollectionsType.body)
                                        .lineLimit(1)
                                    Text(tr(.songCountPlural(visibleCount)))
                                        .font(CollectionsType.bodySmall)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.title3.weight(.regular))
                                    .foregroundStyle(selected ? accent : .secondary)
                            }
                            .padding(.horizontal, 22)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SheetRowButtonStyle())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("localPicker.playlist")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.localPlaylistPicker")
    }

    private func createPlaylist() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        focused = false
        _ = downloads.service.localPlaylists.createPlaylist(title: trimmed, trackIDs: [song.videoId])
        newName = ""
        creating = false
    }
}
