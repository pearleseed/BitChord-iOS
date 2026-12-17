import Foundation

// Ports SettingsSearch / SettingsGroupScope / SearchableSettingsGroup from ui/screens/SettingsSheet.kt.
//
// Android decided which rows answered the query while composing them; here the same decision is a
// value (`SettingsCatalog.groups`) the screen renders, so the filtering is testable without a view.

/// What is typed into the search field, and whether a group, a row, or anything at all answered.
///
/// A blank query matches everything, so the screen with the field untouched is the screen as it
/// was before there was a field.
struct SettingsSearch {
    /// Trimmed, because a trailing space is a typo rather than a search for something ending in one
    /// — and on a phone keyboard it is one keystroke away from every word typed.
    let needle: String

    init(_ query: String) {
        needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isBlank: Bool { needle.isEmpty }

    /// Whether any of `keywords` contains the query, ignoring case (and, as iOS search does,
    /// diacritics). The group header counts for every row beneath it: searching "playback" turns up
    /// the playback group entire, not nothing at all.
    func matches(_ keywords: [String?]) -> Bool {
        guard !needle.isEmpty else { return true }
        return keywords.contains { keyword in
            guard let keyword else { return false }
            return keyword.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

/// Every row on the Settings screen, in Android's order.
///
/// Rows Android draws that iOS can't honour are left out, per PORTING.md §3: Output precision and
/// Prefer USB DAC (Android output rules), Liquid Glass (Haze/glass shaders; SwiftUI materials are
/// always on), Export compatible downloads (no shared Music folder), Stop music on close (iOS has
/// no task-removed callback for a playing audio app), the whole Performance group (ProMotion is the
/// system's) and the whole Local music group (MediaStore scanning; Files imports live on the
/// Downloads screen).
enum SettingsRowID: String, CaseIterable, Hashable {
    // No header: the account and the party.
    case account, listenTogether
    // Audio quality
    case source, onWifi, onMobileData, dolbyAtmos, directSourceStream
    // Downloads
    case downloadQuality, downloadWifiOnly, autoDownloadLikedSongs, autoSyncSavedPlaylists, filterNonMusicAudio
    // Playback
    case preferMusicOnly, loudnessNormalization, crossfade, sleepTimerFadeOut, automix, automixArtTransition,
        automixMiniArtTransition, automixPerformance, skipSilence, spatialAudio, equalizer
    // Appearance
    case theme, reduceAnimation, reduceDynamicBlur, fullScreenCoverArt, legacyMeshGradient,
        simplePlayerLayout, hidePlayerStatusBar, showLyricsPreview, showBestPart, squareVideoThumbnails,
        showDetailArtwork, appFont,
        animatedCoverArt, animatedCoverCellular, spotifyCanvas, artistSignature, syncedLyrics, lyricsBlur,
        letterByLetterLyrics, lyricsSources, translationLanguage,
        homeShowRecents, homeShowTopPicks, homeShowMoods, homeHideVideos
    // Storage
    case showCacheFolder, songCacheLimit, clearSongCache, clearImageCache
    // Your data
    case replay, workOutGenres, googleDriveBackup, exportData, importData
    // Miscellaneous
    case playNextOnSwipe, dontRepeatSongs, hideVolumeBar, showTotalTime, showPartyShortcut, showQueueHistory,
        hideSongStatus
    // Language
    case appLanguage
    // Advanced
    case smartVersionAlignment, showNerdStats, appIcon, keepDiagnosticLog, shareDiagnosticLog
}

/// One searchable setting: what somebody might type looking for it, and whether it is drawn as
/// part of the row above it (Android's `divided = false`) rather than as a setting of its own.
struct SettingsRowSpec: Hashable, Identifiable {
    let id: SettingsRowID
    let keywords: [String]
    var isSubRow = false
}

/// One group of rows under an optional header.
struct SettingsGroupSpec: Hashable, Identifiable {
    let id: String
    let header: String?
    var rows: [SettingsRowSpec]
}

/// The switches that decide which rows exist at all, read off `AppSettings`.
struct SettingsVisibility: Hashable {
    /// Automix picks its own overlap, so the crossfade slider goes while it is on.
    var automix = false
    /// The cellular and Spotify rows only mean something while animated covers are on.
    var animatedCanvas = true
    /// The lyrics appearance and source rows only apply while synced lyrics are on.
    var syncedLyrics = true
    /// The app icon row only where the system can change the icon: not on Mac Catalyst, which
    /// keeps one Dock icon.
    var alternateIcons = true
    /// Sharing the log file only means something while it is being kept.
    var diagnosticLog = true
}

/// The Settings screen's rows, grouped and filtered.
enum SettingsCatalog {
    /// Every group that has a row answering `search`, with only those rows, in Android's order. An
    /// empty result is the "no settings match" state.
    static func groups(visibility: SettingsVisibility, search: SettingsSearch) -> [SettingsGroupSpec] {
        allGroups(visibility: visibility).compactMap { group in
            var filtered = group
            filtered.rows = group.rows.filter { search.matches([group.header] + $0.keywords) }
            return filtered.rows.isEmpty ? nil : filtered
        }
    }

    /// Every group and row that exists for these switches, before any search.
    static func allGroups(visibility visibilityState: SettingsVisibility) -> [SettingsGroupSpec] {
        func row(_ id: SettingsRowID, _ title: String, _ extra: String..., sub: Bool = false) -> SettingsRowSpec {
            SettingsRowSpec(id: id, keywords: [title] + extra, isSubRow: sub)
        }
        var playback = [
            row(.preferMusicOnly, L10n.preferMusicOnly, "video", "audio", "music video"),
            row(
                .loudnessNormalization, L10n.loudnessNormalization, "loudness", "volume", "normalize", "replaygain",
                "lufs")
        ]
        if !visibilityState.automix {
            playback.append(row(.crossfade, L10n.crossfade, "fade", "gapless"))
        }
        playback.append(
            row(
                .automix, L10n.automix, "crossfade", "smart fade", "mix", "art transition", "mini-player", "cover",
                "artwork"))
        if visibilityState.automix {
            playback += [
                row(
                    .automixArtTransition, L10n.automixArtTransition, L10n.automixArtTransitionSubtitle, "automix",
                    "art transition", "cover", "artwork", "player", sub: true),
                row(
                    .automixMiniArtTransition, L10n.automixMiniArtTransition, L10n.automixMiniArtTransitionSubtitle,
                    "automix", "art transition", "mini-player", "cover", "artwork", sub: true)
            ]
        }
        playback += [
            row(.automixPerformance, L10n.automixPerformance, "cpu", "battery"),
            row(.sleepTimerFadeOut, L10n.tr("sleep_timer_fade_out"), L10n.sleepTimer, "sleep timer", "fade"),
            row(.skipSilence, L10n.skipSilence, "silence"),
            row(.spatialAudio, L10n.spatialAudio, "surround", "3d"),
            row(.equalizer, L10n.equalizer, "eq", "bass", "treble")
        ]

        var appearance = [
            row(.theme, L10n.theme, "dark mode", "light mode"),
            row(.reduceAnimation, L10n.reduceAnimation, "motion"),
            row(.reduceDynamicBlur, L10n.reduceDynamicBlur, "blur", "performance"),
            row(.fullScreenCoverArt, L10n.fullScreenCoverArt, "artwork", "player"),
            row(.legacyMeshGradient, L10n.legacyMeshGradient, "background", "player"),
            row(.simplePlayerLayout, L10n.simplePlayerLayout, "simple", "detailed", "minimal", "player", "layout"),
            row(.hidePlayerStatusBar, L10n.hidePlayerStatusBar, "status bar", "fullscreen", "player"),
            row(.showLyricsPreview, L10n.showLyricsPreview, "lyrics preview", "strip", "player"),
            row(
                .showBestPart, L10n.showBestPart, L10n.showBestPartSubtitle, "best part", "highlight", "chorus",
                "most replayed", "artwork", "player"),
            row(
                .squareVideoThumbnails, L10n.squareVideoThumbnails, "square", "video", "thumbnails", "16:9",
                "widescreen"),
            row(.showDetailArtwork, L10n.showDetailArtwork, "header artwork", "detail artwork", "album", "artist"),
            row(.appFont, L10n.appFont, L10n.appFontSubtitle, "font", "typeface", "rounded", "serif", "monospaced"),
            // Carries the keywords of the rows that only appear once it is on, so searching
            // "spotify" with animated covers off turns up the switch that brings that row back.
            row(
                .animatedCoverArt, L10n.animatedCoverArt, L10n.tr("disable_spotify_canvas"), "canvas", "video",
                "spotify")
        ]
        if visibilityState.animatedCanvas {
            appearance += [
                row(.animatedCoverCellular, L10n.animatedCoverCellular, "canvas", "cellular", sub: true),
                row(
                    .spotifyCanvas, L10n.integrateSpotifyCanvas, L10n.tr("disable_spotify_canvas"), "spotify", "canvas",
                    sub: true)
            ]
        }
        appearance.append(
            row(.artistSignature, L10n.artistSignature, "artist", "signature", "wordmark", "header", "artwork"))
        appearance.append(row(.syncedLyrics, L10n.syncedLyrics, "lyrics", "translation", "lrclib", "musixmatch"))
        if visibilityState.syncedLyrics {
            appearance += [
                row(.lyricsBlur, L10n.blurUnfocusedLyrics, "lyrics", "blur"),
                row(.letterByLetterLyrics, L10n.letterByLetterLyrics, "lyrics", "karaoke", "word sync", "highlight"),
                row(.lyricsSources, L10n.lyricsSources, "lyrics", "lrclib", "musixmatch"),
                row(.translationLanguage, L10n.translationLanguage, "lyrics", "translate")
            ]
        }
        appearance += [
            row(.homeShowRecents, L10n.homeShowRecents, "home", "recents", "recently played"),
            row(.homeShowTopPicks, L10n.homeShowTopPicks, "home", "top picks", "quick picks", "picks"),
            row(.homeShowMoods, L10n.homeShowMoods, "home", "moods", "genres", "vibes"),
            row(.homeHideVideos, L10n.homeHideVideos, "home", "hide videos", "videos", "music video")
        ]

        return [
            SettingsGroupSpec(
                id: "account", header: nil,
                rows: [
                    // The row opens the scrobbling screen, so the services it signs into are worth
                    // typing even though none is named on the row.
                    row(
                        .account, L10n.accountIntegrations, "scrobbling", "last.fm", "listenbrainz",
                        L10n.youtubePremiumAudio, "premium"),
                    row(.listenTogether, L10n.listenTogether, "jam", "party", "sync", "friends")
                ]),
            SettingsGroupSpec(
                id: "audioQuality", header: L10n.audioQuality,
                rows: [
                    row(.source, L10n.source, L10n.sourcesSubtitle, "addon", "lossless"),
                    row(.onWifi, L10n.onWifi, "wi-fi", "streaming quality"),
                    row(.onMobileData, L10n.onMobileData, "cellular", "streaming quality"),
                    row(.dolbyAtmos, L10n.dolbyAtmos, "surround", "e-ac-3"),
                    row(
                        .directSourceStream, L10n.directSourceStream, L10n.directSourceStreamSubtitle, "addon",
                        "lossless", "atmos", "youtube", "fallback")
                ]),
            SettingsGroupSpec(
                id: "downloads", header: L10n.downloads,
                rows: [
                    row(.downloadQuality, L10n.downloadQuality, "offline", "lossless"),
                    row(.downloadWifiOnly, L10n.downloadWifiOnly, "wi-fi", "cellular", sub: true),
                    row(
                        .autoDownloadLikedSongs, L10n.autoDownloadLikedSongs, L10n.autoDownloadLikedSongsSubtitle,
                        "liked", "likes", "sync", "offline", "auto"),
                    row(
                        .autoSyncSavedPlaylists, L10n.autoSyncSavedPlaylists, L10n.autoSyncSavedPlaylistsSubtitle,
                        "playlist", "downloaded playlists", "sync", "offline", "auto"),
                    row(
                        .filterNonMusicAudio, L10n.filterNonMusicAudio, L10n.filterNonMusicAudioSubtitle,
                        "filter", "import", "local music", "short", "wav", "recordings", "voice notes")
                ]),
            SettingsGroupSpec(id: "playback", header: L10n.playback, rows: playback),
            SettingsGroupSpec(id: "appearance", header: L10n.appearance, rows: appearance),
            SettingsGroupSpec(
                id: "storage", header: L10n.storage,
                rows: [
                    row(.showCacheFolder, L10n.tr("show_cache_folder"), "offline backup", "cache", "library"),
                    row(.songCacheLimit, L10n.songCacheLimit, "cache", "space"),
                    row(.clearSongCache, L10n.clearSongCache, "cache", "free space"),
                    row(.clearImageCache, L10n.clearImageCache, "cache", "artwork", "free space")
                ]),
            SettingsGroupSpec(
                id: "yourData", header: L10n.yourData,
                rows: [
                    row(.replay, L10n.replay, "stats", "history", "wrapped"),
                    row(.workOutGenres, L10n.workOutGenres, "genre", "replay"),
                    row(
                        .googleDriveBackup, L10n.driveBackupTitle, L10n.driveBackupRowSubtitle,
                        "google", "drive", "cloud", "backup", "restore", "sync", "devices"),
                    row(.exportData, L10n.exportData, "backup"),
                    row(.importData, L10n.importData, "backup", "restore")
                ]),
            SettingsGroupSpec(
                id: "miscellaneous", header: L10n.miscellaneous,
                rows: [
                    row(.playNextOnSwipe, L10n.playNextOnSwipe, "swipe", "queue"),
                    row(.dontRepeatSongs, L10n.dontRepeatSongs, "radio", "suggestions"),
                    row(.hideVolumeBar, L10n.hideVolumeBar, "volume", "player"),
                    row(.showTotalTime, L10n.showTotalTime, "total", "remaining", "time", "duration", "player"),
                    row(
                        .showPartyShortcut, L10n.showPartyShortcut, "party shortcut", "listen together", "jam", "player"
                    ),
                    row(.showQueueHistory, L10n.showQueueHistory, "player", "queue", "history", "previously played"),
                    row(.hideSongStatus, L10n.hideSongStatus, "player", "playing from", "played by")
                ]),
            SettingsGroupSpec(
                id: "language", header: L10n.language,
                rows: [
                    row(.appLanguage, L10n.appLanguage, "locale", "translate")
                ]),
            SettingsGroupSpec(
                id: "advanced", header: L10n.advancedOptions,
                rows: [
                    row(
                        .smartVersionAlignment, L10n.smartVersionAlignment, "alignment", "sync", "waveform", "video",
                        "audio", "skit", "intro"),
                    row(.showNerdStats, L10n.showNerdStats, "debug", "bitrate", "codec"),
                    row(.keepDiagnosticLog, L10n.keepDiagnosticLog, "debug", "logs", "bug report", "support")
                ]
                    + (visibilityState.diagnosticLog
                        ? [
                            row(
                                .shareDiagnosticLog, L10n.shareDiagnosticLog, "debug", "logs", "bug report", "support",
                                "export")
                        ] : [])
                    + (visibilityState.alternateIcons ? [row(.appIcon, L10n.appIcon, "icon", "launcher", "logo")] : []))
        ]
    }
}
