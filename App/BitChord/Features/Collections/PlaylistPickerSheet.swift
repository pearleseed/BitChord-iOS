import BitChordCore
import Downloads
import SwiftUI

/// Where a track goes: one of the account's playlists, an offline on-device playlist, or a new one
/// (ports ui/components/PlaylistPickerSheet.kt and QueuePlaylistPicker.kt).
///
/// Single-song flows keep their original YouTube-only behavior (`SongActionsSheet`, `SearchScreen`,
/// and `LibraryScreen` new-playlist creation). Multi-track, local, and queue selections expose both
/// YouTube playlists and T26 offline playlists, filter each destination to compatible tracks in
/// queue order, keep cancellation atomic (no writes until confirmed), and report added/skipped/failed
/// counts separately for local and online destinations.
struct PlaylistPickerSheet: View {
    let songs: [Song]
    let showsLocalPlaylists: Bool

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var creating: Bool
    @State private var creatingLocal = false
    @State private var importingSpotify = false
    @State private var spotifyImportModel: SpotifyImportModel?
    @State private var selection = PlaylistPickerSelection()
    @State private var localSelection = LocalPlaylistPickerSelection()
    @State private var isSaving = false
    @State private var saveSummary: QueueSelection.BatchSaveSummary?

    private var store: CollectionsStore { model.collectionsStore }
    private var downloads: DownloadsContext { model.downloadsContext }

    init(songs: [Song], showsLocalPlaylists: Bool? = nil) {
        self.songs = songs
        self.showsLocalPlaylists =
            showsLocalPlaylists
            ?? (songs.count > 1
                || songs.contains {
                    $0.localUri != nil || $0.localPath != nil || LocalBrowseID.isLocal($0.videoId)
                })
        _creating = State(initialValue: songs.isEmpty)
    }

    private var partition: QueueSelection.Partition {
        QueueSelection.partition(songs, isDownloaded: { downloads.service.isDownloaded($0) })
    }

    private var totalTickedCount: Int {
        selection.ticked.count + localSelection.ticked.count
    }

    private var confirmButtonTitle: String {
        totalTickedCount == 0 ? tr(.addToPlaylist) : tr(.addToPlaylistsCount(totalTickedCount))
    }

