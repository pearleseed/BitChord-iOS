import BitChordCore
import Observation
import Replay
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Shared transient UI state and sheet presentation for `SettingsScreen` and `SettingsCategoryScreen`.
@MainActor
@Observable
final class SettingsRowController {
    var metered: Bool?
    var picking: QualityTarget?
    var pickingDownloadQuality = false
    var pickingAutomixPerformance = false
    var pickingLoudnessMode = false
    var pickingDirectSourceStream = false
    var pickingLanguage = false
    var pickingAppFont = false
    var openingSpotifyCanvas = false
    var editingArtistSignature = false
    // What the last export or import did, shown on the row that did it rather than as a toast: a
    // backup is the one action here whose outcome nobody can check by looking at the app
    // afterwards. Held per direction, or an import's result reports itself under "Export".
    var backupInProgress = false
    var exportStatus: String?
    var importStatus: String?
    var confirmImport = false
    var exportDocument: SettingsBackupDocument?
    var exportMonths = 0
    var showExporter = false
    var showImporter = false

    func startExport(backup: SettingsBackup) {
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

    func startImport(_ url: URL, backup: SettingsBackup) {
        guard !backupInProgress else { return }
        backupInProgress = true
        Task {
            defer { backupInProgress = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) { try Self.read(url) }.value
                importStatus = SettingsBackup.importStatus(.success(try await backup.importArchive(from: data)))
            } catch {
                importStatus = SettingsBackup.importStatus(.failure(error))
            }
        }
    }

    nonisolated static func read(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
            try BackupRestorePolicy.validateImportSize(fileSize)
        }
        let data = try Data(contentsOf: url)
        try BackupRestorePolicy.validateImportSize(data.count)
        return data
    }
}

/// Attaches the shared Settings picker sheets, backup exporter/importer, and network observer.
struct SettingsRowsModifier: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Bindable var controller: SettingsRowController

    private var backup: SettingsBackup {
        SettingsBackup(settings: settings, stats: app.replayStats, searchHistory: app.searchHistory)
    }

    func body(content: Content) -> some View {
        content
            .navigationDestination(isPresented: $controller.openingSpotifyCanvas) { SpotifyCanvasSetupScreen() }
            .task {
                for await status in app.network.statusUpdates() {
                    controller.metered = status.isMetered
                }
            }
            .sheet(item: $controller.picking) { target in qualitySheet(target) }
            .sheet(isPresented: $controller.pickingDownloadQuality) { downloadQualitySheet }
            .sheet(isPresented: $controller.pickingAutomixPerformance) { automixPerformanceSheet }
            .sheet(isPresented: $controller.pickingLoudnessMode) { loudnessModeSheet }
            .sheet(isPresented: $controller.pickingDirectSourceStream) { directSourceStreamSheet }
            .sheet(isPresented: $controller.editingArtistSignature) { SignatureApiEditorSheet() }
            .sheet(isPresented: $controller.pickingAppFont) { appFontSheet }
            .sheet(isPresented: $controller.pickingLanguage) {
                AppLanguagePicker(selected: AppLanguage.current()) { language in
                    app.setLanguage(language.code)
                }
            }
            // Asked before the picker opens rather than after a file is chosen: what is being
            // confirmed is that this device's own history is about to be replaced, whichever file.
            .alert(tr(.importBackupTitle), isPresented: $controller.confirmImport) {
                Button(tr(.chooseFile)) { controller.showImporter = true }
                Button(tr(.cancel), role: .cancel) {}
            } message: {
                Text(tr(.importBackupWarning))
            }
            .fileExporter(
                isPresented: $controller.showExporter, document: controller.exportDocument, contentType: .json,
                defaultFilename: ReplayBackup.suggestedName()
            ) { result in
                switch result {
                case .success: controller.exportStatus = SettingsBackup.exportStatus(.success(controller.exportMonths))
                case .failure(let error):
                    // Cancelling the picker is not a failed export.
                    if (error as NSError).code != NSUserCancelledError {
                        controller.exportStatus = SettingsBackup.exportStatus(.failure(error))
                    }
                }
                controller.exportDocument = nil
            }
            .fileImporter(
                isPresented: $controller.showImporter, allowedContentTypes: SettingsBackupDocument.readableContentTypes
            ) { result in
                guard case .success(let url) = result else { return }
                controller.startImport(url, backup: backup)
            }
    }

    // MARK: - Sheets

    private func qualitySheet(_ target: QualityTarget) -> some View {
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

    private var downloadQualitySheet: some View {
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

    private var directSourceStreamSheet: some View {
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

    private var automixPerformanceSheet: some View {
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

    private var loudnessModeSheet: some View {
        SettingsChoiceSheet(
            symbol: "speaker.wave.2",
            title: tr(.loudnessNormalization),
            subtitle: tr(.loudnessNormalizationModeDetail),
            options: LoudnessMode.allCases.map { SettingsChoice(value: $0, label: $0.settingsLabel) },
            selected: settings.loudnessMode
        ) { settings.loudnessMode = $0 }
    }

    private var appFontSheet: some View {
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
