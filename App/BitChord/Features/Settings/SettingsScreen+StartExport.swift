import BitChordCore
import Lyrics
import Replay
import Sources
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension SettingsScreen {

    var exportRow: some View {
        SettingsRow(
            symbol: "square.and.arrow.up", title: tr(.exportData),
            subtitle: exportStatus ?? tr(.exportDataSubtitle)
        ) { startExport() }
        .disabled(backupInProgress)
        .accessibilityIdentifier("settings.export")
    }

    var importRow: some View {
        SettingsRow(
            symbol: "square.and.arrow.down", title: tr(.importData),
            subtitle: importStatus ?? tr(.importDataSubtitle)
        ) { confirmImport = true }
        .disabled(backupInProgress)
        .accessibilityIdentifier("settings.import")
    }

    func startExport() {
        guard !backupInProgress else { return }
        backupInProgress = true
        Task {
            defer { backupInProgress = false }
            do {
                let (data, months) = try await backup.export()
                exportDocument = SettingsBackupDocument(data: data)
                exportMonths = months
                showExporter = true
            } catch {
                exportStatus = SettingsBackup.exportStatus(.failure(error))
            }
        }
    }

    func startImport(_ url: URL) {
        guard !backupInProgress else { return }
        backupInProgress = true
        Task {
            defer { backupInProgress = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) { try Self.read(url) }.value
                importStatus = SettingsBackup.importStatus(.success(try backup.restore(from: data)))
            } catch {
                importStatus = SettingsBackup.importStatus(.failure(error))
            }
        }
    }

    // MARK: - Sheets

    func qualitySheet(_ target: QualityTarget) -> some View {
        let selected = target == .wifi ? settings.audioQualityWifi : settings.audioQualityCellular
        // Best first — the option most people want shouldn't be last.
        return SettingsChoiceSheet(
            symbol: target.symbol,
            title: tr(.audioQuality),
            subtitle: tr(.audioQualityConnection(target.title.lowercased(with: LanguageBundle.locale))),
            options: AudioQuality.allCases.reversed().map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: tr(.qualityHourly($0.detail, $0.hourly)))
            },
            selected: selected
        ) { quality in
            // Writes the one ceiling being edited and nothing else: which sources a rung consults
            // is read per stream off the connection in force (AudioQuality.permits).
            switch target {
            case .wifi: settings.audioQualityWifi = quality
            case .cellular: settings.audioQualityCellular = quality
            }
        }
    }

    var downloadQualitySheet: some View {
        // Priced per track rather than per hour: a download is paid for once.
        SettingsChoiceSheet(
            symbol: "arrow.down.circle",
            title: tr(.downloadQuality),
            subtitle: tr(.downloadQualityDialogSubtitle),
            options: DownloadQuality.allCases.reversed().map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: tr(.qualityPerTrack($0.detail, $0.perTrack)))
            },
            selected: settings.downloadQuality
        ) { settings.downloadQuality = $0 }
    }

    var directSourceStreamSheet: some View {
        SettingsChoiceSheet(
            symbol: "arrow.triangle.branch",
            title: tr(.directSourceStream),
            subtitle: tr(.directSourceStreamSubtitle),
            options: DirectSourceStream.allCases.map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail)
            },
            selected: settings.directSourceStream
        ) { settings.directSourceStream = $0 }
    }

    var automixPerformanceSheet: some View {
        SettingsChoiceSheet(
            symbol: "slider.horizontal.3",
            title: tr(.automixPerformance),
            subtitle: tr(.automixPerformanceWarning),
            options: AutomixPerformanceMode.allCases.map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail)
            },
            selected: settings.automixPerformanceMode
        ) { settings.automixPerformanceMode = $0 }
    }

    var loudnessModeSheet: some View {
        SettingsChoiceSheet(
            symbol: "speaker.wave.2.fill",
            title: tr(.loudnessNormalization),
            subtitle: tr(.loudnessNormalizationModeDetail),
            options: LoudnessMode.allCases.map { SettingsChoice(value: $0, label: $0.settingsLabel) },
            selected: settings.loudnessMode
        ) { settings.loudnessMode = $0 }
    }

    var appFontSheet: some View {
        SettingsChoiceSheet(
            symbol: "textformat",
            title: tr(.appFont),
            subtitle: tr(.appFontSubtitle),
            options: AppFontChoice.allCases.map {
                SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.settingsDetail)
            },
            selected: settings.appFont
        ) { settings.appFont = $0 }
    }
}