    var body: some View {
        Group {
            if let saveSummary {
                QueueSaveSummaryPanel(songCount: songs.count, summary: saveSummary) {
                    close()
                }
            } else if creatingLocal {
                NewLocalPlaylistPanel(
                    onBack: { creatingLocal = false },
                    onCreate: { title in createLocalPlaylist(title: title) }
                )
            } else if importingSpotify {
                let activeImport = spotifyImportModel ?? SpotifyImportModel(store: store)
                SpotifyImportBody(
                    importModel: activeImport,
                    onBack: {
                        activeImport.cancel()
                        importingSpotify = false
                    },
                    onClose: {
                        activeImport.cancel()
                        close()
                    }
                )
            } else if creating {
                NewPlaylistForm(
                    onBack: songs.isEmpty ? nil : { creating = false },
                    onImportSpotify: songs.isEmpty
                        ? {
                            if spotifyImportModel == nil {
                                spotifyImportModel = SpotifyImportModel(store: store)
                            }
                            importingSpotify = true
                        } : nil,
                    onCreate: { title, privacy in
                        if showsLocalPlaylists {
                            Task { await createOnlinePlaylistForQueue(title: title, privacy: privacy) }
                        } else {
                            let seeds = songs
                            close()
                            Task { await store.createPlaylist(title: title, privacy: privacy, songs: seeds) }
                        }
                    }
                )
            } else if showsLocalPlaylists {
                mixedPicker
            } else {
                picker
            }
        }
        .adaptiveSheetBackground()
        .presentationDragIndicator(.visible)
        .task {
            if !showsLocalPlaylists || (store.service.isSignedIn && !partition.online.isEmpty) {
                await store.loadPlaylists()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.playlistPicker")
        .inAppLayoutDirection()
    }

    private var picker: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let song = songs.first {
                    SheetTrackHeader(song: song)
                    SheetDivider()
                }
                SheetHeading(text: songs.isEmpty ? tr(.yourPlaylists) : tr(.addToPlaylist))
                SheetActionRow(symbol: AppSymbol.plus, label: tr(.newPlaylist), identifier: "picker.newPlaylist") {
                    creating = true
                }
                if store.playlistsLoading && store.playlists.isEmpty {
                    // Only while there is nothing to show: a refetch under a list already up would
                    // swap it for a spinner for no gain.
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                } else if store.playlists.isEmpty {
                    Text(tr(.noPlaylistsYet))
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 18)
                } else {
                    SheetDivider(vertical: 6)
                    ForEach(store.playlists) { playlist in
                        PlaylistRow(playlist: playlist, selected: selection.isTicked(playlist.playlistId)) {
                            selection.toggle(playlist.playlistId)
                        }
                    }
                    Button(action: addTicked) {
                        Text(selection.buttonTitle)
                            .font(CollectionsType.title)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .buttonBorderShape(.capsule)
                    .disabled(selection.isEmpty)
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    .accessibilityIdentifier("picker.add")
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var mixedPicker: some View {
        let split = partition
        let localPlaylists = downloads.service.localPlaylists.playlists
        let present = downloads.service.presentTrackIDs
        return ScrollView {
            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 8) {
                    if songs.count == 1, let song = songs.first {
                        SheetTrackHeader(song: song)
                    } else {
                        MultiTrackHeader(songs: songs, partition: split)
                    }
                    Button(tr(.cancel)) {
                        close()
                    }
                    .font(CollectionsType.titleSmall)
                    .padding(.trailing, 22)
                    .disabled(isSaving)
                    .accessibilityIdentifier("picker.cancel")
                }
                SheetDivider()

                SheetHeading(text: tr(.offlinePlaylists))
                SheetActionRow(
                    symbol: AppSymbol.plus,
                    label: tr(.newPlaylist),
                    enabled: !split.local.isEmpty && !isSaving,
                    identifier: "picker.newLocalPlaylist"
                ) {
                    creatingLocal = true
                }
                if split.local.isEmpty {
                    Text(tr(.noCompatibleLocalTracks))
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 8)
                }
                ForEach(localPlaylists) { playlist in
                    let visibleCount =
                        present.isEmpty
                        ? playlist.trackIDs.count
                        : LocalPlaylistIndex.visibleIDs(saved: playlist.trackIDs, present: Array(present)).count
                    LocalDestinationRow(
                        playlist: playlist,
                        count: visibleCount,
                        selected: localSelection.isTicked(playlist.id),
                        enabled: !split.local.isEmpty && !isSaving
                    ) {
                        localSelection.toggle(playlist.id)
                    }
                }

                SheetDivider(vertical: 6)
                SheetHeading(text: tr(.onlinePlaylists))
                if !store.service.isSignedIn {
                    Text(tr(.signInYoutubeMusic))
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                } else if split.online.isEmpty {
                    Text(tr(.noCompatibleOnlineTracks))
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                } else {
                    SheetActionRow(
                        symbol: AppSymbol.plus,
                        label: tr(.newPlaylist),
                        enabled: !isSaving,
                        identifier: "picker.newPlaylist"
                    ) {
                        creating = true
                    }
                    if store.playlistsLoading && store.playlists.isEmpty {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 96)
                    } else if store.playlists.isEmpty {
                        Text(tr(.noPlaylistsYet))
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                    } else {
                        ForEach(store.playlists) { playlist in
                            PlaylistRow(playlist: playlist, selected: selection.isTicked(playlist.playlistId)) {
                                selection.toggle(playlist.playlistId)
                            }
                            .disabled(isSaving)
                        }
                    }
                }

                Button {
                    Task { await saveMixedSelection() }
                } label: {
                    Text(isSaving ? tr(.saving) : confirmButtonTitle)
                        .font(CollectionsType.title)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .disabled(totalTickedCount == 0 || isSaving)
                .padding(.horizontal, 22)
                .padding(.top, 14)
                .accessibilityIdentifier("picker.add")
            }
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// One line for the whole batch, saying the outcome that matters most (MainActivity's `onAdd`).
    private func addTicked() {
        let picked = selection.picked(from: store.playlists)
        let adding = songs
        close()
        guard !adding.isEmpty else { return }
        Task {
            guard let result = await store.addToPlaylists(picked, songs: adding) else { return }
            store.notify(
                PlaylistBatchNotice.text(added: result.added, alreadyThere: result.alreadyThere, failed: result.failed),
                AppSymbol.playlistAdd
            )
        }
    }

    private func saveMixedSelection() async {
        guard !isSaving, !songs.isEmpty else { return }
        let onlinePicked = selection.picked(from: store.playlists)
        let localPicked = localSelection.picked(from: downloads.service.localPlaylists.playlists)
        guard !onlinePicked.isEmpty || !localPicked.isEmpty else { return }

        isSaving = true
        let summary = await QueueSelection.save(
            songs: songs,
            toOnlinePlaylists: onlinePicked,
            localPlaylists: localPicked,
            collectionsStore: store,
            localPlaylistStore: downloads.service.localPlaylists,
            isDownloaded: { downloads.service.isDownloaded($0) },
            trackIDs: { downloads.service.trackIDs(for: $0) }
        )
        isSaving = false
        guard !Task.isCancelled else { return }
        presentSummary(summary)
    }

    private func createOnlinePlaylistForQueue(title: String, privacy: PlaylistPrivacy) async {
        guard !isSaving else { return }
        let plan = QueueSelection.planOnlineAdd(songs: songs, existingVideoIDs: [])
        guard !plan.toAdd.isEmpty else { return }
        isSaving = true
        let created = await store.createPlaylistWithResult(title: title, privacy: privacy, songs: plan.toAdd)
        isSaving = false
        guard !Task.isCancelled else { return }
        creating = false
        let counts = QueueSelection.DestinationCounts(
            added: created == nil ? 0 : plan.toAdd.count,
            skipped: plan.skippedCount,
            failed: created == nil ? plan.toAdd.count : 0
        )
        presentSummary(QueueSelection.BatchSaveSummary(local: nil, online: counts))
    }

    private func createLocalPlaylist(title: String) {
        let plan = QueueSelection.planLocalAdd(
            songs: songs,
            existingTrackIDs: [],
            isDownloaded: { downloads.service.isDownloaded($0) },
            trackIDs: { downloads.service.trackIDs(for: $0) }
        )
        guard !plan.toAddIDs.isEmpty else { return }
        let created = downloads.service.localPlaylists.createPlaylist(title: title, trackIDs: plan.toAddIDs)
        creatingLocal = false
        let counts = QueueSelection.DestinationCounts(
            added: created == nil ? 0 : plan.toAddIDs.count,
            skipped: plan.skippedCount,
            failed: created == nil ? plan.toAddIDs.count : 0
        )
        presentSummary(QueueSelection.BatchSaveSummary(local: counts, online: nil))
    }

    private func presentSummary(_ summary: QueueSelection.BatchSaveSummary) {
        saveSummary = summary
        store.queueSaveRevision += 1
        let notice = summary.noticeText
        if !notice.isEmpty {
            store.notify(notice, AppSymbol.playlistAdd)
        }
    }

    private func close() {
        model.router.dismissSheet()
        dismiss()
    }
}

private struct LocalPlaylistPickerSelection: Equatable {
    private(set) var ticked: Set<String> = []

    func isTicked(_ playlistID: String) -> Bool { ticked.contains(playlistID) }

    mutating func toggle(_ playlistID: String) {
        if ticked.contains(playlistID) {
            ticked.remove(playlistID)
        } else {
            ticked.insert(playlistID)
        }
    }

    func picked(from playlists: [LocalPlaylist]) -> [LocalPlaylist] {
        playlists.filter { isTicked($0.id) }
    }
}

private struct MultiTrackHeader: View {
    let songs: [Song]
    let partition: QueueSelection.Partition

    var body: some View {
        HStack(spacing: 14) {
            ArtworkImage(songs.first?.thumbnailUrl, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                .artworkFrame(52, cornerRadius: AppTheme.artCorner)
            VStack(alignment: .leading, spacing: 2) {
                Text(tr(.songCountPlural(songs.count)))
                    .font(CollectionsType.title)
                Text(
                    "\(partition.online.count) \(tr(.onlinePlaylists)) · \(partition.local.count) \(tr(.offlinePlaylists))"
                )
                .font(CollectionsType.bodySmall)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 20)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct LocalDestinationRow: View {
    let playlist: LocalPlaylist
    let count: Int
    let selected: Bool
    let enabled: Bool
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var title: String {
        playlist.isFavorites ? tr(.localFavorites) : playlist.title
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                LocalPlaylistArtwork(isFavorites: playlist.isFavorites, artworkUrl: nil)
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(CollectionsType.body)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    Text(tr(.songCountPlural(count)))
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.regular))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 8)
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .disabled(!enabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("picker.localPlaylist")
    }
}

private struct NewLocalPlaylistPanel: View {
    let onBack: () -> Void
    let onCreate: (String) -> Void

    @State private var name = ""
    @FocusState private var focused: Bool

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                SheetPanelHeader(title: tr(.newPlaylist), subtitle: tr(.savedOnThisDevice), onBack: onBack)
                SheetDivider()
                PillNameField(placeholder: tr(.playlistName), text: $name, focused: $focused, onSubmit: submit)
                Button(action: submit) {
                    Text(tr(.createPlaylist)).font(CollectionsType.title).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .disabled(trimmed.isEmpty)
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .accessibilityIdentifier("localPicker.create")
            }
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.newLocalPlaylist")
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        focused = false
        onCreate(trimmed)
    }
}

private struct QueueSaveSummaryPanel: View {
    let songCount: Int
    let summary: QueueSelection.BatchSaveSummary
    let onDone: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                SheetPanelHeader(title: tr(.saved), subtitle: tr(.songCountPlural(songCount)))
                SheetDivider()
                if let local = summary.local {
                    SummaryDestinationRow(
                        symbol: AppSymbol.playlistAdd,
                        title: tr(.offlinePlaylists),
                        counts: local,
                        identifier: "picker.summary.local"
                    )
                }
                if let online = summary.online {
                    SummaryDestinationRow(
                        symbol: AppSymbol.musicNote,
                        title: tr(.onlinePlaylists),
                        counts: online,
                        identifier: "picker.summary.online"
                    )
                }
                Button(action: onDone) {
                    Text(tr(.done))
                        .font(CollectionsType.title)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .padding(.horizontal, 22)
                .padding(.top, 20)
                .accessibilityIdentifier("picker.done")
            }
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityIdentifier("picker.summary")
    }
}

private struct SummaryDestinationRow: View {
    let symbol: String
    let title: String
    let counts: QueueSelection.DestinationCounts
    let identifier: String

    var body: some View {
        let subtitle = tr(.playlistSaveCounts(counts.added, counts.skipped, counts.failed))
        HStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 36, height: 36)
                .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(CollectionsType.body)
                Text(subtitle)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}

/// The sheet's ticked rows, kept by playlist id so a refreshed list keeps its ticks
/// (PlaylistPickerSheet.kt's `selected`).
struct PlaylistPickerSelection: Equatable {
    private(set) var ticked: Set<String> = []

    init() {}

    var isEmpty: Bool { ticked.isEmpty }

    func isTicked(_ playlistId: String) -> Bool { ticked.contains(playlistId) }

    mutating func toggle(_ playlistId: String) {
        if ticked.contains(playlistId) {
            ticked.remove(playlistId)
        } else {
            ticked.insert(playlistId)
        }
    }

    /// "Add to playlist" until something is ticked, then the count.
    var buttonTitle: String {
        isEmpty ? tr(.addToPlaylist) : tr(.addToPlaylistsCount(ticked.count))
    }

    /// The ticked playlists in the list's order — the order they are added in.
    func picked(from playlists: [UserPlaylist]) -> [UserPlaylist] {
        playlists.filter { isTicked($0.playlistId) }
    }
}

private struct PlaylistRow: View {
    let playlist: UserPlaylist
    let selected: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                ArtworkImage(playlist.thumbnailUrl, pixels: ArtworkSize.row, cornerRadius: 7)
                    .artworkFrame(44, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(playlist.title)
                        .font(CollectionsType.body)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    if !playlist.subtitle.isEmpty {
                        Text(playlist.subtitle)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.regular))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("picker.playlist")
    }
}

/// Name and visibility, and nothing else (PlaylistPickerSheet.kt's NewPlaylistForm): YouTube also
/// takes a description, which nobody fills in from a phone at the moment of saving a song.
struct NewPlaylistForm: View {
    /// Nil when the sheet opened straight onto the form: its own dismiss is the way out.
    let onBack: (() -> Void)?
    var onImportSpotify: (() -> Void)?
    let onCreate: (String, PlaylistPrivacy) -> Void

