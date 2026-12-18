import BitChordCore
import Foundation

extension YTMusicRepository {

    // MARK: - Home

    /// The core personalised feed, with FEmusic_home's own continuation for ``moreHome(token:)``.
    /// Deliberately independent from the optional shelves below, so it can be painted immediately.
    /// Signed in, the continuation keeps paging into mood mixes and more personalised shelves;
    /// signed out it comes back empty.
    public func home() async throws -> HomeFeed {
        try await call("home") {
            let home = try await self.client.browseHome()
            return HomeFeed(
                shelves: InnerTubeParser.parseHome(home), continuation: InnerTubeParser.continuationToken(home))
        }
    }

    /// "Recently played", rendered independently at the top of the Home page. Nil signed out, and
    /// when the history is empty.
    public func homeRecentlyPlayed() async throws -> HomeShelf? {
        try await call("home:recent") { try await self.recentlyPlayed() }
    }

    /// Extra Home shelves, independently fetchable so each can appear as soon as it arrives.
    public func homeSupplement(browseId: String) async throws -> [HomeShelf] {
        try await call("home:\(browseId)") { try await self.shelves(of: browseId) }
    }

    /// More Home shelves past ``home()``'s first page, following FEmusic_home's own continuation.
    /// "Recently played" and the supplements are one-shot and don't participate.
    public func moreHome(token: String) async throws -> HomeFeed {
        try await call("home:more") {
            let response = try await self.client.browseContinuation(token)
            return HomeFeed(
                shelves: InnerTubeParser.parseHomeContinuation(response),
                continuation: InnerTubeParser.continuationToken(response)
            )
        }
    }

    /// The lead shelf: the account's listening history, newest first.
    ///
    /// YouTube's home already carries a "Listen again", but it ranks by how *often* something has
    /// been played rather than how recently, so it keeps leading with last month's favourites for
    /// days after a change of mood. The history feed reflects a play the moment it's registered.
    private func recentlyPlayed() async throws -> HomeShelf? {
        let songs: [Song]
        if await client.isSignedIn {
            songs = (try? await fetchHistory()) ?? []
        } else {
            songs = []
        }
        let recent = Array(songs.distinct(by: \.videoId).prefix(Self.recentLimit))
        if recent.isEmpty { return nil }
        return HomeShelf(
            title: Self.recentTitle,
            items: recent.map {
                ShelfItem(
                    title: $0.title, subtitle: $0.artist, thumbnailUrl: $0.thumbnailUrl, videoId: $0.videoId,
                    browseId: nil, isVideo: $0.isVideo)
            }
        )
    }

    /// The raw fetch behind the recents shelf and ``history()``: one row per track, newest first.
    /// A track played three times today is three rows in the feed; the dedupe costs the times, which
    /// is fine for "what you have been listening to".
    private func fetchHistory() async throws -> [Song] {
        let (response, uploads) = try await client.browseWithUploads(Self.historyBrowseId)
        return InnerTubeParser.collectSongsDeep(response, uploads: uploads).distinct(by: \.videoId)
    }

    /// The account's listening history, in the order YouTube Music keeps it — the page opened when
    /// the recents shelf's twenty is not enough.
    public func history() async throws -> [Song] {
        try await call("history") { try await self.fetchHistory() }
    }

    /// Account listening history for the Recents feed (CarPlay's browse tree); empty signed out.
    public func recents() async throws -> [Song] {
        try await call("recents") {
            if await self.client.isSignedIn, let history = try? await self.fetchHistory(), !history.isEmpty {
                return history
            }
            return []
        }
    }

