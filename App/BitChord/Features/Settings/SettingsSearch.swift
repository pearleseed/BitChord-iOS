import Foundation

/// What is typed into the search field, and whether a group, a row, or anything at all answered.
///
/// A blank query matches everything. Normalizes Vietnamese `đ`/`Đ` to `d` in addition to standard
/// case- and diacritic-insensitive matching so queries like `"dong bo"` match `"đồng bộ"`.
struct SettingsSearch {
    /// Trimmed, because a trailing space is a typo rather than a search for something ending in one.
    let needle: String
    private let normalizedNeedle: String

    init(_ query: String) {
        needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        normalizedNeedle = Self.normalize(needle)
    }

    var isBlank: Bool { needle.isEmpty }

    /// Whether any of `keywords` contains the query, ignoring case, diacritics, and Vietnamese `đ`/`Đ`.
    func matches(_ keywords: [String?]) -> Bool {
        guard !normalizedNeedle.isEmpty else { return true }
        return keywords.contains { keyword in
            guard let keyword else { return false }
            return Self.normalize(keyword).range(
                of: normalizedNeedle, options: [.caseInsensitive, .diacriticInsensitive])
                != nil
        }
    }

    private static func normalize(_ value: String) -> String {
        value.replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "Đ", with: "D")
    }
}

/// The 10 top-level categories on the Settings hub, following Apple Settings grouping.
enum SettingsCategoryID: String, CaseIterable, Identifiable, Hashable, Sendable {
    case accountAndConnections
    case qualityAndSources
    case playbackAndQueue
    case audioAndAutomix
    case playerAndArtwork
    case lyrics
    case appearanceAndLanguage
    case downloadsAndStorage
    case replayAndBackup
    case advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accountAndConnections: return tr(.settingsCatAccountConnections)
        case .qualityAndSources: return tr(.settingsCatQualitySources)
        case .playbackAndQueue: return tr(.settingsCatPlaybackQueue)
        case .audioAndAutomix: return tr(.settingsCatAudioAutomix)
        case .playerAndArtwork: return tr(.settingsCatPlayerArtwork)
        case .lyrics: return tr(.openLyrics)
        case .appearanceAndLanguage: return tr(.settingsCatAppearanceLanguage)
        case .downloadsAndStorage: return tr(.settingsCatDownloadsStorage)
        case .replayAndBackup:
            return ReplayFeature.isEnabled ? tr(.settingsCatReplayBackup) : tr(.settingsGroupBackup)
        case .advanced: return tr(.settingsCatAdvanced)
        }
    }

    var symbol: String {
        switch self {
        case .accountAndConnections: return "person"
        case .qualityAndSources: return "wifi"
        case .playbackAndQueue: return "play"
        case .audioAndAutomix: return "waveform"
        case .playerAndArtwork: return "play.rectangle"
        case .lyrics: return "quote.bubble"
        case .appearanceAndLanguage: return "paintpalette"
        case .downloadsAndStorage: return "arrow.down.circle"
        case .replayAndBackup: return ReplayFeature.isEnabled ? "chart.bar" : "icloud"
        case .advanced: return "gearshape"
        }
    }

    var accessibilityID: String { "settings.category.\(rawValue)" }
}

/// A cluster of categories on the root Settings hub.
struct SettingsHubSection: Identifiable, Hashable {
    let id: String
    let header: String?
    let categories: [SettingsCategoryID]
}