    @State private var name = ""
    @State private var privacy: PlaylistPrivacy = .private
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                SheetPanelHeader(title: tr(.newPlaylist), subtitle: tr(.savedToYoutubeMusicAccount), onBack: onBack)
                SheetDivider()
                PillNameField(placeholder: tr(.playlistName), text: $name, focused: $focused, onSubmit: submit)
                SheetHeading(text: tr(.whoCanSeeIt).uppercased(with: LanguageBundle.locale))
                HStack(spacing: 8) {
                    ForEach(PlaylistPrivacy.allCases, id: \.self) { option in
                        PrivacyPill(option: option, selected: option == privacy) { privacy = option }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 4)
                Button(action: submit) {
                    Text(tr(.createPlaylist)).font(CollectionsType.title).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .buttonBorderShape(.capsule)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .padding(.horizontal, 22)
                .padding(.top, 20)
                .accessibilityIdentifier("playlist.create")
                if let onImportSpotify {
                    SheetDivider(vertical: 16)
                    SheetActionRow(
                        symbol: "square.and.arrow.down",
                        label: tr(.importSpotifyPlaylist),
                        value: tr(.spotifyPublicPlaylistSubtitle),
                        identifier: "picker.importSpotify",
                        action: onImportSpotify
                    )
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .scrollBounceBehavior(.basedOnSize)
        // Opened to be typed into: the keyboard comes up with it.
        .onAppear { focused = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.newPlaylist")
    }

    private func submit() {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        focused = false
        onCreate(name, privacy)
    }
}

/// A visibility choice with the glyph that says what it means — a padlock, a shared link, a globe.
private struct PrivacyPill: View {
    let option: PlaylistPrivacy
    let selected: Bool
    let action: () -> Void

    private var symbol: String {
        switch option {
        case .private: return "lock.fill"
        case .unlisted: return "link"
        case .public: return "globe"
        }
    }

    var body: some View {
        Button {
            Haptics.shared.play(.select)
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.footnote.weight(.semibold))
                // Android labels these with the enum's own English words too (Models.kt).
                Text(option.label).font(CollectionsType.title)
            }
            .foregroundStyle(selected ? Color.white : Color.secondary)
            .padding(.leading, 11)
            .padding(.trailing, 14)
            .padding(.vertical, 7)
            .background(selected ? Color.accentColor : Color(.secondarySystemFill), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("privacy.\(option.rawValue)")
    }
}
