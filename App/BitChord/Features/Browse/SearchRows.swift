import BitChordCore
import SwiftUI

// The rows of ui/screens/SearchScreen.kt: SearchFilterTabs, SuggestionRow, TypeaheadSongRow,
// BrowseRow, RecentSearchEntityRow and TopResultCard. (Song hits use the shared SongRow.)

/// `SearchFilterTabs`: capsule glass pills scrolling sideways on iOS 26+, rounded pills earlier.
struct SearchFilterPills: View {
    let filter: SearchFilter
    let onChange: (SearchFilter) -> Void
    @Namespace private var filterNS
    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchFilter.allCases) { entry in
                    let selected = entry == filter
                    filterChip(entry, selected: selected)
                        .adaptiveGlassID(entry.rawValue, in: filterNS)
                        .adaptiveGlassTransition(.materialize)
                }
            }
            .modifier(GlassControlGroup(spacing: 8))
            .padding(.horizontal, BrowseMetrics.gutter)
            .padding(.vertical, 6)
        }
        .scrollClipDisabled()
    }

    @ViewBuilder
    private func filterChip(_ entry: SearchFilter, selected: Bool) -> some View {
        let opaque = reduceTransparency || settings?.reduceDynamicBlur == true
        let stroke = AppTheme.borderStroke(.clear, contrast: colorSchemeContrast)
        if #available(iOS 26.0, *), !opaque {
            Button {
                if !selected { Haptics.shared.play(.select) }
                onChange(entry)
            } label: {
                Text(BrowseStrings.filterLabel(entry))
                    .font(BrowseFont.label)
                    .lineLimit(1)
                    .foregroundStyle(selected ? .white : .primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .glassEffect((selected ? Glass.regular.tint(Color.accentColor) : Glass.regular).interactive(), in: .capsule)
            .overlay {
                if colorSchemeContrast == .increased {
                    Capsule().strokeBorder(stroke.color, lineWidth: stroke.width)
                }
            }
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier("search.filter.\(entry.rawValue)")
        } else {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            Button {
                if !selected { Haptics.shared.play(.select) }
                onChange(entry)
            } label: {
                Text(BrowseStrings.filterLabel(entry))
                    .font(BrowseFont.label)
                    .lineLimit(1)
                    .foregroundStyle(selected ? Color(.systemBackground) : Color.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(selected ? Color.primary : Color(.secondarySystemFill), in: shape)
                    .overlay {
                        if colorSchemeContrast == .increased {
                            shape.strokeBorder(stroke.color, lineWidth: stroke.width)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier("search.filter.\(entry.rawValue)")
        }
    }
}

/// `SuggestionRow`: tap the text to search it, or the arrow to put it in the field and keep typing.
struct SuggestionRow: View {
    let term: String
    let onSearch: () -> Void
    let onFill: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: AppSymbol.search)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Text(term)
                .font(BrowseFont.title)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onFill) {
                // The arrow points up and back toward the field, mirrored in right-to-left.
                Image(systemName: "arrow.up.left")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .flipsForRightToLeftLayoutDirection(true)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr(.recentSearchEdit(term)))
        }
        .padding(.leading, BrowseMetrics.gutter)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSearch)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(tr(.search)), onSearch)
        .accessibilityIdentifier("search.suggestion")
    }
}

/// `TypeaheadSongRow`: a live hit under the completions. Tap plays; holding opens the song menu.
struct TypeaheadSongRow: View {
    let song: Song
    let onTap: () -> Void
    let onMenu: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            CroppedArtwork(raw: song.thumbnailUrl, pixels: ArtworkSize.row, width: 48, isVideo: song.isVideo)
            VStack(alignment: .leading, spacing: 2) {
                ExplicitSongTitle(song: song, font: BrowseFont.title)
                Text(song.artist)
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onMenu) {
                Image(systemName: AppSymbol.more)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr(.more))
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.4) {
            Haptics.shared.play(.tap)
            onMenu()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(tr(.more)), onMenu)
        .accessibilityIdentifier("songRow")
    }
}

/// `BrowseRow`: an album, playlist or artist (artists round).
struct BrowseResultRow: View {
    let item: BrowseItem
    let onTap: () -> Void
    let onMenu: (() -> Void)?
    @Environment(\.navigationZoomNamespace) private var zoomNamespace

