import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI

/// Connected Spotify library browser for Liked Songs and user playlists.
///
/// Tracks are matched through T29's `SpotifyImport` matcher to playable YouTube Music catalogue
/// tracks, unavailable/unmatched rows stay clearly surfaced, and confirmed imports persist in
/// `ImportedCataloguePlaylistStore` independently of disconnecting Spotify.
struct SpotifyLibraryScreen: View {
    enum Tab: Hashable {
        case likedSongs
        case playlists
    }

    let initialPlaylistId: String?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: Tab
    @State private var selectedPlaylist: SpotifyLibraryPlaylist?
    @State private var saveNotice: String?

    init(initialPlaylistId: String? = nil) {
        self.initialPlaylistId = initialPlaylistId
        if let initialPlaylistId, initialPlaylistId != SpotifyLibrarySession.likedSongsCollectionID {
            _selectedTab = State(initialValue: .playlists)
        } else {
            _selectedTab = State(initialValue: .likedSongs)
        }
    }

    private var session: SpotifyLibrarySession { model.spotifyLibrary }
    private var store: CollectionsStore { model.collectionsStore }

    var body: some View {
        Group {
            if !session.isConnected {
                disconnectedState
            } else {
                connectedContent
            }
        }
        .navigationTitle(activeTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if session.isConnected {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(tr(.disconnectSpotify), role: .destructive) {
                        selectedPlaylist = nil
                        session.disconnect()
                    }
                    .accessibilityIdentifier("spotifyLibrary.disconnect")
                }
            }
        }
        .task(id: "\(session.isConnected)|\(session.activeProfileKey ?? "")") {
            guard session.isConnected else {
                selectedPlaylist = nil
                return
            }
            await session.loadLibraryIfNeeded()
            syncInitialPlaylistSelection()
        }
        .onChange(of: session.isConnected) { _, connected in
            if !connected {
                selectedPlaylist = nil
                saveNotice = nil
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.spotifyLibrary")
    }

    private var activeTitle: String {
        if let selectedPlaylist, selectedTab == .playlists {
            return selectedPlaylist.title
        }
        return tr(.spotifyLibrary)
    }

    private var disconnectedState: some View {
        ScrollView {
            VStack(spacing: 16) {
                if session.isOAuthConfigured {
                    MessageState(
                        message: tr(.spotifyConnectSubtitle),
                        actionLabel: session.isAuthorizing ? tr(.spotifyConnecting) : tr(.connectSpotify)
                    ) {
                        Task { await session.connect() }
                    }
                    if let error = session.authError {
                        Text(error)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.red)
                            .padding(.horizontal, CollectionsMetrics.gutter)
                    }
                } else {
                    MessageState(message: tr(.spotifyOauthUnavailableFooter))
                }
            }
            .padding(.top, 24)
        }
        .collectionsListBottomInset()
        .adaptiveScrollEdgeEffect(.top)
    }

