import BitChordCore
import Foundation

extension YTMusicRepository {

    // MARK: - Account

    /// Signed-in profile for the settings header.
    public func account() async throws -> Account {
        try await call("account") { try await Self.readAccount(from: self.client) }
    }

    static func readAccount(from client: InnerTubeClient) async throws -> Account {
        guard let account = InnerTubeParser.parseAccount(try await client.accountMenu()) else {
            throw InnerTubeError.missingData("No account details")
        }
        return account
    }

    /// The channels this login can act as — its own, plus any brand channels.
    ///
    /// Two endpoints are asked in turn because either can come back with no `accountItem` at all, and
    /// the two do not fail together. An empty list from the first is not an answer — it is a shape
    /// the parser didn't recognise — so it is treated the same as a failure.
    public func accountChannels() async throws -> [AccountChannel] {
        try await call("channels") {
            do {
                let viaInnertube = InnerTubeParser.parseAccountChannels(try await self.client.accountsList())
                if !viaInnertube.isEmpty { return viaInnertube }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                DebugLog.w(Self.log, "accounts_list unavailable: \(error.localizedDescription)")
            }
            return InnerTubeParser.parseAccountChannels(try await self.client.accountSwitcher())
        }
    }

    /// The whole library in one shot — requires a signed-in session.
    ///
    /// YouTube Music has no single "my library" feed: Liked Music is the `LM` auto-playlist, library
    /// songs are a separate feed, and every saved collection has its own browse id. They're fetched
    /// in parallel, and a feed that fails or is simply empty is dropped rather than failing the page.
    ///
    /// Liked Music is read one page at a time: the first page fills the Library tab and seeds
    /// ``LikeState``; the rest is synced in the background with ``syncLikedMusic(from:loadNext:)``
    /// using ``LibraryPage/likedContinuation``, so a liked track past the first page still reads as
    /// liked without holding this page open.
    public func library() async throws -> LibraryPage {
        let generation = await ratings.generation
        return try await call("library") {
            async let liked = try? self.browseSongs(browseId: Self.likedMusicBrowseId)
            async let added = (try? self.songsPaged(Self.librarySongsBrowseId)) ?? []
            let shelves = await withTaskGroup(of: (Int, HomeShelf).self) { group -> [HomeShelf] in
                for (index, feed) in Self.libraryFeeds.enumerated() {
                    group.addTask {
                        (index, HomeShelf(title: feed.title, items: (try? await self.itemsPaged(feed.browseId)) ?? []))
                    }
                }
                var collected: [(Int, HomeShelf)] = []
                for await result in group { collected.append(result) }
                return collected.sorted { $0.0 < $1.0 }.map(\.1).filter { !$0.items.isEmpty }
            }
            let likedPage = await liked
            let likedSongs = likedPage?.songs ?? []
            let likedIds = Set(likedSongs.map(\.videoId))
            guard await self.seedLiked(likedIds, generation: generation) else { throw CancellationError() }
            return LibraryPage(
                likedSongs: likedSongs,
                // Thumbs-up'd tracks are also in the library feed; only what Liked Music doesn't
                // already cover is worth a second section.
                librarySongs: await added.filter { !likedIds.contains($0.videoId) },
                shelves: shelves,
                likedContinuation: likedPage?.continuation
            )
        }
    }

    /// Finishes syncing the liked collection into ``LikeState``, following `firstToken` page by page
    /// until the feed runs dry.
    ///
    /// Deliberately unbounded, unlike ``maxPages``: it seeds only video ids, so a long Liked Music
    /// library stays cheap, and stopping at a page cap would leave every liked track past that page
    /// reading as "not liked" (kushagrasinghx/BitChord#219). Guards only against a token repeating: a page
    /// pointing back at one already read would otherwise spin forever. A failed page (nil) ends the
    /// sync quietly; cancellation stops it before the next page is seeded.
    ///
    /// - Parameter loadNext: reads one page; defaults to ``moreSongs(token:)`` with failures read as
    ///   the end of the feed. Injectable so the loop is testable.
    public func syncLikedMusic(
        from firstToken: String?,
        loadNext: (@Sendable (String) async -> SongPage?)? = nil
    ) async {
        guard let firstToken else { return }
        let generation = await ratings.generation
        let load = loadNext ?? { [self] token in try? await self.moreSongs(token: token) }
        var seen = Set<String>()
        var next: String? = firstToken
        while let token = next, seen.insert(token).inserted {
            guard let page = await load(token) else { return }
            if Task.isCancelled { return }
            guard await seedLiked(Set(page.songs.map(\.videoId)), generation: generation) else { return }
            next = page.continuation
        }
    }

