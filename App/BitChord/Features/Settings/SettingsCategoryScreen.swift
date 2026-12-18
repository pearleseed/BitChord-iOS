import BitChordCore
import SwiftUI
import UIKit

/// Detail screen for one of the 10 top-level Settings categories.
struct SettingsCategoryScreen: View {
    let category: SettingsCategoryID

    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(\.locale) private var locale
    @State private var controller = SettingsRowController()

    private var visibility: SettingsVisibility {
        SettingsVisibility(
            automix: settings.smartFadeEnabled,
            animatedCanvas: settings.animatedCanvas,
            syncedLyrics: settings.syncedLyrics,
            alternateIcons: UIApplication.shared.supportsAlternateIcons,
            diagnosticLog: settings.keepDiagnosticLog)
    }

    var body: some View {
        let sections = currentSections()
        List {
            ForEach(sections) { section in
                SettingsGroup(header: section.header) {
                    SettingsGroupRows(rows: section.rows, controller: controller)
                }
            }
        }
        .settingsGroupList()
        .navigationTitle(category.title)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(SettingsRowsModifier(controller: controller))
    }

    private func currentSections() -> [SettingsGroupSpec] {
        _ = (locale, app.languageRevision)
        return SettingsCatalog.sections(for: category, visibility: visibility)
    }
}
