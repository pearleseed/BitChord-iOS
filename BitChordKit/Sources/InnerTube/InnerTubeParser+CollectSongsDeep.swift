import BitChordCore
import Foundation

extension InnerTubeParser {

    // MARK: - Generic / robust

    /// Walks the whole response collecting any `musicResponsiveListItemRenderer` that carries a
    /// videoId. Layout-agnostic, so it survives the differences between playlist, album, library
    /// and history pages. One row per video id, in the order each id was first seen, holding the
    /// last row read for it (Android's LinkedHashMap).
    static func collectSongsDeep(
        _ root: InnerTubeJSON, uploads: PrivateUploadContext = .empty
    ) -> [Song] {
        collectSongsDeep(root, uploads: uploads, keyBy: \.videoId)
    }

    /// Playlist continuations delivered via `onResponseReceivedActions` preserve distinct playlist
    /// occurrences (`setVideoId`) even when the same `videoId` appears multiple times.
    static func collectPlaylistContinuationSongs(
        _ root: InnerTubeJSON, uploads: PrivateUploadContext = .empty
    ) -> [Song] {
        collectSongsDeep(root, uploads: uploads, keyBy: playlistEntryIdentity)
    }

    static func playlistEntryIdentity(_ song: Song) -> String {
        if let setVideoId = song.setVideoId?.trimmingCharacters(in: .whitespacesAndNewlines), !setVideoId.isEmpty {
            return "set:\(setVideoId)"
        }
        return "vid:\(song.videoId)"
    }

    private static func collectSongsDeep(
        _ root: InnerTubeJSON, uploads: PrivateUploadContext, keyBy: (Song) -> String
    ) -> [Song] {
        var order: [String] = []
        var byKey: [String: Song] = [:]
        // A release's own rows are credited by its header, not one by one.
        let credit = pageCredit(root)
        func walk(_ node: InnerTubeJSON) {
            switch node {
            case .object(let object):
                if let renderer = object["musicResponsiveListItemRenderer"],
                    let song = parseResponsiveListItem(renderer, fallback: credit, uploads: uploads)
                {
                    let key = keyBy(song)
                    let previous = byKey.updateValue(song, forKey: key)
                    if previous == nil { order.append(key) }
                }
                for value in object.values { walk(value) }
            case .array(let array):
                for value in array { walk(value) }
            default:
                break
            }
        }
        walk(root)
        return order.compactMap { byKey[$0] }
    }

    /// A playlist page's own tracks, the ones YouTube suggests adding, and the token for the rest.
    public struct PlaylistShelfPage: Hashable, Sendable {
        public var songs: [Song]
        public var suggested: [Song]
        public var continuation: String?
    }

