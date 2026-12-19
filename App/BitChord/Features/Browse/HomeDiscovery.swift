import BitChordCore
import SwiftUI

enum HomeDiscovery {
    static func ordered(_ shelves: [HomeShelf], enableGrid: Bool) -> [HomeShelf] {
        guard enableGrid, let index = shelves.firstIndex(where: { !picks($0).isEmpty }), index > 0 else {
            return shelves
        }
        var result = shelves
        result.insert(result.remove(at: index), at: 0)
        return result
    }

    static func picks(_ shelf: HomeShelf) -> [ShelfItem] {
        guard shelf.title.lowercased() != "recents", shelf.items.count >= 9,
            shelf.items.allSatisfy({ $0.videoId?.isEmpty == false })
        else { return [] }
        var seen = Set<String>()
        let songs = shelf.items.filter { seen.insert($0.videoId ?? "").inserted }
        // Keep a full column of tracks below the grid when possible.
        let pages = songs.count >= 13 ? min(3, (songs.count - 4) / 9) : songs.count / 9
        return Array(songs.prefix(pages * 9))
    }

    static func remaining(_ shelf: HomeShelf, excluding picks: [ShelfItem]) -> HomeShelf {
        guard !picks.isEmpty else { return shelf }
        let ids = Set(picks.compactMap(\.videoId))
        var result = shelf
        var seen = ids
        result.items.removeAll { !seen.insert($0.videoId ?? "").inserted }
        return result
    }

    static func side(_ width: CGFloat) -> CGFloat {
        max(1, min(180, (width - BrowseMetrics.gutter * 2 - 12) / 3))
    }
}

struct HomeGridSkeleton: View {
    let width: CGFloat

    var body: some View {
        let side = HomeDiscovery.side(width)
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 6), count: 3), spacing: 6) {
            ForEach(0..<9, id: \.self) { _ in
                ShimmerBlock(cornerRadius: 11).frame(width: side, height: side)
            }
        }
        .padding(.vertical, 10)
        .accessibilityHidden(true)
    }
}

struct HomePickGrid: View {
    let items: [ShelfItem]
    let width: CGFloat
    let onOpen: (ShelfItem) -> Void
    let onMenu: (ShelfItem) -> Void
    @Environment(AppModel.self) private var model
    @State private var selection = 0

    var body: some View {
        let side = HomeDiscovery.side(width)
        let pages = items.count / 9
        VStack(spacing: 10) {
            TabView(selection: $selection) {
                ForEach(0..<pages, id: \.self) { page in
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(side), spacing: 6), count: 3), spacing: 6) {
                        ForEach(items[(page * 9)..<(page * 9 + 9)], id: \.videoId) { item in
                            tile(item, side: side)
                        }
                    }
                    .tag(page)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: side * 3 + 12)
            .onChange(of: items) { selection = 0 }
            if pages > 1 {
                HStack(spacing: 5) {
                    ForEach(0..<pages, id: \.self) { index in
                        Circle().fill(Color.primary.opacity(selection == index ? 1 : 0.25))
                            .frame(width: 7, height: 7)
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr(.autoQuickPicks))
    }

    private func tile(_ item: ShelfItem, side: CGFloat) -> some View {
        CroppedArtwork(raw: item.thumbnailUrl, pixels: ArtworkSize.card, width: side, cornerRadius: 11)
            .overlay {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.88)],
                    startPoint: UnitPoint(x: 0.5, y: 0.32), endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                Text(item.title)
                    .font(.footnote.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .padding(8)
            }
            .overlay(alignment: .topLeading) {
                if model.player.currentSong?.videoId == item.videoId {
                    Image(systemName: "waveform")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.7), in: Circle())
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.title), \(item.subtitle)")
            .accessibilityAddTraits(.isButton)
            .cardGestures(item: item, onOpen: onOpen, onMenu: onMenu)
    }
}

struct HomeArtists: View {
    let shelf: HomeShelf
    let onOpen: (ShelfItem) -> Void

    var body: some View {
        VStack(spacing: 0) {
            BrowseSectionHeader(title: shelf.title, subtitle: shelf.subtitle)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: BrowseMetrics.cardSpacing) {
                    ForEach(Array(shelf.items.enumerated()), id: \.offset) { _, item in
                        Button {
                            onOpen(item)
                        } label: {
                            VStack {
                                CroppedArtwork(raw: item.thumbnailUrl, pixels: ArtworkSize.card, width: 104)
                                    .clipShape(Circle())
                                Text(item.title).font(BrowseFont.title).lineLimit(2)
                            }
                            .frame(width: 104)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
            }
        }
        .padding(.bottom, BrowseMetrics.shelfBottom)
    }
}