    private var connectedContent: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                Text(tr(.spotifyLikedSongs)).tag(Tab.likedSongs)
                Text(tr(.spotifyPlaylists)).tag(Tab.playlists)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, CollectionsMetrics.gutter)
            .padding(.vertical, 10)
            .onChange(of: selectedTab) { _, tab in
                saveNotice = nil
                if tab == .likedSongs {
                    selectedPlaylist = nil
                }
            }
            .onChange(of: selectedPlaylist?.id) { _, _ in
                saveNotice = nil
            }

            if selectedTab == .likedSongs {
                trackCollectionView(
                    collectionID: SpotifyLibrarySession.likedSongsCollectionID,
                    title: tr(.spotifyLikedSongs),
                    subtitle: session.profile?.displayName ?? "",
                    thumbnailUrl: nil,
                    sourceURL: nil,
                    emptyMessage: tr(.spotifyNoLikedSongs)
                ) { reset in
                    await session.loadLikedSongs(reset: reset)
                }
            } else if let playlist = selectedPlaylist {
                playlistDetailHeader(playlist)
                trackCollectionView(
                    collectionID: playlist.id,
                    title: playlist.title,
                    subtitle: playlist.ownerName,
                    thumbnailUrl: playlist.thumbnailUrl,
                    sourceURL: playlist.sourceURL,
                    emptyMessage: tr(.noTracksHere)
                ) { reset in
                    await session.loadPlaylistTracks(playlist, reset: reset)
                }
                .task(id: playlist.id) {
                    if session.rows(for: playlist.id).isEmpty, !session.isLoading(collectionID: playlist.id) {
                        await session.loadPlaylistTracks(playlist, reset: true)
                    }
                }
            } else {
                playlistsListView
            }
        }
    }

    private func playlistDetailHeader(_ playlist: SpotifyLibraryPlaylist) -> some View {
        HStack(spacing: 8) {
            Button {
                selectedPlaylist = nil
            } label: {
                Label(tr(.spotifyPlaylists), systemImage: "chevron.left")
                    .font(CollectionsType.titleSmall)
            }
            .accessibilityIdentifier("spotifyLibrary.backToPlaylists")
            Spacer()
        }
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.bottom, 6)
    }

    private var playlistsListView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if session.isLoadingPlaylists, session.playlists.isEmpty {
                    ListSkeleton()
                } else if let error = session.playlistsError, session.playlists.isEmpty {
                    MessageState(message: error, actionLabel: tr(.retry)) {
                        Task { await session.loadPlaylists(reset: true) }
                    }
                } else if session.playlists.isEmpty {
                    MessageState(message: tr(.spotifyNoPlaylists))
                } else {
                    ForEach(session.playlists) { playlist in
                        Button {
                            selectedPlaylist = playlist
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkImage(playlist.thumbnailUrl, pixels: ArtworkSize.row, cornerRadius: 8)
                                    .frame(width: 52, height: 52)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.title)
                                        .font(CollectionsType.title)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    let detail = [
                                        playlist.ownerName.isEmpty ? nil : playlist.ownerName,
                                        playlist.trackCount.map { tr(.songCountPlural($0)) }
                                    ]
                                    .compactMap { $0 }
                                    .joined(separator: " · ")
                                    if !detail.isEmpty {
                                        Text(detail)
                                            .font(CollectionsType.bodySmall)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, CollectionsMetrics.gutter)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("spotifyLibrary.playlist.\(playlist.id)")
                        SheetDivider()
                    }
                    if session.playlistsNextOffset != nil {
                        Button {
                            Task { await session.loadPlaylists() }
                        } label: {
                            HStack {
                                if session.isLoadingPlaylists { ProgressView() }
                                Text(tr(.spotifyLoadMore))
                                    .font(CollectionsType.titleSmall)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                        }
                        .disabled(session.isLoadingPlaylists)
                        .accessibilityIdentifier("spotifyLibrary.loadMorePlaylists")
                    }
                }
            }
        }
        .collectionsListBottomInset()
        .adaptiveScrollEdgeEffect(.top)
        .refreshable {
            await session.loadPlaylists(reset: true)
        }
    }

    @ViewBuilder
    private func trackCollectionView(
        collectionID: String,
        title: String,
        subtitle: String,
        thumbnailUrl: String?,
        sourceURL: URL?,
        emptyMessage: String,
        load: @escaping (Bool) async -> Void
    ) -> some View {
        let rows = session.rows(for: collectionID)
        let isLoading = session.isLoading(collectionID: collectionID)
        let error = session.errorMessage(for: collectionID)
        let nextOffset = session.nextOffset(for: collectionID)
        let confirmed = session.confirmedSongs(for: collectionID)
        let playableCount = confirmed.count
        let ambiguousCount = rows.filter(\.isAmbiguous).count
        let unavailableCount = rows.filter(\.isUnavailable).count

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if isLoading, rows.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text(tr(.spotifyLoadingTracks))
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 180)
                } else if let error, rows.isEmpty {
                    MessageState(message: error, actionLabel: tr(.retry)) {
                        Task { await load(true) }
                    }
                } else if rows.isEmpty {
                    MessageState(message: emptyMessage)
                } else {
                    collectionSummaryHeader(
                        collectionID: collectionID,
                        title: title,
                        subtitle: subtitle,
                        thumbnailUrl: thumbnailUrl,
                        sourceURL: sourceURL,
                        confirmed: confirmed,
                        playableCount: playableCount,
                        ambiguousCount: ambiguousCount,
                        unavailableCount: unavailableCount
                    )

                    if let saveNotice {
                        Text(saveNotice)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.green)
                            .padding(.horizontal, CollectionsMetrics.gutter)
                            .padding(.bottom, 8)
                    }

                    SheetDivider()

                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        trackRowView(row, index: index, collectionID: collectionID, title: title)
                        if index < rows.count - 1 {
                            SheetDivider()
                        }
                    }

                    if nextOffset != nil {
                        Button {
                            Task { await load(false) }
                        } label: {
                            HStack(spacing: 8) {
                                if isLoading { ProgressView() }
                                Text(tr(.spotifyLoadMore))
                                    .font(CollectionsType.titleSmall)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                        }
                        .disabled(isLoading)
                        .accessibilityIdentifier("spotifyLibrary.loadMore")
                    }
                }
            }
        }
        .collectionsListBottomInset()
        .adaptiveScrollEdgeEffect(.top)
        .refreshable {
            await load(true)
        }
    }

    private func collectionSummaryHeader(
        collectionID: String,
        title: String,
        subtitle: String,
        thumbnailUrl: String?,
        sourceURL: URL?,
        confirmed: [Song],
        playableCount: Int,
        ambiguousCount: Int,
        unavailableCount: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tr(.spotifyTracksSummary(playableCount, ambiguousCount, unavailableCount)))
                .font(CollectionsType.label)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("spotifyLibrary.summary")

            HStack(spacing: 10) {
                Button {
                    guard !confirmed.isEmpty else { return }
                    model.player.play(
                        confirmed,
                        startAt: 0,
                        source: QueueSource(title: title, type: .browse, id: collectionID)
                    )
                } label: {
                    Label(tr(.spotifyPlayMatched), systemImage: "play.fill")
                        .font(CollectionsType.titleSmall)
                }
                .buttonStyle(.borderedProminent)
                .disabled(confirmed.isEmpty)
                .accessibilityIdentifier("spotifyLibrary.playMatched")

                Button {
                    saveNotice = nil
                    if let saved = store.saveImportedPlaylist(
                        title: title,
                        subtitle: subtitle.isEmpty ? tr(.songCountPlural(confirmed.count)) : subtitle,
                        sourceURL: sourceURL?.absoluteString,
                        sourcePlaylistId: collectionID == SpotifyLibrarySession.likedSongsCollectionID
                            ? nil : collectionID,
                        thumbnailUrl: thumbnailUrl ?? confirmed.first?.thumbnailUrl,
                        songs: confirmed
                    ) {
                        saveNotice = tr(.spotifyImportedNotice(saved.title, saved.tracks.count))
                    }
                } label: {
                    Label(tr(.spotifySaveImportedPlaylist), systemImage: "square.and.arrow.down")
                        .font(CollectionsType.titleSmall)
                }
                .buttonStyle(.bordered)
                .disabled(confirmed.isEmpty)
                .accessibilityIdentifier("spotifyLibrary.saveImport")
            }
        }
        .padding(.horizontal, CollectionsMetrics.gutter)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func trackRowView(
        _ row: SpotifyLibraryTrackRow,
        index: Int,
        collectionID: String,
        title: String
    ) -> some View {
        if row.sourceEntry.isUnavailableOnSource {
            VStack(alignment: .leading, spacing: 4) {
                rowHeader(
                    row.track,
                    badge: tr(.spotifyUnavailableOnSource),
                    badgeColor: .red
                )
            }
            .padding(.horizontal, CollectionsMetrics.gutter)
            .padding(.vertical, 10)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("spotifyLibrary.row.\(index)")
        } else {
            switch row.matched.status {
            case .matched(let song, _):
                let included = row.matched.selectedSong != nil
                HStack(alignment: .top, spacing: 12) {
                    Button {
                        session.toggleMatchedRow(id: row.id, in: collectionID)
                    } label: {
                        Image(systemName: included ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(included ? Color.accentColor : Color.secondary)
                            .padding(.top, 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("spotifyLibrary.toggle.\(index)")

                    Button {
                        guard let queue = session.playbackQueue(forRowID: row.id, in: collectionID) else { return }
                        model.player.play(
                            queue.songs,
                            startAt: queue.startAt,
                            source: QueueSource(title: title, type: .browse, id: collectionID)
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            rowHeader(
                                row.track,
                                badge: included ? tr(.spotifyMatchConfirmed) : tr(.spotifyMatchSkipped),
                                badgeColor: included ? .green : .secondary
                            )
                            Text(songDescription(song))
                                .font(CollectionsType.bodySmall)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("spotifyLibrary.play.\(index)")
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
                .padding(.vertical, 10)
                .accessibilityIdentifier("spotifyLibrary.row.\(index)")

            case .ambiguous(let candidates, _):
                VStack(alignment: .leading, spacing: 8) {
                    rowHeader(
                        row.track,
                        badge: row.matched.selectedSong == nil
                            ? tr(.spotifyChooseMatch) : tr(.spotifyMatchConfirmed),
                        badgeColor: row.matched.selectedSong == nil ? .orange : .green
                    )
                    ForEach(Array(candidates.enumerated()), id: \.element.videoId) { candidateIndex, candidate in
                        let selected = row.matched.selectedSong?.videoId == candidate.videoId
                        Button {
                            session.selectCandidate(
                                selected ? nil : candidate,
                                forRowID: row.id,
                                in: collectionID
                            )
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                Text(songDescription(candidate))
                                    .font(CollectionsType.bodySmall)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                selected ? Color.accentColor.opacity(0.14) : Color(.secondarySystemFill),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("spotifyLibrary.candidate.\(index).\(candidateIndex)")
                    }
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
                .padding(.vertical, 10)
                .accessibilityIdentifier("spotifyLibrary.row.\(index)")

            case .unmatched(let reason):
                VStack(alignment: .leading, spacing: 4) {
                    rowHeader(
                        row.track,
                        badge: unmatchedLabel(reason),
                        badgeColor: .red
                    )
                }
                .padding(.horizontal, CollectionsMetrics.gutter)
                .padding(.vertical, 10)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("spotifyLibrary.row.\(index)")
            }
        }
    }

    private func rowHeader(_ track: SpotifyTrack, badge: String, badgeColor: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(track.position + 1). \(track.title)")
                    .font(CollectionsType.title)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                let meta = [track.artist, track.album, track.durationText]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !meta.isEmpty {
                    Text(meta)
                        .font(CollectionsType.bodySmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(badge)
                .font(CollectionsType.labelSmall)
                .foregroundStyle(badgeColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(badgeColor.opacity(0.14), in: Capsule())
        }
    }

    private func songDescription(_ song: Song) -> String {
        [song.title, song.artist, song.albumName, song.durationText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func unmatchedLabel(_ reason: SpotifyUnmatchedReason) -> String {
        switch reason {
        case .noResults: return tr(.spotifyUnmatchedNoResults)
        case .lowConfidence: return tr(.spotifyUnmatchedLowConfidence)
        case .timedOut: return tr(.spotifyUnmatchedTimedOut)
        case .lookupFailed: return tr(.spotifyUnmatchedFailed)
        }
    }

    private func syncInitialPlaylistSelection() {
        guard let initialPlaylistId,
            initialPlaylistId != SpotifyLibrarySession.likedSongsCollectionID,
            selectedPlaylist == nil,
            let matched = session.playlists.first(where: { $0.id == initialPlaylistId })
        else { return }
        selectedTab = .playlists
        selectedPlaylist = matched
    }
}
