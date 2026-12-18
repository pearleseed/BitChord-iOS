import Foundation
import Observation

/// Shared `UserDefaults` read/write helper owned by ``AppSettings`` and passed to domain preference stores.
@MainActor
final class DefaultsPreferenceIO {
    let defaults: UserDefaults
    var isLoading = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func write(_ key: AppSettings.Key, _ value: Any) {
        guard !isLoading else { return }
        defaults.set(value, forKey: key.rawValue)
    }

    func readBool(_ key: AppSettings.Key, default fallback: Bool) -> Bool {
        (defaults.object(forKey: key.rawValue) as? NSNumber)?.boolValue ?? fallback
    }

    func readInt(_ key: AppSettings.Key, default fallback: Int) -> Int {
        (defaults.object(forKey: key.rawValue) as? NSNumber)?.intValue ?? fallback
    }

    func readInt64(_ key: AppSettings.Key, default fallback: Int64) -> Int64 {
        (defaults.object(forKey: key.rawValue) as? NSNumber)?.int64Value ?? fallback
    }

    func readFloat(_ key: AppSettings.Key, default fallback: Float) -> Float {
        (defaults.object(forKey: key.rawValue) as? NSNumber)?.floatValue ?? fallback
    }

    func readString(_ key: AppSettings.Key) -> String? {
        defaults.object(forKey: key.rawValue) as? String
    }

    func readEnum<E: RawRepresentable>(_ key: AppSettings.Key, default fallback: E) -> E where E.RawValue == String {
        readString(key).flatMap { E(rawValue: $0) } ?? fallback
    }
}

/// Domain store for audio quality, playback engine, and equalizer preferences.
@MainActor
@Observable
public final class PlaybackPreferences {
    @ObservationIgnored private let io: DefaultsPreferenceIO
    private static let premiumProfilesKey = "youtube_premium_audio_profiles"

    var premiumProfiles = Set<String>() {
        didSet {
            if !io.isLoading { io.defaults.set(premiumProfiles.sorted(), forKey: Self.premiumProfilesKey) }
        }
    }

    public var audioQualityWifi: AudioQuality = .lossless {
        didSet { io.write(.audioQualityWifi, audioQualityWifi.rawValue) }
    }

    public var audioQualityCellular: AudioQuality = .lossless {
        didSet { io.write(.audioQualityCellular, audioQualityCellular.rawValue) }
    }

    public var upgradeLengthSlackSeconds: Int = AppSettings.defaultUpgradeLengthSlackSeconds {
        didSet {
            let clamped = min(
                max(upgradeLengthSlackSeconds, AppSettings.upgradeLengthSlackRange.lowerBound),
                AppSettings.upgradeLengthSlackRange.upperBound)
            if clamped != upgradeLengthSlackSeconds {
                upgradeLengthSlackSeconds = clamped
                return
            }
            io.write(.upgradeLengthSlackSeconds, upgradeLengthSlackSeconds)
        }
    }

    public var downloadQuality: DownloadQuality = .lossless {
        didSet { io.write(.downloadQuality, downloadQuality.rawValue) }
    }

    public var wifiOnlyDownloads: Bool = true {
        didSet { io.write(.wifiOnlyDownloads, wifiOnlyDownloads) }
    }

    public var autoDownloadLikedSongs: Bool = false {
        didSet { io.write(.autoDownloadLikedSongs, autoDownloadLikedSongs) }
    }

    public var autoSyncSavedPlaylists: Bool = false {
        didSet { io.write(.autoSyncSavedPlaylists, autoSyncSavedPlaylists) }
    }

    public var filterNonMusicAudio: Bool = true {
        didSet { io.write(.filterNonMusicAudio, filterNonMusicAudio) }
    }

    public var crossfadeSeconds: Int = 0 {
        didSet {
            let clamped = min(
                max(crossfadeSeconds, AppSettings.crossfadeRange.lowerBound), AppSettings.crossfadeRange.upperBound)
            if clamped != crossfadeSeconds {
                crossfadeSeconds = clamped
                return
            }
            io.write(.crossfadeSeconds, crossfadeSeconds)
        }
    }

    public var smartFadeEnabled: Bool = false {
        didSet { io.write(.smartFadeEnabled, smartFadeEnabled) }
    }

    public var automixPerformanceMode: AutomixPerformanceMode = .balanced {
        didSet { io.write(.automixPerformanceMode, automixPerformanceMode.rawValue) }
    }

    public var automixArtTransition: Bool = false {
        didSet { io.write(.automixArtTransition, automixArtTransition) }
    }

    public var automixMiniArtTransition: Bool = false {
        didSet { io.write(.automixMiniArtTransition, automixMiniArtTransition) }
    }

    public var skipSilence: Bool = false {
        didSet { io.write(.skipSilence, skipSilence) }
    }