    /// Recommended discovery tracks for Quick Picks, excluding `excludedIds` (the recents).
    ///
    /// Tried in order until something is left: a "quick picks"/"mix"/"recommend" shelf on Home; every
    /// Home shelf but the first and anything history-flavoured; any Home track; New releases; and
    /// finally whatever was found even if all of it was excluded.
    public func quickPicks(excluding excludedIds: Set<String> = []) async throws -> [Song] {
        try await call("quickPicks") {
            let shelves = (try? await self.client.browse("FEmusic_home")).map(InnerTubeParser.parseHome) ?? []
            func songs(_ shelves: [HomeShelf], excluding: Set<String>) -> [Song] {
                shelves.flatMap { shelf in
                    shelf.items.compactMap { item -> Song? in
                        guard let id = item.videoId, !excluding.contains(id) else { return nil }
                        return Song(
                            videoId: id, title: item.title, artist: InnerTubeParser.artistFromSubtitle(item.subtitle),
                            thumbnailUrl: item.thumbnailUrl)
                    }
                }
            }
            if let shelf = shelves.first(where: { shelf in
                ["quick", "pick", "mix", "recommend"].contains {
                    shelf.title.range(of: $0, options: .caseInsensitive) != nil
                }
            }) {
                let picks = songs([shelf], excluding: excludedIds)
                if !picks.isEmpty { return picks }
            }
            let candidates =
                shelves.count > 1
                ? shelves.dropFirst().filter { shelf in
                    !["recent", "history", "listen again"].contains {
                        shelf.title.range(of: $0, options: .caseInsensitive) != nil
                    }
                }
                : shelves
            let fromHome = songs(Array(candidates), excluding: excludedIds).distinct(by: \.videoId)
            if !fromHome.isEmpty { return fromHome }

            let allHome = songs(shelves, excluding: []).distinct(by: \.videoId)
            let unique = allHome.filter { !excludedIds.contains($0.videoId) }
            if !unique.isEmpty { return unique }

            let explore = (try? await self.shelves(of: "FEmusic_new_releases")) ?? []
            let fromExplore = songs(explore, excluding: excludedIds).distinct(by: \.videoId)
            if !fromExplore.isEmpty { return fromExplore }

            return allHome.isEmpty ? fromExplore : allHome
        }
    }

    func shelves(of browseId: String) async throws -> [HomeShelf] {
        InnerTubeParser.parseHome(try await client.browse(browseId))
    }

    // MARK: - Explore

    /// The server-defined mood and genre categories shown on Explore.
    public func moodAndGenres() async throws -> [MoodGenreSection] {
        try await call("moods-and-genres") {
            InnerTubeParser.parseMoodAndGenres(try await self.client.browse("FEmusic_moods_and_genres"))
        }
    }

    /// The playlist shelves behind one mood/genre category. Cached: the result also supplies the
    /// category tile's artwork, so a tap on a category whose cover already appeared costs nothing.
    public func moodGenreShelves(browseId: String, params: String?) async throws -> [HomeShelf] {
        let key = "\(browseId):\(params ?? "")"
        if let cached = await caches.moodGenre(key) { return cached }
        let shelves = try await call("mood-genre:\(browseId)") {
            InnerTubeParser.parseHome(try await self.client.browse(browseId, params: params))
        }
        await caches.storeMoodGenre(shelves, for: key)
        return shelves
    }

    /// A category card borrows the first real cover from the playlists it opens.
    public func moodGenreArtwork(browseId: String, params: String?) async throws -> String? {
        try await moodGenreShelves(browseId: browseId, params: params)
            .lazy.flatMap(\.items).compactMap(\.thumbnailUrl).first
    }

    // MARK: - Search

