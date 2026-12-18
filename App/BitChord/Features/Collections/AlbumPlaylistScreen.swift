import BitChordCore
import Canvas
import InnerTube
import PlaybackQueue
import SwiftUI
import Theming

/// An album or playlist page (ports ui/screens/DetailScreen.kt's release half, placed the way
/// MainActivity.kt places it).
///
/// The page paints itself in the artwork's colours: the wash behind everything, the sleeve across
/// the top running up under the bar, and glass across the join so the two read as one surface.
/// Under the sleeve: the title, the credit (tap → the artist), the metadata line and the circles —
/// save to library (signed in, where YouTube offers it), Shuffle, Play, search this list, More (the
/// release's actions sheet). Then the About block (albums), the track list — filtered live by the
/// search field, reordered by the bar's sort button, album rows numbered by the sleeve — and a
/// playlist's Suggested songs with their add buttons.
struct AlbumPlaylistScreen: View {
    let browseId: String
    let seed: BrowseItem?

    @Environment(AppModel.self) var model
    @Environment(PlayerController.self) var player
    @Environment(AppSettings.self) var settings
    @State private var opened = false
    @State var searching = false
    @State var query = ""
    /// Whether the header has gone under the bar, read only by ``DetailBar``: it flips mid-scroll,
    /// and read here it would rebuild the whole track list each time it did.
    @State var bar = DetailBarState()
    @State private var trackList = ViewMemo<DetailTrackList.Input, DetailTrackList>()
    /// The album's looping clip over the sleeve, when its label published one.
    @State var canvas: CanvasArtwork?
    @FocusState var searchFocused: Bool

}

extension AlbumPlaylistScreen {

    var store: CollectionsStore { model.collectionsStore }

    var page: DetailPage {
        store.page(browseId)
            ?? DetailPage(
                browseId: browseId, title: seed?.title ?? "", subtitle: seed?.subtitle ?? "",
                thumbnailUrl: seed?.thumbnailUrl, songs: .loading, type: type
            )
    }

    var type: BrowseType { BrowseType.of(browseId: browseId, fallback: seed?.type ?? .playlist) }