    /// A playlist page's own track list, scoped rather than walked — plus whatever YouTube offers
    /// alongside it to round the playlist out.
    ///
    /// A playlist the account owns can carry a "Suggestions" shelf below the list actually built by
    /// hand. Its continuation lands as a plain `sectionListContinuation` carrying a
    /// `musicShelfRenderer` titled "Suggestions", structurally unrelated to the shelf the real tracks
    /// came from, so the scope here is the whole secondary column (or, for a continuation response,
    /// the whole `continuationContents`). What tells a suggested row from a real one is which shelf
    /// it sits in. ``collectSongsDeep(_:)`` has no notion of any of this, so a plain walk reads
    /// suggestions as songs the user added.
    ///
    /// Returns nil off a page with nothing playlist-shaped in scope (an album, say, or a
    /// continuation delivered as `onResponseReceivedActions`), so callers fall back to the generic
    /// walk.
    static func parsePlaylistShelf(
        _ root: InnerTubeJSON, uploads: PrivateUploadContext = .empty
    ) -> PlaylistShelfPage? {
        guard
            let scope = root.o("continuationContents")
                ?? root.o("contents").o("twoColumnBrowseResultsRenderer").o("secondaryContents")
        else { return nil }
        let playlistScope =
            scope.o("musicPlaylistShelfContinuation")
            ?? collectRenderers(scope, "musicPlaylistShelfRenderer").first
        let suggestionShelves = collectRenderers(scope, "musicShelfRenderer")
            .filter { $0.o("title").runs() == "Suggestions" }
        if playlistScope == nil && suggestionShelves.isEmpty { return nil }

        let credit = pageCredit(root)
        let songs =
            playlistScope.map { playlist in
                collectRenderers(playlist, "musicResponsiveListItemRenderer")
                    .compactMap { parseResponsiveListItem($0, fallback: credit, uploads: uploads) }
                    .distinct(by: playlistEntryIdentity)
            } ?? []
        let known = Set(songs.map(\.videoId))
        let suggested =
            suggestionShelves
            .flatMap { collectRenderers($0, "musicResponsiveListItemRenderer") }
            .compactMap { parseResponsiveListItem($0, fallback: credit, uploads: uploads) }
            .filter { !known.contains($0.videoId) }
            .distinct(by: \.videoId)
        // The "Suggestions" shelf's own continuation reloads it with a fresh batch rather than
        // paging it (see its "Refresh" button, wired to a `reloadContinuationData` token). Only the
        // playlist shelf's own continuation means more real tracks.
        let token = playlistScope.flatMap { playlist in
            collectRenderers(playlist, "continuationItemRenderer").first
                .o("continuationEndpoint").o("continuationCommand").s("token")
                ?? collectRenderers(playlist, "nextContinuationData").first.s("continuation")
        }
        return PlaylistShelfPage(songs: songs, suggested: suggested, continuation: token)
    }

    /// One page of saved library cards, plus the token for the next page.
    public struct LibraryItemPage: Hashable, Sendable {
        public var items: [ShelfItem]
        public var continuation: String?
    }

    /// The cards on a library feed — saved playlists, albums, artists, podcasts.
    ///
    /// Library pages remember whether the account last used the grid or the list view, and serve
    /// `musicTwoRowItemRenderer` cards for one and `musicResponsiveListItemRenderer` rows for the
    /// other, so both are read.
    static func parseLibraryItems(_ root: InnerTubeJSON) -> [ShelfItem] {
        parseLibraryItemPage(root).items
    }

    static func parseLibraryItemPage(_ root: InnerTubeJSON) -> LibraryItemPage {
        var order: [String] = []
        var byId: [String: ShelfItem] = [:]
        func keep(_ key: String, _ item: ShelfItem) {
            guard byId[key] == nil else { return }
            byId[key] = item
            order.append(key)
        }
        for renderer in collectRenderers(root, "musicTwoRowItemRenderer") {
            guard let item = parseTwoRowItem(renderer), let browseId = item.browseId else { continue }
            keep(browseId, item)
        }
        for renderer in collectRenderers(root, "musicResponsiveListItemRenderer") {
            guard let item = parseBrowseItem(renderer) else { continue }
            keep(
                item.browseId,
                ShelfItem(
                    title: item.title, subtitle: item.subtitle, thumbnailUrl: item.thumbnailUrl, videoId: nil,
                    browseId: item.browseId))
        }
        return LibraryItemPage(items: order.compactMap { byId[$0] }, continuation: continuationToken(root))
    }

    /// Token for the next page of a paged response, or nil once it has run out. Both the modern
    /// `continuationItemRenderer` and the older `continuations` array are in circulation, sometimes
    /// within the same account.
    static func continuationToken(_ root: InnerTubeJSON) -> String? {
        if let token = collectRenderers(root, "continuationItemRenderer").first
            .o("continuationEndpoint").o("continuationCommand").s("token")
        {
            return token
        }
        return collectRenderers(root, "nextContinuationData").first.s("continuation")
    }

    // MARK: - Renderers

