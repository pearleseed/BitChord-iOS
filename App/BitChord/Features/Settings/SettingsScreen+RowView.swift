import BitChordCore
import Lyrics
import Replay
import Sources
import SwiftUI
import UIKit

/// Renders a list of ``SettingsRowSpec`` rows with shared sub-row separator collapsing.
struct SettingsGroupRows: View {
    let rows: [SettingsRowSpec]
    @Bindable var controller: SettingsRowController

    var body: some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, spec in
            let nextIsSub = index + 1 < rows.count && rows[index + 1].isSubRow
            SettingsRowView(id: spec.id, controller: controller)
                .id(spec.id)
                .listRowSeparator(nextIsSub ? .hidden : .automatic, edges: .bottom)
                .listRowSeparator(spec.isSubRow && index > 0 ? .hidden : .automatic, edges: .top)
        }
    }
}

/// Renders one `SettingsRowID` against the shared environment and controller.
struct SettingsRowView: View {
    let id: SettingsRowID
    @Bindable var controller: SettingsRowController

    @Environment(AppModel.self) var app
    @Environment(AppSettings.self) var settings
    @Environment(AppRouter.self) var router
    @Environment(PlayerController.self) var player

    var backup: SettingsBackup {
        SettingsBackup(settings: settings, stats: app.replayStats, searchHistory: app.searchHistory)
    }

    var body: some View {
        switch id {
        case .account, .listenTogether, .source, .onWifi, .onMobileData, .dolbyAtmos, .directSourceStream:
            accountAndQualityRow
        case .downloadQuality, .downloadWifiOnly, .autoDownloadLikedSongs, .autoSyncSavedPlaylists,
            .filterNonMusicAudio, .showCacheFolder, .songCacheLimit, .clearSongCache, .clearImageCache:
            downloadsAndStorageRow
        case .preferMusicOnly, .loudnessNormalization, .crossfade, .automix, .automixArtTransition,
            .automixMiniArtTransition, .automixPerformance, .sleepTimerFadeOut, .skipSilence, .spatialAudio,
            .equalizer:
            playbackAndAudioRow
        case .theme, .reduceAnimation, .reduceDynamicBlur, .fullScreenCoverArt, .legacyMeshGradient,
            .simplePlayerLayout, .hidePlayerStatusBar, .showLyricsPreview, .showBestPart, .squareVideoThumbnails,
            .showDetailArtwork, .appFont, .animatedCoverArt, .animatedCoverCellular, .spotifyCanvas,
            .artistSignature, .appLanguage, .appIcon:
            appearanceAndPlayerRow
        case .syncedLyrics, .lyricsBlur, .letterByLetterLyrics, .lyricsSources, .translationLanguage,
            .homeShowRecents, .homeShowTopPicks, .homeShowMoods, .homeHideVideos:
            lyricsAndHomeRow
        case .replay, .workOutGenres, .googleDriveBackup, .exportData, .importData,
            .playNextOnSwipe, .dontRepeatSongs, .hideVolumeBar, .showTotalTime, .showPartyShortcut,
            .showQueueHistory, .hideSongStatus, .smartVersionAlignment, .showNerdStats,
            .keepDiagnosticLog, .shareDiagnosticLog:
            replayQueueAndAdvancedRow
        }
    }

