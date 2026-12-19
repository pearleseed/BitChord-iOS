import Foundation

extension AppSettings {
    // MARK: Appearance & player

    public var themeMode: ThemeMode {
        get { appearance.themeMode }
        set { appearance.themeMode = newValue }
    }
    public var showNerdStats: Bool {
        get { appearance.showNerdStats }
        set { appearance.showNerdStats = newValue }
    }
    public var keepDiagnosticLog: Bool {
        get { appearance.keepDiagnosticLog }
        set { appearance.keepDiagnosticLog = newValue }
    }
    public var reduceAnimation: Bool {
        get { appearance.reduceAnimation }
        set { appearance.reduceAnimation = newValue }
    }
    public var reduceDynamicBlur: Bool {
        get { appearance.reduceDynamicBlur }
        set { appearance.reduceDynamicBlur = newValue }
    }
    public var hideVolumeBar: Bool {
        get { appearance.hideVolumeBar }
        set { appearance.hideVolumeBar = newValue }
    }
    public var showQueueHistory: Bool {
        get { appearance.showQueueHistory }
        set { appearance.showQueueHistory = newValue }
    }
    public var hideSongStatus: Bool {
        get { appearance.hideSongStatus }
        set { appearance.hideSongStatus = newValue }
    }
    public var fullBleedArtwork: Bool {
        get { appearance.fullBleedArtwork }
        set { appearance.fullBleedArtwork = newValue }
    }
    public var legacyMeshGradient: Bool {
        get { appearance.legacyMeshGradient }
        set { appearance.legacyMeshGradient = newValue }
    }
    public var lastPlayerScreen: LastPlayerScreen {
        get { appearance.lastPlayerScreen }
        set { appearance.lastPlayerScreen = newValue }
    }
    public var artistSignatureEnabled: Bool {
        get { appearance.artistSignatureEnabled }
        set { appearance.artistSignatureEnabled = newValue }
    }
    public var artistSignatureApiUrl: String {
        get { appearance.artistSignatureApiUrl }
        set { appearance.artistSignatureApiUrl = newValue }
    }
    public var showTotalTime: Bool {
        get { appearance.showTotalTime }
        set { appearance.showTotalTime = newValue }
    }
    public var showLyricsPreview: Bool {
        get { appearance.showLyricsPreview }
        set { appearance.showLyricsPreview = newValue }
    }
    public var showBestPart: Bool {
        get { appearance.showBestPart }
        set { appearance.showBestPart = newValue }
    }
    public var hidePlayerStatusBar: Bool {
        get { appearance.hidePlayerStatusBar }
        set { appearance.hidePlayerStatusBar = newValue }
    }
    public var showPartyShortcut: Bool {
        get { appearance.showPartyShortcut }
        set { appearance.showPartyShortcut = newValue }
    }
    public var simplePlayerLayout: Bool {
        get { appearance.simplePlayerLayout }
        set { appearance.simplePlayerLayout = newValue }
    }
    public var squareVideoThumbnails: Bool {
        get { appearance.squareVideoThumbnails }
        set { appearance.squareVideoThumbnails = newValue }
    }
    public var showDetailArtwork: Bool {
        get { appearance.showDetailArtwork }
        set { appearance.showDetailArtwork = newValue }
    }
    public var appFont: AppFontChoice {
        get { appearance.appFont }
        set { appearance.appFont = newValue }
    }

    // MARK: Canvas

    public var animatedCanvas: Bool {
        get { appearance.animatedCanvas }
        set { appearance.animatedCanvas = newValue }
    }
    public var canvasOverCellular: Bool {
        get { appearance.canvasOverCellular }
        set { appearance.canvasOverCellular = newValue }
    }
    public var spotifyCanvasAutoHide: Bool {
        get { appearance.spotifyCanvasAutoHide }
        set { appearance.spotifyCanvasAutoHide = newValue }
    }
    public var prioritizeSpotifyCanvas: Bool {
        get { appearance.prioritizeSpotifyCanvas }
        set { appearance.prioritizeSpotifyCanvas = newValue }
    }
    public func animatedCanvasAllowed(on network: NetworkStatus) -> Bool {
        animatedCanvas && (canvasOverCellular || network.isMetered != true)
    }

    // MARK: Lyrics

