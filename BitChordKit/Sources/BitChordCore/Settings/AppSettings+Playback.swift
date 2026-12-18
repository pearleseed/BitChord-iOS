import Foundation

extension AppSettings {
    // MARK: Audio quality & downloads

    public func premiumAudioEnabled(for listenerKey: String?) -> Bool {
        guard let listenerKey, !listenerKey.isEmpty else { return false }
        return playback.premiumProfiles.contains(listenerKey)
    }

    public func setPremiumAudio(_ enabled: Bool, for listenerKey: String) {
        guard !listenerKey.isEmpty else { return }
        if enabled {
            playback.premiumProfiles.insert(listenerKey)
        } else {
            playback.premiumProfiles.remove(listenerKey)
        }
    }

    public var audioQualityWifi: AudioQuality {
        get { playback.audioQualityWifi }
        set { playback.audioQualityWifi = newValue }
    }

    public var audioQualityCellular: AudioQuality {
        get { playback.audioQualityCellular }
        set { playback.audioQualityCellular = newValue }
    }

    public var upgradeLengthSlackSeconds: Int {
        get { playback.upgradeLengthSlackSeconds }
        set { playback.upgradeLengthSlackSeconds = newValue }
    }

    public var downloadQuality: DownloadQuality {
        get { playback.downloadQuality }
        set { playback.downloadQuality = newValue }
    }

    public var wifiOnlyDownloads: Bool {
        get { playback.wifiOnlyDownloads }
        set { playback.wifiOnlyDownloads = newValue }
    }

    public var autoDownloadLikedSongs: Bool {
        get { playback.autoDownloadLikedSongs }
        set { playback.autoDownloadLikedSongs = newValue }
    }

    public var autoSyncSavedPlaylists: Bool {
        get { playback.autoSyncSavedPlaylists }
        set { playback.autoSyncSavedPlaylists = newValue }
    }

    public var filterNonMusicAudio: Bool {
        get { playback.filterNonMusicAudio }
        set { playback.filterNonMusicAudio = newValue }
    }

    // MARK: Playback

    public var crossfadeSeconds: Int {
        get { playback.crossfadeSeconds }
        set { playback.crossfadeSeconds = newValue }
    }

    public var smartFadeEnabled: Bool {
        get { playback.smartFadeEnabled }
        set { playback.smartFadeEnabled = newValue }
    }

    public var automixPerformanceMode: AutomixPerformanceMode {
        get { playback.automixPerformanceMode }
        set { playback.automixPerformanceMode = newValue }
    }

    public var automixArtTransition: Bool {
        get { playback.automixArtTransition }
        set { playback.automixArtTransition = newValue }
    }

    public var automixMiniArtTransition: Bool {
        get { playback.automixMiniArtTransition }
        set { playback.automixMiniArtTransition = newValue }
    }

    public var skipSilence: Bool {
        get { playback.skipSilence }
        set { playback.skipSilence = newValue }
    }

    public var loudnessMode: LoudnessMode {
        get { playback.loudnessMode }
        set { playback.loudnessMode = newValue }
    }

    public var loudnessNormalization: Bool {
        get { playback.loudnessMode != .off }
        set {
            if !newValue {
                playback.loudnessMode = .off
            } else if playback.loudnessMode == .off {
                playback.loudnessMode = .normal
            }
        }
    }

    public var dolbyAtmos: Bool {
        get { playback.dolbyAtmos }
        set { playback.dolbyAtmos = newValue }
    }

    public var directSourceStream: DirectSourceStream {
        get { playback.directSourceStream }
        set { playback.directSourceStream = newValue }
    }

    public var spatialAudio: Bool {
        get { playback.spatialAudio }
        set { playback.spatialAudio = newValue }
    }

    public var playbackSpeed: Float {
        get { playback.playbackSpeed }
        set { playback.playbackSpeed = newValue }
    }

    public var autoplay: Bool {
        get { playback.autoplay }
        set { playback.autoplay = newValue }
    }

    public var shuffleEnabled: Bool {
        get { playback.shuffleEnabled }
        set { playback.shuffleEnabled = newValue }
    }

    public var repeatMode: RepeatMode {
        get { playback.repeatMode }
        set { playback.repeatMode = newValue }
    }

    public var swipeToPlayNext: Bool {
        get { playback.swipeToPlayNext }
        set { playback.swipeToPlayNext = newValue }
    }

    public var dontRepeatSuggestions: Bool {
        get { playback.dontRepeatSuggestions }
        set { playback.dontRepeatSuggestions = newValue }
    }

    public var preferMusicOnly: Bool {
        get { playback.preferMusicOnly }
        set { playback.preferMusicOnly = newValue }
    }

    public var smartVersionAlignment: Bool {
        get { playback.smartVersionAlignment }
        set { playback.smartVersionAlignment = newValue }
    }

    public var showCacheFolder: Bool {
        get { playback.showCacheFolder }
        set { playback.showCacheFolder = newValue }
    }

    public var disableSpotifyCanvas: Bool {
        get { playback.disableSpotifyCanvas }
        set { playback.disableSpotifyCanvas = newValue }
    }

    public var sleepTimerFadeOut: Bool {
        get { playback.sleepTimerFadeOut }
        set { playback.sleepTimerFadeOut = newValue }
    }

    public var audioCacheLimitBytes: Int64 {
        get { playback.audioCacheLimitBytes }
        set { playback.audioCacheLimitBytes = newValue }
    }

    // MARK: Equalizer

    public var equalizerEnabled: Bool {
        get { playback.equalizerEnabled }
        set { playback.equalizerEnabled = newValue }
    }

    public var equalizerMode: EqualizerMode {
        get { playback.equalizerMode }
        set { playback.equalizerMode = newValue }
    }

    public var equalizerToneX: Int {
        get { playback.equalizerToneX }
        set { playback.equalizerToneX = newValue }
    }

    public var equalizerToneY: Int {
        get { playback.equalizerToneY }
        set { playback.equalizerToneY = newValue }
    }

    public var equalizerFocused: Bool {
        get { playback.equalizerFocused }
        set { playback.equalizerFocused = newValue }
    }

    public var equalizerBalance: Float {
        get { playback.equalizerBalance }
        set { playback.equalizerBalance = newValue }
    }

    public var equalizerBands: [Float] {
        get { playback.equalizerBands }
        set { playback.equalizerBands = newValue }
    }

    // MARK: Derived values

    public func effectiveAudioQuality(for network: NetworkStatus) -> AudioQuality {
        network.isMetered == true ? audioQualityCellular : audioQualityWifi
    }

    public func playbackStreamRequest(for network: NetworkStatus) -> StreamRequest {
        .playback(effectiveAudioQuality(for: network), directSource: directSourceStream)
    }

    public var downloadStreamRequest: StreamRequest {
        .download(downloadQuality)
    }

    public func downloadsAllowed(on network: NetworkStatus) -> Bool {
        !wifiOnlyDownloads || network.isMetered != true
    }
}