    @ViewBuilder
    private var accountAndQualityRow: some View {
        switch id {
        case .account:
            let account = app.accounts.account
            SettingsRow(
                symbol: "person", title: tr(.accountIntegrations),
                subtitle: account.map(\.email).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (app.accounts.isSignedIn ? tr(.signedIn) : tr(.notSignedIn))
            ) { router.open(.account) }
        case .listenTogether:
            let party = app.listenTogether.state
            SettingsRow(
                symbol: "person.3", title: tr(.listenTogether),
                subtitle: party.code.map { tr(.listenTogetherInParty($0)) } ?? tr(.listenTogetherSubtitle),
                badge: party.inParty && party.members.count > 1 ? "\(party.members.count)" : nil
            ) { router.open(.listenTogether) }
        case .source:
            SettingsRow(symbol: "puzzlepiece.extension", title: tr(.source), subtitle: tr(.sourcesSubtitle)) {
                router.open(.sources)
            }
        case .onWifi:
            SettingsRow(
                symbol: "wifi", title: tr(.onWifi), value: settings.audioQualityWifi.settingsLabel,
                badge: controller.metered == false ? tr(.inUse) : nil
            ) { controller.picking = .wifi }
        case .onMobileData:
            SettingsRow(
                symbol: "antenna.radiowaves.left.and.right", title: tr(.onMobileData),
                value: settings.audioQualityCellular.settingsLabel,
                badge: controller.metered == true ? tr(.inUse) : nil
            ) { controller.picking = .cellular }
        case .dolbyAtmos:
            let supported = DeviceCodecs.shared.playsDolbyAtmos
            SettingsToggleRow(
                symbol: "hifispeaker.2", title: tr(.dolbyAtmos),
                subtitle: supported ? tr(.dolbyAtmosSubtitle) : tr(.dolbyAtmosUnavailable),
                enabled: supported,
                isOn: Binding(get: { settings.dolbyAtmos && supported }, set: { settings.dolbyAtmos = $0 }))
        case .directSourceStream:
            SettingsRow(
                symbol: "arrow.triangle.branch", title: tr(.directSourceStream),
                subtitle: tr(.directSourceStreamSubtitle),
                value: settings.directSourceStream.settingsLabel
            ) { controller.pickingDirectSourceStream = true }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var downloadsAndStorageRow: some View {
        @Bindable var settings = settings
        switch id {
        case .downloadQuality:
            SettingsRow(
                symbol: "arrow.down.circle", title: tr(.downloadQuality),
                subtitle: tr(.downloadQualitySubtitle(settings.downloadQuality.perTrack)),
                value: settings.downloadQuality.settingsLabel
            ) { controller.pickingDownloadQuality = true }
        case .downloadWifiOnly:
            SettingsSubToggleRow(
                title: tr(.downloadWifiOnly),
                badge: settings.wifiOnlyDownloads && controller.metered == true ? tr(.blocking) : nil,
                isOn: $settings.wifiOnlyDownloads)
        case .autoDownloadLikedSongs:
            SettingsToggleRow(
                symbol: "heart.circle", title: tr(.autoDownloadLikedSongs),
                subtitle: tr(.autoDownloadLikedSongsSubtitle), isOn: $settings.autoDownloadLikedSongs)
        case .autoSyncSavedPlaylists:
            SettingsToggleRow(
                symbol: "arrow.triangle.2.circlepath", title: tr(.autoSyncSavedPlaylists),
                subtitle: tr(.autoSyncSavedPlaylistsSubtitle), isOn: $settings.autoSyncSavedPlaylists)
        case .filterNonMusicAudio:
            SettingsToggleRow(
                symbol: "line.3.horizontal.decrease.circle", title: tr(.filterNonMusicAudio),
                subtitle: tr(.filterNonMusicAudioSubtitle), isOn: $settings.filterNonMusicAudio)
        case .showCacheFolder:
            SettingsToggleRow(
                symbol: "folder", title: tr(.showCacheFolder),
                subtitle: tr(.showCacheFolderDetail), isOn: $settings.showCacheFolder)
        case .songCacheLimit:
            let localMegabytes = SongCacheLimit.megabytes(ofBytes: settings.audioCacheLimitBytes)
            SettingsSliderRow(
                symbol: "internaldrive", title: tr(.songCacheLimit),
                subtitle: SongCacheLimit.subtitle(megabytes: localMegabytes),
                value: SongCacheLimit.format(megabytes: localMegabytes),
                sliderValue: Binding(
                    get: { Double(SongCacheLimit.megabytes(ofBytes: settings.audioCacheLimitBytes)) },
                    set: { settings.audioCacheLimitBytes = SongCacheLimit.bytes(ofMegabytes: Int($0.rounded())) }),
                range: Double(SongCacheLimit.minMB)...Double(SongCacheLimit.maxMB),
                step: Double(SongCacheLimit.stepMB))
        case .clearSongCache:
            SettingsRow(symbol: "trash", title: tr(.clearSongCache), subtitle: tr(.clearSongCacheSubtitle)) {
                Task {
                    await SettingsStorage.clearSongCache(app.audioCache)
                    player.notice = QueueNotice(message: tr(.songCacheCleared), symbol: "trash")
                }
            }
        case .clearImageCache:
            SettingsRow(symbol: "trash", title: tr(.clearImageCache), subtitle: tr(.clearImageCacheSubtitle)) {
                Task {
                    await SettingsStorage.clearImageCache(ArtworkImageCache.shared)
                    player.notice = QueueNotice(message: tr(.imageCacheCleared), symbol: "trash")
                }
            }
        default:
            EmptyView()
        }
    }
}
