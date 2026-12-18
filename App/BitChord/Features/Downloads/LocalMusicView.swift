import BitChordCore
import Downloads
import PlaybackQueue
import SwiftUI

/// Ports ui/screens/LocalMusicScreen.kt, with the callbacks MainActivity.kt handed it.
///
/// The Downloads folder, the Local Music folder and the SMB/WebDAV libraries are all this one page:
/// a flat list of tracks with Songs, Artists and Albums tabs, a filter and a sort above them. What
/// differs is where the list came from, what to say when it is empty, and — for the Downloads
/// folder only — that holding a row selects it, so the selection bar can delete or upload.
///
/// Tapping an artist or album slides its songs in inline, so the tab row stays and Back returns to
/// the grid rather than leaving the page.
struct LocalMusicView: View {
    @Environment(\.prefersReducedMotion) var reduceMotion
    /// The page's title, which is also what "Playing from" says.
    let title: String
    let browseId: String
    let songs: [Song]
    /// All present on-device tracks for resolving offline playlists (defaults to ``songs``).
    var playlistSongs: [Song]?
    var collections: [DownloadedCollection] = []
    /// Shown instead of the tabs' content when there are no songs at all.
    var emptyMessage: String?
    /// The listing hasn't answered yet (a remote library).
    var isLoading = false
    /// Saved-list reconciliation is running.
    var isRefreshing = false
    /// Deletes the rows selected in the Downloads folder.
    var onDelete: (([Song]) -> Void)?
    /// Copies the selected rows to WebDAV; nil (no server) hides the action.
    var onUpload: (([Song]) -> Void)?
    /// Triggers manual saved-list sync when enabled.
    var onRefresh: (() -> Void)?
    var isDownloaded: (String) -> Bool = { _ in false }

    @State var state: LocalMusicState
    @State var creatingPlaylist = false
    @State var renamingPlaylist: LocalPlaylist?
    @State var deletingPlaylist: LocalPlaylist?
    /// The three tabs, kept until the songs, the sort or the filter change: a selection toggled or
    /// the playing row moving on re-runs the body, and must not sort and group the folder again.
    @State private var listings = ViewMemo<LocalMusicListing.Input, LocalMusicListing>()
    @Environment(AppModel.self) var model
    @Environment(PlayerController.self) var player
    @Environment(AppRouter.self) var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    init(
        title: String, browseId: String, songs: [Song], playlistSongs: [Song]? = nil,
        collections: [DownloadedCollection] = [],
        isDownloads: Bool, showsPlaylists: Bool = true, emptyMessage: String? = nil, isLoading: Bool = false,
        isRefreshing: Bool = false,
        onDelete: (([Song]) -> Void)? = nil, onUpload: (([Song]) -> Void)? = nil, onRefresh: (() -> Void)? = nil,
        isDownloaded: @escaping (String) -> Bool = { _ in false }
    ) {
        self.title = title
        self.browseId = browseId
        self.songs = songs
        self.playlistSongs = playlistSongs
        self.collections = collections
        self.emptyMessage = emptyMessage
        self.isLoading = isLoading
        self.isRefreshing = isRefreshing
        self.onDelete = onDelete
        self.onUpload = onUpload
        self.onRefresh = onRefresh
        self.isDownloaded = isDownloaded
        _state = State(initialValue: LocalMusicState(isDownloads: isDownloads, showsPlaylists: showsPlaylists))
    }

    #if DEBUG
        /// `-downloadsOpen` targets that set the page up (see ``DownloadsDemoService``).
        private func applyDebugTargets(_ listing: LocalMusicListing) {
            guard !songs.isEmpty else { return }
            if DownloadsDemoService.take("grid") {
                if state.isDownloads {
                    settings.downloadedMusicViewType = .grid
                } else {
                    settings.localMusicViewType = .grid
                }
            }
            if DownloadsDemoService.take("list") {
                if state.isDownloads {
                    settings.downloadedMusicViewType = .list
                } else {
                    settings.localMusicViewType = .list
                }
            }
            if DownloadsDemoService.take("artists") { state.select(.artists) }
            if DownloadsDemoService.take("albums") { state.select(.albums) }
            if DownloadsDemoService.take("drill"), let album = listing.albums.first { state.tap(album) }
            if state.isDownloads, DownloadsDemoService.take("select") {
                for song in listing.songs.prefix(3) { _ = state.hold(song, fromDrillDown: true) }
            }
        }
    #endif

}

extension LocalMusicView {

