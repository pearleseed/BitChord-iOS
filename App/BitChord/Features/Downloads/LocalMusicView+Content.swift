import BitChordCore
import Downloads
import PlaybackQueue
import SwiftUI

extension LocalMusicView {

    // MARK: - Content

    @ViewBuilder
    func content(_ listing: LocalMusicListing) -> some View {
        Group {
            if isLoading {
                // Android drew "0 songs" until the listing arrived; placeholder rows say "loading"
                // without claiming the folder is empty.
                ScrollView { ListSkeleton(rows: 10).padding(.top, 8) }
                    .scrollDisabled(true)
            } else if listing.sorted.isEmpty, let emptyMessage {
                // The tab row stays put rather than being swapped out, so the page still reads as
                // itself while it says why it's empty.
                ScrollView { LocalMessageState(message: emptyMessage) }
            } else if let drill = state.drillDown {
                drillDownList(drill)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            } else {
                switch state.tab {
                case .songs: songsTab(listing.songs)
                case .artists: artistsTab(listing.artists)
                case .albums: albumsTab(listing.albums)
                }
            }
        }
    }

    private var isGrid: Bool { viewType == .grid }

    func grid(minimum: CGFloat) -> [GridItem] {
        [GridItem(.adaptive(minimum: minimum), spacing: 12, alignment: .top)]
    }