    public var syncedLyrics: Bool {
        get { appearance.syncedLyrics }
        set { appearance.syncedLyrics = newValue }
    }
    public var lyricsBlur: Bool {
        get { appearance.lyricsBlur }
        set { appearance.lyricsBlur = newValue }
    }
    public var letterByLetterLyrics: Bool {
        get { appearance.letterByLetterLyrics }
        set { appearance.letterByLetterLyrics = newValue }
    }
    public var lyricsOffsetMs: Int {
        get { appearance.lyricsOffsetMs }
        set { appearance.lyricsOffsetMs = newValue }
    }
    public var translationLanguage: String {
        get { appearance.translationLanguage }
        set { appearance.translationLanguage = newValue }
    }
    public var lyricsSources: Set<LyricsSource> {
        get { appearance.lyricsSources }
        set { appearance.lyricsSources = newValue }
    }
    public var lyricsSourceOrder: [LyricsSource] {
        get { appearance.lyricsSourceOrder }
        set { appearance.lyricsSourceOrder = newValue }
    }
    public var prioritizeSyllableSync: Bool {
        get { appearance.prioritizeSyllableSync }
        set { appearance.prioritizeSyllableSync = newValue }
    }
    public var enabledLyricsSourcesInOrder: [LyricsSource] {
        guard syncedLyrics else { return [] }
        return lyricsSourceOrder.filter(lyricsSources.contains)
    }
    public func resetLyricsSourceSettings() {
        lyricsSources = LyricsSource.defaultEnabled
        lyricsSourceOrder = LyricsSource.allCases
        prioritizeSyllableSync = false
    }

    // MARK: Library

    public var replayGenres: Bool {
        get { appearance.replayGenres }
        set { appearance.replayGenres = newValue }
    }
    public var localMusicSort: LocalMusicSort {
        get { appearance.localMusicSort }
        set { appearance.localMusicSort = newValue }
    }
    public var downloadedMusicSort: LocalMusicSort {
        get { appearance.downloadedMusicSort }
        set { appearance.downloadedMusicSort = newValue }
    }
    public var localMusicViewType: LibraryViewType {
        get { appearance.localMusicViewType }
        set { appearance.localMusicViewType = newValue }
    }
    public var downloadedMusicViewType: LibraryViewType {
        get { appearance.downloadedMusicViewType }
        set { appearance.downloadedMusicViewType = newValue }
    }
    public var homeRecentsViewType: LibraryViewType {
        get { appearance.homeRecentsViewType }
        set { appearance.homeRecentsViewType = newValue }
    }
    public var homeShowRecents: Bool {
        get { appearance.homeShowRecents }
        set { appearance.homeShowRecents = newValue }
    }
    public var homeShowTopPicks: Bool {
        get { appearance.homeShowTopPicks }
        set { appearance.homeShowTopPicks = newValue }
    }
    public var homeShowMoods: Bool {
        get { appearance.homeShowMoods }
        set { appearance.homeShowMoods = newValue }
    }
    public var homeHideVideos: Bool {
        get { appearance.homeHideVideos }
        set { appearance.homeHideVideos = newValue }
    }
    public var homeSectionOrder: [HomeSectionKind] {
        get { appearance.homeSectionOrder }
        set { appearance.homeSectionOrder = HomeSectionKind.normalizedOrder(newValue) }
    }
    public var homeHiddenContentTypes: Set<HomeContentType> {
        get { appearance.homeHiddenContentTypes }
        set { appearance.homeHiddenContentTypes = newValue }
    }
    public func isHomeContentHidden(_ type: HomeContentType) -> Bool {
        appearance.homeHiddenContentTypes.contains(type)
    }
    public func setHomeContentHidden(_ type: HomeContentType, hidden: Bool) {
        if hidden {
            appearance.homeHiddenContentTypes.insert(type)
        } else {
            appearance.homeHiddenContentTypes.remove(type)
        }
    }
    public var librarySort: LibrarySort {
        get { appearance.librarySort }
        set { appearance.librarySort = newValue }
    }
    public internal(set) var detailSongSorts: [String: SongSort] {
        get { appearance.detailSongSorts }
        set { appearance.detailSongSorts = newValue }
    }
    public internal(set) var pinnedPlaylists: [String] {
        get { appearance.pinnedPlaylists }
        set { appearance.pinnedPlaylists = newValue }
    }
    public func detailSongSort(for browseId: String) -> SongSort {
        detailSongSorts[browseId] ?? .default
    }
    public func setDetailSongSort(_ sort: SongSort, for browseId: String) {
        detailSongSorts[browseId] = sort
    }
    @discardableResult
    public func togglePinnedPlaylist(_ browseId: String) -> Bool {
        if let index = pinnedPlaylists.firstIndex(of: browseId) {
            pinnedPlaylists.remove(at: index)
            return false
        }
        guard pinnedPlaylists.count < Self.maxPinnedPlaylists else { return false }
        pinnedPlaylists.append(browseId)
        return true
    }
}