    @MainActor private var ratings: LikeState { likeState ?? .shared }

    @MainActor private func seedLiked(_ ids: Set<String>, generation: Int) -> Bool {
        guard ratings.generation == generation, !Task.isCancelled else { return false }
        ratings.seedLiked(ids)
        return true
    }

    /// The playlists a track can be added to. Paged, because accounts with long playlist collections
    /// otherwise lose everything past YouTube's first library-feed response.
    public func userPlaylists() async throws -> [UserPlaylist] {
        try await call("playlists") {
            InnerTubeParser.parseUserPlaylists(try await self.itemsPaged(Self.libraryPlaylistsBrowseId))
        }
    }

    /// Every playlist in the library, Liked Music and saved playlists included (first page).
    public func libraryPlaylists() async throws -> [ShelfItem] {
        try await call("libraryPlaylists") {
            InnerTubeParser.parseLibraryItems(try await self.client.browse(Self.libraryPlaylistsBrowseId))
        }
    }

    /// Every card behind a feed or "more" browse id (an artist's full Albums or Singles shelf, a
    /// library feed), following continuations up to ``maxPages`` — the "Show all" page.
    public func shelfItems(browseId: String, params: String? = nil) async throws -> [ShelfItem] {
        try await call("items:\(browseId)") { try await self.itemsPaged(browseId, params: params) }
    }

    // MARK: - Pages

    /// One page of a browse feed's tracks, and the token for the page after it.
    public struct SongPage: Hashable, Sendable {
        public var songs: [Song]
        public var continuation: String?
        /// Only ever non-empty for a playlist page — see ``InnerTubeParser/parsePlaylistShelf(_:)``.
        public var suggested: [Song]
        /// Whether the release is in the library. Only the first page can answer — a continuation
        /// carries rows and nothing else — so it is nil from ``moreSongs(token:)`` and must not
        /// overwrite what ``browseSongs(browseId:)`` established.
        public var library: LibraryState?
        /// Whether this page's playlist is one the account made rather than saved. Nil for an album,
        /// a continuation, or a page that doesn't say.
        public var owned: Bool?
        /// What the page calls itself — needed by callers that opened it with nothing but a browse
        /// id (a tapped link). Nil on a continuation.
        public var header: InnerTubeParser.BrowseHeader?
        /// The editorial blurb for the release, when it has one. Nil on a continuation.
        public var description: String?

        public init(
            songs: [Song],
            continuation: String?,
            suggested: [Song] = [],
            library: LibraryState? = nil,
            owned: Bool? = nil,
            header: InnerTubeParser.BrowseHeader? = nil,
            description: String? = nil
        ) {
            self.songs = songs
            self.continuation = continuation
            self.suggested = suggested
            self.library = library
            self.owned = owned
            self.header = header
            self.description = description
        }
    }

    /// The first page of an album/playlist's tracks, and nothing more. Following every continuation
    /// before returning meant a long playlist spent up to ten round trips on a spinner; the rest
    /// arrives through ``moreSongs(token:)`` behind a page that is already being read.
    public func browseSongs(browseId: String) async throws -> SongPage {
        try await call("browse:\(browseId)") {
            let (response, uploads) = try await self.client.browseWithUploads(browseId)
            var page =
                browseId.hasPrefix("MPREb")
                ? try await self.albumPage(response, uploads: uploads)
                : Self.page(of: response, uploads: uploads)
            // Only a playlist has an owner in the sense that matters, and only its own first
            // response can be asked.
            if browseId.hasPrefix("VL") { page.owned = InnerTubeParser.parsePlaylistOwned(response) }
            return page
        }
    }

    /// Joins an album's metadata page to its authoritative track listing. Catalogue album pages
    /// sometimes carry only a handful of preview rows; their header play action names a backing
    /// playlist containing every track, so songs and paging come from there while the richer album
    /// header and controls come from the album response.
    private func albumPage(
        _ albumResponse: InnerTubeJSON, uploads: PrivateUploadContext
    ) async throws -> SongPage {
        let metadata = Self.page(of: albumResponse, uploads: uploads)
        guard let playlistId = InnerTubeParser.parseAlbumPlaylistId(albumResponse) else { return metadata }
        let (tracksResponse, tracksUploads) = try await client.browseWithUploads("VL\(playlistId.removingPrefix("VL"))")
        var tracks = Self.page(of: tracksResponse, uploads: tracksUploads)
        tracks.library = metadata.library
        tracks.header = metadata.header
        tracks.description = metadata.description
        return tracks
    }

