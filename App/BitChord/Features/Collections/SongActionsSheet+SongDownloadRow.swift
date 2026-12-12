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

    @Environment(AppModel.self) var model

    var body: some View {
        let store = CollectionsStore.shared(for: model)
        let service = store.service
        switch service.downloadState(song.videoId) {
        case .queued:
            // Held for Wi-Fi says why it sits still; a plain "Queued" on a stuck row reads as
            // broken (Android says it in the tap's toast; the row carries it here).
            SheetActionRow(
                symbol: "arrow.down.circle.dotted",
                label: DownloadNotice.queuedRowLabel(waitingForWiFi: service.isWaitingForWiFi),
                value: L10n.cancel, accent: accent,
                identifier: "songActions.download"
            ) {
                service.cancelDownload(song.videoId)
            }
        case .running(let fraction):
            // Indeterminate until the first response names a length: a stuck "0%" reads as broken.
            SheetActionRow(
                symbol: "arrow.down.circle.dotted", label: L10n.downloadNotificationTitle,
                value: fraction > 0 ? "\(Int(fraction * 100))%" : nil, tint: accent, accent: accent,
                identifier: "songActions.download"
            ) {
                service.cancelDownload(song.videoId)
            }
        case .failed(let reason):
            SheetActionRow(
                symbol: "exclamationmark.circle", label: reason, value: L10n.retry, tint: .red, accent: .red,
                identifier: "songActions.download"
            ) {
                store.download(song)
            }
        case nil:
            if service.isDownloaded(song.videoId) {
                SheetActionRow(
                    symbol: AppSymbol.downloaded, label: L10n.savedToDownloads, value: L10n.delete, tint: accent,
                    accent: accent,
                    identifier: "songActions.download"
                ) {
                    service.deleteDownload(song.videoId)
                }
            } else if !isOffline {
                SheetActionRow(
                    symbol: AppSymbol.download, label: L10n.download, accent: accent, identifier: "songActions.download"
                ) {
                    // Stays open: the row it turns into is the progress.
                    store.download(song)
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
                SheetPanelHeader(title: L10n.sleepTimer, subtitle: subtitle(timer), onBack: onBack)
            }
            SheetDivider(color: divider)
            Toggle(L10n.tr("sleep_timer_fade_out"), isOn: $settings.sleepTimerFadeOut)
                .tint(accent)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .accessibilityIdentifier("sleepTimer.fade")
            option(L10n.afterThisSong, selected: timer?.afterTrack == true) {
                player.startSleepTimerAfterTrack()
            }
            ForEach(SleepTimerRequest.presetMinutes, id: \.self) { minutes in
                presetOption(minutes, timer: timer)
            }
            if timer != nil {
                SheetActionRow(
                    symbol: AppSymbol.close, label: L10n.turnOffTimer, accent: accent, identifier: "sleepTimer.off"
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
            return L10n.pauseCountdown(String(format: "%d:%02d", seconds / 60, seconds % 60))
        }
        return timer?.afterTrack == true ? L10n.pauseAfterSong : L10n.pauseAfterAWhile
    }

    private func presetOption(_ minutes: Int, timer: SleepTimerState?) -> some View {
        let label: String = minutes == 60 ? L10n.oneHour : L10n.minuteCount(minutes)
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
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(accent)
                        .accessibilityLabel(L10n.running)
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