    public var loudnessMode: LoudnessMode = .normal {
        didSet {
            io.write(.loudnessMode, loudnessMode.rawValue)
            io.write(.loudnessNormalization, loudnessMode != .off)
        }
    }

    public var dolbyAtmos: Bool = true {
        didSet { io.write(.dolbyAtmos, dolbyAtmos) }
    }

    public var directSourceStream: DirectSourceStream = .off {
        didSet {
            io.write(.directSourceStream, directSourceStream.rawValue)
            io.write(.directSourceStreamLegacy, directSourceStream == .always)
        }
    }

    public var spatialAudio: Bool = false {
        didSet { io.write(.spatialAudio, spatialAudio) }
    }

    public var playbackSpeed: Float = 1.0 {
        didSet {
            let clamped = min(
                max(playbackSpeed, AppSettings.playbackSpeedRange.lowerBound), AppSettings.playbackSpeedRange.upperBound
            )
            if clamped != playbackSpeed {
                playbackSpeed = clamped
                return
            }
            io.write(.playbackSpeed, playbackSpeed)
        }
    }

    public var autoplay: Bool = true {
        didSet { io.write(.autoplay, autoplay) }
    }

    public var shuffleEnabled: Bool = false {
        didSet { io.write(.shuffleEnabled, shuffleEnabled) }
    }

    public var repeatMode: RepeatMode = .off {
        didSet { io.write(.repeatMode, repeatMode.rawValue) }
    }

    public var swipeToPlayNext: Bool = false {
        didSet { io.write(.swipeToPlayNext, swipeToPlayNext) }
    }

    public var dontRepeatSuggestions: Bool = false {
        didSet { io.write(.dontRepeatSuggestions, dontRepeatSuggestions) }
    }

    public var preferMusicOnly: Bool = false {
        didSet { io.write(.preferMusicOnly, preferMusicOnly) }
    }

    public var smartVersionAlignment: Bool = true {
        didSet { io.write(.smartVersionAlignment, smartVersionAlignment) }
    }

    public var showCacheFolder: Bool = true {
        didSet { io.write(.showCacheFolder, showCacheFolder) }
    }

    public var disableSpotifyCanvas: Bool = false {
        didSet { io.write(.disableSpotifyCanvas, disableSpotifyCanvas) }
    }

    public var sleepTimerFadeOut: Bool = false {
        didSet { io.write(.sleepTimerFadeOut, sleepTimerFadeOut) }
    }

    public var audioCacheLimitBytes: Int64 = AppSettings.defaultAudioCacheLimitBytes {
        didSet {
            let clamped = min(
                max(audioCacheLimitBytes, AppSettings.defaultAudioCacheLimitBytes), AppSettings.maxAudioCacheLimitBytes)
            if clamped != audioCacheLimitBytes {
                audioCacheLimitBytes = clamped
                return
            }
            io.write(.audioCacheLimitBytes, audioCacheLimitBytes)
        }
    }

    public var equalizerEnabled: Bool = false {
        didSet { io.write(.equalizerEnabled, equalizerEnabled) }
    }

    public var equalizerMode: EqualizerMode = .dynamic {
        didSet { io.write(.equalizerMode, equalizerMode.rawValue) }
    }

    public var equalizerToneX: Int = 0 {
        didSet {
            let clamped = min(max(equalizerToneX, -AppSettings.equalizerToneSteps), AppSettings.equalizerToneSteps)
            if clamped != equalizerToneX {
                equalizerToneX = clamped
                return
            }
            io.write(.equalizerToneX, equalizerToneX)
        }
    }

    public var equalizerToneY: Int = 0 {
        didSet {
            let clamped = min(max(equalizerToneY, -AppSettings.equalizerToneSteps), AppSettings.equalizerToneSteps)
            if clamped != equalizerToneY {
                equalizerToneY = clamped
                return
            }
            io.write(.equalizerToneY, equalizerToneY)
        }
    }

    public var equalizerFocused: Bool = false {
        didSet { io.write(.equalizerFocused, equalizerFocused) }
    }

    public var equalizerBalance: Float = 0 {
        didSet {
            let clamped = min(max(equalizerBalance, -1), 1)
            if clamped != equalizerBalance {
                equalizerBalance = clamped
                return
            }
            io.write(.equalizerBalance, equalizerBalance)
        }
    }

    public var equalizerBands: [Float] = Array(repeating: 0, count: AppSettings.equalizerBandCount) {
        didSet {
            let normalized = AppSettings.normalizedBands(equalizerBands)
            if normalized != equalizerBands {
                equalizerBands = normalized
                return
            }
            io.write(.equalizerBands, equalizerBands.map { $0.description }.joined(separator: ","))
        }
    }

    init(io: DefaultsPreferenceIO) {
        self.io = io
    }