    /// One track row. `fallback` is what the page it came from is billed to — see pageCredit — and
    /// is used only where the row itself says nothing.
    static func parseResponsiveListItem(
        _ renderer: InnerTubeJSON?,
        fallback: Credits = Credits(),
        uploads: PrivateUploadContext = .empty
    ) -> Song? {
        guard let renderer, let videoId = trackID(renderer), !videoId.isBlankText else { return nil }
        let columns = renderer.a("flexColumns") ?? []
        let title = columns.first.o("musicResponsiveListItemFlexColumnRenderer").o("text").runs()
        if title.isBlankText { return nil }

        let subtitleRuns =
            columns.element(at: 1).o("musicResponsiveListItemFlexColumnRenderer").o("text").a("runs") ?? []
        let subtitle = subtitleRuns.map { $0.s("text") ?? "" }.joined()
        let parts = subtitle.splitText(" • ").filter { !$0.isBlankText }
        // A search row states its runtime in the subtitle; an album's own rows do not — the release
        // is billed once in the header and the per-track duration sits in a `fixedColumns` entry off
        // to the right instead. Without it, lyrics matching falls back to title and artist alone
        // against providers that key on runtime, and version matching loses the one check that
        // separates the album cut from the extended mix beside it.
        let duration =
            parts.last.flatMap { Patterns.duration.matches($0) ? $0 : nil }
            ?? (renderer.a("fixedColumns") ?? []).lazy.compactMap { column -> String? in
                let text = column.o("musicResponsiveListItemFixedColumnRenderer").o("text").runs()
                return Patterns.duration.matches(text) ? text : nil
            }.first
        // On the "All" tab the first segment is the row type ("Song", "Video"), not the artist — skip
        // those so the subtitle reads like a credit.
        let rowType = parts.first { typeWords.contains($0.lowercased()) }?.lowercased()
        // A track row on an album lists its play count where a search row lists the artist, so a
        // segment that reads as a tally is no credit.
        let artist = parts.first {
            !Patterns.duration.matches($0) && !typeWords.contains($0.lowercased()) && !Patterns.tally.matches($0)
        }

        // The artist/album names in the subtitle carry browse endpoints; pull them out so the
        // long-press menu can open those pages.
        let credits = creditsOf(
            columns.flatMap {
                $0.o("musicResponsiveListItemFlexColumnRenderer").o("text").a("runs") ?? []
            })
        let creditedArtists = artistNamesFromRuns(subtitleRuns)

        let thumbnails = renderer.o("thumbnail").o("musicThumbnailRenderer").o("thumbnail").a("thumbnails")

        return Song(
            videoId: videoId,
            title: title,
            // Preserve the whole artist segment even when only some of its names link to artist
            // pages. The "All" tab can list only "Song • 4:30" instead, and an album's own rows can
            // carry no credit at all, so retain the linked and page-level fallbacks.
            artist: creditedArtists
                ?? credits.artistName.flatMap { $0.isBlankText ? nil : $0 }
                ?? artist
                ?? fallback.artistName
                ?? "Unknown artist",
            thumbnailUrl: thumbnails.bestThumbnail(),
            durationText: duration,
            artistId: credits.artistId ?? fallback.artistId,
            albumId: credits.albumId ?? fallback.albumId,
            albumName: credits.albumName ?? fallback.albumName,
            // The row type word is the clean signal when present ("All" tab); otherwise a
            // music-video upload gives itself away with widescreen art where a catalogue track has
            // square album cover art.
            isVideo: rowType == "video" || thumbnails.isNotSquare(),
            privateUploadOwner: uploads.owner(for: videoId, isUploadRow: isPrivateUpload(renderer)),
            // Only playlist rows carry one; on an album or a search hit this is simply absent, which
            // is what makes "remove from playlist" offer itself exactly where it means something.
            setVideoId: renderer.o("playlistItemData").s("playlistSetVideoId"),
            isExplicit: hasExplicitBadge(renderer)
        )
    }

