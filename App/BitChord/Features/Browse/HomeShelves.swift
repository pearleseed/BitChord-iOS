import BitChordCore
import SwiftUI

// Ports the shelf composables of ui/screens/HomeScreen.kt: SectionHeader, RecentShelf (with its
// list / grid toggle), HeroShelf + HeroCard, Shelf + ShelfCard. Explore's mood pages reuse
// HomeShelfRow and BrowseSectionHeader, as Android reuses Shelf and SectionHeader.

/// `SectionHeader`: a shelf's heading and strapline, both in the app's language where known.
struct BrowseSectionHeader: View {
    let title: String
    var subtitle: String = ""
    /// Optional layout toggle or playback action.
    var trailing: AnyView?
    var artwork: String?

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if let artwork {
                CroppedArtwork(raw: artwork, pixels: ArtworkSize.row, width: 44).clipShape(Circle())
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(ShelfLocalization.title(title))
                    .font(BrowseFont.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                let strapline = ShelfLocalization.subtitle(subtitle)
                if !strapline.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text(strapline)
                        .font(BrowseFont.title)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let trailing { trailing }
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 10)
    }
}

/// `Shelf`: a heading over a sideways row of square cards.
struct HomeShelfRow: View {
    let shelf: HomeShelf
    let onOpen: (ShelfItem) -> Void
    /// Nil where a card has nothing behind it to act on (Explore's mood pages).
    var onMenu: ((ShelfItem) -> Void)?
    var compact = false
    @Environment(\.navigationZoomNamespace) private var zoomNamespace

    var body: some View {
        let cardWidth: CGFloat = compact ? 126 : BrowseMetrics.shelfCardWidth
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(title: shelf.title, subtitle: shelf.subtitle)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: BrowseMetrics.cardSpacing) {
                    ForEach(Array(shelf.items.enumerated()), id: \.offset) { index, item in
                        HomeShelfCard(item: item, width: cardWidth)
                            .cardZoomSource(for: item, in: zoomNamespace)
                            .cardGestures(item: item, onOpen: onOpen, onMenu: onMenu)
                            .prefetchingCovers(after: index, in: shelf.items, ahead: 6, pixels: ArtworkSize.card) {
                                [$0.thumbnailUrl]
                            }
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
            .scrollClipDisabled()
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
    }
}

extension View {
    /// When this shelf appears, starts loading the first cards of the two shelves below it, so a
    /// shelf scrolled up into view has its covers (a sideways row's cards warm each other).
    func prefetchingShelfCovers(after index: Int, in shelves: [HomeShelf]) -> some View {
        prefetchingCovers(after: index, in: shelves, ahead: 2, pixels: ArtworkSize.card) {
            $0.items.prefix(6).map(\.thumbnailUrl)
        }
    }
}

/// `ShelfCard`: square artwork, one-line title, one-line subtitle.
struct HomeShelfCard: View {
    let item: ShelfItem
    var width: CGFloat = BrowseMetrics.shelfCardWidth

    var body: some View {
        let isVideo = HomeVisibility.isVideoItem(item)
        VStack(alignment: .leading, spacing: 0) {
            CroppedArtwork(
                raw: item.thumbnailUrl, pixels: ArtworkSize.card, width: width,
                isVideo: isVideo, cornerRadius: 12)
            Text(item.title)
                .font(BrowseFont.title)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.top, 10)
            Text(ShelfLocalization.cardSubtitle(item.subtitle))
                .font(BrowseFont.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("shelfCard")
    }
}

private struct HeroCardsRow: View {
    let items: [ShelfItem]
    let width: CGFloat
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?
    @Environment(\.navigationZoomNamespace) private var zoomNamespace

    var body: some View {
        let cardWidth = BrowseMetrics.heroCardWidth(width)
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: BrowseMetrics.cardSpacing) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HeroCard(item: item, width: cardWidth)
                        .cardZoomSource(for: item, in: zoomNamespace)
                        .cardGestures(item: item, onOpen: onOpen, onMenu: onMenu)
                        .prefetchingCovers(after: index, in: items, ahead: 2, pixels: ArtworkSize.header) {
                            [$0.thumbnailUrl]
                        }
                }
            }
            .padding(.horizontal, BrowseMetrics.gutter)
        }
        .scrollClipDisabled()
    }
}

/// `HeroCard`: artwork with the caption laid over a dark scrim, as on Apple Music's Listen Now.
struct HeroCard: View {
    let item: ShelfItem
    let width: CGFloat
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let stroke = AppTheme.borderStroke(Color.primary.opacity(0.08), contrast: colorSchemeContrast)
        // The artwork is square and the card isn't: it fills the card's own frame and is cropped
        // to it, rather than sizing the card.
        Color.clear
            .frame(width: width, height: width / BrowseMetrics.heroCardRatio)
            .overlay { ArtworkImage(item.thumbnailUrl, pixels: ArtworkSize.header, cornerRadius: 0) }
            .overlay(alignment: .bottomLeading) { caption }
            .clipShape(shape)
            .overlay(shape.strokeBorder(stroke.color, lineWidth: stroke.width))
            .contentShape(shape)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("heroCard")
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(BrowseFont.titleLarge)
                .foregroundStyle(.white)
                .lineLimit(1)
            if !item.subtitle.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(ShelfLocalization.cardSubtitle(item.subtitle))
                    .font(BrowseFont.body)
                    .foregroundStyle(.white.opacity(AppTheme.foregroundOpacity(0.72, contrast: colorSchemeContrast)))
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 34)
        .padding(.bottom, 14)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom))
    }
}

