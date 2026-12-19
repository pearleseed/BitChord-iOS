import Foundation
import Observation

/// Domain store for appearance, canvas, lyrics, and library preferences.
@MainActor
@Observable
public final class AppearancePreferences {
    @ObservationIgnored private let io: DefaultsPreferenceIO
    private static let maxDetailSongSorts = 500
    private static let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()
    private static let decoder = JSONDecoder()

    public var themeMode: ThemeMode = .dark {
        didSet { io.write(.themeMode, themeMode.rawValue) }
    }
    public var showNerdStats: Bool = false {
        didSet { io.write(.showNerdStats, showNerdStats) }
    }
    public var keepDiagnosticLog: Bool = true {
        didSet { io.write(.keepDiagnosticLog, keepDiagnosticLog) }
    }
    public var reduceAnimation: Bool = false {
        didSet { io.write(.reduceAnimation, reduceAnimation) }
    }
    public var reduceDynamicBlur: Bool = false {
        didSet { io.write(.reduceDynamicBlur, reduceDynamicBlur) }
    }
    public var hideVolumeBar: Bool = false {
        didSet { io.write(.hideVolumeBar, hideVolumeBar) }
    }
    public var showQueueHistory: Bool = true {
        didSet { io.write(.showQueueHistory, showQueueHistory) }
    }
    public var hideSongStatus: Bool = false {
        didSet { io.write(.hideSongStatus, hideSongStatus) }
    }
    public var fullBleedArtwork: Bool = true {
        didSet { io.write(.fullBleedArtwork, fullBleedArtwork) }
    }
    public var legacyMeshGradient: Bool = false {
        didSet { io.write(.legacyMeshGradient, legacyMeshGradient) }
    }
    public var lastPlayerScreen: LastPlayerScreen = .main {
        didSet { io.write(.lastPlayerScreen, lastPlayerScreen.rawValue) }
    }
    public var artistSignatureEnabled: Bool = false {
        didSet { io.write(.artistSignatureEnabled, artistSignatureEnabled) }
    }
    public var artistSignatureApiUrl: String = "" {
        didSet { io.write(.artistSignatureApiUrl, artistSignatureApiUrl) }
    }
    public var showTotalTime: Bool = false {
        didSet { io.write(.showTotalTime, showTotalTime) }
    }
    public var showLyricsPreview: Bool = true {
        didSet { io.write(.showLyricsPreview, showLyricsPreview) }
    }
    public var showBestPart: Bool = true {
        didSet { io.write(.showBestPart, showBestPart) }
    }
    public var hidePlayerStatusBar: Bool = false {
        didSet { io.write(.hidePlayerStatusBar, hidePlayerStatusBar) }
    }
    public var showPartyShortcut: Bool = true {
        didSet { io.write(.showPartyShortcut, showPartyShortcut) }
    }
    public var simplePlayerLayout: Bool = false {
        didSet { io.write(.simplePlayerLayout, simplePlayerLayout) }
    }
    public var squareVideoThumbnails: Bool = true {
        didSet { io.write(.squareVideoThumbnails, squareVideoThumbnails) }
    }
    public var showDetailArtwork: Bool = true {
        didSet { io.write(.showDetailArtwork, showDetailArtwork) }
    }
    public var appFont: AppFontChoice = .system {
        didSet { io.write(.appFont, appFont.rawValue) }
    }

    public var animatedCanvas: Bool = true {
        didSet { io.write(.animatedCanvas, animatedCanvas) }
    }
    public var canvasOverCellular: Bool = false {
        didSet { io.write(.canvasOverCellular, canvasOverCellular) }
    }
    public var spotifyCanvasAutoHide: Bool = true {
        didSet { io.write(.spotifyCanvasAutoHide, spotifyCanvasAutoHide) }
    }
    public var prioritizeSpotifyCanvas: Bool = false {
        didSet { io.write(.prioritizeSpotifyCanvas, prioritizeSpotifyCanvas) }
    }

