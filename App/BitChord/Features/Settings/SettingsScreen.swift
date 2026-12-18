import BitChordCore
import Lyrics
import Replay
import Sources
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Ports ui/screens/SettingsSheet.kt (SettingsScreen) and the callbacks MainActivity.kt hands it:
// Account & integrations → account screen, Listen Together, Source → Sources, Equalizer, Replay,
// Lyrics sources and Translation language (sheets), Spotify Canvas setup and the app language.
//
// Android's page title ("Settings", displayLarge) and search field under it are the navigation
// bar's large title and its always-visible search field here — the native form of the same
// layout. Rows are grouped in an inset grouped list, which is what Android drew by hand.

/// Grouped settings with search. Opened from the account avatar (signed out) or the account
/// selector's "Open settings" (`AppRoute.settings`).
struct SettingsScreen: View {
    @Environment(AppModel.self) var app
    @Environment(AppSettings.self) var settings
    @Environment(AppRouter.self) var router
    @Environment(PlayerController.self) var player

    @State private var query = ""
    @State var metered: Bool?
    @State var picking: QualityTarget?
    @State var pickingDownloadQuality = false
    @State var pickingAutomixPerformance = false
    @State var pickingLoudnessMode = false
    @State var pickingDirectSourceStream = false
    @State var pickingLanguage = false
    @State var pickingAppFont = false
    @State var openingSpotifyCanvas = false
    @State var editingArtistSignature = false
    // What the last export or import did, shown on the row that did it rather than as a toast: a
    // backup is the one action here whose outcome nobody can check by looking at the app
    // afterwards. Held per direction, or an import's result reports itself under "Export".
    @State var backupInProgress = false
    @State var exportStatus: String?
    @State var importStatus: String?
    @State var confirmImport = false
    @State var exportDocument: SettingsBackupDocument?
    @State var exportMonths = 0
    @State var showExporter = false
    @State private var showImporter = false

}

extension SettingsScreen {

    @ViewBuilder
    var body: some View {
        let search = SettingsSearch(query)
        let groups = SettingsCatalog.groups(visibility: visibility, search: search)
        ScrollViewReader { proxy in
            List {
                ForEach(groups) { group in
                    SettingsGroup(header: group.header) {
                        ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, spec in
                            let nextIsSub = index + 1 < group.rows.count && group.rows[index + 1].isSubRow
                            rowView(spec.id)
                                .id(spec.id)
                                .listRowSeparator(nextIsSub ? .hidden : .automatic, edges: .bottom)
                                .listRowSeparator(spec.isSubRow && index > 0 ? .hidden : .automatic, edges: .top)
                        }
                    }
                    .id(group.id)
                }

                // Read after every group has had its turn at the query, which is what makes this
                // an accurate "nothing here" rather than a guess.
                if groups.isEmpty {
                    Section {
                        Text(tr(.settingsSearchEmpty(query)))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 24)
                            .listRowBackground(Color.clear)
                    }
                }

                // The version line is the page's colophon, not a setting: it goes when the list is
                // narrowed to a few rows.
                if search.isBlank {
                    Section {
                        SettingsColophon()
                            .listRowBackground(Color.clear)
                    }
                }
            }
            .settingsGroupList()
            // What is left after a keystroke is a different list, and the offset the last one was
            // scrolled to means nothing in it.
            .onChange(of: query) { _, _ in
                if let first = groups.first { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
        .searchable(
            text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: tr(.settingsSearchHint)
        )
        .navigationTitle(tr(.settings))
        .navigationBarTitleDisplayMode(.large)
        .navigationDestination(isPresented: $openingSpotifyCanvas) { SpotifyCanvasSetupScreen() }
        .task {
            for await status in app.network.statusUpdates() {
                metered = status.isMetered
            }
        }
        .sheet(item: $picking) { target in qualitySheet(target) }
        .sheet(isPresented: $pickingDownloadQuality) { downloadQualitySheet }
        .sheet(isPresented: $pickingAutomixPerformance) { automixPerformanceSheet }
        .sheet(isPresented: $pickingLoudnessMode) { loudnessModeSheet }
        .sheet(isPresented: $pickingDirectSourceStream) { directSourceStreamSheet }
        .sheet(isPresented: $editingArtistSignature) { SignatureApiEditorSheet() }
        .sheet(isPresented: $pickingAppFont) { appFontSheet }
        .sheet(isPresented: $pickingLanguage) {
            AppLanguagePicker(selected: AppLanguage.current()) { language in
                app.setLanguage(language.code)
            }
        }
        // Asked before the picker opens rather than after a file is chosen: what is being
        // confirmed is that this device's own history is about to be replaced, whichever file.
        .alert(tr(.importBackupTitle), isPresented: $confirmImport) {
            Button(tr(.chooseFile)) { showImporter = true }
            Button(tr(.cancel), role: .cancel) {}
        } message: {
            Text(tr(.importBackupWarning))
        }
        .fileExporter(
            isPresented: $showExporter, document: exportDocument, contentType: .json,
            defaultFilename: ReplayBackup.suggestedName()
        ) { result in
            switch result {
            case .success: exportStatus = SettingsBackup.exportStatus(.success(exportMonths))
            case .failure(let error):
                // Cancelling the picker is not a failed export.
                if (error as NSError).code != NSUserCancelledError {
                    exportStatus = SettingsBackup.exportStatus(.failure(error))
                }
            }
            exportDocument = nil
        }
        .fileImporter(
            isPresented: $showImporter, allowedContentTypes: SettingsBackupDocument.readableContentTypes
        ) { result in
            guard case .success(let url) = result else { return }
            startImport(url)
        }
    }

    // MARK: - State

    private var visibility: SettingsVisibility {
        SettingsVisibility(
            automix: settings.smartFadeEnabled,
            animatedCanvas: settings.animatedCanvas,
            syncedLyrics: settings.syncedLyrics,
            alternateIcons: UIApplication.shared.supportsAlternateIcons,
            diagnosticLog: settings.keepDiagnosticLog)
    }

    var backup: SettingsBackup {
        SettingsBackup(settings: settings, stats: app.replayStats, searchHistory: app.searchHistory)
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
