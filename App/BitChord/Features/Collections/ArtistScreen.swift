import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI
import Theming

/// An artist page (ports ui/screens/DetailScreen.kt's artist half, placed the way MainActivity.kt
/// places it).
///
/// The photo across the top with the name under it; the subscriber and monthly-listener chips;
/// Subscribe (signed in, where the header offers it), the labelled Play pill and Shuffle; "About the
/// artist"; Top songs — up to twenty, paged sideways four to a column; then each release shelf
/// (Albums, Singles & EPs…) capped at five cards with "Show all" opening the whole shelf as a grid.
struct ArtistScreen: View {
    let browseId: String
    let seed: BrowseItem?
    var headerLoader: ArtistHeaderLoader?

    @Environment(AppModel.self) private var model
    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.navigationZoomNamespace) private var zoomNamespace
    @State private var ownedHeaderLoader = ArtistHeaderLoader()
    @State private var openedBrowseId: String?
    @State private var scrolled = false
    @State private var activeShelf: HomeShelf?

    private var store: CollectionsStore { model.collectionsStore }
    private var activeHeaderLoader: ArtistHeaderLoader { headerLoader ?? ownedHeaderLoader }

    private var page: DetailPage {
        store.page(browseId)
            ?? DetailPage(
                browseId: browseId, title: seed?.title ?? "", subtitle: seed?.subtitle ?? "",
                thumbnailUrl: seed?.thumbnailUrl, songs: .loading, type: .artist
            )
    }

    var body: some View {
        let page = page
        let hasError = page.songs.errorMessage != nil
        let headerPhoto =
            hasError
            ? page.thumbnailUrl
            : ArtistHeaderChoice.photo(
                primary: page.thumbnailUrl,
                catalogueFallback: activeHeaderLoader.cataloguePhotoURL
            )
        let headerQuery = ArtistHeaderQuery(
            browseId: browseId,
            title: page.title,
            thumbnailUrl: page.thumbnailUrl,
            songsReady: page.songs.value != nil,
            hasError: hasError,
            showDetailArtwork: settings.showDetailArtwork,
            signatureEnabled: settings.artistSignatureEnabled,
            signatureAPIURL: settings.artistSignatureApiUrl
        )
        ArtworkPaletteReader(artwork: headerPhoto) { palette in
            GeometryReader { proxy in
                content(
                    page: page, palette: palette, headerPhoto: headerPhoto, size: proxy.size,
                    topInset: proxy.safeAreaInsets.top)
            }
            // Outside the scroll view, so the header's reading moves as the page scrolls.
            .coordinateSpace(name: "artist")
            .background(ArtworkWash(palette: palette))
            .environment(\.colorScheme, palette.background.luminance < 0.5 ? .dark : .light)
            .navigationDestination(item: $activeShelf) { shelf in
                ArtistShelfGridPage(shelf: shelf, palette: palette, onOpen: open, onLongPress: longPress)
                    .navigationTitle(shelf.title)
            }
        }
        .navigationTitle(scrolled ? page.title : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(scrolled ? .visible : .hidden, for: .navigationBar)
        .task(id: browseId) {
            if openedBrowseId != browseId {
                scrolled = false
                activeHeaderLoader.reset()
                await store.openPage(browseId, seed: seed, type: .artist)
                if !Task.isCancelled {
                    openedBrowseId = browseId
                }
            }
        }
        .task(id: headerQuery) {
            guard headerQuery.showDetailArtwork, headerQuery.songsReady, !headerQuery.hasError else {
                activeHeaderLoader.reset()
                return
            }
            await activeHeaderLoader.load(
                browseId: browseId,
                artistName: page.title,
                existingPhotoURL: page.thumbnailUrl,
                signatureOptedIn: settings.artistSignatureEnabled,
                signatureAPIURL: settings.artistSignatureApiUrl
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.artist")
    }

    @ViewBuilder
    private func content(
        page: DetailPage, palette: ArtworkPalette, headerPhoto: String?, size: CGSize, topInset: CGFloat
    ) -> some View {
        let artHeight = detailArtHeight(size: size, isArtist: true)
        let songs = page.songs.value ?? []
        ScrollView {
            // The header outside the lazy stack, so its scroll reading survives it going out of
            // sight (see AlbumPlaylistScreen).
            VStack(spacing: 0) {
                header(page: page, palette: palette, headerPhoto: headerPhoto, artHeight: artHeight, topInset: topInset)
                LazyVStack(spacing: 0) {
                    if page.subscriberCountText != nil || page.monthlyListenerCount != nil {
                        statsRow(page: page, palette: palette)
                    }
                    if !songs.isEmpty {
                        actionRow(page: page, palette: palette, songs: songs)
                            // Halved when About follows directly; its own top inset makes up the rest.
                            .padding(.bottom, (page.description ?? "").isEmpty ? 22 : 11)
                    }
                    if let description = page.description, !description.isEmpty {
                        AboutSection(title: tr(.aboutArtist), text: description, palette: palette)
                    }
                    switch page.songs {
                    case .loading:
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(0..<4, id: \.self) { _ in SongRowSkeleton() }
                            ShelfSkeleton()
                        }
                    case .error(let message):
                        MessageState(message: message, textColor: palette.onBackgroundVariantColor)
                    case .success(let all):
                        topSongs(CollectionsLimits.topSongs(of: all), page: page, palette: palette, width: size.width)
                    }
                    ForEach(Array(page.sections.enumerated()), id: \.offset) { _, shelf in
                        releaseShelf(shelf, palette: palette)
                            .padding(.top, 22)
                    }
                }
            }
        }
        .collectionsListBottomInset()
        .adaptiveScrollEdgeEffect(.top)
        .ignoresSafeArea(edges: .top)
    }

    private func header(
        page: DetailPage, palette: ArtworkPalette, headerPhoto: String?, artHeight: CGFloat, topInset: CGFloat
    ) -> some View {
        let resolvedArtwork =
            (settings.showDetailArtwork && !dynamicTypeSize.isAccessibilitySize && page.songs.errorMessage == nil)
            ? ArtistHeaderChoice.artwork(
                logo: activeHeaderLoader.logoURL,
                signature: activeHeaderLoader.signatureURL,
                optedIn: settings.artistSignatureEnabled
            )
            : nil
        return Group {
            if settings.showDetailArtwork {
                ZStack(alignment: .bottom) {
                    DetailArtworkHeaderBackground(
                        artwork: headerPhoto, palette: palette, artHeight: artHeight,
                        reduceBlur: settings.reduceDynamicBlur)
                    ArtistHeaderTitleView(
                        title: page.title,
                        artworkURLString: resolvedArtwork,
                        textColor: palette.onBackgroundColor
                    )
                }
            } else {
                ArtistHeaderTitleView(
                    title: page.title,
                    artworkURLString: nil,
                    textColor: palette.onBackgroundColor
                )
                .frame(maxWidth: .infinity)
                .padding(.top, topInset + 16)
            }
        }
        // Where the header sits against the page: past the foot of the artwork, its title is under
        // the bar and the bar takes it (MainActivity's `detailScrolled`). Read as geometry rather
        // than through a preference, which a scroll view does not re-send as it scrolls.
        .onGeometryChange(
            for: CGFloat.self, of: { $0.frame(in: .named("artist")).minY },
            action: { minY in
                let threshold = settings.showDetailArtwork ? (artHeight - 40) : (topInset + 44)
                guard threshold > 0 else { return }
                let now = -minY > threshold
                if now != scrolled { withAnimation(.smooth(duration: 0.2)) { scrolled = now } }
            })
    }

    private func statsRow(page: DetailPage, palette: ArtworkPalette) -> some View {
        HStack(spacing: 8) {
            if let subscribers = page.subscriberCountText {
                StatChip(
                    symbol: "person.fill", text: tr(.subscribers(DetailText.leadingNumber(subscribers))),
                    palette: palette)
            }
            if let listeners = page.monthlyListenerCount {
                StatChip(
                    symbol: "waveform", text: tr(.monthlyListeners(DetailText.leadingNumber(listeners))),
                    palette: palette)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.bottom, 14)
    }

    private func actionRow(page: DetailPage, palette: ArtworkPalette, songs: [Song]) -> some View {
        let subscription = store.service.isSignedIn ? page.subscription : nil
        return HStack(spacing: 10) {
            // Subscribing sits where saving does on a release, with the same pair of icons.
            if let subscription {
                CircleIconButton(
                    symbol: subscription.subscribed ? AppSymbol.check : AppSymbol.plus,
                    label: subscription.subscribed ? tr(.unsubscribe) : tr(.subscribe),
                    haptic: subscription.subscribed ? .toggleOff : .toggleOn, identifier: "artist.subscribe"
                ) {
                    Task { await store.toggleSubscription(browseId) }
                }
            }
            PlayPill {
                player.play(songs, startAt: 0, source: source(page))
            }
            CircleIconButton(
                symbol: AppSymbol.shuffle, label: tr(.shuffle), haptic: .resume, identifier: "detail.shuffle"
            ) {
                player.shufflePlay(songs, source: source(page))
            }
        }
        .modifier(GlassControlGroup())
        .frame(maxWidth: .infinity)
        .padding(.horizontal, CollectionsMetrics.headerGutter)
    }

    /// Twenty songs at most, four to a column, paged sideways so the release shelves stay in reach.
    private func topSongs(_ top: [Song], page: DetailPage, palette: ArtworkPalette, width: CGFloat) -> some View {
        let columns = CollectionsLimits.columns(of: top)
        // Track columns leave the next one peeking in, the cue that the grid pages sideways.
        let columnWidth = max(min(width - CollectionsMetrics.gutter * 2 - 36, 420), 240)
        return VStack(alignment: .leading, spacing: 0) {
            DetailSectionHeading(title: tr(.topSongs), palette: palette)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                        VStack(spacing: 0) {
                            ForEach(column, id: \.videoId) { song in
                                CompactSongRow(song: song, palette: palette) {
                                    player.play(top, startAt: top.firstIndex(of: song) ?? 0, source: source(page))
                                } onMore: {
                                    model.router.present(.songActions(song))
                                }
                            }
                        }
                        .frame(width: columnWidth)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
            .scrollTargetBehavior(.viewAligned)
            .accessibilityIdentifier("artist.topSongs")
        }
    }

    private func releaseShelf(_ shelf: HomeShelf, palette: ArtworkPalette) -> some View {
        let (items, canShowAll) = CollectionsLimits.releaseRow(shelf.items)
        return VStack(alignment: .leading, spacing: 0) {
            DetailSectionHeading(
                title: shelf.title, palette: palette, onShowAll: canShowAll ? { activeShelf = shelf } : nil)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        let card = SectionCard(item: item, palette: palette)
                            .onTapGesture { open(item) }
                            .onLongPressGesture(minimumDuration: 0.4) { longPress(item) }
                        if let route = Self.route(for: item) {
                            card.adaptiveMatchedTransitionSource(id: route.page, in: zoomNamespace)
                        } else {
                            card
                        }
                    }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
            }
        }
    }

    private func source(_ page: DetailPage) -> QueueSource {
        QueueSource(title: page.title, type: .browse, id: browseId)
    }

    private func open(_ item: ShelfItem) {
        guard let route = Self.route(for: item) else { return }
        model.router.open(route)
    }

    /// Where a card on an artist page goes (MainActivity's `onSectionItemClick`): opened as an album
    /// unless its id says otherwise — `openDetail` runs the id through `browseTypeOf` first, so a
    /// "Fans might also like" artist or a "Featured on" playlist opens as what it is.
    static func route(for item: ShelfItem) -> AppRoute? {
        guard let id = item.browseId, !id.isEmpty else { return nil }
        let seed = BrowseItem(
            browseId: id, title: item.title, subtitle: item.subtitle, thumbnailUrl: item.thumbnailUrl,
            type: BrowseType.of(browseId: id, fallback: .album))
        return AppRoute.browse(id, seed: seed)
    }

    /// Holding a card: the release's menu, the same one every shelf opens; an artist card gets none.
    private func longPress(_ item: ShelfItem) {
        guard let browse = item.asBrowseItem(), browse.type != .artist else { return }
        Haptics.shared.play(.tap)
        model.router.present(.browseActions(browse))
    }
}

