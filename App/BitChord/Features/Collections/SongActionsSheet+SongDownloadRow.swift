import BitChordCore
import Downloads
import InnerTube
import Playback
import PlaybackPolicy
import SwiftUI
import Theming

/// One row carrying the whole life of a download (SongActionsSheet.kt's DownloadRow): start it,
/// watch it, cancel it, delete what it produced. A failure stays legible as a failure whatever the
/// sleeve is tinted.
struct SongDownloadRow: View {
    let song: Song
    let isOffline: Bool
    let accent: Color
    let onStart: () -> Void

    @Environment(AppModel.self) var model

    var body: some View {
        let store = model.collectionsStore
        let service = store.service
        switch service.downloadState(song.videoId) {
        case .queued:
            // Held for Wi-Fi says why it sits still; a plain "Queued" on a stuck row reads as
            // broken (Android says it in the tap's toast; the row carries it here).
            SheetActionRow(
                symbol: "arrow.down.circle.dotted",
                label: DownloadNotice.queuedRowLabel(waitingForWiFi: service.isWaitingForWiFi),
                value: tr(.cancel), accent: accent,
                identifier: "songActions.download"
            ) {
                service.cancelDownload(song.videoId)
            }
        case .running(let fraction):
            // Indeterminate until the first response names a length: a stuck "0%" reads as broken.
            SheetActionRow(
                symbol: "arrow.down.circle.dotted", label: tr(.downloadNotificationTitle),
                value: fraction > 0 ? LanguageBundle.percent(Int(fraction * 100)) : nil, tint: accent, accent: accent,
                identifier: "songActions.download"
            ) {
                service.cancelDownload(song.videoId)
            }
        case .failed(let reason):
            SheetActionRow(
                symbol: "exclamationmark.circle", label: reason, value: tr(.retry), tint: .red, accent: .red,
                identifier: "songActions.download"
            ) {
                store.download(song)
                onStart()
            }
        case nil:
            if service.isDownloaded(song.videoId) {
                SheetActionRow(
                    symbol: AppSymbol.downloaded, label: tr(.savedToDownloads), value: tr(.delete), tint: accent,
                    accent: accent,
                    identifier: "songActions.download"
                ) {
                    service.deleteDownload(song.videoId)
                }
            } else if !isOffline {
                SheetActionRow(
                    symbol: AppSymbol.download, label: tr(.download), accent: accent, identifier: "songActions.download"
                ) {
                    store.download(song)
                    onStart()
                }
            }
        }
    }
}

/// End of track or a duration, and a way out once one is running (SongActionsSheet.kt's
/// SleepTimerPicker). "After this song" leads: it is the one people reach for at the end of a listen.
struct SleepTimerPicker: View {
    let accent: Color
    let divider: Color
    let onBack: () -> Void

    @Environment(PlayerController.self) var player