    @ViewBuilder
    var body: some View {
        let page = page
        let reorderSession = store.reorderSession(for: browseId)
        let isReordering = reorderSession != nil
        ArtworkPaletteReader(artwork: page.thumbnailUrl) { palette in
            GeometryReader { proxy in
                if let reorderSession {
                    reorderContent(
                        session: reorderSession,
                        page: page,
                        palette: palette,
                        bottomInset: proxy.safeAreaInsets.bottom)
                } else {
                    content(
                        page: page, palette: palette, size: proxy.size, topInset: proxy.safeAreaInsets.top,
                        bottomInset: proxy.safeAreaInsets.bottom)
                }
            }
            // Named outside the scroll view: named on it, the space scrolls with the content and the
            // header's reading never moves.
            .coordinateSpace(name: "detail")
            .background(ArtworkWash(palette: palette))
            .environment(\.colorScheme, palette.background.luminance < 0.5 ? .dark : .light)
        }
        .modifier(DetailBar(state: bar, title: page.title))
        .navigationBarBackButtonHidden(isReordering)
        .toolbar(isReordering ? .hidden : .visible, for: .navigationBar)
        .onChange(of: isReordering) { _, active in
            if active { closeSearch() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !opened else { return }
            opened = true
            await store.openPage(browseId, seed: seed, type: type)
        }
        .task(
            id: CanvasQuery(
                type: page.type, title: page.title, credit: credit(of: page),
                enabled: canvasAllowed && settings.showDetailArtwork,
                spotifyFirst: settings.prioritizeSpotifyCanvas, spotifyDisabled: settings.disableSpotifyCanvas)
        ) {
            await loadCanvas(page: page)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.detail")
    }

    // MARK: - Content

    @ViewBuilder
    func content(
        page: DetailPage, palette: ArtworkPalette, size: CGSize, topInset: CGFloat, bottomInset: CGFloat
    ) -> some View {
        let artHeight = detailArtHeight(size: size, isArtist: false)
        let tracks = trackList.value(
            for: DetailTrackList.Input(
                songs: page.songs.value ?? [], suggested: page.suggestedSongs,
                sort: settings.detailSongSort(for: browseId), query: query),
            DetailTrackList.init)
        let suggested = tracks.suggested
        // Every row qualifies on a page that is itself a reading of this device, where the badge
        // would say nothing. Imported local catalogue playlists hold YouTube catalogue tracks rather
        // than offline files, so they keep the badge check.
        let downloadedTint: Color? =
            (LocalBrowseID.isLocal(browseId) && !LocalBrowseID.isCataloguePlaylist(browseId))
            ? nil : palette.accentColor

        ScrollViewReader { reader in
            ScrollView {
                // The header sits outside the lazy stack: it reports how far the page has scrolled,
                // and a lazy stack drops it once it is out of sight — which put the bar's title
                // back to hidden just as the header's own title had gone under it.
                VStack(spacing: 0) {
                    header(
                        page: page, palette: palette, artHeight: artHeight, topInset: topInset, songs: tracks.sorted,
                        playtime: tracks.playtime
                    )
                    .id("header")
                    LazyVStack(spacing: 0) {
                        if searching {
                            DetailSearchField(
                                query: $query, focused: $searchFocused, palette: palette, onClose: closeSearch
                            )
                            .id("search")
                        }
                        if page.type == .album, let description = page.description, !description.isEmpty {
                            AboutSection(title: tr(.aboutAlbum), text: description, palette: palette)
                                .padding(.bottom, 12)
                        }
                        trackRows(
                            page: page, palette: palette, queue: tracks.rows, numbers: tracks.numbers,
                            downloadedTint: downloadedTint)
                        if !suggested.isEmpty {
                            DetailSectionHeading(title: tr(.suggested), palette: palette)
                            ForEach(Array(suggested.enumerated()), id: \.element.videoId) { index, song in
                                SuggestedSongRow(song: song, palette: palette) {
                                    player.play(suggested, startAt: index, source: source(page))
                                } onMore: {
                                    openSongMenu(song, page: page)
                                } onAdd: {
                                    Task { await store.addSuggestedSong(browseId, song: song) }
                                }
                                .prefetchingCovers(after: index, in: suggested) { [$0.thumbnailUrl] }
                                if index < suggested.count - 1 { RowDivider(color: palette.dividerColor) }
                            }
                        }
                    }
                }
                .padding(.bottom, detailBottomInset(bottomInset: bottomInset, isPlaying: player.currentSong != nil))
            }
            .adaptiveScrollEdgeEffect(.top)
            .ignoresSafeArea(edges: .top)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: searching) { _, isSearching in
                // Opening the search carries the page up to it, so the field lands under the bar
                // with the tracks beneath it.
                guard isSearching else { return }
                searchFocused = true
                // The list runs up under the bar, so "top" would park the field beneath it: the
                // anchor is set just clear of the bar instead (Android scrolls to the item less the
                // top bar's padding).
                let viewport = size.height + topInset
                let anchor = UnitPoint(x: 0.5, y: viewport > 0 ? min(0.5, (topInset + 8) / viewport) : 0)
                withAnimation(.smooth(duration: 0.3)) { reader.scrollTo("search", anchor: anchor) }
            }
        }
    }

    func header(
        page: DetailPage, palette: ArtworkPalette, artHeight: CGFloat, topInset: CGFloat, songs: [Song],
        playtime: String?
    ) -> some View {
        let lines = DetailText.headerLines(
            subtitle: page.subtitle, type: page.type, trackCount: songs.count,
            playtime: playtime)
        // A browse card's subtitle sometimes omits the artist; the tracks know who it is.
        let credit = lines.credit.isEmpty ? (songs.first?.artist ?? "") : lines.credit
        let artist = songs.first
        let titleBlock = VStack(spacing: 0) {
            Text(page.title)
                .font(CollectionsType.headline)
                .foregroundStyle(palette.onBackgroundColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("detail.title")
            if !credit.isEmpty {
                creditLine(credit, artist: artist, palette: palette)
                    .padding(.top, 2)
            }
            if !lines.meta.isEmpty {
                Text(lines.meta)
                    .font(CollectionsType.labelSmall)
                    .tracking(0.7)
                    .foregroundStyle(palette.onBackgroundVariantColor)
                    .lineLimit(1)
                    .padding(.top, 5)
            }
            if !songs.isEmpty {
                actionRow(page: page, songs: songs)
                    .padding(.top, 14)
            }
        }
        .padding(.horizontal, CollectionsMetrics.headerGutter)
        .padding(.bottom, 14)

        return Group {
            if settings.showDetailArtwork {
                ZStack(alignment: .bottom) {
                    DetailArtworkHeaderBackground(
                        artwork: page.thumbnailUrl, palette: palette, artHeight: artHeight,
                        reduceBlur: settings.reduceDynamicBlur, canvas: canvas)
                    titleBlock
                }
            } else {
                titleBlock
                    .frame(maxWidth: .infinity)
                    .padding(.top, topInset + 16)
            }
        }
        // Where the header sits against the page: past the foot of the artwork, its title is under
        // the bar and the bar takes it (MainActivity's `detailScrolled`). Read as geometry rather
        // than through a preference, which a scroll view does not re-send as it scrolls.
        .onGeometryChange(
            for: CGFloat.self, of: { $0.frame(in: .named("detail")).minY },
            action: { minY in
                let threshold = settings.showDetailArtwork ? (artHeight - 40) : (topInset + 44)
                guard threshold > 0 else { return }
                let now = -minY > threshold
                if now != bar.scrolled { withAnimation(.smooth(duration: 0.2)) { bar.scrolled = now } }
            })
    }

    @ViewBuilder
    private func creditLine(_ credit: String, artist: Song?, palette: ArtworkPalette) -> some View {
        let text = Text(credit)
            .font(CollectionsType.title)
            .foregroundStyle(palette.accentColor)
            .lineLimit(1)
        if let artist, let id = artist.artistId, !id.isEmpty {
            Button {
                model.router.open(
                    .artist(
                        browseId: id,
                        seed: BrowseItem(
                            browseId: id, title: artist.artist, subtitle: tr(.artist),
                            thumbnailUrl: nil, type: .artist)))
            } label: {
                text
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail.credit")
        } else {
            text
        }
    }

    /// Every release action is a circle; five of them come down a size so the row stays inside the
    /// header's gutter.
    private func actionRow(page: DetailPage, songs: [Song]) -> some View {
        let library = store.service.isSignedIn ? page.library : nil
        let circles = (library == nil ? 0 : 1) + 3
        let full = circles >= 4
        let size: CGFloat = full ? 46 : 50
        return HStack(spacing: full ? 8 : 10) {
            if let library {
                // A tick, not a filled plus: the pair reads "not yet / done", which is the state.
                CircleIconButton(
                    symbol: library.saved ? AppSymbol.check : AppSymbol.plus,
                    label: library.saved ? tr(.removeFromLibrary) : tr(.addToLibrary),
                    size: size, haptic: library.saved ? .toggleOff : .toggleOn, identifier: "detail.library"
                ) {
                    Task { await store.toggleLibrary(browseId) }
                }
            }
            CircleIconButton(
                symbol: AppSymbol.shuffle, label: tr(.shuffle), size: size, haptic: .resume,
                identifier: "detail.shuffle"
            ) {
                player.shufflePlay(songs, source: source(page), continuation: continuation(for: page))
            }
            PlayPill(iconOnly: true, size: size) {
                player.play(songs, startAt: 0, source: source(page), continuation: continuation(for: page))
            }
            CircleIconButton(
                symbol: searching ? AppSymbol.close : AppSymbol.search,
                label: searching ? tr(.closeSearch) : tr(.searchThisList), size: size, identifier: "detail.search"
            ) {
                if searching { closeSearch() } else { searching = true }
            }
            CircleIconButton(symbol: AppSymbol.more, label: tr(.more), size: size, identifier: "detail.more") {
                openPageMenu(page: page, songs: songs)
            }
        }
        .modifier(GlassControlGroup())
        .frame(maxWidth: .infinity)
    }
}