    func readAll() {
        premiumProfiles = Set(io.defaults.stringArray(forKey: Self.premiumProfilesKey) ?? [])
        migrateSingleQuality()
        audioQualityWifi = io.readEnum(.audioQualityWifi, default: .lossless)
        audioQualityCellular = io.readEnum(.audioQualityCellular, default: .lossless)
        upgradeLengthSlackSeconds = io.readInt(
            .upgradeLengthSlackSeconds, default: AppSettings.defaultUpgradeLengthSlackSeconds)
        downloadQuality = io.readEnum(.downloadQuality, default: .lossless)
        wifiOnlyDownloads = io.readBool(.wifiOnlyDownloads, default: true)
        autoDownloadLikedSongs = io.readBool(.autoDownloadLikedSongs, default: false)
        autoSyncSavedPlaylists = io.readBool(.autoSyncSavedPlaylists, default: false)
        filterNonMusicAudio = io.readBool(.filterNonMusicAudio, default: true)

        crossfadeSeconds = io.readInt(.crossfadeSeconds, default: 0)
        smartFadeEnabled = io.readBool(.smartFadeEnabled, default: false)
        automixPerformanceMode = io.readEnum(.automixPerformanceMode, default: .balanced)
        automixArtTransition = io.readBool(.automixArtTransition, default: false)
        automixMiniArtTransition = io.readBool(.automixMiniArtTransition, default: false)
        skipSilence = io.readBool(.skipSilence, default: false)
        loudnessMode = io.readEnum(
            .loudnessMode, default: io.readBool(.loudnessNormalization, default: true) ? .normal : .off)
        dolbyAtmos = io.readBool(.dolbyAtmos, default: true)
        migrateDirectSourceStream()
        directSourceStream = io.readEnum(.directSourceStream, default: .off)
        spatialAudio = io.readBool(.spatialAudio, default: false)
        playbackSpeed = io.readFloat(.playbackSpeed, default: 1.0)
        autoplay = io.readBool(.autoplay, default: true)
        shuffleEnabled = io.readBool(.shuffleEnabled, default: false)
        repeatMode = RepeatMode(rawValue: io.readInt(.repeatMode, default: RepeatMode.off.rawValue)) ?? .off
        swipeToPlayNext = io.readBool(.swipeToPlayNext, default: false)
        dontRepeatSuggestions = io.readBool(.dontRepeatSuggestions, default: false)
        preferMusicOnly = io.readBool(.preferMusicOnly, default: false)
        smartVersionAlignment = io.readBool(.smartVersionAlignment, default: true)
        showCacheFolder = io.readBool(.showCacheFolder, default: true)
        disableSpotifyCanvas = io.readBool(.disableSpotifyCanvas, default: false)
        sleepTimerFadeOut = io.readBool(.sleepTimerFadeOut, default: false)
        audioCacheLimitBytes = io.readInt64(.audioCacheLimitBytes, default: AppSettings.defaultAudioCacheLimitBytes)

        equalizerEnabled = io.readBool(.equalizerEnabled, default: false)
        equalizerMode = io.readEnum(.equalizerMode, default: .dynamic)
        equalizerToneX = io.readInt(.equalizerToneX, default: 0)
        equalizerToneY = io.readInt(.equalizerToneY, default: 0)
        equalizerFocused = io.readBool(.equalizerFocused, default: false)
        equalizerBalance = io.readFloat(.equalizerBalance, default: 0)
        equalizerBands = AppSettings.normalizedBands(
            (io.readString(.equalizerBands) ?? "").split(separator: ",")
                .compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
        )
    }

    func migrateDownloadQualityIfNeeded() {
        guard io.defaults.object(forKey: AppSettings.Key.downloadQuality.rawValue) == nil else { return }
        io.defaults.set(DownloadQuality.lossless.rawValue, forKey: AppSettings.Key.downloadQuality.rawValue)
    }

    private func migrateSingleQuality() {
        guard let legacy = io.defaults.string(forKey: AppSettings.Key.audioQualityLegacy.rawValue) else { return }
        io.defaults.set(legacy, forKey: AppSettings.Key.audioQualityWifi.rawValue)
        io.defaults.set(legacy, forKey: AppSettings.Key.audioQualityCellular.rawValue)
        io.defaults.removeObject(forKey: AppSettings.Key.audioQualityLegacy.rawValue)
    }

    private func migrateDirectSourceStream() {
        guard io.defaults.object(forKey: AppSettings.Key.directSourceStream.rawValue) == nil,
            let legacy = io.defaults.object(forKey: AppSettings.Key.directSourceStreamLegacy.rawValue) as? NSNumber
        else { return }
        let mode: DirectSourceStream = legacy.boolValue ? .always : .off
        io.defaults.set(mode.rawValue, forKey: AppSettings.Key.directSourceStream.rawValue)
    }
}
