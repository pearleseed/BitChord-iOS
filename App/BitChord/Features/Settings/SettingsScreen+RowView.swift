import BitChordCore
import Lyrics
import Replay
import Sources
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension SettingsScreen {

    // MARK: - Rows

    @ViewBuilder
    func rowView(_ id: SettingsRowID) -> some View {
        @Bindable var settings = settings
        switch id {
        case .account:
            let account = app.accounts.account
            SettingsRow(
                symbol: "person.fill", title: L10n.accountIntegrations,
                subtitle: account.map(\.email).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (app.accounts.isSignedIn ? L10n.signedIn : L10n.notSignedIn)
            ) {
                router.open(.account)
            }
        case .listenTogether:
            let party = app.listenTogether.state
            SettingsRow(
                symbol: "person.3.fill", title: L10n.listenTogether,
                subtitle: party.code.map { L10n.listenTogetherInParty($0) } ?? L10n.listenTogetherSubtitle,
                badge: party.inParty && party.members.count > 1 ? "\(party.members.count)" : nil
            ) {
                router.open(.listenTogether)
            }

        case .source:
            SettingsRow(symbol: "puzzlepiece.extension.fill", title: L10n.source, subtitle: L10n.sourcesSubtitle) {
                router.open(.sources)
            }
        case .onWifi:
            SettingsRow(
                symbol: "wifi", title: L10n.onWifi, value: settings.audioQualityWifi.settingsLabel,
                badge: metered == false ? L10n.inUse : nil
            ) { picking = .wifi }
        case .onMobileData:
            SettingsRow(
                symbol: "antenna.radiowaves.left.and.right", title: L10n.onMobileData,
                value: settings.audioQualityCellular.settingsLabel,
                badge: metered == true ? L10n.inUse : nil
            ) { picking = .cellular }
        case .dolbyAtmos:
            // Greyed rather than hidden where the device can't decode E-AC-3: a missing row reads as
            // a feature the app doesn't have; a disabled one says the phone has no decoder. The
            // stored preference is left untouched either way.
            let supported = DeviceCodecs.shared.playsDolbyAtmos
            SettingsToggleRow(
                symbol: "hifispeaker.2.fill", title: L10n.dolbyAtmos,
                subtitle: supported ? L10n.dolbyAtmosSubtitle : L10n.dolbyAtmosUnavailable,
                enabled: supported,
                isOn: Binding(get: { settings.dolbyAtmos && supported }, set: { settings.dolbyAtmos = $0 }))
        case .directSourceStream:
            SettingsRow(
                symbol: "arrow.triangle.branch", title: L10n.directSourceStream,
                subtitle: L10n.directSourceStreamSubtitle,
                value: settings.directSourceStream.settingsLabel
            ) { pickingDirectSourceStream = true }

        case .downloadQuality:
            SettingsRow(
                symbol: "arrow.down.circle", title: L10n.downloadQuality,
                subtitle: L10n.downloadQualitySubtitle(settings.downloadQuality.perTrack),
                value: settings.downloadQuality.settingsLabel
            ) { pickingDownloadQuality = true }
        case .downloadWifiOnly:
            SettingsSubToggleRow(
                title: L10n.downloadWifiOnly,
                badge: settings.wifiOnlyDownloads && metered == true ? L10n.blocking : nil,
                isOn: $settings.wifiOnlyDownloads)
        case .autoDownloadLikedSongs:
            SettingsToggleRow(
                symbol: "heart.circle", title: L10n.autoDownloadLikedSongs,
                subtitle: L10n.autoDownloadLikedSongsSubtitle, isOn: $settings.autoDownloadLikedSongs)
        case .autoSyncSavedPlaylists:
            SettingsToggleRow(
                symbol: "arrow.triangle.2.circlepath", title: L10n.autoSyncSavedPlaylists,
                subtitle: L10n.autoSyncSavedPlaylistsSubtitle, isOn: $settings.autoSyncSavedPlaylists)
        case .filterNonMusicAudio:
            SettingsToggleRow(
                symbol: "line.3.horizontal.decrease.circle", title: L10n.filterNonMusicAudio,
                subtitle: L10n.filterNonMusicAudioSubtitle, isOn: $settings.filterNonMusicAudio)

        case .preferMusicOnly:
            SettingsToggleRow(
                symbol: "play.rectangle", title: L10n.preferMusicOnly,
                subtitle: L10n.preferMusicOnlySubtitle, isOn: $settings.preferMusicOnly)
        case .loudnessNormalization:
            SettingsRow(
                symbol: "speaker.wave.2.fill", title: L10n.loudnessNormalization,
                subtitle: L10n.loudnessNormalizationSubtitle, value: settings.loudnessMode.settingsLabel
            ) {
                pickingLoudnessMode = true
            }
        case .crossfade:
            SettingsSliderRow(
                symbol: "water.waves", title: L10n.crossfade, subtitle: L10n.crossfadeSubtitle,
                value: settings.crossfadeSeconds == 0 ? L10n.off : L10n.secondsShort(settings.crossfadeSeconds),
                sliderValue: Binding(
                    get: { Double(settings.crossfadeSeconds) },
                    set: { settings.crossfadeSeconds = Int($0.rounded()) }),
                range: Double(AppSettings.crossfadeRange.lowerBound)...Double(AppSettings.crossfadeRange.upperBound),
                step: 1)
        case .automix:
            SettingsToggleRow(
                symbol: "sparkles", title: L10n.automix,
                subtitle: settings.smartFadeEnabled ? L10n.automixEnabledSubtitle : L10n.automixDisabledSubtitle,
                isOn: $settings.smartFadeEnabled)
        case .automixArtTransition:
            SettingsSubToggleRow(
                title: L10n.automixArtTransition,
                subtitle: L10n.automixArtTransitionSubtitle,
                isOn: $settings.automixArtTransition)
        case .automixMiniArtTransition:
            SettingsSubToggleRow(
                title: L10n.automixMiniArtTransition,
                subtitle: L10n.automixMiniArtTransitionSubtitle,
                isOn: $settings.automixMiniArtTransition)
        case .automixPerformance:
            SettingsRow(
                symbol: "slider.horizontal.3", title: L10n.automixPerformance,
                subtitle: L10n.automixPerformanceSubtitle,
                value: settings.automixPerformanceMode.settingsLabel
            ) { pickingAutomixPerformance = true }
        case .sleepTimerFadeOut:
            SettingsToggleRow(
                symbol: AppSymbol.sleepTimer, title: L10n.sleepTimer,
                subtitle: L10n.tr("sleep_timer_fade_out"), isOn: $settings.sleepTimerFadeOut)
        case .skipSilence:
            // Android explains that silence skipping does nothing on its float output branch; on
            // iOS the detector runs in the app's own tap, so the plain subtitle is always true.
            SettingsToggleRow(
                symbol: "speaker.slash.fill", title: L10n.skipSilence,
                subtitle: L10n.skipSilenceSubtitle, isOn: $settings.skipSilence)
        case .spatialAudio:
            // Held off for the length of an Atmos track (the object mix is spatialized already);
            // said on the row because the switch stays where the listener left it.
            SettingsToggleRow(
                symbol: "dot.radiowaves.left.and.right", title: L10n.spatialAudio,
                subtitle: player.signalPath == .spatialPassthrough
                    ? L10n.spatialAudioAtmosSubtitle : L10n.spatialAudioSubtitle,
                isOn: $settings.spatialAudio)
        case .equalizer:
            SettingsRow(symbol: "slider.vertical.3", title: L10n.equalizer, subtitle: L10n.equalizerSubtitle) {
                router.open(.equalizer)
            }

        case .theme:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: SettingsMetrics.iconGap) {
                    SettingsIcon(symbol: "circle.lefthalf.filled")
                    Text(L10n.theme)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                }
                Picker(L10n.theme, selection: $settings.themeMode) {
                    ForEach(ThemeMode.allCases) { mode in
                        Text(mode.settingsLabel).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: settings.themeMode)
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
        case .reduceAnimation:
            SettingsToggleRow(
                symbol: "circle.dashed", title: L10n.reduceAnimation,
                subtitle: L10n.reduceAnimationSubtitle, isOn: $settings.reduceAnimation)
        case .reduceDynamicBlur:
            SettingsToggleRow(
                symbol: "drop.halffull", title: L10n.reduceDynamicBlur,
                subtitle: L10n.reduceDynamicBlurSubtitle, isOn: $settings.reduceDynamicBlur)
        case .fullScreenCoverArt:
            // Android hides this where its player can't fill the window; the iOS player always
            // does (a full-screen cover on iPhone and iPad), so the row is always here.
            SettingsToggleRow(
                symbol: "arrow.up.left.and.arrow.down.right", title: L10n.fullScreenCoverArt,
                subtitle: L10n.fullScreenCoverArtSubtitle, isOn: $settings.fullBleedArtwork)
        case .legacyMeshGradient:
            SettingsToggleRow(
                symbol: "circle.hexagongrid.fill", title: L10n.legacyMeshGradient,
                subtitle: L10n.legacyMeshGradientSubtitle, isOn: $settings.legacyMeshGradient)
        case .simplePlayerLayout:
            SettingsToggleRow(
                symbol: "rectangle.compress.vertical", title: L10n.simplePlayerLayout,
                subtitle: L10n.simplePlayerLayoutSubtitle, isOn: $settings.simplePlayerLayout)
        case .hidePlayerStatusBar:
            SettingsToggleRow(
                symbol: "iphone.gen3", title: L10n.hidePlayerStatusBar,
                subtitle: L10n.hidePlayerStatusBarSubtitle, isOn: $settings.hidePlayerStatusBar)
        case .showLyricsPreview:
            SettingsToggleRow(
                symbol: "text.quote", title: L10n.showLyricsPreview,
                subtitle: L10n.showLyricsPreviewSubtitle, isOn: $settings.showLyricsPreview)
        case .showBestPart:
            SettingsToggleRow(
                symbol: "flame.fill", title: L10n.showBestPart,
                subtitle: L10n.showBestPartSubtitle, isOn: $settings.showBestPart)
        case .squareVideoThumbnails:
            SettingsToggleRow(
                symbol: "square.resize", title: L10n.squareVideoThumbnails,
                subtitle: L10n.squareVideoThumbnailsSubtitle, isOn: $settings.squareVideoThumbnails)
        case .showDetailArtwork:
            SettingsToggleRow(
                symbol: "photo.on.rectangle.angled", title: L10n.showDetailArtwork,
                subtitle: L10n.showDetailArtworkSubtitle, isOn: $settings.showDetailArtwork)
        case .appFont:
            SettingsRow(
                symbol: "textformat", title: L10n.appFont,
                subtitle: L10n.appFontSubtitle, value: settings.appFont.settingsLabel
            ) { pickingAppFont = true }
        case .animatedCoverArt:
            SettingsToggleRow(
                symbol: "play.square.stack", title: L10n.animatedCoverArt,
                subtitle: L10n.animatedCoverArtSubtitle, isOn: $settings.animatedCanvas)
        case .animatedCoverCellular:
            SettingsSubToggleRow(title: L10n.animatedCoverCellular, isOn: $settings.canvasOverCellular)
        case .spotifyCanvas:
            Button {
                openingSpotifyCanvas = true
            } label: {
                HStack {
                    Text(L10n.integrateSpotifyCanvas).foregroundStyle(.primary).lineLimit(1)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    Spacer()
                    SettingsChevron()
                }
                .padding(.leading, SettingsMetrics.textInset)
                .contentShape(Rectangle())
            }
            .buttonStyle(SettingsRowButtonStyle())
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 10, trailing: 16))
        case .artistSignature:
            let active =
                settings.artistSignatureEnabled
                && ArtistHeaderChoice.validatedEndpointURL(settings.artistSignatureApiUrl) != nil
            SettingsRow(
                symbol: "signature",
                title: L10n.artistSignature,
                subtitle: L10n.artistSignatureSubtitle,
                value: active ? L10n.enabled : L10n.off
            ) {
                editingArtistSignature = true
            }
        case .syncedLyrics:
            SettingsToggleRow(
                symbol: "text.alignleft", title: L10n.syncedLyrics,
                subtitle: L10n.syncedLyricsSubtitle, isOn: $settings.syncedLyrics)
        case .lyricsBlur:
            SettingsToggleRow(
                symbol: "aqi.medium", title: L10n.blurUnfocusedLyrics,
                subtitle: L10n.blurUnfocusedLyricsSubtitle, isOn: $settings.lyricsBlur)
        case .letterByLetterLyrics:
            SettingsToggleRow(
                symbol: "textformat.abc", title: L10n.letterByLetterLyrics,
                subtitle: L10n.letterByLetterLyricsSubtitle, isOn: $settings.letterByLetterLyrics)
        case .lyricsSources:
            let enabled = settings.lyricsSources.intersection(app.lyrics.availableSources)
            let names = settings.lyricsSourceOrder.filter(enabled.contains).map(\.label)
            SettingsRow(
                symbol: "globe", title: L10n.lyricsSources,
                subtitle: names.isEmpty ? L10n.noLyricsSourcesEnabled : names.joined(separator: ", ")
            ) {
                router.present(.lyricsSources)
            }
        case .translationLanguage:
            SettingsRow(
                symbol: "character.bubble", title: L10n.translationLanguage,
                subtitle: settings.translationLanguage.isEmpty
                    ? L10n.translationLanguageSubtitle
                    : TranslationLanguage.displayName(for: settings.translationLanguage, in: LanguageBundle.locale)
            ) {
                router.present(.translationLanguage)
            }
        case .homeShowRecents:
            SettingsToggleRow(
                symbol: AppSymbol.clock, title: L10n.homeShowRecents,
                subtitle: L10n.homeShowRecentsSubtitle, isOn: $settings.homeShowRecents)
        case .homeShowTopPicks:
            SettingsToggleRow(
                symbol: AppSymbol.replay, title: L10n.homeShowTopPicks,
                subtitle: L10n.homeShowTopPicksSubtitle, isOn: $settings.homeShowTopPicks)
        case .homeShowMoods:
            SettingsToggleRow(
                symbol: AppSymbol.gridView, title: L10n.homeShowMoods,
                subtitle: L10n.homeShowMoodsSubtitle, isOn: $settings.homeShowMoods)
        case .homeHideVideos:
            SettingsToggleRow(
                symbol: "video.slash", title: L10n.homeHideVideos,
                subtitle: L10n.homeHideVideosSubtitle, isOn: $settings.homeHideVideos)

        case .showCacheFolder:
            SettingsToggleRow(
                symbol: "folder", title: L10n.tr("show_cache_folder"),
                subtitle: L10n.tr("show_cache_folder_detail"), isOn: $settings.showCacheFolder)
        case .songCacheLimit:
            // Read straight off the setting (as Android's slider is), so a restored backup or any
            // other writer moves the slider too.
            let localMegabytes = SongCacheLimit.megabytes(ofBytes: settings.audioCacheLimitBytes)
            SettingsSliderRow(
                symbol: "internaldrive", title: L10n.songCacheLimit,
                subtitle: SongCacheLimit.subtitle(megabytes: localMegabytes),
                value: SongCacheLimit.format(megabytes: localMegabytes),
                sliderValue: Binding(
                    get: { Double(SongCacheLimit.megabytes(ofBytes: settings.audioCacheLimitBytes)) },
                    set: { settings.audioCacheLimitBytes = SongCacheLimit.bytes(ofMegabytes: Int($0.rounded())) }),
                range: Double(SongCacheLimit.minMB)...Double(SongCacheLimit.maxMB),
                step: Double(SongCacheLimit.stepMB))
        case .clearSongCache:
            SettingsRow(symbol: "trash", title: L10n.clearSongCache, subtitle: L10n.clearSongCacheSubtitle) {
                Task {
                    await SettingsStorage.clearSongCache(app.audioCache)
                    player.notice = QueueNotice(message: L10n.songCacheCleared, symbol: "trash")
                }
            }
        case .clearImageCache:
            SettingsRow(symbol: "trash", title: L10n.clearImageCache, subtitle: L10n.clearImageCacheSubtitle) {
                Task {
                    await SettingsStorage.clearImageCache(ArtworkImageCache.shared)
                    player.notice = QueueNotice(message: L10n.imageCacheCleared, symbol: "trash")
                }
            }

        case .replay:
            SettingsRow(symbol: "chart.bar.fill", title: L10n.replay, subtitle: L10n.replaySubtitle) {
                router.open(.replay)
            }
        case .workOutGenres:
            SettingsToggleRow(
                symbol: "tag.fill", title: L10n.workOutGenres,
                subtitle: settings.replayGenres ? L10n.replayGenresEnabledSubtitle : L10n.replayGenresDisabledSubtitle,
                isOn: $settings.replayGenres)
        case .googleDriveBackup:
            DriveBackupSettingsRow { router.open(.driveBackup) }
        case .exportData:
            SettingsRow(
                symbol: "square.and.arrow.up", title: L10n.exportData,
                subtitle: exportStatus ?? L10n.exportDataSubtitle
            ) { startExport() }
        case .importData:
            SettingsRow(
                symbol: "square.and.arrow.down", title: L10n.importData,
                subtitle: importStatus ?? L10n.importDataSubtitle
            ) { confirmImport = true }

        case .playNextOnSwipe:
            SettingsToggleRow(
                symbol: "text.line.first.and.arrowtriangle.forward", title: L10n.playNextOnSwipe,
                subtitle: settings.swipeToPlayNext ? L10n.swipePlaysNext : L10n.swipeAddsToQueue,
                isOn: $settings.swipeToPlayNext)
        case .dontRepeatSongs:
            SettingsToggleRow(
                symbol: "clock.arrow.circlepath", title: L10n.dontRepeatSongs,
                subtitle: L10n.dontRepeatSongsSubtitle, isOn: $settings.dontRepeatSuggestions)
        case .hideVolumeBar:
            SettingsToggleRow(
                symbol: "speaker.slash", title: L10n.hideVolumeBar,
                subtitle: L10n.hideVolumeBarSubtitle, isOn: $settings.hideVolumeBar)
        case .showTotalTime:
            SettingsToggleRow(
                symbol: "timer", title: L10n.showTotalTime,
                subtitle: L10n.showTotalTimeSubtitle, isOn: $settings.showTotalTime)
        case .showPartyShortcut:
            SettingsToggleRow(
                symbol: "person.2.fill", title: L10n.showPartyShortcut,
                subtitle: L10n.showPartyShortcutSubtitle, isOn: $settings.showPartyShortcut)
        case .showQueueHistory:
            SettingsToggleRow(
                symbol: "clock.arrow.circlepath", title: L10n.showQueueHistory,
                subtitle: L10n.showQueueHistorySubtitle, isOn: $settings.showQueueHistory)
        case .hideSongStatus:
            SettingsToggleRow(
                symbol: "eye.slash", title: L10n.hideSongStatus,
                subtitle: L10n.hideSongStatusSubtitle, isOn: $settings.hideSongStatus)

        case .appLanguage:
            SettingsRow(symbol: "globe", title: L10n.appLanguage, subtitle: AppLanguage.current().name()) {
                pickingLanguage = true
            }

        case .smartVersionAlignment:
            SettingsToggleRow(
                symbol: "waveform", title: L10n.smartVersionAlignment,
                subtitle: L10n.smartVersionAlignmentSubtitle, isOn: $settings.smartVersionAlignment)
        case .showNerdStats:
            SettingsToggleRow(
                symbol: "chart.bar.xaxis", title: L10n.showNerdStats,
                subtitle: L10n.showNerdStatsSubtitle, isOn: $settings.showNerdStats)
        case .keepDiagnosticLog:
            SettingsToggleRow(
                symbol: "doc.text", title: L10n.keepDiagnosticLog,
                subtitle: L10n.keepDiagnosticLogSubtitle, isOn: $settings.keepDiagnosticLog)
        case .shareDiagnosticLog:
            // Both files once the log has rotated. Turning the log on writes its first line at
            // once, so the current file is there to share even when this row was drawn before it.
            let files = DiagnosticLog.shared.existingFileURLs
            ShareLink(items: files.isEmpty ? [DiagnosticLog.shared.fileURL] : files) {
                SettingsRow(
                    symbol: "square.and.arrow.up", title: L10n.shareDiagnosticLog,
                    subtitle: L10n.shareDiagnosticLogSubtitle)
            }
            .buttonStyle(SettingsRowButtonStyle())
        case .appIcon:
            AppIconPickerRow()
        }
    }
}
