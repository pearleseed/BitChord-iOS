import BitChordCore
import SwiftUI
import UIKit

/// Grouped Settings hub with full-catalog search. Opened from the account avatar (`AppRoute.settings`).
struct SettingsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(AppSettings.self) private var settings
    @Environment(\.locale) private var locale

    @State private var query = ""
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
        let search = SettingsSearch(query)
        let groups = currentGroups(search: search)
        ScrollViewReader { proxy in
            List {
                if search.isBlank {
                    ForEach(SettingsCatalog.hubSections) { section in
                        SettingsGroup(header: section.header) {
                            ForEach(section.categories) { category in
                                NavigationLink(value: AppRoute.settingsCategory(category)) {
                                    SettingsCategoryRow(
                                        category: category,
                                        subtitle: categorySubtitle(category)
                                    )
                                }
                            }
                        }
                        .id(section.id)
                    }

                    Section {
                        SettingsColophon()
                            .listRowBackground(Color.clear)
                    }
                } else {
                    ForEach(groups) { group in
                        SettingsGroup(header: group.header) {
                            SettingsGroupRows(rows: group.rows, controller: controller)
                        }
                        .id(group.id)
                    }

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
                }
            }
            .settingsGroupList()
            .onChange(of: query) { _, _ in
                if search.isBlank, let first = SettingsCatalog.hubSections.first {
                    proxy.scrollTo(first.id, anchor: .top)
                } else if let first = groups.first {
                    proxy.scrollTo(first.id, anchor: .top)
                }
            }
        }
        .searchable(
            text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: tr(.settingsSearchHint)
        )
        .navigationTitle(tr(.settings))
        .navigationBarTitleDisplayMode(.large)
        .modifier(SettingsRowsModifier(controller: controller))
    }

    private func currentGroups(search: SettingsSearch) -> [SettingsGroupSpec] {
        _ = (locale, app.languageRevision)
        return SettingsCatalog.groups(visibility: visibility, search: search)
    }

    private func categorySubtitle(_ category: SettingsCategoryID) -> String? {
        guard category == .accountAndConnections else { return nil }
        let email = app.accounts.account.map(\.email).flatMap { $0.isEmpty ? nil : $0 }
        if let email { return email }
        return app.accounts.isSignedIn ? tr(.signedIn) : tr(.settingsCatAccountConnectionsSubtitle)
    }
}