/// "1.2M subscribers" / "3.4M monthly listeners" (DetailScreen.kt's StatChip).
private struct StatChip: View {
    let symbol: String
    let text: String
    let palette: ArtworkPalette

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.caption.weight(.semibold))
            Text(text).font(CollectionsType.label).lineLimit(1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(palette.onBackgroundVariantColor)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .modifier(ControlSurface(shape: Capsule(), legacy: .ultraThinMaterial, interactive: false))
        .accessibilityElement(children: .combine)
    }
}

/// A release shelf's "Show all" (DetailScreen.kt's ArtistShelfGridPage): the whole shelf as a grid,
/// on the page's own background.
struct ArtistShelfGridPage: View {
    let shelf: HomeShelf
    let palette: ArtworkPalette
    let onOpen: (ShelfItem) -> Void
    let onLongPress: (ShelfItem) -> Void
    @Environment(\.navigationZoomNamespace) private var zoomNamespace

    var body: some View {
        GeometryReader { proxy in
            let available = proxy.size.width - CollectionsMetrics.gutter * 2
            let count = CollectionsMetrics.gridColumns(available: available)
            let columns = Array(
                repeating: GridItem(.flexible(), spacing: CollectionsMetrics.gridSpacing, alignment: .top), count: count
            )
            ScrollView {
                LazyVGrid(columns: columns, spacing: 20) {
                    ForEach(Array(shelf.items.enumerated()), id: \.offset) { _, item in
                        let card = SectionCard(item: item, palette: palette, width: nil)
                            .onTapGesture { onOpen(item) }
                            .onLongPressGesture(minimumDuration: 0.4) { onLongPress(item) }
                        if let route = ArtistScreen.route(for: item) {
                            card.adaptiveMatchedTransitionSource(id: route.page, in: zoomNamespace)
                        } else {
                            card
                        }
                    }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
                .padding(.vertical, 16)
            }
            .collectionsListBottomInset()
            .adaptiveScrollEdgeEffect(.top)
        }
        .background(palette.backgroundColor.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.artistShelf")
    }
}

private struct ArtistHeaderQuery: Equatable {
    let browseId: String
    let title: String
    let thumbnailUrl: String?
    let songsReady: Bool
    let hasError: Bool
    let showDetailArtwork: Bool
    let signatureEnabled: Bool
    let signatureAPIURL: String
}

/// Renders an optional catalogue logo or opt-in signature image over the header wash, always
/// falling back to the readable artist name while loading, on decode failure, or in accessibility
/// / offline modes.
private struct ArtistHeaderTitleView: View {
    let title: String
    let artworkURLString: String?
    let textColor: Color

    @State private var loadedImage: UIImage?
    @State private var loadedURL: URL?

    private var targetURL: URL? {
        artworkURLString.flatMap { ArtistHeaderChoice.validatedEndpointURL($0) }
    }

    var body: some View {
        Group {
            if let image = currentImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 280, maxHeight: 84)
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("detail.titleArtwork")
            } else {
                Text(title)
                    .font(CollectionsType.display)
                    .foregroundStyle(textColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("detail.title")
            }
        }
        .padding(.horizontal, CollectionsMetrics.headerGutter)
        .padding(.top, 14)
        // Half the top inset: the chips (or the actions) sit closer under the name than the
        // name sits under the photo.
        .padding(.bottom, 7)
        .task(id: targetURL) {
            guard let url = targetURL else {
                loadedImage = nil
                loadedURL = nil
                return
            }
            if loadedURL == url, loadedImage != nil { return }
            let fetched = await ArtworkImageCache.shared.image(for: url, pixels: ArtworkSize.header)
            guard !Task.isCancelled else { return }
            loadedImage = fetched
            loadedURL = fetched == nil ? nil : url
        }
    }

    private var currentImage: UIImage? {
        guard let url = targetURL else { return nil }
        if let loadedImage, loadedURL == url { return loadedImage }
        return ArtworkImageCache.shared.memoryImage(for: url, pixels: ArtworkSize.header)
    }
}
