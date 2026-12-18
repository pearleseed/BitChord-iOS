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
                symbol: "person.fill", title: tr(.accountIntegrations),
                subtitle: account.map(\.email).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (app.accounts.isSignedIn ? tr(.signedIn) : tr(.notSignedIn))
            ) {
                router.open(.account)
            }
        case .listenTogether:
            let party = app.listenTogether.state
            SettingsRow(
                symbol: "person.3.fill", title: tr(.listenTogether),
                subtitle: party.code.map { tr(.listenTogetherInParty($0)) } ?? tr(.listenTogetherSubtitle),
                badge: party.inParty && party.members.count > 1 ? "\(party.members.count)" : nil
            ) {
                router.open(.listenTogether)
            }

        case .source:
            SettingsRow(symbol: "puzzlepiece.extension.fill", title: tr(.source), subtitle: tr(.sourcesSubtitle)) {
                router.open(.sources)
            }
        case .onWifi:
            SettingsRow(
                symbol: "wifi", title: tr(.onWifi), value: settings.audioQualityWifi.settingsLabel,
                badge: metered == false ? tr(.inUse) : nil
            ) { picking = .wifi }
        case .onMobileData:
            SettingsRow(
                symbol: "antenna.radiowaves.left.and.right", title: tr(.onMobileData),
                value: settings.audioQualityCellular.settingsLabel,
                badge: metered == true ? tr(.inUse) : nil
            ) { picking = .cellular }
        case .dolbyAtmos:
            // Greyed rather than hidden where the device can't decode E-AC-3: a missing row reads as
            // a feature the app doesn't have; a disabled one says the phone has no decoder. The
            // stored preference is left untouched either way.
            let supported = DeviceCodecs.shared.playsDolbyAtmos
            SettingsToggleRow(
                symbol: "hifispeaker.2.fill", title: tr(.dolbyAtmos),
                subtitle: supported ? tr(.dolbyAtmosSubtitle) : tr(.dolbyAtmosUnavailable),
                enabled: supported,
                isOn: Binding(get: { settings.dolbyAtmos && supported }, set: { settings.dolbyAtmos = $0 }))
        case .directSourceStream:
            SettingsRow(
                symbol: "arrow.triangle.branch", title: tr(.directSourceStream),
                subtitle: tr(.directSourceStreamSubtitle),
                value: settings.directSourceStream.settingsLabel
            ) { pickingDirectSourceStream = true }

        case .downloadQuality:
            SettingsRow(
                symbol: "arrow.down.circle", title: tr(.downloadQuality),
                subtitle: tr(.downloadQualitySubtitle(settings.downloadQuality.perTrack)),
                value: settings.downloadQuality.settingsLabel
            ) { pickingDownloadQuality = true }
        case .downloadWifiOnly:
            SettingsSubToggleRow(
                title: tr(.downloadWifiOnly),
                badge: settings.wifiOnlyDownloads && metered == true ? tr(.blocking) : nil,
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

        case .preferMusicOnly:
            SettingsToggleRow(
                symbol: "play.rectangle", title: tr(.preferMusicOnly),
                subtitle: tr(.preferMusicOnlySubtitle), isOn: $settings.preferMusicOnly)
        case .loudnessNormalization:
            SettingsRow(
                symbol: "speaker.wave.2.fill", title: tr(.loudnessNormalization),
                subtitle: tr(.loudnessNormalizationSubtitle), value: settings.loudnessMode.settingsLabel
            ) {
                pickingLoudnessMode = true
            }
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
                title: tr(.automixArtTransition),
                subtitle: tr(.automixArtTransitionSubtitle),
                isOn: $settings.automixArtTransition)
        case .automixMiniArtTransition:
            SettingsSubToggleRow(
                title: tr(.automixMiniArtTransition),
                subtitle: tr(.automixMiniArtTransitionSubtitle),
                isOn: $settings.automixMiniArtTransition)
        case .automixPerformance:
            SettingsRow(
                symbol: "slider.horizontal.3", title: tr(.automixPerformance),
                subtitle: tr(.automixPerformanceSubtitle),
                value: settings.automixPerformanceMode.settingsLabel
            ) { pickingAutomixPerformance = true }
        case .sleepTimerFadeOut:
            SettingsToggleRow(
                symbol: AppSymbol.sleepTimer, title: tr(.sleepTimer),
                subtitle: tr(.sleepTimerFadeOut), isOn: $settings.sleepTimerFadeOut)
        case .skipSilence:
            // Android explains that silence skipping does nothing on its float output branch; on
            // iOS the detector runs in the app's own tap, so the plain subtitle is always true.
            SettingsToggleRow(
                symbol: "speaker.slash.fill", title: tr(.skipSilence),
                subtitle: tr(.skipSilenceSubtitle), isOn: $settings.skipSilence)
        case .spatialAudio:
            // Held off for the length of an Atmos track (the object mix is spatialized already);
            // said on the row because the switch stays where the listener left it.
            SettingsToggleRow(
                symbol: "dot.radiowaves.left.and.right", title: tr(.spatialAudio),
                subtitle: player.signalPath == .spatialPassthrough
                    ? tr(.spatialAudioAtmosSubtitle) : tr(.spatialAudioSubtitle),
                isOn: $settings.spatialAudio)
        case .equalizer:
            SettingsRow(symbol: "slider.vertical.3", title: tr(.equalizer), subtitle: tr(.equalizerSubtitle)) {
                router.open(.equalizer)
            }

        case .theme:
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: SettingsMetrics.iconGap) {
                    SettingsIcon(symbol: "circle.lefthalf.filled")
                    Text(tr(.theme))
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                }
                Picker(tr(.theme), selection: $settings.themeMode) {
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
                symbol: "circle.dashed", title: tr(.reduceAnimation),
                subtitle: tr(.reduceAnimationSubtitle), isOn: $settings.reduceAnimation)
        case .reduceDynamicBlur:
            SettingsToggleRow(
                symbol: "drop.halffull", title: tr(.reduceDynamicBlur),
                subtitle: tr(.reduceDynamicBlurSubtitle), isOn: $settings.reduceDynamicBlur)
        case .fullScreenCoverArt:
            // Android hides this where its player can't fill the window; the iOS player always
            // does (a full-screen cover on iPhone and iPad), so the row is always here.
            SettingsToggleRow(
                symbol: "arrow.up.left.and.arrow.down.right", title: tr(.fullScreenCoverArt),
                subtitle: tr(.fullScreenCoverArtSubtitle), isOn: $settings.fullBleedArtwork)
        case .legacyMeshGradient:
            SettingsToggleRow(
                symbol: "circle.hexagongrid.fill", title: tr(.legacyMeshGradient),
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
                symbol: "flame.fill", title: tr(.showBestPart),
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
            ) { pickingAppFont = true }
        case .animatedCoverArt:
            SettingsToggleRow(
                symbol: "play.square.stack", title: tr(.animatedCoverArt),
                subtitle: tr(.animatedCoverArtSubtitle), isOn: $settings.animatedCanvas)
        case .animatedCoverCellular:
            SettingsSubToggleRow(title: tr(.animatedCoverCellular), isOn: $settings.canvasOverCellular)
        case .spotifyCanvas:
            Button {
                openingSpotifyCanvas = true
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
                symbol: "signature",
                title: tr(.artistSignature),
                subtitle: tr(.artistSignatureSubtitle),
                value: active ? tr(.enabled) : tr(.off)
            ) {
                editingArtistSignature = true
            }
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
            ) {
                router.present(.lyricsSources)
            }
        case .translationLanguage:
            SettingsRow(
                symbol: "character.bubble", title: tr(.translationLanguage),
                subtitle: settings.translationLanguage.isEmpty
                    ? tr(.translationLanguageSubtitle)
                    : TranslationLanguage.displayName(for: settings.translationLanguage, in: LanguageBundle.locale)
            ) {
                router.present(.translationLanguage)
            }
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

        case .showCacheFolder:
            SettingsToggleRow(
                symbol: "folder", title: tr(.showCacheFolder),
                subtitle: tr(.showCacheFolderDetail), isOn: $settings.showCacheFolder)
        case .songCacheLimit:
            // Read straight off the setting (as Android's slider is), so a restored backup or any
            // other writer moves the slider too.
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

        case .replay:
            SettingsRow(symbol: "chart.bar.fill", title: tr(.replay), subtitle: tr(.replaySubtitle)) {
                router.open(.replay)
            }
        case .workOutGenres:
            SettingsToggleRow(
                symbol: "tag.fill", title: tr(.workOutGenres),
                subtitle: settings.replayGenres ? tr(.replayGenresEnabledSubtitle) : tr(.replayGenresDisabledSubtitle),
                isOn: $settings.replayGenres)
        case .googleDriveBackup:
            DriveBackupSettingsRow { router.open(.driveBackup) }
        case .exportData: exportRow
        case .importData: importRow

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
                symbol: "person.2.fill", title: tr(.showPartyShortcut),
                subtitle: tr(.showPartyShortcutSubtitle), isOn: $settings.showPartyShortcut)
        case .showQueueHistory:
            SettingsToggleRow(
                symbol: "clock.arrow.circlepath", title: tr(.showQueueHistory),
                subtitle: tr(.showQueueHistorySubtitle), isOn: $settings.showQueueHistory)
        case .hideSongStatus:
            SettingsToggleRow(
                symbol: "eye.slash", title: tr(.hideSongStatus),
                subtitle: tr(.hideSongStatusSubtitle), isOn: $settings.hideSongStatus)

        case .appLanguage:
            SettingsRow(symbol: "globe", title: tr(.appLanguage), subtitle: AppLanguage.current().name()) {
                pickingLanguage = true
            }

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
            // Both files once the log has rotated. Turning the log on writes its first line at
            // once, so the current file is there to share even when this row was drawn before it.
            let files = DiagnosticLog.shared.existingFileURLs
            ShareLink(items: files.isEmpty ? [DiagnosticLog.shared.fileURL] : files) {
                SettingsRow(
                    symbol: "square.and.arrow.up", title: tr(.shareDiagnosticLog),
                    subtitle: tr(.shareDiagnosticLogSubtitle))
            }
            .buttonStyle(SettingsRowButtonStyle())
        case .appIcon:
            AppIconPickerRow()
        }
    }
}