/// Which ceiling the open quality sheet is editing.
enum QualityTarget: String, Identifiable {
    case wifi, cellular
    var id: String { rawValue }

    var symbol: String { self == .wifi ? "wifi" : "antenna.radiowaves.left.and.right" }
    var title: String { self == .wifi ? tr(.wifi) : tr(.mobileData) }
}

// MARK: - Localized labels

extension LoudnessMode {
    var settingsLabel: String {
        switch self {
        case .off: tr(.off)
        case .quiet: tr(.loudnessPresetQuiet)
        case .normal: tr(.loudnessPresetNormal)
        case .loud: tr(.loudnessPresetLoud)
        }
    }
}

extension AudioQuality {
    var settingsLabel: String {
        switch self {
        case .low: return tr(.low)
        case .medium: return tr(.medium)
        case .high: return tr(.high)
        case .lossless: return tr(.lossless)
        }
    }
}

extension DownloadQuality {
    var settingsLabel: String {
        switch self {
        case .standard: return tr(.standard)
        case .high: return tr(.high)
        case .lossless: return tr(.lossless)
        }
    }
}

extension ThemeMode {
    var settingsLabel: String {
        switch self {
        case .system: return tr(.system)
        case .light: return tr(.light)
        case .dark: return tr(.dark)
        }
    }
}

extension AppFontChoice {
    var settingsLabel: String {
        switch self {
        case .system: return tr(.appFontSystem)
        case .rounded: return tr(.appFontRounded)
        case .serif: return tr(.appFontSerif)
        case .monospaced: return tr(.appFontMonospaced)
        }
    }

    var settingsDetail: String {
        switch self {
        case .system: return tr(.appFontSystemDetail)
        case .rounded: return tr(.appFontRoundedDetail)
        case .serif: return tr(.appFontSerifDetail)
        case .monospaced: return tr(.appFontMonospacedDetail)
        }
    }
}

extension DirectSourceStream {
    var settingsLabel: String {
        switch self {
        case .off: return tr(.off)
        case .queueOnly: return tr(.directSourceStreamQueueOnly)
        case .always: return tr(.directSourceStreamAlways)
        }
    }

    var settingsDetail: String {
        switch self {
        case .off: return tr(.directSourceStreamOffSubtitle)
        case .queueOnly: return tr(.directSourceStreamQueueOnlySubtitle)
        case .always: return tr(.directSourceStreamAlwaysSubtitle)
        }
    }
}

extension AutomixPerformanceMode {
    var settingsLabel: String {
        switch self {
        case .efficient: return tr(.automixModeEfficient)
        case .balanced: return tr(.automixModeBalanced)
        case .performance: return tr(.automixModePerformance)
        }
    }

    var settingsDetail: String {
        switch self {
        case .efficient: return tr(.automixModeEfficientSubtitle)
        case .balanced: return tr(.automixModeBalancedSubtitle)
        case .performance: return tr(.automixModePerformanceSubtitle)
        }
    }
}

// MARK: - Colophon

/// "bitchord 1.0  GitHub  Developer  Discord  Website" and the backend credit, centred under the
/// last group (not localized on Android either: names and links).
struct SettingsColophon: View {
    var body: some View {
        Text(Self.text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .tint(Color.accentColor)
    }

    static var text: AttributedString {
        let links: [(String, String)] = [
            ("GitHub", "https://github.com/kushagrasinghx/BitChord"),
            ("Developer", "https://github.com/kushagrasinghx"),
            ("Discord", "https://discord.gg/pDdKfrdHY6"),
            ("Website", "https://bitchord.kushagrasingh.in/")
        ]
        var result = AttributedString("bitchord \(SettingsBackup.appVersion)")
        for (label, url) in links {
            result += AttributedString("  ")
            var link = AttributedString(label)
            link.link = URL(string: url)
            link.underlineStyle = .single
            result += link
        }
        result += AttributedString("\n~YouTube Music & Listen Together Backend")
        return result
    }
}