    var body: some View {
        @Bindable var settings = player.settings
        let timer = player.sleepTimer
        VStack(spacing: 0) {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                SheetPanelHeader(title: tr(.sleepTimer), subtitle: subtitle(timer), onBack: onBack)
            }
            SheetDivider(color: divider)
            Toggle(tr(.sleepTimerFadeOut), isOn: $settings.sleepTimerFadeOut)
                .tint(accent)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .accessibilityIdentifier("sleepTimer.fade")
            option(tr(.afterThisSong), selected: timer?.afterTrack == true) {
                player.startSleepTimerAfterTrack()
            }
            ForEach(SleepTimerRequest.presetMinutes, id: \.self) { minutes in
                presetOption(minutes, timer: timer)
            }
            if timer != nil {
                SheetActionRow(
                    symbol: AppSymbol.close, label: tr(.turnOffTimer), accent: accent, identifier: "sleepTimer.off"
                ) {
                    player.cancelSleepTimer()
                    onBack()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.sleepTimer")
    }

    func subtitle(_ timer: SleepTimerState?) -> String {
        if let remaining = player.sleepTimerRemaining {
            let seconds = Int(remaining.rounded(.up))
            return tr(.pauseCountdown(String(format: "%d:%02d", seconds / 60, seconds % 60)))
        }
        return timer?.afterTrack == true ? tr(.pauseAfterSong) : tr(.pauseAfterAWhile)
    }

    private func presetOption(_ minutes: Int, timer: SleepTimerState?) -> some View {
        let label: String = minutes == 60 ? tr(.oneHour) : tr(.minuteCount(minutes))
        let selected: Bool = timer?.presetMinutes == minutes && timer?.afterTrack != true
        return option(label, selected: selected) { player.startSleepTimer(minutes: minutes) }
    }

    private func option(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.shared.play(.select)
            action()
            onBack()
        } label: {
            HStack {
                Text(label).font(CollectionsType.body)
                Spacer()
                if selected {
                    Image(systemName: AppSymbol.check)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(accent)
                        .accessibilityLabel(tr(.running))
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension SongActionsSheet {

    /// The version and Best Part rows: answered before anything else on the menu.
    @ViewBuilder
    func versionRows(palette: ArtworkPalette) -> some View {
        let quality = PlayerQualityMenu.row(
            for: song, openedFromPlayer: fromPlayer,
            currentItem: player.currentSong.map { PlayerQualityMenu.CurrentItem(mediaId: $0.videoId, playbackURI: nil) }
        )
        // Offered from the player outside a party (every member plays the same cut). Android showed
        // it only once the other cut was known to exist; the iOS player looks for it when asked and
        // says so if there is none.
        let offersVersion = fromPlayer && !player.isInParty && !isOffline
        let highlightMs =
            fromPlayer
            ? nowPlaying?.highlightStartMs(for: song.videoId, showBestPart: player.settings.showBestPart)
            : nil
        if quality != nil || offersVersion || highlightMs != nil {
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
            if let highlightMs {
                bestPartRow(ms: highlightMs, palette: palette)
            }
            SheetDivider(color: palette.dividerColor, vertical: 6)
        }
    }

    private func bestPartRow(ms: Int64, palette: ArtworkPalette) -> some View {
        let effectiveDuration = player.duration > 0 ? player.duration : Double(song.durationMillis) / 1_000.0
        let targetSeconds = NowPlayingModel.clampedHighlightSeconds(ms: ms, duration: effectiveDuration)
        return SheetActionRow(
            symbol: "flame",
            label: tr(.bestPart),
            value: PlayerTime.format(targetSeconds),
            accent: palette.accentColor,
            enabled: !player.controlsLocked,
            identifier: "songActions.bestPart"
        ) {
            nowPlaying?.jumpToHighlight(for: song, player: player, showBestPart: player.settings.showBestPart)
            close()
        }
    }

    func loadingRow(symbol: String, label: String, palette: ArtworkPalette) -> some View {
        SheetActionRowLabel(
            symbol: symbol, label: label, enabled: false, trailing: AnyView(ProgressView().controlSize(.small)))
    }

    /// "Remove from this playlist": only on a playlist page the account can edit, for a row that
    /// carries the per-entry id a removal is expressed in, and never from the player.
    var editablePlaylist: UserPlaylist? {
        guard !fromPlayer, song.setVideoId != nil else { return nil }
        guard let top = model.router.path(for: model.router.selectedTab).last, case .playlist(let browseId, _) = top
        else { return nil }
        return store.editablePlaylist(browseId)
    }

    var sleepTimerStatus: String? {
        guard let timer = player.sleepTimer else { return nil }
        if timer.afterTrack { return tr(.afterThisSong) }
        guard let remaining = player.sleepTimerRemaining else { return nil }
        let seconds = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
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

    /// Navigating takes the player down with the sheet, or the page lands behind a still-covering
    /// player.
    func openPage(_ route: AppRoute) {
        close()
        model.router.nowPlaying.close()
        model.router.open(route)
    }

    func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

struct LocalPlaylistPickerPanel: View {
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
