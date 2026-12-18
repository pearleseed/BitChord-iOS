import BitChordCore
import InnerTube
import SwiftUI

/// Presents the public Spotify playlist link input, track matching preview, candidate selection,
/// and save destination confirmation sheet.
struct SpotifyImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var importModel: SpotifyImportModel?

    private let providedModel: SpotifyImportModel?

    init(importModel: SpotifyImportModel? = nil) {
        self.providedModel = importModel
        _importModel = State(initialValue: importModel)
    }

    var body: some View {
        let activeModel = importModel ?? SpotifyImportModel(store: model.collectionsStore)
        SpotifyImportBody(importModel: activeModel) {
            activeModel.cancel()
            model.router.dismissSheet()
            dismiss()
        }
        .onAppear {
            if importModel == nil {
                importModel = activeModel
            }
        }
        .adaptiveSheetBackground()
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sheet.spotifyImport")
        .inAppLayoutDirection()
    }
}

/// Reusable Spotify import content shared by ``SpotifyImportSheet`` and ``PlaylistPickerSheet``.
struct SpotifyImportBody: View {
    @Bindable var importModel: SpotifyImportModel
    var onBack: (() -> Void)?
    let onClose: () -> Void

    @FocusState private var linkFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            SheetDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch importModel.phase {
                    case .input:
                        inputSection
                    case .loading(let stage):
                        loadingSection(stage: stage)
                    case .preview(let preview):
                        previewSection(preview)
                    }
                }
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .adaptiveScrollEdgeEffect(.top)
            if let preview = importModel.preview {
                SheetDivider()
                footerSaveBar(preview)
            }
        }
        .onDisappear { importModel.cancel() }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            SheetPanelHeader(
                title: tr(.importSpotifyPlaylist),
                subtitle: tr(.spotifyPublicPlaylistSubtitle),
                onBack: onBack
            )
            Button(tr(.cancel)) {
                importModel.cancel()
                onClose()
            }
            .font(CollectionsType.titleSmall)
            .padding(.trailing, 22)
            .disabled(importModel.isSaving)
            .accessibilityIdentifier("spotify.cancel")
        }
        .padding(.top, 8)
    }

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr(.spotifyImportDescription))
                .font(CollectionsType.bodySmall)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 22)

            HStack(spacing: 8) {
                TextField(tr(.spotifyPlaylistLinkPlaceholder), text: $importModel.linkInput)
                    .font(CollectionsType.body)
                    .focused($linkFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit { importModel.startPreview() }
                    .accessibilityIdentifier("spotify.linkField")
                if !importModel.linkInput.isEmpty {
                    Button {
                        importModel.linkInput = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr(.clearName))
                }
            }
            .padding(12)
            .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .padding(.horizontal, 22)

            if let errorMessage = importModel.errorMessage {
                Text(errorMessage)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 22)
                    .accessibilityIdentifier("spotify.error")
            }

            Button {
                linkFocused = false
                importModel.startPreview()
            } label: {
                Text(tr(.spotifyPreviewTracks))
                    .font(CollectionsType.title)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .disabled(importModel.linkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .padding(.horizontal, 22)
            .accessibilityIdentifier("spotify.previewButton")
        }
        .onAppear { linkFocused = true }
    }

    private func loadingSection(stage: SpotifyImportModel.LoadingStage) -> some View {
        let message: String =
            switch stage {
            case .fetchingPlaylist: tr(.spotifyLoadingPlaylist)
            case .matchingTracks(let count): tr(.spotifyMatchingTracks(count))
            }
        return VStack(spacing: 16) {
            ProgressView()
                .controlSize(.large)
            Text(message)
                .font(CollectionsType.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 200)
        .padding(.horizontal, 22)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("spotify.loading")
    }

    @ViewBuilder
    private func previewSection(_ preview: SpotifyImportPreview) -> some View {
        if preview.playlist.isPartial, let warning = preview.playlist.partialWarning {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(warning)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .padding(.horizontal, 22)
            .padding(.bottom, 10)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("spotify.partialWarning")
        }

        HStack(spacing: 8) {
            TextField(tr(.playlistName), text: $importModel.playlistTitle)
                .font(CollectionsType.title)
                .disabled(importModel.isSaving)
                .accessibilityIdentifier("spotify.titleField")
        }
        .padding(12)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .padding(.horizontal, 22)
        .padding(.bottom, 10)

        Text(tr(.spotifyMatchedSummary(preview.matchedCount, preview.ambiguousCount, preview.unmatchedCount)))
            .font(CollectionsType.label)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 22)
            .padding(.bottom, 8)
            .accessibilityIdentifier("spotify.summary")

        destinationSection

        SheetDivider(vertical: 8)

        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(preview.rows) { row in
                previewRow(row)
                if row.index < preview.rows.count - 1 {
                    SheetDivider()
                }
            }
        }
    }

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeading(text: tr(.spotifySaveDestination))
            destinationButton(
                title: tr(.spotifyDestinationLocal),
                subtitle: tr(.spotifyDestinationLocalSubtitle),
                selected: importModel.destination == .local,
                identifier: "spotify.dest.local"
            ) {
                importModel.destination = .local
            }

            if importModel.store.service.isSignedIn {
                destinationButton(
                    title: tr(.spotifyDestinationYoutubeNew),
                    subtitle: tr(.savedToYoutubeMusicAccount),
                    selected: importModel.destination == .newYouTubePlaylist,
                    identifier: "spotify.dest.youtubeNew"
                ) {
                    importModel.destination = .newYouTubePlaylist
                }
                if importModel.destination == .newYouTubePlaylist {
                    HStack(spacing: 8) {
                        ForEach(PlaylistPrivacy.allCases, id: \.self) { option in
                            Button {
                                importModel.newPlaylistPrivacy = option
                            } label: {
                                Text(option.label)
                                    .font(CollectionsType.label)
                                    .foregroundStyle(
                                        option == importModel.newPlaylistPrivacy ? Color.white : Color.secondary
                                    )
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        option == importModel.newPlaylistPrivacy
                                            ? Color.accentColor : Color(.secondarySystemFill),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(option == importModel.newPlaylistPrivacy ? .isSelected : [])
                            .accessibilityIdentifier("spotify.privacy.\(option.rawValue)")
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 6)
                }

                destinationButton(
                    title: tr(.spotifyDestinationYoutubeExisting),
                    subtitle: nil,
                    selected: importModel.destination == .existingYouTubePlaylist,
                    identifier: "spotify.dest.youtubeExisting"
                ) {
                    importModel.destination = .existingYouTubePlaylist
                    if importModel.ownedPlaylists.isEmpty && !importModel.isLoadingOwnedPlaylists {
                        Task { await importModel.refreshOwnedPlaylists() }
                    }
                }
                if importModel.destination == .existingYouTubePlaylist {
                    existingOwnedPlaylistList
                }
            } else {
                Text(tr(.signInYoutubeMusic))
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 6)
            }
        }
    }

    @ViewBuilder
    private var existingOwnedPlaylistList: some View {
        if importModel.isLoadingOwnedPlaylists {
            HStack(spacing: 10) {
                ProgressView()
                Text(tr(.spotifyLoadingOwnedPlaylists))
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 8)
        } else if importModel.ownedPlaylists.isEmpty {
            Text(tr(.spotifyNoOwnedPlaylists))
                .font(CollectionsType.bodySmall)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 22)
                .padding(.vertical, 8)
        } else {
            ForEach(importModel.ownedPlaylists) { playlist in
                let selected = importModel.selectedOwnedPlaylistId == playlist.playlistId
                Button {
                    importModel.selectedOwnedPlaylistId = playlist.playlistId
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        Text(playlist.title)
                            .font(CollectionsType.bodySmall)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 36)
                    .padding(.trailing, 22)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SheetRowButtonStyle())
                .disabled(importModel.isSaving)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("spotify.ownedPlaylist.\(playlist.playlistId)")
            }
        }
    }

    private func destinationButton(
        title: String,
        subtitle: String?,
        selected: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3.weight(.regular))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(CollectionsType.body)
                    if let subtitle {
                        Text(subtitle)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(SheetRowButtonStyle())
        .disabled(importModel.isSaving)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private func previewRow(_ row: SpotifyMatchedTrack) -> some View {
        switch row.status {
        case .matched(let song, _):
            let included = row.selectedSong != nil
            Button {
                importModel.toggleMatchedRow(id: row.id)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: included ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(included ? Color.accentColor : Color.secondary)
                        .padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        sourceTrackHeader(
                            row.source, badge: included ? tr(.spotifyMatchConfirmed) : tr(.spotifyMatchSkipped),
                            badgeColor: included ? .green : .secondary)
                        Text(songDescription(song))
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(SheetRowButtonStyle())
            .disabled(importModel.isSaving)
            .accessibilityAddTraits(included ? .isSelected : [])
            .accessibilityIdentifier("spotify.row.\(row.index)")

        case .ambiguous(let candidates, _):
            VStack(alignment: .leading, spacing: 8) {
                sourceTrackHeader(
                    row.source,
                    badge: row.selectedSong == nil ? tr(.spotifyChooseMatch) : tr(.spotifyMatchConfirmed),
                    badgeColor: row.selectedSong == nil ? .orange : .green
                )
                ForEach(Array(candidates.enumerated()), id: \.element.videoId) { candidateIndex, candidate in
                    let isSelected = row.selectedSong?.videoId == candidate.videoId
                    Button {
                        importModel.selectCandidate(isSelected ? nil : candidate, forRowID: row.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            Text(songDescription(candidate))
                                .font(CollectionsType.bodySmall)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.14) : Color(.secondarySystemFill),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(importModel.isSaving)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("spotify.candidate.\(row.index).\(candidateIndex)")
                }
                if row.selectedSong != nil {
                    Button(tr(.spotifySkipTrack)) {
                        importModel.selectCandidate(nil, forRowID: row.id)
                    }
                    .font(CollectionsType.label)
                    .foregroundStyle(.secondary)
                    .disabled(importModel.isSaving)
                    .accessibilityIdentifier("spotify.skip.\(row.index)")
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("spotify.row.\(row.index)")

        case .unmatched(let reason):
            VStack(alignment: .leading, spacing: 4) {
                sourceTrackHeader(row.source, badge: unmatchedReasonLabel(reason), badgeColor: .red)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("spotify.row.\(row.index)")
        }
    }

    private func sourceTrackHeader(_ track: SpotifyTrack, badge: String, badgeColor: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(track.position + 1). \(track.title)")
                    .font(CollectionsType.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                let meta = [track.artist, track.album, track.durationText]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !meta.isEmpty {
                    Text(meta)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(badge)
                .font(CollectionsType.labelSmall)
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(badgeColor.opacity(0.14), in: Capsule())
        }
    }

    private func songDescription(_ song: Song) -> String {
        [song.title, song.artist, song.albumName, song.durationText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func unmatchedReasonLabel(_ reason: SpotifyUnmatchedReason) -> String {
        switch reason {
        case .noResults: return tr(.spotifyUnmatchedNoResults)
        case .lowConfidence: return tr(.spotifyUnmatchedLowConfidence)
        case .timedOut: return tr(.spotifyUnmatchedTimedOut)
        case .lookupFailed: return tr(.spotifyUnmatchedFailed)
        }
    }

    private func footerSaveBar(_ preview: SpotifyImportPreview) -> some View {
        VStack(spacing: 8) {
            if let errorMessage = importModel.errorMessage {
                Text(errorMessage)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("spotify.error")
            }
            Button {
                Task {
                    if await importModel.confirmSave() != nil {
                        onClose()
                    }
                }
            } label: {
                Text(importModel.isSaving ? tr(.saving) : tr(.spotifyImportSaveCount(preview.confirmedSongs.count)))
                    .font(CollectionsType.title)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .buttonBorderShape(.capsule)
            .disabled(!importModel.canSave)
            .accessibilityIdentifier("spotify.save")
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
    }
}