    /// The page ``SongPage/continuation`` points at.
    public func moreSongs(token: String) async throws -> SongPage {
        try await call("browse:more") {
            let (response, uploads) = try await self.client.browseContinuationWithUploads(token)
            return Self.page(of: response, uploads: uploads)
        }
    }

    /// Whether `browseId` is a playlist the account made — asked on its own by whatever needs it
    /// without a page open (holding a playlist card offers Rename and Delete, and the card itself
    /// cannot say whether either applies).
    public func playlistOwned(browseId: String) async throws -> Bool? {
        try await call("owner:\(browseId)") {
            InnerTubeParser.parsePlaylistOwned(try await self.client.browse(browseId))
        }
    }

    /// Moves one playlist entry (`setVideoId`) before `beforeSetVideoId`, or to the end when nil.
    public func movePlaylistItem(playlistId: String, setVideoId: String, beforeSetVideoId: String?) async throws {
        try await call("playlist:move") {
            try await self.client.movePlaylistItem(
                playlistId: playlistId, setVideoId: setVideoId, beforeSetVideoId: beforeSetVideoId)
        }
    }

    /// Reorders an owned playlist by applying the minimal LIS move plan sequentially.
    ///
    /// On a non-cancellation failure mid-sequence (partial server save) or refusal, automatically
    /// refetches the authoritative playlist order across all pages and surfaces ``PlaylistReorderError``.
    public func reorderPlaylist(
        playlistId: String,
        originalSetVideoIds: [String],
        desiredSetVideoIds: [String]
    ) async throws {
        let moves = PlaylistMoves.plan(original: originalSetVideoIds, desired: desiredSetVideoIds)
        guard !moves.isEmpty else { return }
        for (completedCount, move) in moves.enumerated() {
            do {
                try await movePlaylistItem(
                    playlistId: playlistId,
                    setVideoId: move.setVideoId,
                    beforeSetVideoId: move.movedSetVideoIdSuccessor)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let browseId = playlistId.hasPrefix("VL") ? playlistId : "VL\(playlistId)"
                let refreshed = try? await playlistEntries(browseId: browseId)
                throw PlaylistReorderError(
                    completedMoves: completedCount,
                    totalMoves: moves.count,
                    underlyingDescription: error.localizedDescription,
                    refreshedSongs: refreshed
                )
            }
        }
    }

