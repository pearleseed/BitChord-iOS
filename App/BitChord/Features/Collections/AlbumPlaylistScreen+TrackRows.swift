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
        downloadedTint: Color?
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
                MessageState(message: L10n.nothingMatches(query), textColor: palette.onBackgroundVariantColor)
            }
            ForEach(queue.indices, id: \.self) { position in
                let song = queue[position]
                CollectionsSongRow(
                    song: numbered ? song : song.withFallbackArtwork(page.thumbnailUrl),
                    // The track's place on the release, not in what a filter or sort left.
                    trackNumber: numbered ? numbers[song.videoId] : nil,
                    subtitleColor: palette.onBackgroundVariantColor,
                    titleColor: palette.onBackgroundColor,
                    downloadedTint: downloadedTint,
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
        guard canvasAllowed, page.type == .album else {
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
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(palette.onBackgroundVariantColor)
            TextField(L10n.searchThisList, text: $query)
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
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(query.isEmpty ? L10n.closeSearch : L10n.clearSearch)
        }
        .padding(.horizontal, 12)
        .frame(height: 46)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(
                Color.white.opacity(0.10), lineWidth: 0.5)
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
}
