import BitChordCore
import Downloads
import PlaybackQueue
import SwiftUI

extension LocalMusicView {

    // MARK: - Content

    @ViewBuilder
    func content(_ listing: LocalMusicListing) -> some View {
        let context = DownloadsContext.shared(for: model)
        let localPlaylists = context.service.localPlaylists
        let pool = playlistSongs ?? songs
        Group {
            if isLoading {
                // Android drew "0 songs" until the listing arrived; placeholder rows say "loading"
                // without claiming the folder is empty.
                ScrollView { ListSkeleton(rows: 10).padding(.top, 8) }
                    .scrollDisabled(true)
            } else if let drill = liveDrillDown(state.drillDown, context: context, pool: pool) {
                drillDownList(drill, localPlaylists: localPlaylists)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            } else if state.tab == .playlists && state.showsPlaylists {
                playlistsTab(context: context, localPlaylists: localPlaylists, pool: pool)
            } else if listing.sorted.isEmpty, let emptyMessage {
                // The tab row stays put rather than being swapped out, so the page still reads as
                // itself while it says why it's empty.
                ScrollView { LocalMessageState(message: emptyMessage) }
            } else {
                switch state.tab {
                case .songs: songsTab(listing.songs)
                case .artists: artistsTab(listing.artists)
                case .albums: albumsTab(listing.albums)
                case .playlists: playlistsTab(context: context, localPlaylists: localPlaylists, pool: pool)
                }
            }
        }
    }

    private func liveDrillDown(
        _ drill: LocalMusicState.DrillDown?, context: DownloadsContext, pool: [Song]
    ) -> LocalMusicState.DrillDown? {
        guard var drill else { return nil }
        guard let playlistID = drill.playlistID else { return drill }
        guard let playlist = context.service.localPlaylists.playlist(id: playlistID) else { return nil }
        let visible = context.service.visibleSongs(for: playlist, among: pool)
        drill.label = playlist.isFavorites ? tr(.localFavorites) : playlist.title
        drill.songs = visible
        drill.artworkUrl = visible.first?.thumbnailUrl
        return drill
    }

    private var isGrid: Bool { viewType == .grid }

    func grid(minimum: CGFloat) -> [GridItem] {
        [GridItem(.adaptive(minimum: minimum), spacing: 12, alignment: .top)]
    }