    /// The promoted result at the top of an unfiltered search is a `musicCardShelfRenderer`. Unlike
    /// the rows below it, its playable id and credits are placed directly on the card, so it would
    /// otherwise vanish from the All tab while remaining first in the Songs tab.
    static func parseCardShelfSong(
        _ renderer: InnerTubeJSON, uploads: PrivateUploadContext = .empty
    ) -> Song? {
        guard let videoId = renderer.o("onTap").o("watchEndpoint").s("videoId") else { return nil }
        let title = renderer.o("title").runs()
        if title.isBlankText { return nil }

        let subtitleRuns = renderer.o("subtitle").a("runs") ?? []
        let subtitle = subtitleRuns.map { $0.s("text") ?? "" }.joined()
        let parts = subtitle.splitText(" • ").filter { !$0.isBlankText }
        let duration = parts.last.flatMap { Patterns.duration.matches($0) ? $0 : nil }
        let rowType = parts.first { typeWords.contains($0.lowercased()) }?.lowercased()
        let credits = creditsOf(subtitleRuns)
        let creditedArtists = artistNamesFromRuns(subtitleRuns)
        let artist = parts.first {
            !Patterns.duration.matches($0) && !typeWords.contains($0.lowercased()) && !Patterns.tally.matches($0)
        }
        let thumbnails = renderer.o("thumbnail").o("musicThumbnailRenderer").o("thumbnail").a("thumbnails")

        return Song(
            videoId: videoId,
            title: title,
            artist: creditedArtists
                ?? credits.artistName.flatMap { $0.isBlankText ? nil : $0 }
                ?? artist
                ?? "Unknown artist",
            thumbnailUrl: thumbnails.bestThumbnail(),
            durationText: duration,
            artistId: credits.artistId,
            albumId: credits.albumId,
            albumName: credits.albumName,
            isVideo: rowType == "video" || thumbnails.isNotSquare(),
            privateUploadOwner: uploads.owner(for: videoId, isUploadRow: isPrivateUpload(renderer)),
            isExplicit: hasExplicitBadge(renderer["subtitleBadges"])
        )
    }

    /// Who the rows inside a promoted card are by, or nil if the card isn't one that bills them.
    ///
    /// An artist card is a header with a track list under it, the same shape a release page has:
    /// searching "mc stan" promotes the artist and hangs three of their songs off the card, and those
    /// rows say only "Song • 3:16" — the credit is on the card, stated once.
    ///
    /// Only artist cards, which is why this reads `onTap` rather than the subtitle. A song or video
    /// card's rows are *related* uploads rather than its own — "Shape of You" promotes the track and
    /// lists a dance cover under it, by other people entirely — so lending them the card's credit
    /// would put the wrong name on rows that are not missing one to begin with.
    static func cardShelfCredit(_ card: InnerTubeJSON) -> Credits? {
        guard let endpoint = card.o("onTap").o("browseEndpoint"), pageTypeOf(endpoint).contains("ARTIST") else {
            return nil
        }
        let name = card.o("title").runs()
        if name.isBlankText { return nil }
        // Deliberately no album: the card says who the song is by and nothing about which release
        // it came off, and a guess there would show up as a wrong "go to album".
        return Credits(artistId: endpoint.s("browseId"), artistName: name)
    }

    /// Artist, album and playlist cards use the same promoted-search container as a song.
    static func parseCardShelfBrowse(_ renderer: InnerTubeJSON) -> BrowseItem? {
        guard let endpoint = renderer.o("onTap").o("browseEndpoint"), let browseId = endpoint.s("browseId") else {
            return nil
        }
        let title = renderer.o("title").runs()
        if title.isBlankText { return nil }
        let subtitle = renderer.o("subtitle").runs()
        if Patterns.videoWord.containsMatch(in: title) || Patterns.videoWord.containsMatch(in: subtitle) { return nil }
        return BrowseItem(
            browseId: browseId,
            title: title,
            subtitle: subtitle,
            thumbnailUrl: renderer.o("thumbnail").o("musicThumbnailRenderer").o("thumbnail").a("thumbnails")
                .bestThumbnail(),
            type: browseType(forPageType: pageTypeOf(endpoint))
        )
    }
}
