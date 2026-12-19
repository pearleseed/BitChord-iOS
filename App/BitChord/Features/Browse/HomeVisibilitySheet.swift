import BitChordCore
import SwiftUI

/// Sheet allowing listeners to toggle Home visibility, hide content types, and reorder sections.
struct HomeVisibilitySheet: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var editMode: EditMode = .inactive

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            List {
                visibilitySection(settings)
                contentTypesSection(settings)
                sectionOrderSection(settings)
            }
            .environment(\.editMode, $editMode)
            .navigationTitle(tr(.homeControlsTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr(.done)) { dismiss() }
                }
            }
        }
        .adaptiveSheetBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func visibilitySection(_ settings: AppSettings) -> some View {
        @Bindable var settings = settings
        return Section(BrowseStrings.controlsVisibility) {
            toggleRow(
                title: tr(.homeShowRecents),
                subtitle: tr(.homeShowRecentsSubtitle),
                isOn: $settings.homeShowRecents,
                identifier: "home.toggle.recents")
            toggleRow(
                title: tr(.homeShowTopPicks),
                subtitle: tr(.homeShowTopPicksSubtitle),
                isOn: $settings.homeShowTopPicks,
                identifier: "home.toggle.topPicks")
            toggleRow(
                title: tr(.homeShowMoods),
                subtitle: tr(.homeShowMoodsSubtitle),
                isOn: $settings.homeShowMoods,
                identifier: "home.toggle.moods")
            toggleRow(
                title: tr(.homeHideVideos),
                subtitle: tr(.homeHideVideosSubtitle),
                isOn: $settings.homeHideVideos,
                identifier: "home.toggle.hideVideos")
        }
    }

    private func contentTypesSection(_ settings: AppSettings) -> some View {
        Section(BrowseStrings.controlsContentTypes) {
            ForEach(HomeContentType.allCases) { type in
                let binding = Binding(
                    get: { !settings.isHomeContentHidden(type) },
                    set: { settings.setHomeContentHidden(type, hidden: !$0) }
                )
                Toggle(BrowseStrings.contentTypeName(type), isOn: binding)
                    .accessibilityIdentifier("home.contentType.\(type.rawValue)")
            }
        }
    }

    private func sectionOrderSection(_ settings: AppSettings) -> some View {
        Section {
            ForEach(settings.homeSectionOrder) { kind in
                Label(BrowseStrings.sectionName(kind), systemImage: icon(for: kind))
            }
            .onMove { source, destination in
                var updated = settings.homeSectionOrder
                updated.move(fromOffsets: source, toOffset: destination)
                settings.homeSectionOrder = updated
            }
            if settings.homeSectionOrder != HomeSectionKind.defaultOrder {
                Button(BrowseStrings.controlsResetOrder, role: .destructive) {
                    settings.homeSectionOrder = HomeSectionKind.defaultOrder
                }
                .accessibilityIdentifier("home.resetOrder")
            }
        } header: {
            HStack {
                Text(BrowseStrings.controlsSectionOrder)
                Spacer()
                Button(editMode == .active ? tr(.done) : BrowseStrings.controlsReorder) {
                    withAnimation { editMode = editMode == .active ? .inactive : .active }
                }
                .font(.caption.weight(.semibold))
                .textCase(nil)
            }
        }
    }

    private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>, identifier: String) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier(identifier)
    }

    private func icon(for kind: HomeSectionKind) -> String {
        switch kind {
        case .quickPicks: return "square.grid.3x3"
        case .mixes: return "square.stack.3d.up"
        case .recents: return AppSymbol.clock
        case .discover: return "sparkles"
        case .library: return "music.note.list"
        case .playlists: return "list.bullet"
        case .albums: return "square.stack"
        case .artists: return "person.2"
        }
    }
}
