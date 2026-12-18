import Foundation
import Observation

// Ports data/settings/AppSettings.kt.
//
// Dropped as Android-only (PORTING.md §3 and §4): export_downloads, output_pcm_mode,
// prefer_usb_dac, high_performance_mode, performance_refresh_rate, liquid_glass,
// stop_on_task_removed, local_music_folder_uri (MediaStore scanning),
// audioSessionId. `meteredConnection` is replaced by NetworkMonitor.

/// Every user setting, persisted to `UserDefaults` and observable from SwiftUI.
///
/// Decomposed internally into domain preference stores (`playback`, `appearance`, `integrations`)
/// and a lazy Keychain-backed ``CredentialVault`` (zero synchronous Keychain IPCs during `init`).
@MainActor
@Observable
public final class AppSettings {
    /// The app's instance: `UserDefaults.standard` and the Keychain.
    public static let shared = AppSettings()

    // MARK: Constants

    nonisolated public static let defaultAudioCacheLimitBytes: Int64 = 512 * 1_024 * 1_024
    nonisolated public static let maxAudioCacheLimitBytes: Int64 = 10 * 1_024 * 1_024 * 1_024
    nonisolated public static let lyricsOffsetRangeMs: ClosedRange<Int> = -5_000...5_000
    nonisolated public static let defaultUpgradeLengthSlackSeconds = 3
    nonisolated public static let upgradeLengthSlackRange: ClosedRange<Int> = 0...10
    nonisolated public static let crossfadeRange: ClosedRange<Int> = 0...12
    nonisolated public static let playbackSpeedRange: ClosedRange<Float> = 0.5...2.0
    nonisolated public static let maxPinnedPlaylists = 5
    nonisolated public static let equalizerBandCount = 7
    nonisolated public static let equalizerBandRangeDb: Float = 12
    nonisolated public static let equalizerToneSteps = 5
    nonisolated public static let scrobblingAvailable = true

    // MARK: Domain stores & storage

    public let playback: PlaybackPreferences
    public let appearance: AppearancePreferences
    public let integrations: IntegrationPreferences

    @ObservationIgnored let io: DefaultsPreferenceIO
    @ObservationIgnored public let credentials: any CredentialStoring
    @ObservationIgnored let credentialVault: CredentialVault
    @ObservationIgnored let bundledLastfmAPIKey: String
    @ObservationIgnored let bundledLastfmSecret: String
    @ObservationIgnored public var onImportPrefs: (() -> Void)?

    /// Observed when any credential changes or `reload()` invalidates the lazy vault cache.
    var credentialRevision = 0

    public var storageDefaults: UserDefaults { io.defaults }

    package var lastfmSessionReadFailed: Bool {
        _ = lastfmSessionKey
        return credentialVault.hasFailed(.lastfmSessionKey)
    }

    package var listenBrainzTokenReadFailed: Bool {
        _ = listenBrainzToken
        return credentialVault.hasFailed(.listenBrainzToken)
    }

    public init(
        defaults: UserDefaults = .standard,
        credentials: CredentialStoring = KeychainStore(),
        bundledLastfmAPIKey: String = "",
        bundledLastfmSecret: String = ""
    ) {
        let io = DefaultsPreferenceIO(defaults: defaults)
        self.io = io
        self.playback = PlaybackPreferences(io: io)
        self.appearance = AppearancePreferences(io: io)
        self.integrations = IntegrationPreferences(io: io)
        self.credentials = credentials
        self.credentialVault = CredentialVault(store: credentials)
        self.bundledLastfmAPIKey = bundledLastfmAPIKey
        self.bundledLastfmSecret = bundledLastfmSecret
        readAll()
    }

    /// Re-reads every setting from storage and clears the lazy credential cache.
    public func reload() {
        credentialVault.invalidateAll()
        credentialRevision &+= 1
        readAll()
    }

    /// Performs explicit launch-time storage migrations without side effects during reads.
    public func runLaunchMigrations() {
        playback.migrateDownloadQualityIfNeeded()
    }

    func readAll() {
        io.isLoading = true
        defer { io.isLoading = false }
        playback.readAll()
        appearance.readAll()
        integrations.readAll()
    }

    func readCredential(_ key: CredentialKey) -> String {
        _ = credentialRevision
        return credentialVault.read(key)
    }

    func writeCredential(_ key: CredentialKey, _ value: String) {
        guard !io.isLoading else { return }
        credentialVault.write(value, for: key)
        credentialRevision &+= 1
    }

    // MARK: Normalisation helpers

    nonisolated static func normalizedBands(_ values: [Float]) -> [Float] {
        (0..<equalizerBandCount).map { index in
            let value = index < values.count ? values[index] : 0
            return value.isFinite ? min(max(value, -equalizerBandRangeDb), equalizerBandRangeDb) : 0
        }
    }

    nonisolated static func completedOrder(_ saved: [LyricsSource]) -> [LyricsSource] {
        var seen = Set<LyricsSource>()
        let unique = saved.filter { seen.insert($0).inserted }
        return unique + LyricsSource.allCases.filter { !seen.contains($0) }
    }

    nonisolated static func parseNames<E: RawRepresentable>(_ joined: String?) -> [E] where E.RawValue == String {
        (joined ?? "").split(separator: ",").compactMap { E(rawValue: String($0)) }
    }

    nonisolated static func joinNames<E: RawRepresentable>(_ values: [E]) -> String where E.RawValue == String {
        values.map(\.rawValue).joined(separator: ",")
    }

    nonisolated static func normalizedPaxSenixKey(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bearer "), let space = trimmed.firstIndex(of: " ") else {
            return trimmed
        }
        return trimmed[trimmed.index(after: space)...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func trimSlashes(_ value: String) -> String {
        Self.trimTrailingSlashes(String(value.drop(while: { $0 == "/" })))
    }

    nonisolated static func trimTrailingSlashes(_ value: String) -> String {
        var result = value
        while result.hasSuffix("/") { result.removeLast() }
        return result
    }
}