/// Every setting row across the Settings screens.
enum SettingsRowID: String, CaseIterable, Hashable {
    // Account & connections
    case account, listenTogether, showPartyShortcut
    // Quality & sources
    case source, onWifi, onMobileData, dolbyAtmos, directSourceStream
    // Playback & queue
    case preferMusicOnly, skipSilence, sleepTimerFadeOut, playNextOnSwipe, dontRepeatSongs, showQueueHistory
    // Audio & Automix
    case equalizer, loudnessNormalization, spatialAudio, automix, crossfade, automixArtTransition,
        automixMiniArtTransition, automixPerformance
    // Player & artwork
    case simplePlayerLayout, showBestPart, showLyricsPreview, hidePlayerStatusBar, hideVolumeBar, showTotalTime,
        hideSongStatus, fullScreenCoverArt, legacyMeshGradient, animatedCoverArt, animatedCoverCellular, spotifyCanvas
    // Lyrics
    case syncedLyrics, lyricsBlur, letterByLetterLyrics, lyricsSources, translationLanguage
    // Appearance & language
    case theme, appLanguage, appFont, appIcon, reduceAnimation, reduceDynamicBlur, homeShowRecents,
        homeShowTopPicks, homeShowMoods, homeHideVideos, squareVideoThumbnails, showDetailArtwork, artistSignature
    // Downloads & storage
    case downloadQuality, downloadWifiOnly, autoDownloadLikedSongs, autoSyncSavedPlaylists, filterNonMusicAudio,
        songCacheLimit, showCacheFolder, clearSongCache, clearImageCache
    // Replay & backup
    case replay, workOutGenres, googleDriveBackup, exportData, importData
    // Advanced
    case smartVersionAlignment, showNerdStats, keepDiagnosticLog, shareDiagnosticLog
}

/// One searchable setting: what somebody might type looking for it, and whether it is drawn as
/// part of the row above it rather than as a setting of its own.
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
    /// Replay listening-history rows are hidden while the feature flag is off.
    var replay = ReplayFeature.isEnabled
}

/// The Settings screens' categories, sub-sections, and search catalog.
enum SettingsCatalog {
    /// The four hub sections on the root Settings screen.
    static var hubSections: [SettingsHubSection] {
        [
            SettingsHubSection(id: "account", header: nil, categories: [.accountAndConnections]),
            SettingsHubSection(
                id: "listening", header: tr(.settingsSectionListening),
                categories: [.qualityAndSources, .playbackAndQueue, .audioAndAutomix]),
            SettingsHubSection(
                id: "personalization", header: tr(.settingsSectionPersonalization),
                categories: [.playerAndArtwork, .lyrics, .appearanceAndLanguage]),
            SettingsHubSection(
                id: "dataAndSystem", header: tr(.settingsSectionDataSystem),
                categories: [.downloadsAndStorage, .replayAndBackup, .advanced])
        ]
    }

    /// Sub-sections inside `category`, shaped by `visibility`.
    static func sections(for category: SettingsCategoryID, visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        switch category {
        case .accountAndConnections: return accountSections()
        case .qualityAndSources: return qualitySections()
        case .playbackAndQueue: return playbackSections()
        case .audioAndAutomix: return audioSections(visibility: visibility)
        case .playerAndArtwork: return playerSections(visibility: visibility)
        case .lyrics: return lyricsSections(visibility: visibility)
        case .appearanceAndLanguage: return appearanceSections(visibility: visibility)
        case .downloadsAndStorage: return downloadsSections()
        case .replayAndBackup: return replaySections(visibility: visibility)
        case .advanced: return advancedSections(visibility: visibility)
        }
    }

    /// Every category that has a row answering `search`, with only those rows, in hub order.
    static func groups(visibility: SettingsVisibility, search: SettingsSearch) -> [SettingsGroupSpec] {
        SettingsCategoryID.allCases.compactMap { category in
            let matches = sections(for: category, visibility: visibility).flatMap { section in
                section.rows.filter { spec in
                    search.matches([category.title, section.header] + spec.keywords)
                }
            }
            return matches.isEmpty
                ? nil : SettingsGroupSpec(id: category.rawValue, header: category.title, rows: matches)
        }
    }

    /// Every category and its flattened rows for `visibility`, before any search.
    static func allGroups(visibility: SettingsVisibility) -> [SettingsGroupSpec] {
        SettingsCategoryID.allCases.map { category in
            SettingsGroupSpec(
                id: category.rawValue,
                header: category.title,
                rows: sections(for: category, visibility: visibility).flatMap(\.rows)
            )
        }
    }

    static func row(_ id: SettingsRowID, _ title: String, _ extra: String..., sub: Bool = false) -> SettingsRowSpec {
        SettingsRowSpec(id: id, keywords: [title] + extra, isSubRow: sub)
    }
}
