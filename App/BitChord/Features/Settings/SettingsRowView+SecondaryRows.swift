import BitChordCore
import Lyrics
import Replay
import Sources
import SwiftUI

extension SettingsRowView {
    @ViewBuilder
    var playbackAndAudioRow: some View {
        @Bindable var settings = settings
        switch id {
        case .preferMusicOnly:
            SettingsToggleRow(
                symbol: "play.rectangle", title: tr(.preferMusicOnly),
                subtitle: tr(.preferMusicOnlySubtitle), isOn: $settings.preferMusicOnly)
        case .loudnessNormalization:
            SettingsRow(
                symbol: "speaker.wave.2", title: tr(.loudnessNormalization),
                subtitle: tr(.loudnessNormalizationSubtitle), value: settings.loudnessMode.settingsLabel
            ) { controller.pickingLoudnessMode = true }
        case .crossfade:
            SettingsSliderRow(
                symbol: "water.waves", title: tr(.crossfade), subtitle: tr(.crossfadeSubtitle),
                value: settings.crossfadeSeconds == 0 ? tr(.off) : tr(.secondsShort(settings.crossfadeSeconds)),
                sliderValue: Binding(
                    get: { Double(settings.crossfadeSeconds) },
                    set: { settings.crossfadeSeconds = Int($0.rounded()) }),
                range: Double(AppSettings.crossfadeRange.lowerBound)...Double(AppSettings.crossfadeRange.upperBound),
                step: 1)
        case .automix:
            SettingsToggleRow(
                symbol: "sparkles", title: tr(.automix),
                subtitle: settings.smartFadeEnabled ? tr(.automixEnabledSubtitle) : tr(.automixDisabledSubtitle),
                isOn: $settings.smartFadeEnabled)
        case .automixArtTransition:
            SettingsSubToggleRow(
                title: tr(.automixArtTransition), subtitle: tr(.automixArtTransitionSubtitle),
                isOn: $settings.automixArtTransition)
        case .automixMiniArtTransition:
            SettingsSubToggleRow(
                title: tr(.automixMiniArtTransition), subtitle: tr(.automixMiniArtTransitionSubtitle),
                isOn: $settings.automixMiniArtTransition)
        case .automixPerformance:
            SettingsRow(
                symbol: "slider.horizontal.3", title: tr(.automixPerformance),
                subtitle: tr(.automixPerformanceSubtitle), value: settings.automixPerformanceMode.settingsLabel
            ) { controller.pickingAutomixPerformance = true }
        case .sleepTimerFadeOut:
            SettingsToggleRow(
                symbol: AppSymbol.sleepTimer, title: tr(.sleepTimer),
                subtitle: tr(.sleepTimerFadeOut), isOn: $settings.sleepTimerFadeOut)
        case .skipSilence:
            SettingsToggleRow(
                symbol: "speaker.slash", title: tr(.skipSilence),
                subtitle: tr(.skipSilenceSubtitle), isOn: $settings.skipSilence)
        case .spatialAudio:
            SettingsToggleRow(
                symbol: "dot.radiowaves.left.and.right", title: tr(.spatialAudio),
                subtitle: player.signalPath == .spatialPassthrough
                    ? tr(.spatialAudioAtmosSubtitle) : tr(.spatialAudioSubtitle),
                isOn: $settings.spatialAudio)
        case .equalizer:
            SettingsRow(symbol: "slider.vertical.3", title: tr(.equalizer), subtitle: tr(.equalizerSubtitle)) {
                router.open(.equalizer)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    var appearanceAndPlayerRow: some View {
        @Bindable var settings = settings
        switch id {
        case .theme:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: SettingsMetrics.iconGap) {
                    SettingsIcon(symbol: "circle.lefthalf.filled")
                    Text(tr(.theme)).alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                }
                Picker(tr(.theme), selection: $settings.themeMode) {
                    ForEach(ThemeMode.allCases) { mode in Text(mode.settingsLabel).tag(mode) }
                }
                .pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: settings.themeMode)
            }
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
        case .reduceAnimation:
            SettingsToggleRow(
                symbol: "circle.dashed", title: tr(.reduceAnimation),
                subtitle: tr(.reduceAnimationSubtitle), isOn: $settings.reduceAnimation)
        case .reduceDynamicBlur:
            SettingsToggleRow(
                symbol: "drop.halffull", title: tr(.reduceDynamicBlur),
                subtitle: tr(.reduceDynamicBlurSubtitle), isOn: $settings.reduceDynamicBlur)
        case .fullScreenCoverArt:
            SettingsToggleRow(
                symbol: "arrow.up.left.and.arrow.down.right", title: tr(.fullScreenCoverArt),
                subtitle: tr(.fullScreenCoverArtSubtitle), isOn: $settings.fullBleedArtwork)
        case .legacyMeshGradient:
            SettingsToggleRow(
                symbol: "circle.hexagongrid", title: tr(.legacyMeshGradient),
                subtitle: tr(.legacyMeshGradientSubtitle), isOn: $settings.legacyMeshGradient)
        case .simplePlayerLayout:
            SettingsToggleRow(
                symbol: "rectangle.compress.vertical", title: tr(.simplePlayerLayout),
                subtitle: tr(.simplePlayerLayoutSubtitle), isOn: $settings.simplePlayerLayout)
        case .hidePlayerStatusBar:
            SettingsToggleRow(
                symbol: "iphone.gen3", title: tr(.hidePlayerStatusBar),
                subtitle: tr(.hidePlayerStatusBarSubtitle), isOn: $settings.hidePlayerStatusBar)
        case .showLyricsPreview:
            SettingsToggleRow(
                symbol: "text.quote", title: tr(.showLyricsPreview),
                subtitle: tr(.showLyricsPreviewSubtitle), isOn: $settings.showLyricsPreview)
        case .showBestPart:
            SettingsToggleRow(
                symbol: "flame", title: tr(.showBestPart),
                subtitle: tr(.showBestPartSubtitle), isOn: $settings.showBestPart)
        case .squareVideoThumbnails:
            SettingsToggleRow(
                symbol: "square.resize", title: tr(.squareVideoThumbnails),
                subtitle: tr(.squareVideoThumbnailsSubtitle), isOn: $settings.squareVideoThumbnails)
        case .showDetailArtwork:
            SettingsToggleRow(
                symbol: "photo.on.rectangle.angled", title: tr(.showDetailArtwork),
                subtitle: tr(.showDetailArtworkSubtitle), isOn: $settings.showDetailArtwork)
        case .appFont:
            SettingsRow(
                symbol: "textformat", title: tr(.appFont),
                subtitle: tr(.appFontSubtitle), value: settings.appFont.settingsLabel
            ) { controller.pickingAppFont = true }
        case .animatedCoverArt:
            SettingsToggleRow(
                symbol: "play.square.stack", title: tr(.animatedCoverArt),
                subtitle: tr(.animatedCoverArtSubtitle), isOn: $settings.animatedCanvas)
        case .animatedCoverCellular:
            SettingsSubToggleRow(title: tr(.animatedCoverCellular), isOn: $settings.canvasOverCellular)
        case .spotifyCanvas:
            Button {
                controller.openingSpotifyCanvas = true
            } label: {
                HStack {
                    Text(tr(.integrateSpotifyCanvas)).foregroundStyle(.primary).lineLimit(1)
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
                symbol: "signature", title: tr(.artistSignature),
                subtitle: tr(.artistSignatureSubtitle), value: active ? tr(.enabled) : tr(.off)
            ) { controller.editingArtistSignature = true }
        case .appLanguage:
            SettingsRow(symbol: "globe", title: tr(.appLanguage), subtitle: AppLanguage.current().name()) {
                controller.pickingLanguage = true
            }
        case .appIcon:
            AppIconPickerRow()
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    var lyricsAndHomeRow: some View {
        @Bindable var settings = settings
        switch id {
        case .syncedLyrics:
            SettingsToggleRow(
                symbol: "text.alignleft", title: tr(.syncedLyrics),
                subtitle: tr(.syncedLyricsSubtitle), isOn: $settings.syncedLyrics)
        case .lyricsBlur:
            SettingsToggleRow(
                symbol: "aqi.medium", title: tr(.blurUnfocusedLyrics),
                subtitle: tr(.blurUnfocusedLyricsSubtitle), isOn: $settings.lyricsBlur)
        case .letterByLetterLyrics:
            SettingsToggleRow(
                symbol: "textformat.abc", title: tr(.letterByLetterLyrics),
                subtitle: tr(.letterByLetterLyricsSubtitle), isOn: $settings.letterByLetterLyrics)
        case .lyricsSources:
            let enabled = settings.lyricsSources.intersection(app.lyrics.availableSources)
            let names = settings.lyricsSourceOrder.filter(enabled.contains).map(\.label)
            SettingsRow(
                symbol: "globe", title: tr(.lyricsSources),
                subtitle: names.isEmpty ? tr(.noLyricsSourcesEnabled) : names.joined(separator: ", ")
            ) { router.present(.lyricsSources) }
        case .translationLanguage:
            SettingsRow(
                symbol: "character.bubble", title: tr(.translationLanguage),
                subtitle: settings.translationLanguage.isEmpty
                    ? tr(.translationLanguageSubtitle)
                    : TranslationLanguage.displayName(for: settings.translationLanguage, in: LanguageBundle.locale)
            ) { router.present(.translationLanguage) }
        case .homeShowRecents:
            SettingsToggleRow(
                symbol: AppSymbol.clock, title: tr(.homeShowRecents),
                subtitle: tr(.homeShowRecentsSubtitle), isOn: $settings.homeShowRecents)
        case .homeShowTopPicks:
            SettingsToggleRow(
                symbol: AppSymbol.replay, title: tr(.homeShowTopPicks),
                subtitle: tr(.homeShowTopPicksSubtitle), isOn: $settings.homeShowTopPicks)
        case .homeShowMoods:
            SettingsToggleRow(
                symbol: AppSymbol.gridView, title: tr(.homeShowMoods),
                subtitle: tr(.homeShowMoodsSubtitle), isOn: $settings.homeShowMoods)
        case .homeHideVideos:
            SettingsToggleRow(
                symbol: "video.slash", title: tr(.homeHideVideos),
                subtitle: tr(.homeHideVideosSubtitle), isOn: $settings.homeHideVideos)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    var replayQueueAndAdvancedRow: some View {
        @Bindable var settings = settings
        switch id {
        case .replay:
            SettingsRow(symbol: "chart.bar", title: tr(.replay), subtitle: tr(.replaySubtitle)) {
                router.open(.replay)
            }
        case .workOutGenres:
            SettingsToggleRow(
                symbol: "tag", title: tr(.workOutGenres),
                subtitle: settings.replayGenres ? tr(.replayGenresEnabledSubtitle) : tr(.replayGenresDisabledSubtitle),
                isOn: $settings.replayGenres)
        case .googleDriveBackup:
            DriveBackupSettingsRow { router.open(.driveBackup) }
        case .exportData:
            SettingsRow(
                symbol: "square.and.arrow.up", title: tr(.exportData),
                subtitle: controller.exportStatus ?? tr(.exportDataSubtitle)
            ) { controller.startExport(backup: backup) }
            .disabled(controller.backupInProgress)
            .accessibilityIdentifier("settings.export")
        case .importData:
            SettingsRow(
                symbol: "square.and.arrow.down", title: tr(.importData),
                subtitle: controller.importStatus ?? tr(.importDataSubtitle)
            ) { controller.confirmImport = true }
            .disabled(controller.backupInProgress)
            .accessibilityIdentifier("settings.import")
        case .playNextOnSwipe:
            SettingsToggleRow(
                symbol: "text.line.first.and.arrowtriangle.forward", title: tr(.playNextOnSwipe),
                subtitle: settings.swipeToPlayNext ? tr(.swipePlaysNext) : tr(.swipeAddsToQueue),
                isOn: $settings.swipeToPlayNext)
        case .dontRepeatSongs:
            SettingsToggleRow(
                symbol: "clock.arrow.circlepath", title: tr(.dontRepeatSongs),
                subtitle: tr(.dontRepeatSongsSubtitle), isOn: $settings.dontRepeatSuggestions)
        case .hideVolumeBar:
            SettingsToggleRow(
                symbol: "speaker.slash", title: tr(.hideVolumeBar),
                subtitle: tr(.hideVolumeBarSubtitle), isOn: $settings.hideVolumeBar)
        case .showTotalTime:
            SettingsToggleRow(
                symbol: "timer", title: tr(.showTotalTime),
                subtitle: tr(.showTotalTimeSubtitle), isOn: $settings.showTotalTime)
        case .showPartyShortcut:
            SettingsToggleRow(
                symbol: "person.2", title: tr(.showPartyShortcut),
                subtitle: tr(.showPartyShortcutSubtitle), isOn: $settings.showPartyShortcut)
        case .showQueueHistory:
            SettingsToggleRow(
                symbol: "clock.arrow.circlepath", title: tr(.showQueueHistory),
                subtitle: tr(.showQueueHistorySubtitle), isOn: $settings.showQueueHistory)
        case .hideSongStatus:
            SettingsToggleRow(
                symbol: "eye.slash", title: tr(.hideSongStatus),
                subtitle: tr(.hideSongStatusSubtitle), isOn: $settings.hideSongStatus)
        case .smartVersionAlignment:
            SettingsToggleRow(
                symbol: "waveform", title: tr(.smartVersionAlignment),
                subtitle: tr(.smartVersionAlignmentSubtitle), isOn: $settings.smartVersionAlignment)
        case .showNerdStats:
            SettingsToggleRow(
                symbol: "chart.bar.xaxis", title: tr(.showNerdStats),
                subtitle: tr(.showNerdStatsSubtitle), isOn: $settings.showNerdStats)
        case .keepDiagnosticLog:
            SettingsToggleRow(
                symbol: "doc.text", title: tr(.keepDiagnosticLog),
                subtitle: tr(.keepDiagnosticLogSubtitle), isOn: $settings.keepDiagnosticLog)
        case .shareDiagnosticLog:
            let files = DiagnosticLog.shared.existingFileURLs
            ShareLink(items: files.isEmpty ? [DiagnosticLog.shared.fileURL] : files) {
                SettingsRow(
                    symbol: "square.and.arrow.up", title: tr(.shareDiagnosticLog),
                    subtitle: tr(.shareDiagnosticLogSubtitle))
            }
            .buttonStyle(SettingsRowButtonStyle())
        default:
            EmptyView()
        }
    }
}