    private func songsTab(_ rows: [Song]) -> some View {
        ScrollView {
            if isGrid {
                VStack(spacing: 0) {
                    LocalSectionHeader(symbol: "music.note.list", title: tr(.songCountPlural(rows.count)))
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
                    LocalSectionHeader(symbol: "music.note.list", title: tr(.songCountPlural(rows.count)))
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
        .collectionsListBottomInset()
        .adaptiveScrollEdgeEffect(.top)
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("downloads.songs")
    }

    private func artistsTab(_ artists: [LocalArtistGroup]) -> some View {
        ScrollView {
            if isGrid {
                VStack(spacing: 0) {
                    LocalSectionHeader(symbol: "person.fill", title: tr(.artistCount(artists.count)))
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
                    LocalSectionHeader(symbol: "person.fill", title: tr(.artistCount(artists.count)))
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
        .collectionsListBottomInset()
        .adaptiveScrollEdgeEffect(.top)
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("downloads.artists")
    }

    private func albumsTab(_ albums: [LocalAlbumGroup]) -> some View {
        ScrollView {
            if isGrid {
                VStack(spacing: 0) {
                    LocalSectionHeader(symbol: "square.stack.fill", title: tr(.albumCount(albums.count)))
                        .padding(.vertical, 10)
                    if albums.isEmpty { LocalMessageState(message: tr(.noLocalAlbums)) }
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
                    LocalSectionHeader(symbol: "square.stack.fill", title: tr(.albumCount(albums.count)))
                        .padding(.horizontal, AppTheme.gutter)
                        .padding(.vertical, 14)
                    if albums.isEmpty { LocalMessageState(message: tr(.noLocalAlbums)) }
                    ForEach(albums) { album in
                        LocalAlbumRow(
                            album: album, selected: state.isSelected(album),
                            onTap: { tap(album) }, onHold: { hold(album) })
                        LocalRowDivider()
                    }
                }
            }
        }
        .collectionsListBottomInset()
        .adaptiveScrollEdgeEffect(.top)
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("downloads.albums")
    }

    private func playlistsTab(
        context: DownloadsContext, localPlaylists: LocalPlaylistStore, pool: [Song]
    ) -> some View {
        let filtered = LocalMusicState.filteredPlaylists(localPlaylists.playlists, query: state.query)
        return ScrollView {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    LocalSectionHeader(symbol: "music.note.list", title: tr(.playlistCount(filtered.count)))
                    Button {
                        Haptics.shared.play(.tap)
                        creatingPlaylist = true
                    } label: {
                        Label(tr(.newPlaylist), systemImage: AppSymbol.plus)
                            .font(.subheadline.weight(.semibold))
                            .fixedSize()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("downloads.newPlaylist")
                }
                .padding(.horizontal, isGrid ? 0 : AppTheme.gutter)
                .padding(.vertical, isGrid ? 10 : 14)

                if isGrid {
                    LazyVGrid(columns: grid(minimum: 140), spacing: 16) {
                        ForEach(filtered) { playlist in
                            let visible = context.service.visibleSongs(for: playlist, among: pool)
                            LocalPlaylistCard(
                                playlist: playlist,
                                songs: visible,
                                onTap: { open(playlist, songs: visible) },
                                onPlay: { play(visible, at: 0, title: playlistTitle(playlist)) },
                                onShuffle: { shuffle(visible, title: playlistTitle(playlist)) },
                                onRename: playlist.isFavorites ? nil : { renamingPlaylist = playlist },
                                onDelete: playlist.isFavorites ? nil : { deletingPlaylist = playlist }
                            )
                        }
                    }
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { index, playlist in
                            let visible = context.service.visibleSongs(for: playlist, among: pool)
                            LocalPlaylistRow(
                                playlist: playlist,
                                songs: visible,
                                onTap: { open(playlist, songs: visible) },
                                onPlay: { play(visible, at: 0, title: playlistTitle(playlist)) },
                                onShuffle: { shuffle(visible, title: playlistTitle(playlist)) },
                                onRename: playlist.isFavorites ? nil : { renamingPlaylist = playlist },
                                onDelete: playlist.isFavorites ? nil : { deletingPlaylist = playlist }
                            )
                            if index < filtered.count - 1 { LocalRowDivider() }
                        }
                    }
                }
            }
            .padding(.horizontal, isGrid ? AppTheme.gutter : 0)
            .padding(.top, isGrid ? 6 : 0)
            .padding(.bottom, 8)
        }
        .collectionsListBottomInset()
        .adaptiveScrollEdgeEffect(.top)
        .scrollDismissesKeyboard(.immediately)
        .accessibilityIdentifier("downloads.playlists")
    }

    private func playlistTitle(_ playlist: LocalPlaylist) -> String {
        playlist.isFavorites ? tr(.localFavorites) : playlist.title
    }

    private func drillDownList(_ drill: LocalMusicState.DrillDown, localPlaylists: LocalPlaylistStore) -> some View {
        let playlistActions: DrillDownHeader.PlaylistActions? = drill.playlistID.flatMap { playlistID in
            guard let playlist = localPlaylists.playlist(id: playlistID) else { return nil }
            return DrillDownHeader.PlaylistActions(
                canEdit: !playlist.isFavorites,
                hasSongs: !drill.songs.isEmpty,
                onPlayNext: { player.playNext(drill.songs) },
                onAddToQueue: { player.addToQueue(drill.songs) },
                onRename: { renamingPlaylist = playlist },
                onDelete: { deletingPlaylist = playlist }
            )
        }
        return ScrollView {
            VStack(spacing: 0) {
                DrillDownHeader(
                    drill: drill,
                    onBack: { withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { state.leaveDrillDown() } },
                    onMore: { openMenu(drill.label, drill.songs) },
                    playlistActions: playlistActions)
                DrillDownActions(onShuffle: { shuffle(drill.songs) }, onPlay: { play(drill.songs, at: 0) })
                if drill.songs.isEmpty {
                    LocalMessageState(message: tr(.noTracksHere))
                } else if isGrid {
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
        .collectionsListBottomInset()
        .adaptiveScrollEdgeEffect(.top)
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
            onMore: { presentSongActions(song, fromDrillDown: fromDrillDown) },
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

    private var source: QueueSource {
        if let drill = state.drillDown, drill.playlistID != nil {
            return QueueSource(title: drill.label, type: .browse, id: browseId)
        }
        return QueueSource(title: title, type: .browse, id: browseId)
    }

    func tap(_ list: [Song], at index: Int) {
        guard list.indices.contains(index) else { return }
        if !state.tap(list[index]) { play(list, at: index) }
    }

    func hold(_ song: Song, fromDrillDown: Bool) {
        let selected = withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
            state.hold(song, fromDrillDown: fromDrillDown)
        }
        if !selected { presentSongActions(song, fromDrillDown: fromDrillDown) }
    }

    private func presentSongActions(_ song: Song, fromDrillDown: Bool) {
        DownloadsContext.shared(for: model).activeLocalPlaylistID = fromDrillDown ? state.drillDown?.playlistID : nil
        router.present(.songActions(song))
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

    private func open(_ playlist: LocalPlaylist, songs: [Song]) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) { state.open(playlist, songs: songs) }
    }

    func play(_ list: [Song], at index: Int, title customTitle: String? = nil) {
        guard !list.isEmpty else { return }
        let queueSource =
            customTitle.map { QueueSource(title: $0, type: .browse, id: browseId) } ?? source
        _ = player.play(list, startAt: index, source: queueSource)
    }

    func shuffle(_ list: [Song], title customTitle: String? = nil) {
        guard !list.isEmpty else { return }
        let queueSource =
            customTitle.map { QueueSource(title: $0, type: .browse, id: browseId) } ?? source
        _ = player.shufflePlay(list, source: queueSource)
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
        model.collectionsStore.pageMenuContext = (browseId, grouped)
        router.present(.browseActions(item))
    }
}

/// The Songs / Artists / Albums row (TabRow with LocalTab and the secondary indicator). A segmented
/// control is iOS's usual answer, but Android's tabs carry an icon beside each label and an
/// underline, and are kept.
struct LocalTabRow: View {
    var tabs: [LocalMusicState.Tab] = LocalMusicState.Tab.allCases
    let selection: LocalMusicState.Tab
    let onSelect: (LocalMusicState.Tab) -> Void
    @Namespace private var indicator

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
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