    /// Fetches only the first search page. Publishing it immediately keeps search responsive; the
    /// UI asks ``searchContinuation(token:filter:)`` for later pages as the list nears its end.
    public func searchPage(query: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage {
        try await call("search:\(filter.rawValue)") {
            let (response, uploads) = try await self.client.searchWithUploads(query, params: filter.params)
            return Self.deduplicated(
                InnerTubeParser.parseSearchPage(
                    response,
                    includeVideos: filter == .videos,
                    uploads: uploads
                ))
        }
    }

    /// The next page of a search, only when the result list needs it.
    public func searchContinuation(token: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage {
        try await call("search:continuation") {
            let (response, uploads) = try await self.client.searchContinuationWithUploads(token)
            return Self.deduplicated(
                InnerTubeParser.parseSearchPage(
                    response,
                    includeVideos: filter == .videos,
                    uploads: uploads
                ))
        }
    }

    /// The first, most relevant page only — for callers that need candidates rather than a
    /// scrolling result screen (autoplay fallbacks, version matching).
    public func search(query: String, filter: SearchFilter) async throws -> [SearchResult] {
        try await searchPage(query: query, filter: filter).rows
    }

    /// What YouTube Music would suggest completing `input` to. Unfiltered on purpose: a suggestion
    /// is a query, and which tab it runs against is the user's to pick afterwards.
    public func searchSuggestions(input: String) async throws -> [String] {
        try await call("suggest") {
            InnerTubeParser.parseSearchSuggestions(try await self.client.searchSuggestions(input))
        }
    }

    /// Live media results for the typeahead phase, so the dropdown can show playable cards beside
    /// the text completions. Deliberately unauthenticated (see
    /// ``InnerTubeClient/searchTypeahead(_:)``); confirmed searches go through
    /// ``searchPage(query:filter:)`` and are recorded properly.
    public func searchTypeahead(input: String) async throws -> InnerTubeParser.SearchPage {
        try await call("typeahead") {
            Self.deduplicated(
                InnerTubeParser.parseSearchPage(try await self.client.searchTypeahead(input), includeVideos: false))
        }
    }

    private static func deduplicated(_ page: InnerTubeParser.SearchPage) -> InnerTubeParser.SearchPage {
        InnerTubeParser.SearchPage(rows: page.rows.distinct(by: identityKey), continuation: page.continuation)
    }

    private static func identityKey(_ result: SearchResult) -> String {
        switch result {
        case .topTrack(let song), .track(let song): return "v:\(song.videoId)"
        case .browse(let item): return "b:\(item.browseId)"
        }
    }

    // MARK: - Versions (song ↔ music video)

    public func cachedAudioVersion(videoId: String) async -> Song? { await caches.audioVersion(videoId) }
    public func cachedVideoVersion(videoId: String) async -> Song? { await caches.videoVersion(videoId)?.song }

    /// The catalogue (audio-only) release of a music-video upload, found the way the "Switch to
    /// audio" toggle in the official app lands on it: searching the title and artist and taking the
    /// closest song match through `matcher`.
    ///
    /// Returns `song` unchanged when it isn't a video, or when nothing better turns up — playing the
    /// video's own audio beats guessing at a substitute (a Telugu folk video once resolved to an
    /// unrelated devotional track from exactly this path). The answer is remembered either way, so
    /// the prefetcher and the eventual player switch agree on the same rendition. Search already
    /// drops video rows outside the Videos filter, so every candidate is audio-only.
    public func resolveAudio(for song: Song, using matcher: some SongVersionMatching) async -> Song {
        guard song.isVideo else { return song }
        if let cached = await caches.audioVersion(song.videoId) { return cached }
        for query in matcher.searchQueries(for: song) {
            let candidates = ((try? await search(query: query, filter: .songs)) ?? []).compactMap { result -> Song? in
                if case .track(let found) = result { return found }
                return nil
            }
            if let match = matcher.bestMatch(among: candidates, for: song) {
                DebugLog.d(Self.log, "audio switch: '\(song.title)' -> '\(match.title)' (\(query))")
                await caches.storeAudioVersion(match, for: song.videoId)
                return match
            }
            // Music-video timing is visual timing, not the audio release's timing, so the manual
            // switch may use the exact official song/artist match despite a long intro or outro.
            if let match = matcher.bestOfficialAudio(forVideo: song, among: candidates) {
                DebugLog.d(
                    Self.log,
                    "audio switch: accepted video/runtime drift '\(song.title)' -> '\(match.title)' (\(query))")
                await caches.storeAudioVersion(match, for: song.videoId)
                return match
            }
        }
        DebugLog.w(Self.log, "audio switch: no official song match for '\(song.title)' by '\(song.artist)'")
        await caches.storeAudioVersion(song, for: song.videoId)
        return song
    }

    /// The inverse of ``resolveAudio(for:using:)``: the music video of a catalogue track, or nil when
    /// there isn't one (also remembered).
    public func resolveVideo(for song: Song, using matcher: some SongVersionMatching) async -> Song? {
        guard !song.isVideo else { return nil }
        if let cached = await caches.videoVersion(song.videoId) { return cached.song }
        for query in matcher.searchQueries(for: song) {
            let candidates = ((try? await search(query: query, filter: .videos)) ?? []).compactMap { result -> Song? in
                if case .track(let found) = result { return found }
                return nil
            }
            if let match = matcher.bestMatch(among: candidates, for: song) {
                DebugLog.d(Self.log, "video switch: '\(song.title)' -> '\(match.title)' (\(query))")
                await caches.storeVideoVersion(match, for: song.videoId)
                return match
            }
        }
        DebugLog.w(Self.log, "video switch: no video match for '\(song.title)' by '\(song.artist)'")
        await caches.storeVideoVersion(nil, for: song.videoId)
        return nil
    }
}