    public var syncedLyrics: Bool = true {
        didSet { io.write(.syncedLyrics, syncedLyrics) }
    }
    public var lyricsBlur: Bool = true {
        didSet { io.write(.lyricsBlur, lyricsBlur) }
    }
    public var letterByLetterLyrics: Bool = true {
        didSet { io.write(.letterByLetterLyrics, letterByLetterLyrics) }
    }
    public var lyricsOffsetMs: Int = 0 {
        didSet {
            let clamped = min(
                max(lyricsOffsetMs, AppSettings.lyricsOffsetRangeMs.lowerBound),
                AppSettings.lyricsOffsetRangeMs.upperBound)
            if clamped != lyricsOffsetMs {
                lyricsOffsetMs = clamped
                return
            }
            io.write(.lyricsOffsetMs, lyricsOffsetMs)
        }
    }
    public var translationLanguage: String = "" {
        didSet { io.write(.translationLanguage, translationLanguage) }
    }
    public var lyricsSources: Set<LyricsSource> = LyricsSource.defaultEnabled {
        didSet {
            io.write(.lyricsSources, AppSettings.joinNames(LyricsSource.allCases.filter(lyricsSources.contains)))
            io.write(.lyricsSourcesSeen, AppSettings.joinNames(LyricsSource.allCases))
        }
    }
    public var lyricsSourceOrder: [LyricsSource] = LyricsSource.allCases {
        didSet {
            let normalized = AppSettings.completedOrder(lyricsSourceOrder)
            if normalized != lyricsSourceOrder {
                lyricsSourceOrder = normalized
                return
            }
            io.write(.lyricsSourceOrder, AppSettings.joinNames(lyricsSourceOrder))
        }
    }
    public var prioritizeSyllableSync: Bool = false {
        didSet { io.write(.prioritizeSyllableSync, prioritizeSyllableSync) }
    }

    public var replayGenres: Bool = true {
        didSet { io.write(.replayGenres, replayGenres) }
    }
    public var localMusicSort: LocalMusicSort = .titleAsc {
        didSet { io.write(.localMusicSort, localMusicSort.rawValue) }
    }
    public var downloadedMusicSort: LocalMusicSort = .titleAsc {
        didSet { io.write(.downloadedMusicSort, downloadedMusicSort.rawValue) }
    }
    public var localMusicViewType: LibraryViewType = .list {
        didSet { io.write(.localMusicViewType, localMusicViewType.rawValue) }
    }
    public var downloadedMusicViewType: LibraryViewType = .list {
        didSet { io.write(.downloadedMusicViewType, downloadedMusicViewType.rawValue) }
    }
    public var homeRecentsViewType: LibraryViewType = .list {
        didSet { io.write(.homeRecentsViewType, homeRecentsViewType.rawValue) }
    }
    public var homeShowRecents: Bool = true {
        didSet { io.write(.homeShowRecents, homeShowRecents) }
    }
    public var homeShowTopPicks: Bool = true {
        didSet { io.write(.homeShowTopPicks, homeShowTopPicks) }
    }
    public var homeShowMoods: Bool = true {
        didSet { io.write(.homeShowMoods, homeShowMoods) }
    }
    public var homeHideVideos: Bool = false {
        didSet { io.write(.homeHideVideos, homeHideVideos) }
    }
    public var homeSectionOrder: [HomeSectionKind] = HomeSectionKind.defaultOrder {
        didSet {
            let normalized = HomeSectionKind.normalizedOrder(homeSectionOrder)
            if homeSectionOrder != normalized {
                homeSectionOrder = normalized
                return
            }
            io.write(.homeSectionOrder, HomeSectionKind.encodeOrder(normalized))
        }
    }
    public var homeHiddenContentTypes: Set<HomeContentType> = [] {
        didSet { io.write(.homeHiddenContentTypes, HomeContentType.encodeHidden(homeHiddenContentTypes)) }
    }
    public var librarySort: LibrarySort = .default {
        didSet { io.write(.librarySort, librarySort.rawValue) }
    }
    public var detailSongSorts: [String: SongSort] = [:] {
        didSet {
            guard !io.isLoading else { return }
            let trimmed: [String: String]
            if detailSongSorts.count > Self.maxDetailSongSorts {
                trimmed = Dictionary(
                    uniqueKeysWithValues: detailSongSorts.sorted { $0.key < $1.key }
                        .prefix(Self.maxDetailSongSorts)
                        .map { ($0.key, $0.value.rawValue) })
            } else {
                trimmed = detailSongSorts.mapValues(\.rawValue)
            }
            if let data = try? Self.encoder.encode(trimmed),
                let json = String(data: data, encoding: .utf8)
            {
                io.write(.detailSongSorts, json)
            }
        }
    }
    public var pinnedPlaylists: [String] = [] {
        didSet { io.write(.pinnedPlaylists, pinnedPlaylists.joined(separator: ",")) }
    }

    init(io: DefaultsPreferenceIO) {
        self.io = io
    }
}

