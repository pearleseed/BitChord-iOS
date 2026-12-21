import BitChordCore
import Canvas
import InnerTube
import PlaybackQueue
import SwiftUI
import Theming

extension AlbumPlaylistScreen {

    @ViewBuilder
    func trackRows(
        page: DetailPage, palette: ArtworkPalette, queue: [Song], numbers: [String: Int],
        announcesDownload: Bool
    ) -> some View {
        switch page.songs {
        case .loading:
            ForEach(0..<8, id: \.self) { _ in SongRowSkeleton() }
        case .error(let message):
            MessageState(message: message, textColor: palette.onBackgroundVariantColor)
        case .success(let all):
            // Every row on an album carries the same sleeve, so an album numbers its rows instead.
            let numbered = page.type == .album
            if queue.isEmpty && !all.isEmpty {
                MessageState(message: tr(.nothingMatches(query)), textColor: palette.onBackgroundVariantColor)
            }
            ForEach(queue.indices, id: \.self) { position in
                let song = queue[position]
                CollectionsSongRow(
                    song: withAlbum(song, page: page).withFallbackArtwork(page.thumbnailUrl),
                    // The track's place on the release, not in what a filter or sort left.
                    trackNumber: numbered ? numbers[song.videoId] : nil,
                    subtitleColor: palette.onBackgroundVariantColor,
                    titleColor: palette.onBackgroundColor,
                    announcesDownload: announcesDownload,
                    activeTint: palette.accentColor
                ) {
                    player.play(queue, startAt: position, source: source(page), continuation: continuation(for: page))
                } onMore: {
                    openSongMenu(song, page: page)
                }
                // An album's rows are numbered and draw no cover.
                .prefetchingCovers(after: position, in: numbered ? [] : queue) {
                    [$0.withFallbackArtwork(page.thumbnailUrl).thumbnailUrl]
                }
                if position < queue.count - 1 { RowDivider(color: palette.dividerColor) }
            }
        }
    }

    // MARK: - Canvas

    struct CanvasQuery: Equatable {
        let type: BrowseType
        let title: String
        let credit: String
        let enabled: Bool
        let spotifyFirst: Bool
        let spotifyDisabled: Bool
    }

    /// The animated-canvas switch, with the player's Wi-Fi-only rule (Settings' "over cellular"
    /// switch) — a looping clip re-fetched on every loop is the same data cost on either page.
    var canvasAllowed: Bool {
        CanvasPolicy.isAllowed(
            animatedCanvas: settings.animatedCanvas, canvasOverCellular: settings.canvasOverCellular,
            network: model.network.status)
    }

    /// The credit line as the header shows it: the card's, or failing that the tracks' own artist.
    func credit(of page: DetailPage) -> String {
        let lines = DetailText.headerLines(
            subtitle: page.subtitle, type: page.type, trackCount: page.songs.value?.count ?? 0)
        return lines.credit.isEmpty ? (page.songs.value?.first?.artist ?? "") : lines.credit
    }

    /// Animated cover art on the header, as the player has (DetailScreen.kt): albums only — a
    /// playlist's artwork is a collage, and nobody publishes a clip for one. Runs again when the
    /// credit fills in with the tracks, keeping a clip already playing if that pass finds nothing.
    func loadCanvas(page: DetailPage) async {
        guard settings.showDetailArtwork, canvasAllowed, page.type == .album else {
            canvas = nil
            return
        }
        if settings.disableSpotifyCanvas, canvas?.source == .spotify { canvas = nil }
        let credit = credit(of: page)
        // Nothing to search by until the header or the tracks have said whose album this is.
        guard !page.title.isEmpty, !credit.isEmpty else { return }
        let found = await store.service.albumCanvas(
            page.title, artist: credit, spotifyFirst: settings.prioritizeSpotifyCanvas)
        if !Task.isCancelled, let found { canvas = found }
    }

    // MARK: - Actions

    func source(_ page: DetailPage) -> QueueSource {
        QueueSource(title: page.title, type: .browse, id: browseId)
    }