    var body: some View {
        let isArtist = item.type == .artist
        HStack(spacing: 12) {
            CroppedArtwork(
                raw: item.thumbnailUrl, pixels: ArtworkSize.row, width: 48,
                cornerRadius: isArtist ? 24 : AppTheme.artCorner,
                placeholderSymbol: isArtist ? AppSymbol.artist : AppSymbol.album)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(
                    item.subtitle.trimmingCharacters(in: .whitespaces).isEmpty
                        ? Self.typeLabel(item.type) : item.subtitle
                )
                .font(BrowseFont.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .adaptiveMatchedTransitionSource(id: AppRoute.item(item).page, in: zoomNamespace)
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.4) {
            guard let onMenu else { return }
            Haptics.shared.play(.tap)
            onMenu()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("browseRow")
    }

    /// The type as a word, for a row YouTube sent without a subtitle.
    static func typeLabel(_ type: BrowseType) -> String {
        switch type {
        case .album: return tr(.album)
        case .artist: return tr(.artist)
        case .playlist: return tr(.playlist)
        case .other: return BrowseStrings.sectionMore
        }
    }
}

/// `RecentSearchEntityRow`: what was tapped or searched before, with edit (for queries) and
/// remove actions.
struct RecentSearchRow: View {
    let entity: SearchHistoryEntity
    let onTap: () -> Void
    var onEdit: (() -> Void)?
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if entity.entityType == .query {
                Image(systemName: AppSymbol.search)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
            } else {
                CroppedArtwork(
                    raw: entity.artworkUrl, pixels: ArtworkSize.row, width: 48,
                    cornerRadius: entity.entityType == .artist ? 24 : AppTheme.artCorner,
                    placeholderSymbol: entity.entityType == .artist ? AppSymbol.artist : AppSymbol.musicNote)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entity.title)
                    .font(BrowseFont.title)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if entity.entityType != .query {
                    Text(
                        entity.subtitle.trimmingCharacters(in: .whitespaces).isEmpty
                            ? Self.typeLabel(entity.entityType) : entity.subtitle
                    )
                    .font(BrowseFont.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if entity.entityType == .query, let onEdit {
                Button(action: onEdit) {
                    Image(systemName: "arrow.up.left")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .flipsForRightToLeftLayoutDirection(true)
                        .frame(width: 40, height: 40)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr(.recentSearchEdit(entity.title)))
                .accessibilityIdentifier("search.recent.edit")
            }
            Button(action: onRemove) {
                Image(systemName: AppSymbol.close)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr(.recentSearchRemove(entity.title)))
            .accessibilityIdentifier("search.recent.remove")
        }
        .padding(.leading, BrowseMetrics.gutter)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("search.recent")
    }

    static func typeLabel(_ type: SearchHistoryEntity.EntityType) -> String {
        switch type {
        case .track: return tr(.shelfSongItem)
        case .album: return tr(.album)
        case .artist: return tr(.artist)
        case .playlist: return tr(.playlist)
        case .query: return tr(.search)
        }
    }
}

/// `TopResultCard`: the unfiltered search's promoted hit, with Play and Playlist.
struct TopResultCard: View {
    let song: Song
    let onPlay: () -> Void
    let onPlaylist: () -> Void
    let onMenu: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(BrowseStrings.topResult)
                .font(BrowseFont.label)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 14) {
                CroppedArtwork(
                    raw: song.thumbnailUrl, pixels: ArtworkSize.row, width: 72, isVideo: song.isVideo,
                    cornerRadius: 10)
                VStack(alignment: .leading, spacing: 4) {
                    Text(song.title)
                        .font(BrowseFont.titleLarge)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(song.artist)
                        .font(BrowseFont.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                Button(action: onMenu) {
                    Image(systemName: AppSymbol.more)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr(.more))
            }
            .padding(.top, 10)
            HStack(spacing: 10) {
                Button(action: onPlay) {
                    Label(tr(.play), systemImage: AppSymbol.play)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.prominentAction)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("search.topResult.play")
                Button(action: onPlaylist) {
                    Label(tr(.playlistAction), systemImage: AppSymbol.playlistAdd)
                }
                .buttonStyle(.bordered)
                .tint(.primary)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("search.topResult.playlist")
            }
            .font(BrowseFont.label)
            .padding(.top, 12)
        }
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 18)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
        .onLongPressGesture(minimumDuration: 0.4) {
            Haptics.shared.play(.tap)
            onMenu()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("search.topResult")
    }
}
