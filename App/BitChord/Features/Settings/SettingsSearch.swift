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
            row(.preferMusicOnly, tr(.preferMusicOnly), "video", "audio", "music video"),
            row(
                .loudnessNormalization, tr(.loudnessNormalization), "loudness", "volume", "normalize", "replaygain",
                "lufs")
        ]
        if !visibilityState.automix {
            playback.append(row(.crossfade, tr(.crossfade), "fade", "gapless"))
        }
        playback.append(
            row(
                .automix, tr(.automix), "crossfade", "smart fade", "mix", "art transition", "mini-player", "cover",
                "artwork"))
        if visibilityState.automix {
            playback += [
                row(
                    .automixArtTransition, tr(.automixArtTransition), tr(.automixArtTransitionSubtitle), "automix",
                    "art transition", "cover", "artwork", "player", sub: true),
                row(
                    .automixMiniArtTransition, tr(.automixMiniArtTransition), tr(.automixMiniArtTransitionSubtitle),
                    "automix", "art transition", "mini-player", "cover", "artwork", sub: true)
            ]
        }
        playback += [
            row(.automixPerformance, tr(.automixPerformance), "cpu", "battery"),
            row(.sleepTimerFadeOut, tr(.sleepTimerFadeOut), tr(.sleepTimer), "sleep timer", "fade"),
            row(.skipSilence, tr(.skipSilence), "silence"),
            row(.spatialAudio, tr(.spatialAudio), "surround", "3d"),
            row(.equalizer, tr(.equalizer), "eq", "bass", "treble")
        ]

        var appearance = [
            row(.theme, tr(.theme), "dark mode", "light mode"),
            row(.reduceAnimation, tr(.reduceAnimation), "motion"),
            row(.reduceDynamicBlur, tr(.reduceDynamicBlur), "blur", "performance"),
            row(.fullScreenCoverArt, tr(.fullScreenCoverArt), "artwork", "player"),
            row(.legacyMeshGradient, tr(.legacyMeshGradient), "background", "player"),
            row(.simplePlayerLayout, tr(.simplePlayerLayout), "simple", "detailed", "minimal", "player", "layout"),
            row(.hidePlayerStatusBar, tr(.hidePlayerStatusBar), "status bar", "fullscreen", "player"),
            row(.showLyricsPreview, tr(.showLyricsPreview), "lyrics preview", "strip", "player"),
            row(
                .showBestPart, tr(.showBestPart), tr(.showBestPartSubtitle), "best part", "highlight", "chorus",
                "most replayed", "artwork", "player"),
            row(
                .squareVideoThumbnails, tr(.squareVideoThumbnails), "square", "video", "thumbnails", "16:9",
                "widescreen"),
            row(.showDetailArtwork, tr(.showDetailArtwork), "header artwork", "detail artwork", "album", "artist"),
            row(.appFont, tr(.appFont), tr(.appFontSubtitle), "font", "typeface", "rounded", "serif", "monospaced"),
            // Carries the keywords of the rows that only appear once it is on, so searching
            // "spotify" with animated covers off turns up the switch that brings that row back.
            row(
                .animatedCoverArt, tr(.animatedCoverArt), tr(.disableSpotifyCanvas), "canvas", "video",
                "spotify")
        ]
        if visibilityState.animatedCanvas {
            appearance += [
                row(.animatedCoverCellular, tr(.animatedCoverCellular), "canvas", "cellular", sub: true),
                row(
                    .spotifyCanvas, tr(.integrateSpotifyCanvas), tr(.disableSpotifyCanvas), "spotify", "canvas",
                    sub: true)
            ]
        }
        appearance.append(
            row(.artistSignature, tr(.artistSignature), "artist", "signature", "wordmark", "header", "artwork"))
        appearance.append(row(.syncedLyrics, tr(.syncedLyrics), "lyrics", "translation", "lrclib", "musixmatch"))
        if visibilityState.syncedLyrics {
            appearance += [
                row(.lyricsBlur, tr(.blurUnfocusedLyrics), "lyrics", "blur"),
                row(.letterByLetterLyrics, tr(.letterByLetterLyrics), "lyrics", "karaoke", "word sync", "highlight"),
                row(.lyricsSources, tr(.lyricsSources), "lyrics", "lrclib", "musixmatch"),
                row(.translationLanguage, tr(.translationLanguage), "lyrics", "translate")
            ]
        }
        appearance += [
            row(.homeShowRecents, tr(.homeShowRecents), "home", "recents", "recently played"),
            row(.homeShowTopPicks, tr(.homeShowTopPicks), "home", "top picks", "quick picks", "picks"),
            row(.homeShowMoods, tr(.homeShowMoods), "home", "moods", "genres", "vibes"),
            row(.homeHideVideos, tr(.homeHideVideos), "home", "hide videos", "videos", "music video")
        ]

        return [
            SettingsGroupSpec(
                id: "account", header: nil,
                rows: [
                    // The row opens the scrobbling screen, so the services it signs into are worth
                    // typing even though none is named on the row.
                    row(
                        .account, tr(.accountIntegrations), "scrobbling", "last.fm", "listenbrainz",
                        tr(.youtubePremiumAudio), "premium"),
                    row(.listenTogether, tr(.listenTogether), "jam", "party", "sync", "friends")
                ]),
            SettingsGroupSpec(
                id: "audioQuality", header: tr(.audioQuality),
                rows: [
                    row(.source, tr(.source), tr(.sourcesSubtitle), "addon", "lossless"),
                    row(.onWifi, tr(.onWifi), "wi-fi", "streaming quality"),
                    row(.onMobileData, tr(.onMobileData), "cellular", "streaming quality"),
                    row(.dolbyAtmos, tr(.dolbyAtmos), "surround", "e-ac-3"),
                    row(
                        .directSourceStream, tr(.directSourceStream), tr(.directSourceStreamSubtitle), "addon",
                        "lossless", "atmos", "youtube", "fallback")
                ]),
            SettingsGroupSpec(
                id: "downloads", header: tr(.downloads),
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
            SettingsGroupSpec(id: "playback", header: tr(.playback), rows: playback),
            SettingsGroupSpec(id: "appearance", header: tr(.appearance), rows: appearance),
            SettingsGroupSpec(
                id: "storage", header: tr(.storage),
                rows: [
                    row(.showCacheFolder, tr(.showCacheFolder), "offline backup", "cache", "library"),
                    row(.songCacheLimit, tr(.songCacheLimit), "cache", "space"),
                    row(.clearSongCache, tr(.clearSongCache), "cache", "free space"),
                    row(.clearImageCache, tr(.clearImageCache), "cache", "artwork", "free space")
                ]),
            SettingsGroupSpec(
                id: "yourData", header: tr(.yourData),
                rows: [
                    row(.replay, tr(.replay), "stats", "history", "wrapped"),
                    row(.workOutGenres, tr(.workOutGenres), "genre", "replay"),
                    row(
                        .googleDriveBackup, tr(.driveBackupTitle), tr(.driveBackupRowSubtitle),
                        "google", "drive", "cloud", "backup", "restore", "sync", "devices"),
                    row(.exportData, tr(.exportData), "backup"),
                    row(.importData, tr(.importData), "backup", "restore")
                ]),
            SettingsGroupSpec(
                id: "miscellaneous", header: tr(.miscellaneous),
                rows: [
                    row(.playNextOnSwipe, tr(.playNextOnSwipe), "swipe", "queue"),
                    row(.dontRepeatSongs, tr(.dontRepeatSongs), "radio", "suggestions"),
                    row(.hideVolumeBar, tr(.hideVolumeBar), "volume", "player"),
                    row(.showTotalTime, tr(.showTotalTime), "total", "remaining", "time", "duration", "player"),
                    row(
                        .showPartyShortcut, tr(.showPartyShortcut), "party shortcut", "listen together", "jam", "player"
                    ),
                    row(.showQueueHistory, tr(.showQueueHistory), "player", "queue", "history", "previously played"),
                    row(.hideSongStatus, tr(.hideSongStatus), "player", "playing from", "played by")
                ]),
            SettingsGroupSpec(
                id: "language", header: tr(.language),
                rows: [
                    row(.appLanguage, tr(.appLanguage), "locale", "translate")
                ]),
            SettingsGroupSpec(
                id: "advanced", header: tr(.advancedOptions),
                rows: [
                    row(
                        .smartVersionAlignment, tr(.smartVersionAlignment), "alignment", "sync", "waveform", "video",
                        "audio", "skit", "intro"),
                    row(.showNerdStats, tr(.showNerdStats), "debug", "bitrate", "codec"),
                    row(.keepDiagnosticLog, tr(.keepDiagnosticLog), "debug", "logs", "bug report", "support")
                ]
                    + (visibilityState.diagnosticLog
                        ? [
                            row(
                                .shareDiagnosticLog, tr(.shareDiagnosticLog), "debug", "logs", "bug report", "support",
                                "export")
                        ] : [])
                    + (visibilityState.alternateIcons ? [row(.appIcon, tr(.appIcon), "icon", "launcher", "logo")] : []))
        ]
    }
}