extension AppearancePreferences {
    func readAll() {
        themeMode = io.readEnum(.themeMode, default: .dark)
        showNerdStats = io.readBool(.showNerdStats, default: false)
        keepDiagnosticLog = io.readBool(.keepDiagnosticLog, default: true)
        reduceAnimation = io.readBool(.reduceAnimation, default: false)
        reduceDynamicBlur = io.readBool(.reduceDynamicBlur, default: false)
        hideVolumeBar = io.readBool(.hideVolumeBar, default: false)
        showQueueHistory = io.readBool(.showQueueHistory, default: true)
        hideSongStatus = io.readBool(.hideSongStatus, default: false)
        fullBleedArtwork = io.readBool(.fullBleedArtwork, default: true)
        legacyMeshGradient = io.readBool(.legacyMeshGradient, default: false)
        lastPlayerScreen = io.readEnum(.lastPlayerScreen, default: .main)
        artistSignatureEnabled = io.readBool(.artistSignatureEnabled, default: false)
        artistSignatureApiUrl = io.readString(.artistSignatureApiUrl) ?? ""
        showTotalTime = io.readBool(.showTotalTime, default: false)
        showLyricsPreview = io.readBool(.showLyricsPreview, default: true)
        showBestPart = io.readBool(.showBestPart, default: true)
        hidePlayerStatusBar = io.readBool(.hidePlayerStatusBar, default: false)
        showPartyShortcut = io.readBool(.showPartyShortcut, default: true)
        simplePlayerLayout = io.readBool(.simplePlayerLayout, default: false)
        squareVideoThumbnails = io.readBool(.squareVideoThumbnails, default: true)
        showDetailArtwork = io.readBool(.showDetailArtwork, default: true)
        appFont = io.readEnum(.appFont, default: .system)

        animatedCanvas = io.readBool(.animatedCanvas, default: true)
        canvasOverCellular = io.readBool(.canvasOverCellular, default: false)
        spotifyCanvasAutoHide = io.readBool(.spotifyCanvasAutoHide, default: true)
        prioritizeSpotifyCanvas = io.readBool(.prioritizeSpotifyCanvas, default: false)
        readLyricsAndHome()
    }

    private func readLyricsAndHome() {
        syncedLyrics = io.readBool(.syncedLyrics, default: true)
        lyricsBlur = io.readBool(.lyricsBlur, default: true)
        letterByLetterLyrics = io.readBool(.letterByLetterLyrics, default: true)
        lyricsOffsetMs = io.readInt(.lyricsOffsetMs, default: 0)
        translationLanguage = io.readString(.translationLanguage) ?? ""
        lyricsSources = LyricsSource.enabledSources(
            stored: io.readString(.lyricsSources), seen: io.readString(.lyricsSourcesSeen))
        lyricsSourceOrder = AppSettings.completedOrder(AppSettings.parseNames(io.readString(.lyricsSourceOrder)))
        prioritizeSyllableSync = io.readBool(.prioritizeSyllableSync, default: false)

        replayGenres = io.readBool(.replayGenres, default: true)
        localMusicSort = io.readEnum(.localMusicSort, default: .titleAsc)
        downloadedMusicSort = io.readEnum(.downloadedMusicSort, default: .titleAsc)
        localMusicViewType = io.readEnum(.localMusicViewType, default: .list)
        downloadedMusicViewType = io.readEnum(.downloadedMusicViewType, default: .list)
        homeRecentsViewType = io.readEnum(.homeRecentsViewType, default: .list)
        homeShowRecents = io.readBool(.homeShowRecents, default: true)
        homeShowTopPicks = io.readBool(.homeShowTopPicks, default: true)
        homeShowMoods = io.readBool(.homeShowMoods, default: true)
        homeHideVideos = io.readBool(.homeHideVideos, default: false)
        homeSectionOrder = HomeSectionKind.parseOrder(io.readString(.homeSectionOrder))
        homeHiddenContentTypes = HomeContentType.parseHidden(io.readString(.homeHiddenContentTypes))
        librarySort = io.readEnum(.librarySort, default: .default)
        detailSongSorts = readDetailSongSorts()
        pinnedPlaylists = (io.readString(.pinnedPlaylists) ?? "")
            .split(separator: ",").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private func readDetailSongSorts() -> [String: SongSort] {
        guard let raw = io.readString(.detailSongSorts), !raw.isEmpty else { return [:] }
        if raw.trimmingCharacters(in: .whitespaces).hasPrefix("{"),
            let data = raw.data(using: .utf8),
            let decoded = try? Self.decoder.decode([String: String].self, from: data)
        {
            var out: [String: SongSort] = [:]
            for (id, value) in decoded {
                guard !id.trimmingCharacters(in: .whitespaces).isEmpty, let sort = SongSort(rawValue: value) else {
                    continue
                }
                out[id] = sort
            }
            return out
        }
        var out: [String: SongSort] = [:]
        for entry in raw.split(separator: ",") {
            guard let equals = entry.firstIndex(of: "=") else { continue }
            let id = String(entry[..<equals])
            guard !id.trimmingCharacters(in: .whitespaces).isEmpty,
                let sort = SongSort(rawValue: String(entry[entry.index(after: equals)...]))
            else { continue }
            out[id] = sort
        }
        return out
    }
}
