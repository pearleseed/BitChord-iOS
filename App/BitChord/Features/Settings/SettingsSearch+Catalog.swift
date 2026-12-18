import Foundation

extension SettingsCatalog {
    static func accountSections() -> [SettingsGroupSpec] {
        [
            SettingsGroupSpec(
                id: "profile", header: tr(.settingsGroupProfile),
                rows: [
                    row(
                        .account, tr(.accountIntegrations), "scrobbling", "last.fm", "listenbrainz",
                        tr(.youtubePremiumAudio), "premium"),
                    row(.listenTogether, tr(.listenTogether), "jam", "party", "sync", "friends"),
                    row(
                        .showPartyShortcut, tr(.showPartyShortcut), "party shortcut", "listen together", "jam",
                        "player")
                ])
        ]
    }

    static func qualitySections() -> [SettingsGroupSpec] {
        [
            SettingsGroupSpec(
                id: "streaming", header: tr(.settingsGroupStreaming),
                rows: [
                    row(.onWifi, tr(.onWifi), "wi-fi", "streaming quality"),
                    row(.onMobileData, tr(.onMobileData), "cellular", "streaming quality"),
                    row(.dolbyAtmos, tr(.dolbyAtmos), "surround", "e-ac-3")
                ]),
            SettingsGroupSpec(
                id: "sources", header: tr(.settingsGroupSources),
                rows: [
                    row(.source, tr(.source), tr(.sourcesSubtitle), "addon", "lossless"),
                    row(
                        .directSourceStream, tr(.directSourceStream), tr(.directSourceStreamSubtitle), "addon",
                        "lossless", "atmos", "youtube", "fallback")
                ])
        ]
    }

    static func playbackSections() -> [SettingsGroupSpec] {
        [
            SettingsGroupSpec(
                id: "playback", header: tr(.playback),
                rows: [
                    row(.preferMusicOnly, tr(.preferMusicOnly), "video", "audio", "music video"),
                    row(.skipSilence, tr(.skipSilence), "silence"),
                    row(.sleepTimerFadeOut, tr(.sleepTimerFadeOut), tr(.sleepTimer), "sleep timer", "fade")
                ]),
            SettingsGroupSpec(
                id: "queue", header: tr(.settingsGroupQueue),
                rows: [
                    row(.playNextOnSwipe, tr(.playNextOnSwipe), "swipe", "queue"),
                    row(.dontRepeatSongs, tr(.dontRepeatSongs), "radio", "suggestions"),
                    row(.showQueueHistory, tr(.showQueueHistory), "player", "queue", "history", "previously played")
                ])
        ]
    }

    static func audioSections(visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        var transitions: [SettingsRowSpec] = [
            row(
                .automix, tr(.automix), "crossfade", "smart fade", "mix", "art transition", "mini-player",
                "cover", "artwork")
        ]
        if !visibility.automix {
            transitions.append(row(.crossfade, tr(.crossfade), "fade", "gapless"))
        } else {
            transitions += [
                row(
                    .automixArtTransition, tr(.automixArtTransition), tr(.automixArtTransitionSubtitle),
                    "automix", "art transition", "cover", "artwork", "player", sub: true),
                row(
                    .automixMiniArtTransition, tr(.automixMiniArtTransition), tr(.automixMiniArtTransitionSubtitle),
                    "automix", "art transition", "mini-player", "cover", "artwork", "sub", sub: true)
            ]
        }
        transitions.append(row(.automixPerformance, tr(.automixPerformance), "cpu", "battery"))
        return [
            SettingsGroupSpec(
                id: "audio", header: tr(.settingsGroupAudio),
                rows: [
                    row(.equalizer, tr(.equalizer), "eq", "bass", "treble"),
                    row(
                        .loudnessNormalization, tr(.loudnessNormalization), "loudness", "volume", "normalize",
                        "replaygain", "lufs"),
                    row(.spatialAudio, tr(.spatialAudio), "surround", "3d")
                ]),
            SettingsGroupSpec(id: "transitions", header: tr(.settingsGroupTransitions), rows: transitions)
        ]
    }