    /// Reads every page of a playlist (including duplicate `videoId` rows that carry distinct
    /// `setVideoId`s) without swallowing continuation failures.
    public func playlistEntries(browseId: String) async throws -> [Song] {
        var order: [String] = []
        var byKey: [String: Song] = [:]
        func append(_ songs: [Song]) {
            for song in songs {
                let key = InnerTubeParser.playlistEntryIdentity(song)
                if byKey.updateValue(song, forKey: key) == nil {
                    order.append(key)
                }
            }
        }

        let first = try await browseSongs(browseId: browseId)
        append(first.songs)
        var seenTokens = Set<String>()
        var nextToken = first.continuation?.trimmingCharacters(in: .whitespacesAndNewlines)
        while let token = nextToken, !token.isEmpty, seenTokens.insert(token).inserted {
            try Task.checkCancellation()
            let page = try await moreSongs(token: token)
            append(page.songs)
            nextToken = page.continuation?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return order.compactMap { byKey[$0] }
    }

    static func page(of response: InnerTubeJSON, uploads: PrivateUploadContext = .empty) -> SongPage {
        let library = InnerTubeParser.parseLibraryState(response)
        let header = InnerTubeParser.parseBrowseHeader(response)
        // A playlist page is scoped to its own shelf so its suggestions never read as songs the user
        // added. Anything else (album, library, history, or a continuation delivered as
        // onResponseReceivedActions) falls back to the layout-agnostic walk.
        if let shelf = InnerTubeParser.parsePlaylistShelf(response, uploads: uploads) {
            return SongPage(
                songs: shelf.songs, continuation: shelf.continuation, suggested: shelf.suggested, library: library,
                header: header)
        }
        let songs =
            response.a("onResponseReceivedActions") != nil
            ? InnerTubeParser.collectPlaylistContinuationSongs(response, uploads: uploads)
            : InnerTubeParser.collectSongsDeep(response, uploads: uploads).distinct(by: \.videoId)
        return SongPage(
            // One response can name the same track twice — an album page with a "you might also
            // like" shelf, say.
            songs: songs,
            continuation: InnerTubeParser.continuationToken(response),
            library: library,
            header: header,
            description: InnerTubeParser.parseDescription(response)
        )
    }

    /// The complete track listing behind an album or playlist browse id — for callers that act on
    /// all of it at once ("Add to queue" on a card whose page was never opened). Queueing the first
    /// hundred rows of a three-hundred-track playlist and calling it the playlist would be a quieter
    /// kind of wrong than failing outright.
    public func allSongs(browseId: String) async throws -> [Song] {
        try await call("all:\(browseId)") {
            let songs = try await self.songsPaged(browseId)
            if songs.isEmpty { throw InnerTubeError.missingData("No tracks here") }
            return songs
        }
    }

    /// Every track behind a browse id, following continuations up to ``maxPages``. A failed page
    /// keeps whatever was already collected.
    func songsPaged(_ browseId: String) async throws -> [Song] {
        var order: [String] = []
        var byKey: [String: Song] = [:]
        let isPlaylist = browseId.hasPrefix("VL")
        var (response, uploads) = try await client.browseWithUploads(browseId)
        if browseId.hasPrefix("MPREb"), let playlistId = InnerTubeParser.parseAlbumPlaylistId(response) {
            (response, uploads) = try await client.browseWithUploads("VL\(playlistId.removingPrefix("VL"))")
        }
        var seen = Set<String>()
        var page = 1
        while true {
            // Same shelf-scoping as page(of:): a playlist (Liked Music and the library songs feed
            // included) is read from its own shelf so a trailing suggestions shelf never joins in.
            let shelf = InnerTubeParser.parsePlaylistShelf(response, uploads: uploads)
            let pageSongs =
                shelf?.songs
                ?? (isPlaylist
                    ? InnerTubeParser.collectPlaylistContinuationSongs(response, uploads: uploads)
                    : InnerTubeParser.collectSongsDeep(response, uploads: uploads))
            for song in pageSongs {
                let key = isPlaylist ? InnerTubeParser.playlistEntryIdentity(song) : song.videoId
                let previous = byKey.updateValue(song, forKey: key)
                if previous == nil { order.append(key) }
            }
            guard let token = shelf?.continuation ?? InnerTubeParser.continuationToken(response),
                seen.insert(token).inserted,
                page < Self.maxPages
            else { break }
            page += 1
            guard let next = try? await client.browseContinuationWithUploads(token) else { break }
            try Task.checkCancellation()
            (response, uploads) = next
        }
        return order.compactMap { byKey[$0] }
    }

    /// Every saved library card behind a feed browse id, following continuations. Library shelves
    /// often stop at about twenty-five rows unless their continuation is followed; these are
    /// background loads, so collecting the full bounded set beats a shelf that looks complete and
    /// silently is not.
    func itemsPaged(_ browseId: String, params: String? = nil) async throws -> [ShelfItem] {
        var order: [String] = []
        var byKey: [String: ShelfItem] = [:]
        var response = try await client.browse(browseId, params: params)
        var seen = Set<String>()
        var page = 1
        while true {
            let parsed = InnerTubeParser.parseLibraryItemPage(response)
            for item in parsed.items {
                let key = item.browseId ?? item.videoId ?? "\(item.title)\n\(item.subtitle)"
                if byKey[key] == nil {
                    byKey[key] = item
                    order.append(key)
                }
            }
            guard let token = parsed.continuation, seen.insert(token).inserted, page < Self.maxPages else { break }
            page += 1
            guard let next = try? await client.browseContinuation(token) else { break }
            try Task.checkCancellation()
            response = next
        }
        return order.compactMap { byKey[$0] }
    }
}

/// Error surfaced when a sequential playlist reorder fails mid-way or is refused by YouTube Music.
public struct PlaylistReorderError: LocalizedError, Hashable, Sendable {
    public var completedMoves: Int
    public var totalMoves: Int
    public var underlyingDescription: String
    public var refreshedSongs: [Song]?

    public init(
        completedMoves: Int,
        totalMoves: Int,
        underlyingDescription: String,
        refreshedSongs: [Song]?
    ) {
        self.completedMoves = completedMoves
        self.totalMoves = totalMoves
        self.underlyingDescription = underlyingDescription
        self.refreshedSongs = refreshedSongs
    }

    public var errorDescription: String? { underlyingDescription }
}