    func continuation(for page: DetailPage) -> QueueContinuation.Source? {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return store.playbackContinuation(for: page.browseId)
    }

    func closeSearch() {
        searching = false
        query = ""
        searchFocused = false
    }

    /// An album page's rows carry no album name of their own, so the page title is stamped on as
    /// they leave for the track menu or the download queue (MainActivity's `withAlbum`).
    private func withAlbum(_ song: Song, page: DetailPage) -> Song {
        guard page.type == .album, song.albumName == nil else { return song }
        var copy = song
        copy.albumName = page.title
        return copy
    }

    func openSongMenu(_ song: Song, page: DetailPage) {
        model.router.present(.songActions(withAlbum(song, page: page)))
    }

    func openPageMenu(page: DetailPage, songs: [Song]) {
        store.pageMenuContext = (browseId, songs.map { withAlbum($0, page: page) })
        model.router.present(
            .browseActions(
                BrowseItem(
                    browseId: browseId, title: page.title, subtitle: page.subtitle,
                    thumbnailUrl: page.thumbnailUrl, type: page.type)))
    }

    // MARK: - Reorder mode

    @ViewBuilder
    func reorderContent(
        session: PlaylistReorderSession,
        page: DetailPage,
        palette: ArtworkPalette,
        bottomInset: CGFloat
    ) -> some View {
        let canSave = store.canSavePlaylistReorder(browseId)
        let stale = store.isReorderSessionStale(browseId)
        let bannerText = session.errorMessage ?? (stale ? tr(.playlistOrderChanged) : nil)

        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(tr(.cancel)) {
                    Haptics.shared.play(.tap)
                    store.cancelPlaylistReorder(browseId)
                }
                .font(CollectionsType.titleSmall)
                .foregroundStyle(
                    session.isSaving ? palette.onBackgroundVariantColor.opacity(0.45) : palette.onBackgroundColor
                )
                .disabled(session.isSaving)
                .accessibilityIdentifier("detail.reorderCancel")

                Spacer(minLength: 8)

                VStack(spacing: 1) {
                    Text(tr(.editOrder))
                        .font(CollectionsType.title)
                        .foregroundStyle(palette.onBackgroundColor)
                        .lineLimit(1)
                    Text(session.isSaving ? tr(.saving) : reorderSubtitle(session: session))
                        .font(CollectionsType.labelSmall)
                        .foregroundStyle(palette.onBackgroundVariantColor)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Button {
                    Haptics.shared.play(.select)
                    Task { await store.savePlaylistReorder(browseId) }
                } label: {
                    if session.isSaving {
                        ProgressView()
                            .tint(palette.accentColor)
                    } else {
                        Text(tr(.save))
                            .font(CollectionsType.titleSmall)
                            .foregroundStyle(
                                canSave ? palette.accentColor : palette.onBackgroundVariantColor.opacity(0.45)
                            )
                    }
                }
                .disabled(!canSave)
                .accessibilityLabel(tr(.save))
                .accessibilityIdentifier("detail.reorderSave")
            }
            .padding(.horizontal, CollectionsMetrics.gutter)
            .padding(.vertical, 12)

            if let bannerText {
                HStack(spacing: 8) {
                    Image(systemName: AppSymbol.error)
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                    Text(bannerText)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(palette.onBackgroundColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, CollectionsMetrics.gutter)
                .padding(.bottom, 8)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(bannerText)
                .accessibilityIdentifier("detail.reorderError")
            }

            List {
                ForEach(session.draftSongs, id: \.playlistReorderRowID) { song in
                    reorderRow(song: song, fallbackArtwork: page.thumbnailUrl, palette: palette)
                        .moveDisabled(session.isSaving)
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(palette.dividerColor)
                        .listRowInsets(
                            EdgeInsets(
                                top: 6, leading: CollectionsMetrics.gutter, bottom: 6,
                                trailing: CollectionsMetrics.gutter))
                }
                .onMove { offsets, destination in
                    Haptics.shared.play(.select)
                    store.movePlaylistReorderRow(browseId, from: offsets, to: destination)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contentMargins(
                .bottom, detailBottomInset(bottomInset: bottomInset, isPlaying: player.currentSong != nil),
                for: .scrollContent
            )
            .environment(\.editMode, .constant(.active))
            .accessibilityIdentifier("detail.reorderList")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.reorderView")
    }

    private func reorderSubtitle(session: PlaylistReorderSession) -> String {
        let desired = session.draftSongs.compactMap { $0.setVideoId?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard desired.count == session.snapshot.setVideoIds.count else { return tr(.playlistOrderNoChanges) }
        let count = PlaylistMoves.moveCount(original: session.snapshot.setVideoIds, desired: desired)
        return count > 0 ? tr(.playlistOrderMovesCount(count)) : tr(.playlistOrderNoChanges)
    }

    private func reorderRow(song: Song, fallbackArtwork: String?, palette: ArtworkPalette) -> some View {
        HStack(spacing: 12) {
            ArtworkImage(
                song: song.withFallbackArtwork(fallbackArtwork), pixels: ArtworkSize.row,
                cornerRadius: AppTheme.artCorner
            )
            .artworkFrame(48, cornerRadius: AppTheme.artCorner)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: CollectionsType.title, color: palette.onBackgroundColor)
                Text(song.artist)
                    .font(CollectionsType.bodySmall)
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let duration = song.durationText, !duration.isEmpty {
                Text(duration)
                    .font(CollectionsType.label.weight(.medium).monospacedDigit())
                    .foregroundStyle(palette.onBackgroundVariantColor)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(DetailText.songRowLabel(song))
        .accessibilityHint(tr(.dragToReorder))
        .accessibilityIdentifier("detail.reorderRow")
    }
}

/// Whether an album or playlist page has scrolled its header under the bar.
@MainActor
@Observable
final class DetailBarState {
    var scrolled = false
}

/// The bar's title and background, which come in once the header's own title has gone under it
/// (MainActivity's `detailScrolled`). A modifier of its own so the flag is read here alone: the
/// page's body, and the track list it builds, stay put as the flag flips.
struct DetailBar: ViewModifier {
    let state: DetailBarState
    let title: String

    func body(content: Content) -> some View {
        content
            .navigationTitle(state.scrolled ? title : "")
            .toolbarBackground(state.scrolled ? .visible : .hidden, for: .navigationBar)
    }
}

/// The filter box under the header while the search circle is lit (DetailScreen.kt's
/// DetailSearchField): live rather than submit-on-enter, since the list is already in memory. Its
/// ✕ clears the text, or closes the search when there is nothing to clear.
struct DetailSearchField: View {
    @Binding var query: String
    var focused: FocusState<Bool>.Binding
    let palette: ArtworkPalette
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: AppSymbol.search)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.onBackgroundVariantColor)
            TextField(tr(.searchThisList), text: $query)
                .font(CollectionsType.body)
                .foregroundStyle(palette.onBackgroundColor)
                .tint(palette.accentColor)
                .focused(focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("detail.searchField")
            Button {
                if query.isEmpty { onClose() } else { query = "" }
            } label: {
                Image(systemName: AppSymbol.close)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(query.isEmpty ? tr(.closeSearch) : tr(.clearSearch))
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .modifier(
            ControlSurface(
                shape: RoundedRectangle(cornerRadius: 16, style: .continuous),
                legacy: .ultraThinMaterial,
                interactive: true,
                border: Color.white.opacity(0.10)
            )
        )
        .padding(.horizontal, CollectionsMetrics.headerGutter)
        .padding(.bottom, 10)
    }
}

extension Song {
    /// A playlist row with no cover of its own borrows the page's.
    func withFallbackArtwork(_ fallback: String?) -> Song {
        guard thumbnailUrl == nil, let fallback else { return self }
        var copy = self
        copy.thumbnailUrl = fallback
        return copy
    }

    /// Stable canonical identifier for reorder mode so duplicate `videoId` entries stay distinct.
    fileprivate var playlistReorderRowID: String {
        setVideoId ?? videoId
    }
}