    static func playerSections(visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        var artwork: [SettingsRowSpec] = [
            row(.fullScreenCoverArt, tr(.fullScreenCoverArt), "artwork", "player"),
            row(.legacyMeshGradient, tr(.legacyMeshGradient), "background", "player"),
            row(
                .animatedCoverArt, tr(.animatedCoverArt), tr(.disableSpotifyCanvas), "canvas", "video",
                "spotify")
        ]
        if visibility.animatedCanvas {
            artwork += [
                row(.animatedCoverCellular, tr(.animatedCoverCellular), "canvas", "cellular", sub: true),
                row(
                    .spotifyCanvas, tr(.integrateSpotifyCanvas), tr(.disableSpotifyCanvas), "spotify", "canvas",
                    sub: true)
            ]
        }
        return [
            SettingsGroupSpec(
                id: "player", header: tr(.settingsGroupPlayer),
                rows: [
                    row(
                        .simplePlayerLayout, tr(.simplePlayerLayout), "simple", "detailed", "minimal", "player",
                        "layout"),
                    row(
                        .showBestPart, tr(.showBestPart), tr(.showBestPartSubtitle), "best part", "highlight",
                        "chorus", "most replayed", "song menu", "menu", "player"),
                    row(.showLyricsPreview, tr(.showLyricsPreview), "lyrics preview", "strip", "player"),
                    row(.hidePlayerStatusBar, tr(.hidePlayerStatusBar), "status bar", "fullscreen", "player"),
                    row(.hideVolumeBar, tr(.hideVolumeBar), "volume", "player"),
                    row(.showTotalTime, tr(.showTotalTime), "total", "remaining", "time", "duration", "player"),
                    row(.hideSongStatus, tr(.hideSongStatus), "player", "playing from", "played by")
                ]),
            SettingsGroupSpec(id: "artwork", header: tr(.settingsGroupArtwork), rows: artwork)
        ]
    }

    static func lyricsSections(visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        var display: [SettingsRowSpec] = [
            row(.syncedLyrics, tr(.syncedLyrics), "lyrics", "translation", "lrclib", "musixmatch")
        ]
        if visibility.syncedLyrics {
            display += [
                row(.lyricsBlur, tr(.blurUnfocusedLyrics), "lyrics", "blur"),
                row(.letterByLetterLyrics, tr(.letterByLetterLyrics), "lyrics", "karaoke", "word sync", "highlight")
            ]
        }
        var sections = [SettingsGroupSpec(id: "display", header: tr(.settingsGroupDisplay), rows: display)]
        if visibility.syncedLyrics {
            sections.append(
                SettingsGroupSpec(
                    id: "sourcesAndTranslation", header: tr(.settingsGroupSourcesTranslation),
                    rows: [
                        row(.lyricsSources, tr(.lyricsSources), "lyrics", "lrclib", "musixmatch"),
                        row(.translationLanguage, tr(.translationLanguage), "lyrics", "translate")
                    ]))
        }
        return sections
    }

    static func appearanceSections(visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        var appRows: [SettingsRowSpec] = [
            row(.theme, tr(.theme), "dark mode", "light mode"),
            row(.appLanguage, tr(.appLanguage), "locale", "translate", tr(.language)),
            row(
                .appFont, tr(.appFont), tr(.appFontSubtitle), "font", "typeface", "rounded", "serif",
                "monospaced")
        ]
        if visibility.alternateIcons {
            appRows.append(row(.appIcon, tr(.appIcon), "icon", "launcher", "logo"))
        }
        appRows += [
            row(.reduceAnimation, tr(.reduceAnimation), "motion"),
            row(.reduceDynamicBlur, tr(.reduceDynamicBlur), "blur", "performance")
        ]
        return [
            SettingsGroupSpec(id: "app", header: tr(.settingsGroupApp), rows: appRows),
            SettingsGroupSpec(
                id: "home", header: tr(.home),
                rows: [
                    row(.homeShowRecents, tr(.homeShowRecents), "home", "recents", "recently played"),
                    row(.homeShowTopPicks, tr(.homeShowTopPicks), "home", "top picks", "quick picks", "picks"),
                    row(.homeShowMoods, tr(.homeShowMoods), "home", "moods", "genres", "vibes"),
                    row(.homeHideVideos, tr(.homeHideVideos), "home", "hide videos", "videos", "music video")
                ]),
            SettingsGroupSpec(
                id: "imagery", header: tr(.settingsGroupImagery),
                rows: [
                    row(
                        .squareVideoThumbnails, tr(.squareVideoThumbnails), "square", "video", "thumbnails",
                        "16:9", "widescreen"),
                    row(
                        .showDetailArtwork, tr(.showDetailArtwork), "header artwork", "detail artwork", "album",
                        "artist"),
                    row(
                        .artistSignature, tr(.artistSignature), "artist", "signature", "wordmark", "header",
                        "artwork")
                ])
        ]
    }

