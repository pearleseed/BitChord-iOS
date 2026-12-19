import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI
import Theming

/// Load only visible playlist cards. A failed preview still opens the playlist.
struct HomeMixPreview: View {
    let shelf: HomeShelf
    let width: CGFloat
    let onOpen: (ShelfItem) -> Void
    let onMenu: (ShelfItem) -> Void
    @State private var pages: [String: YTMusicRepository.SongPage] = [:]
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    struct PreviewRequest: Hashable {
        let id: String
        let fetchSongs: Bool
    }

    static func visibleSongs(
        in page: YTMusicRepository.SongPage?, hideVideos: Bool, hideSongs: Bool
    ) -> [Song] {
        guard !hideSongs else { return [] }
        return (page?.songs ?? []).filter { !hideVideos || !$0.isVideo }
    }

    nonisolated static func filterContinuation(_ songs: [Song], hideVideos: Bool) -> [Song] {
        songs.filter { !hideVideos || !$0.isVideo }
    }

    var body: some View {
        let hideSongs = settings.isHomeContentHidden(.songs)
        VStack(spacing: 0) {
            BrowseSectionHeader(title: shelf.title, subtitle: shelf.subtitle)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(shelf.items.enumerated()), id: \.offset) { index, item in
                        let id = item.browseId ?? ""
                        HomeMixPreviewCard(
                            item: item, page: pages[id], index: index,
                            onOpen: onOpen, onMenu: onMenu
                        )
                        .frame(width: min(420, width * 0.86))
                        .task(id: PreviewRequest(id: id, fetchSongs: !hideSongs)) {
                            guard !hideSongs, pages[id] == nil, !id.isEmpty,
                                let page = try? await model.repository.browseSongs(browseId: id),
                                !Task.isCancelled
                            else { return }
                            pages[id] = page
                        }
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, BrowseMetrics.gutter)
            }
            .scrollTargetBehavior(.viewAligned)
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
    }
}

private struct HomeMixPreviewCard: View {
    let item: ShelfItem
    let page: YTMusicRepository.SongPage?
    let index: Int
    let onOpen: (ShelfItem) -> Void
    let onMenu: (ShelfItem) -> Void

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.prefersReducedMotion) private var reduceMotion
    @State private var tint = ArtworkTintModel(cache: .shared)

    private var artworkURL: URL? { item.thumbnailUrl.flatMap(URL.init(string:)) }

    private var visibleSongs: [Song] {
        HomeMixPreview.visibleSongs(
            in: page,
            hideVideos: settings.homeHideVideos,
            hideSongs: settings.isHomeContentHidden(.songs))
    }

    var body: some View {
        let scheme = ThemeColorScheme.matching(colorScheme)
        let palette = tint.palette(for: artworkURL, scheme: scheme)
        let fallback: Color = [.purple, .teal, .pink, .indigo][index % 4]
        let accent = palette == .untinted(scheme) ? fallback : palette.accent.color
        let songs = visibleSongs
        VStack(alignment: .leading, spacing: 10) {
            cardHeader(songs: songs)
            Divider()
            ForEach(Array(songs.prefix(3).enumerated()), id: \.offset) { _, song in
                RecentTrackRow(item: HomePersonalization.item(song), onOpen: onOpen, onMenu: onMenu)
            }
            if songs.isEmpty {
                emptyArtwork
            }
        }
        .padding(15)
        .background(
            LinearGradient(
                colors: [accent.opacity(0.32), accent.opacity(0.035)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .animation(
            tint.fade(for: artworkURL, reduceAnimation: settings.reduceAnimation || reduceMotion)
                .map { .easeInOut(duration: $0) },
            value: palette
        )
        .task(id: artworkURL) { await tint.load(artworkURL, artPixels: ArtworkSize.card) }
    }

    private func cardHeader(songs: [Song]) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                CroppedArtwork(raw: item.thumbnailUrl, pixels: ArtworkSize.card, width: 76, cornerRadius: 12)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(.headline).lineLimit(2)
                    Text(ShelfLocalization.cardSubtitle(item.subtitle))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .cardGestures(item: item, onOpen: onOpen, onMenu: onMenu)
            Button {
                playCard(songs: songs)
            } label: {
                Image(systemName: songs.isEmpty ? "chevron.right" : AppSymbol.play)
                    .font(.headline).foregroundStyle(Color.black)
                    .frame(width: 44, height: 44).background(.white, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(songs.isEmpty ? item.title : tr(.play) + " " + item.title)
        }
    }

    private var emptyArtwork: some View {
        Color.clear
            .frame(height: 188).frame(maxWidth: .infinity)
            .overlay {
                Button {
                    onOpen(item)
                } label: {
                    CroppedArtwork(raw: item.thumbnailUrl, pixels: ArtworkSize.card, width: 176, cornerRadius: 12)
                }.accessibilityLabel(item.title)
            }
    }

    private func playCard(songs: [Song]) {
        guard !songs.isEmpty else {
            onOpen(item)
            return
        }
        let hideVideos = settings.homeHideVideos
        let repository = model.repository
        let continuation = page?.continuation.map { token in
            QueueContinuation.Source(browseId: item.browseId, nextToken: token) { next in
                let more = try await repository.moreSongs(token: next)
                return QueueContinuation.Page(
                    songs: HomeMixPreview.filterContinuation(more.songs, hideVideos: hideVideos),
                    continuation: more.continuation)
            }
        }
        model.player.play(
            songs, source: QueueSource(title: item.title, type: .home), continuation: continuation)
    }
}