    var sort: LocalMusicSort {
        state.isDownloads ? settings.downloadedMusicSort : settings.localMusicSort
    }

    var viewType: LibraryViewType {
        state.isDownloads ? settings.downloadedMusicViewType : settings.localMusicViewType
    }

    @ViewBuilder
    var body: some View {
        let listing = listings.value(
            for: LocalMusicListing.Input(
                songs: songs, collections: collections, sort: sort,
                query: state.query),
            LocalMusicListing.init(_:))
        VStack(spacing: 0) {
            Group {
                if state.isSelecting {
                    selectionBar(listing)
                } else {
                    searchBar
                }
            }
            .padding(.horizontal, AppTheme.gutter)
            .padding(.top, 6)
            .padding(.bottom, 4)
            LocalTabRow(tabs: state.visibleTabs, selection: state.tab) { tab in
                if tab != state.tab { Haptics.shared.play(.select) }
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { state.select(tab) }
            }
            content(listing)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: state.isSelecting)
        .background(Color(.systemBackground))
        .sheet(isPresented: $creatingPlaylist) {
            OfflinePlaylistNameSheet(
                title: tr(.newPlaylist),
                subtitle: tr(.savedOnThisDevice),
                initialName: "",
                actionLabel: tr(.createPlaylist),
                fieldIdentifier: "localPlaylist.nameField",
                buttonIdentifier: "localPlaylist.create"
            ) { name in
                _ = DownloadsContext.shared(for: model).service.localPlaylists.createPlaylist(title: name)
            }
            .adaptiveSheetBackground()
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $renamingPlaylist) { playlist in
            OfflinePlaylistNameSheet(
                title: tr(.renamePlaylist),
                subtitle: nil,
                initialName: playlist.title,
                actionLabel: tr(.saveName),
                fieldIdentifier: "localPlaylist.renameField",
                buttonIdentifier: "localPlaylist.saveName"
            ) { name in
                _ = DownloadsContext.shared(for: model).service.localPlaylists.renamePlaylist(id: playlist.id, to: name)
            }
            .adaptiveSheetBackground()
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog(
            tr(.deletePlaylist),
            isPresented: Binding(
                get: { deletingPlaylist != nil },
                set: { if !$0 { deletingPlaylist = nil } }
            ),
            presenting: deletingPlaylist
        ) { playlist in
            Button(tr(.deletePlaylist), role: .destructive) {
                let store = DownloadsContext.shared(for: model).service.localPlaylists
                if store.deletePlaylist(id: playlist.id), state.drillDown?.playlistID == playlist.id {
                    state.leaveDrillDown()
                }
                deletingPlaylist = nil
            }
            Button(tr(.cancel), role: .cancel) { deletingPlaylist = nil }
        } message: { playlist in
            Text(playlist.title)
        }
        #if DEBUG
            .task(id: songs.count) { applyDebugTargets(listing) }
        #endif
        // Android's BackHandlers: Back clears a selection, then leaves a drill-down, before it
        // leaves the page. The system back button can't be intercepted, so it is swapped for one
        // that asks the page first while there is something to undo.
        .navigationBarBackButtonHidden(state.isSelecting || state.inDrillDown)
        .toolbar {
            if state.isSelecting || state.inDrillDown {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { _ = state.back() }
                    } label: {
                        Image(systemName: "chevron.backward")
                            .fontWeight(.semibold)
                    }
                    .accessibilityLabel(tr(.back))
                    .accessibilityIdentifier("downloads.back")
                }
            }
        }
    }

    // MARK: - Search and selection

    /// LocalSearchField: live filter, view toggle and sort menu in one pill.
    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: AppSymbol.search)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(tr(.searchThisFolder), text: $state.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("downloads.search")
            if !state.query.isEmpty {
                Button {
                    state.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr(.clearSearch))
            }
            Button {
                Haptics.shared.play(.select)
                let next: LibraryViewType = viewType == .grid ? .list : .grid
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
                    if state.isDownloads {
                        settings.downloadedMusicViewType = next
                    } else {
                        settings.localMusicViewType = next
                    }
                }
            } label: {
                Image(systemName: viewType == .grid ? AppSymbol.listView : AppSymbol.gridView)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(viewType == .grid ? tr(.switchToListView) : tr(.switchToGridView))
            .accessibilityIdentifier("downloads.viewType")
            Menu {
                ForEach(LocalMusicSort.allCases, id: \.self) { option in
                    Button {
                        if state.isDownloads {
                            settings.downloadedMusicSort = option
                        } else {
                            settings.localMusicSort = option
                        }
                    } label: {
                        if option == sort {
                            Label(option.label, systemImage: AppSymbol.check)
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .tint(.secondary)
            .accessibilityLabel(tr(.sortMusic))
            .accessibilityIdentifier("downloads.sort")
            if let onRefresh {
                Button(action: onRefresh) {
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                            .frame(width: 32, height: 32)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(isRefreshing)
                .accessibilityLabel(tr(.syncSavedLists))
                .accessibilityIdentifier("downloads.refresh")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(minHeight: 44)
        .modifier(LocalFloatingBarSurface())
    }

    /// DownloadSelectionBar: the Downloads folder's replacement for the search field.
    private func selectionBar(_ listing: LocalMusicListing) -> some View {
        let count = state.isSelecting ? songs.filter { state.isSelected($0) }.count : 0
        return HStack(spacing: 4) {
            Button {
                withAnimation(reduceMotion ? nil : .default) { state.selectAll(listing.sorted) }
            } label: {
                Image(systemName: AppSymbol.check)
                    .fontWeight(.semibold)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .disabled(state.allSelected(of: listing.sorted))
            .accessibilityLabel(tr(.selectAll))
            .accessibilityIdentifier("downloads.selectAll")
            Text(verbatim: "\(count) \(tr(.selected))")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("downloads.selectedCount")
            if let onUpload {
                Button {
                    onUpload(state.takeSelection(from: songs))
                } label: {
                    // Android's text button, falling back to its icon alone when "Upload to WebDAV"
                    // and "Delete" don't both fit (large text sizes); VoiceOver reads the label.
                    ViewThatFits(in: .horizontal) {
                        Label(tr(.uploadToWebdav), systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize()
                        Label(tr(.uploadToWebdav), systemImage: "square.and.arrow.up")
                            .labelStyle(.iconOnly)
                            .frame(width: 36, height: 40)
                    }
                    .contentShape(Rectangle())
                }
                .disabled(count == 0)
                .accessibilityIdentifier("downloads.upload")
            }
            Button(role: .destructive) {
                let chosen = state.takeSelection(from: songs)
                onDelete?(chosen)
            } label: {
                Label(tr(.delete), systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(red: 1, green: 0x45 / 255, blue: 0x3A / 255))
            }
            .disabled(count == 0)
            .accessibilityIdentifier("downloads.delete")
            Button(tr(.cancel)) {
                withAnimation(reduceMotion ? nil : .default) { state.clearSelection() }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 8)
            .accessibilityIdentifier("downloads.cancelSelection")
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 44)
        .modifier(LocalFloatingBarSurface())
    }
}

private struct LocalFloatingBarSurface: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.modifier(ControlSurface(shape: Capsule(), legacy: .ultraThinMaterial, interactive: true))
        } else {
            content.background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
    }
}

private struct OfflinePlaylistNameSheet: View {
    let title: String
    let subtitle: String?
    let initialName: String
    let actionLabel: String
    let fieldIdentifier: String
    let buttonIdentifier: String
    let onSubmit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @FocusState private var focused: Bool

    init(
        title: String,
        subtitle: String?,
        initialName: String,
        actionLabel: String,
        fieldIdentifier: String,
        buttonIdentifier: String,
        onSubmit: @escaping (String) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.initialName = initialName
        self.actionLabel = actionLabel
        self.fieldIdentifier = fieldIdentifier
        self.buttonIdentifier = buttonIdentifier
        self.onSubmit = onSubmit
        _name = State(initialValue: initialName)
    }

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        guard !trimmed.isEmpty else { return false }
        let baseline = initialName.trimmingCharacters(in: .whitespacesAndNewlines)
        return baseline.isEmpty || trimmed != baseline
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetPanelHeader(title: title, subtitle: subtitle)
            SheetDivider()
            PillNameField(
                placeholder: tr(.playlistName), text: $name, focused: $focused, showsClear: initialName.isEmpty,
                onSubmit: submit
            )
            .accessibilityIdentifier(fieldIdentifier)
            Button(action: submit) {
                Text(actionLabel)
                    .font(CollectionsType.title)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .disabled(!canSubmit)
            .padding(.horizontal, 22)
            .accessibilityIdentifier(buttonIdentifier)
            Spacer(minLength: 24)
        }
        .padding(.top, 12)
        .onAppear { focused = true }
        .inAppLayoutDirection()
    }

    private func submit() {
        guard canSubmit else { return }
        focused = false
        onSubmit(trimmed)
        dismiss()
    }
}