    private func songsTab(_ rows: [Song]) -> some View {
        ScrollView {
            if isGrid {
                VStack(spacing: 0) {
                    LocalSectionHeader(symbol: "music.note.list", title: L10n.songCountPlural(rows.count))
                        .padding(.vertical, 10)
                    LazyVGrid(columns: grid(minimum: 140), spacing: 16) {
                        ForEach(IndexedSong.list(rows)) { row in
                            let index = row.index
                            let song = row.song
                            songCard(song, in: rows, at: index, fromDrillDown: false)
                                .prefetchingCovers(after: index, in: rows, pixels: ArtworkSize.card, covers: Self.cover)
                        }
                    }
                }
                .padding(.horizontal, AppTheme.gutter)
                .padding(.top, 6)
                .padding(.bottom, 8)
            } else {
                LazyVStack(spacing: 0) {
                    LocalSectionHeader(symbol: "music.note.list", title: L10n.songCountPlural(rows.count))
                        .padding(.horizontal, AppTheme.gutter)
                        .padding(.vertical, 14)
                    ForEach(IndexedSong.list(rows)) { row in
                        let index = row.index
                        let song = row.song
                        songRow(song, in: rows, at: index, number: nil, fromDrillDown: false)
                            .prefetchingCovers(after: index, in: rows, covers: Self.cover)
                        if index < rows.count - 1 { LocalRowDivider() }
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("downloads.songs")
    }

    private func artistsTab(_ artists: [LocalArtistGroup]) -> some View {
        ScrollView {
            if isGrid {
                VStack(spacing: 0) {
                    LocalSectionHeader(symbol: "person.fill", title: L10n.artistCount(artists.count))
                        .padding(.vertical, 10)
                    LazyVGrid(columns: grid(minimum: 130), spacing: 16) {
                        ForEach(artists) { artist in
                            LocalArtistCard(
                                artist: artist, onTap: { open(artist) }, onHold: { openMenu(artist.name, artist.songs) }
                            )
                        }
                    }
                }
                .padding(.horizontal, AppTheme.gutter)
                .padding(.top, 6)
                .padding(.bottom, 8)
            } else {
                LazyVStack(spacing: 0) {
                    LocalSectionHeader(symbol: "person.fill", title: L10n.artistCount(artists.count))
                        .padding(.horizontal, AppTheme.gutter)
                        .padding(.vertical, 14)
                    ForEach(artists) { artist in
                        LocalArtistRow(
                            artist: artist, onTap: { open(artist) }, onHold: { openMenu(artist.name, artist.songs) })
                        LocalRowDivider()
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("downloads.artists")
    }

    private func albumsTab(_ albums: [LocalAlbumGroup]) -> some View {
        ScrollView {
            if isGrid {
                VStack(spacing: 0) {
                    LocalSectionHeader(symbol: "square.stack.fill", title: L10n.albumCount(albums.count))
                        .padding(.vertical, 10)
                    if albums.isEmpty { LocalMessageState(message: L10n.noLocalAlbums) }
                    LazyVGrid(columns: grid(minimum: 140), spacing: 16) {
                        ForEach(albums) { album in
                            LocalAlbumCard(
                                album: album, selected: state.isSelected(album),
                                onTap: { tap(album) }, onHold: { hold(album) })
                        }
                    }
                }
                .padding(.horizontal, AppTheme.gutter)
                .padding(.top, 6)
                .padding(.bottom, 8)
            } else {
                LazyVStack(spacing: 0) {
                    LocalSectionHeader(symbol: "square.stack.fill", title: L10n.albumCount(albums.count))
                        .padding(.horizontal, AppTheme.gutter)
                        .padding(.vertical, 14)
                    if albums.isEmpty { LocalMessageState(message: L10n.noLocalAlbums) }
                    ForEach(albums) { album in
                        LocalAlbumRow(
                            album: album, selected: state.isSelected(album),
                            onTap: { tap(album) }, onHold: { hold(album) })
                        LocalRowDivider()
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("downloads.albums")
    }

    private func drillDownList(_ drill: LocalMusicState.DrillDown) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                DrillDownHeader(
                    drill: drill,
                    onBack: { withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { state.leaveDrillDown() } },
                    onMore: { openMenu(drill.label, drill.songs) })
                DrillDownActions(onShuffle: { shuffle(drill.songs) }, onPlay: { play(drill.songs, at: 0) })
                if isGrid {
                    LazyVGrid(columns: grid(minimum: 140), spacing: 16) {
                        ForEach(IndexedSong.list(drill.songs)) { row in
                            let index = row.index
                            let song = row.song
                            songCard(song, in: drill.songs, at: index, fromDrillDown: true)
                                .prefetchingCovers(
                                    after: index, in: drill.songs, pixels: ArtworkSize.card, covers: Self.cover)
                        }
                    }
                    .padding(.horizontal, AppTheme.gutter)
                    .padding(.bottom, 8)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(IndexedSong.list(drill.songs)) { row in
                            let index = row.index
                            let song = row.song
                            songRow(song, in: drill.songs, at: index, number: index + 1, fromDrillDown: true)
                            if index < drill.songs.count - 1 { LocalRowDivider() }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("downloads.drillDown")
    }

    // MARK: - Rows

    /// The cover a row draws straight from its artwork string, to load ahead of the scroll. A remote
    /// track's cover goes through the resolver instead, which a prefetch can't reach.
    static func cover(_ song: Song) -> [String?] {
        LocalArtwork.needsResolver(song) ? [] : [song.thumbnailUrl]
    }

    private func songRow(_ song: Song, in list: [Song], at index: Int, number: Int?, fromDrillDown: Bool) -> some View {
        let current = song.isSameTrackAs(player.currentSong)
        return LocalSongRow(
            song: song,
            trackNumber: number,
            selected: state.isSelected(song),
            isCurrent: current,
            isPlaying: current && player.isPlaying,
            isDownloaded: isDownloaded(song.videoId),
            onTap: { tap(list, at: index) },
            onHold: { hold(song, fromDrillDown: fromDrillDown) },
            // Downloads redefines the hold as "select", so the ⋯ carries the song menu itself.
            onMore: { router.present(.songActions(song)) },
            onSwipe: { _ = player.queueFromSwipe(song) }
        )
    }

    private func songCard(_ song: Song, in list: [Song], at index: Int, fromDrillDown: Bool) -> some View {
        let current = song.isSameTrackAs(player.currentSong)
        return LocalSongCard(
            song: song,
            selected: state.isSelected(song),
            isCurrent: current,
            isPlaying: current && player.isPlaying,
            onTap: { tap(list, at: index) },
            onHold: { hold(song, fromDrillDown: fromDrillDown) }
        )
    }
}

extension LocalMusicView {

    // MARK: - Actions (MainActivity's callbacks)

    private var source: QueueSource { QueueSource(title: title, type: .browse, id: browseId) }

    func tap(_ list: [Song], at index: Int) {
        guard list.indices.contains(index) else { return }
        if !state.tap(list[index]) { play(list, at: index) }
    }

    func hold(_ song: Song, fromDrillDown: Bool) {
        let selected = withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
            state.hold(song, fromDrillDown: fromDrillDown)
        }
        if !selected { router.present(.songActions(song)) }
    }

    func tap(_ album: LocalAlbumGroup) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { state.tap(album) }
    }

    func hold(_ album: LocalAlbumGroup) {
        let selected = withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) { state.hold(album) }
        if !selected { openMenu(album.title, album.songs) }
    }

    private func open(_ artist: LocalArtistGroup) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { state.open(artist) }
    }

    func play(_ list: [Song], at index: Int) {
        guard !list.isEmpty else { return }
        _ = player.play(list, startAt: index, source: source)
    }

    func shuffle(_ list: [Song]) {
        guard !list.isEmpty else { return }
        _ = player.shufflePlay(list, source: source)
    }

    /// An artist or album grouping held, or a drill-down's ⋯: the album menu with the rows already in
    /// hand, since nothing here has a browse id to fetch (MainActivity's `onCollectionLongPress`).
    /// A release downloaded whole is named by its record, so the menu can offer Delete download.
    private func openMenu(_ label: String, _ grouped: [Song]) {
        let record = collections.first { $0.title == label && $0.songs == grouped }
        let browseId = record.map { DownloadLibrary.pageId(for: $0.id) } ?? "local:group:\(label)"
        let first = grouped.first
        let credit = first?.artist ?? ""
        let item = BrowseItem(
            browseId: browseId, title: label, subtitle: credit == label ? "" : credit,
            thumbnailUrl: record?.thumbnailUrl ?? first?.thumbnailUrl, type: .other)
        // The rows go through the Collections menu's page context. That also leaves Play and Shuffle
        // off, which Android kept for these groupings (BrowseTarget with `songs` and no browse id is
        // still `fromCard`); the fix is in Collections — see the Downloads UI report's requested change.
        CollectionsStore.shared(for: model).pageMenuContext = (browseId, grouped)
        router.present(.browseActions(item))
    }
}

/// The Songs / Artists / Albums row (TabRow with LocalTab and the secondary indicator). A segmented
/// control is iOS's usual answer, but Android's tabs carry an icon beside each label and an
/// underline, and are kept.
struct LocalTabRow: View {
    let selection: LocalMusicState.Tab
    let onSelect: (LocalMusicState.Tab) -> Void
    @Namespace private var indicator

    var body: some View {
        HStack(spacing: 0) {
            ForEach(LocalMusicState.Tab.allCases) { tab in
                let selected = tab == selection
                Button {
                    onSelect(tab)
                } label: {
                    VStack(spacing: 0) {
                        Label(tab.title, systemImage: tab.symbol)
                            .font(.subheadline.weight(.semibold))
                            .labelStyle(TabLabelStyle())
                            .foregroundStyle(selected ? Color.accentColor : .secondary)
                            .padding(.vertical, 12)
                            .padding(.horizontal, 4)
                            .frame(maxWidth: .infinity)
                        ZStack {
                            if selected {
                                Capsule()
                                    .fill(Color.accentColor)
                                    .frame(height: 3)
                                    .matchedGeometryEffect(id: "indicator", in: indicator)
                            }
                        }
                        .frame(height: 3)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier("downloads.tab.\(tab)")
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(.separator)).frame(height: 0.5)
        }
    }

    private struct TabLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 6) {
                configuration.icon.imageScale(.small)
                configuration.title.lineLimit(1).minimumScaleFactor(0.8)
            }
        }
    }
}

/// A row of a track list and its place in it, keyed by the track: an offset would hand one row's
/// state (a remote cover still loading, a swipe half done) to whichever track lands in its slot when
/// the filter or the sort changes. Android keyed by `"${videoId}_$index"`, but with the place in the
/// key one new download at the top of "newest first" shifts every place, so every row was rebuilt
/// and its cover drawn again. A track listed twice is told apart by how many times it has
/// come up so far, as the queue's rows are.
struct IndexedSong: Identifiable {
    let index: Int
    let song: Song
    let id: String

    static func list(_ songs: [Song]) -> [IndexedSong] {
        var seen: [String: Int] = [:]
        return songs.enumerated().map { index, song in
            let repeats = seen[song.videoId, default: 0]
            seen[song.videoId] = repeats + 1
            return IndexedSong(index: index, song: song, id: repeats == 0 ? song.videoId : "\(song.videoId)#\(repeats)")
        }
    }
}