    static func downloadsSections() -> [SettingsGroupSpec] {
        [
            SettingsGroupSpec(
                id: "offline", header: tr(.settingsGroupOffline),
                rows: [
                    row(.downloadQuality, tr(.downloadQuality), "offline", "lossless"),
                    row(.downloadWifiOnly, tr(.downloadWifiOnly), "wi-fi", "cellular", sub: true),
                    row(
                        .autoDownloadLikedSongs, tr(.autoDownloadLikedSongs), tr(.autoDownloadLikedSongsSubtitle),
                        "liked", "likes", "sync", "offline", "auto"),
                    row(
                        .autoSyncSavedPlaylists, tr(.autoSyncSavedPlaylists), tr(.autoSyncSavedPlaylistsSubtitle),
                        "playlist", "downloaded playlists", "sync", "offline", "auto"),
                    row(
                        .filterNonMusicAudio, tr(.filterNonMusicAudio), tr(.filterNonMusicAudioSubtitle),
                        "filter", "import", "local music", "short", "wav", "recordings", "voice notes")
                ]),
            SettingsGroupSpec(
                id: "cache", header: tr(.settingsGroupCache),
                rows: [
                    row(.songCacheLimit, tr(.songCacheLimit), "cache", "space", tr(.storage)),
                    row(.showCacheFolder, tr(.showCacheFolder), "offline backup", "cache", "library", tr(.storage)),
                    row(.clearSongCache, tr(.clearSongCache), "cache", "free space", tr(.storage)),
                    row(.clearImageCache, tr(.clearImageCache), "cache", "artwork", "free space", tr(.storage))
                ])
        ]
    }

    static func replaySections(visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        var sections: [SettingsGroupSpec] = []
        if visibility.replay {
            sections.append(
                SettingsGroupSpec(
                    id: "listeningHistory", header: tr(.settingsGroupListeningHistory),
                    rows: [
                        row(.replay, tr(.replay), "stats", "history", "wrapped"),
                        row(.workOutGenres, tr(.workOutGenres), "genre", "replay")
                    ]))
        }
        var driveKeywords = ["google", "drive", "cloud", "backup", "restore", "sync", "devices"]
        if visibility.replay { driveKeywords.insert(tr(.driveBackupRowSubtitle), at: 0) }
        sections.append(
            SettingsGroupSpec(
                id: "backup", header: visibility.replay ? tr(.settingsGroupBackup) : nil,
                rows: [
                    SettingsRowSpec(id: .googleDriveBackup, keywords: [tr(.driveBackupTitle)] + driveKeywords),
                    row(.exportData, tr(.exportData), "backup"),
                    row(.importData, tr(.importData), "backup", "restore")
                ]))
        return sections
    }

    static func advancedSections(visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        var diagnostics: [SettingsRowSpec] = [
            row(.keepDiagnosticLog, tr(.keepDiagnosticLog), "debug", "logs", "bug report", "support")
        ]
        if visibility.diagnosticLog {
            diagnostics.append(
                row(
                    .shareDiagnosticLog, tr(.shareDiagnosticLog), "debug", "logs", "bug report", "support",
                    "export"))
        }
        return [
            SettingsGroupSpec(
                id: "playback", header: tr(.playback),
                rows: [
                    row(
                        .smartVersionAlignment, tr(.smartVersionAlignment), "alignment", "sync", "waveform",
                        "video", "audio", "skit", "intro"),
                    row(.showNerdStats, tr(.showNerdStats), "debug", "bitrate", "codec")
                ]),
            SettingsGroupSpec(id: "diagnostics", header: tr(.settingsGroupDiagnostics), rows: diagnostics)
        ]
    }
}