/// `RecentShelf`: the listener's history, as four-track columns scrolling sideways (the artist
/// page's Top songs treatment) or as big cards; the heading's button flips between the two and
/// the choice is remembered.
struct RecentShelf: View {
    let shelf: HomeShelf
    let width: CGFloat
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    @Environment(AppSettings.self) private var settings
    var headerArtwork: String?
    var playGroup: (() -> Void)?
    private static let tracksPerColumn = 4

    var body: some View {
        let isList = playGroup != nil || settings.homeRecentsViewType == .list
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(
                title: shelf.title, subtitle: shelf.subtitle, trailing: AnyView(headerAction(isList: isList)),
                artwork: headerArtwork)
            if isList {
                let columnWidth = BrowseMetrics.trackColumnWidth(width)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
                            VStack(spacing: 0) {
                                ForEach(Array(column.enumerated()), id: \.offset) { _, item in
                                    RecentTrackRow(item: item, onOpen: onOpen, onMenu: onMenu)
                                }
                            }
                            .frame(width: columnWidth, alignment: .top)
                        }
                    }
                    .padding(.horizontal, BrowseMetrics.gutter)
                }
                // A free-scrolling row, as HomeScreen.kt's plain LazyRow (no snapping).
                .scrollClipDisabled()
            } else {
                HeroCardsRow(items: shelf.items, width: width, onOpen: onOpen, onMenu: onMenu)
            }
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
    }

    private var columns: [[ShelfItem]] {
        stride(from: 0, to: shelf.items.count, by: Self.tracksPerColumn).map {
            Array(shelf.items[$0..<min($0 + Self.tracksPerColumn, shelf.items.count)])
        }
    }

    @ViewBuilder
    private func headerAction(isList: Bool) -> some View {
        if let playGroup {
            Button(tr(.play), systemImage: AppSymbol.play, action: playGroup)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(AppTheme.prominentAction)
                .accessibilityLabel("\(tr(.play)) \(ShelfLocalization.title(shelf.title))")
        } else {
            toggle(isList: isList)
        }
    }

    private func toggle(isList: Bool) -> some View {
        Button {
            Haptics.shared.play(.select)
            settings.homeRecentsViewType = isList ? .grid : .list
        } label: {
            Image(systemName: isList ? AppSymbol.gridView : AppSymbol.listView)
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isList ? tr(.switchToGridView) : tr(.switchToListView))
        .accessibilityIdentifier("home.recentsLayout")
    }
}

/// `RecentTrackRow`: a compact track row with a More button (the long-press menu).
struct RecentTrackRow: View {
    @Environment(\.downloadsReady) private var downloadsReady
    let item: ShelfItem
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    var body: some View {
        let isVideo = HomeVisibility.isVideoItem(item)
        HStack(spacing: 12) {
            CroppedArtwork(
                raw: item.thumbnailUrl, pixels: ArtworkSize.row, width: 48, isVideo: isVideo, cornerRadius: 7)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if downloadsReady, let song = item.shelfSong {
                SongDownloadButton(song: song)
            }
            if let onMenu {
                Button {
                    onMenu(item)
                } label: {
                    Image(systemName: AppSymbol.more)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr(.more))
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { onOpen(item) }
        .onLongPressGesture(minimumDuration: 0.4) { onMenu?(item) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen(item) }
        .accessibilityActions {
            if let onMenu, item.hasCardMenu {
                Button(tr(.more)) { onMenu(item) }
            }
        }
        .accessibilityIdentifier("recentTrack")
    }
}

extension View {
    @ViewBuilder
    func cardZoomSource(for item: ShelfItem, in namespace: Namespace.ID?) -> some View {
        if item.shelfSong == nil, let page = item.shelfBrowseItem {
            adaptiveMatchedTransitionSource(id: AppRoute.item(page).page, in: namespace)
        } else {
            self
        }
    }

    /// Tap opens a card; holding it (Android's `combinedClickable` long click) opens its menu.
    func cardGestures(
        item: ShelfItem, onOpen: @escaping (ShelfItem) -> Void, onMenu: ((ShelfItem) -> Void)?
    ) -> some View {
        self
            .contentShape(Rectangle())
            .onTapGesture { onOpen(item) }
            .onLongPressGesture(minimumDuration: 0.4) { onMenu?(item) }
            .accessibilityAction { onOpen(item) }
            .accessibilityActions {
                // Only where holding the card opens something: not on a mood page's cards, and
                // not on an artist (MainActivity's onBrowseLongPress skips artists).
                if let onMenu, item.hasCardMenu {
                    Button(tr(.more)) { onMenu(item) }
                }
            }
    }
}

extension ShelfItem {
    /// Whether holding the card opens a menu: a track's, or an album's / playlist's (never an
    /// artist's), as BrowseNavigator.openCardMenu decides.
    var hasCardMenu: Bool {
        if shelfSong != nil { return true }
        guard let page = shelfBrowseItem else { return false }
        return page.type != .artist
    }
}

struct HomeQuickAccessRow: View {
    let onOpenMixes: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var moods: [MoodGenre] = []

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button(tr(.mixes), systemImage: "square.stack.3d.up", action: onOpenMixes)
                    .tint(AppTheme.prominentAction)
                    .accessibilityIdentifier("home.mixes")
                if settings.homeShowMoods {
                    ForEach(moods) { mood in
                        Button(mood.title) { model.router.open(.moodGenre(mood)) }
                            .tint(.primary)
                    }
                }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .padding(.horizontal, BrowseMetrics.gutter)
            .padding(.vertical, 8)
        }
        .task(id: settings.homeShowMoods) {
            guard settings.homeShowMoods else { return }
            let sections = try? await model.repository.moodAndGenres()
            guard !Task.isCancelled else { return }
            moods = Array((sections?.first?.items ?? []).prefix(12))
        }
    }
}
