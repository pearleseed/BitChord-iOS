import BitChordCore
import Foundation

extension YTMusicRepository {

    /// Artist page. The landing page only lists ~5 songs, so the linked "Top songs" playlist is
    /// fetched to fill the list out, and every release shelf with a "more" link (Albums, Singles &
    /// EPs) is fetched in full.
    public func artistPage(browseId: String) async throws -> ArtistPage {
        try await call("artist:\(browseId)") {
            let (response, uploads) = try await self.client.browseWithUploads(browseId)
            var page = InnerTubeParser.parseArtistPage(response, uploads: uploads)
            let moreSongs = page.moreSongsBrowseId
            async let fullSongs: [Song]? = self.fullSongList(moreSongs)
            let sections = page.sections
            let fullShelves = await withTaskGroup(of: (Int, HomeShelf).self) { group -> [HomeShelf] in
                for (index, shelf) in sections.enumerated() {
                    group.addTask {
                        guard let more = shelf.moreBrowseId,
                            let items = try? await self.itemsPaged(more, params: shelf.moreParams),
                            !items.isEmpty
                        else { return (index, shelf) }
                        var full = shelf
                        full.items = items
                        return (index, full)
                    }
                }
                var collected: [(Int, HomeShelf)] = []
                for await result in group { collected.append(result) }
                return collected.sorted { $0.0 < $1.0 }.map(\.1)
            }
            if let songs = await fullSongs, !songs.isEmpty { page.songs = songs }
            page.sections = fullShelves
            return page
        }
    }

    private func fullSongList(_ playlistBrowseId: String?) async -> [Song]? {
        guard let playlistBrowseId else { return nil }
        return try? await songsPaged(playlistBrowseId)
    }

    // MARK: - Radio and track metadata

    /// What YouTube Music would play on after `videoId`. Feeds AutoPlay; the seed track itself comes
    /// back first, so callers filter what they already have.
    public func radio(videoId: String) async throws -> [Song] {
        try await call("radio:\(videoId)") {
            InnerTubeParser.parseWatchQueue(try await self.client.next(videoId: videoId))
        }
    }

    /// Read-only editorial song facts, engagement counts, and grouped credits fetched on demand for
    /// `videoId` without touching queue state or caching stale failures.
    public func songInfo(videoId: String) async throws -> SongInfo {
        guard !videoId.isBlankText else {
            throw InnerTubeError.missingData("missing videoId")
        }
        return try await call("songInfo:\(videoId)") {
            async let nextFetch: Result<InnerTubeJSON, Error> = {
                do {
                    return .success(try await self.client.next(videoId: videoId))
                } catch {
                    return .failure(error)
                }
            }()
            async let playerFetch: Result<InnerTubeJSON, Error> = {
                do {
                    return .success(try await self.client.player(videoId: videoId))
                } catch {
                    return .failure(error)
                }
            }()
            let nextResult = await nextFetch
            let playerResult = await playerFetch
            try Task.checkCancellation()
            if case .failure(let error) = nextResult, error is CancellationError { throw error }
            if case .failure(let error) = playerResult, error is CancellationError { throw error }

            let nextJSON = try? nextResult.get()
            let playerJSON = try? playerResult.get()
            if nextJSON == nil, playerJSON == nil {
                if case .failure(let error) = nextResult, error is InnerTubeError { throw error }
                if case .failure(let error) = playerResult, error is InnerTubeError { throw error }
                if case .failure(let error) = nextResult { throw error }
                if case .failure(let error) = playerResult { throw error }
            }

            var relatedJSON: InnerTubeJSON?
            if let nextJSON, let endpoint = InnerTubeParser.relatedEndpoint(nextJSON) {
                relatedJSON = try? await self.client.browse(endpoint.browseId, params: endpoint.params)
                try Task.checkCancellation()
            }
            return InnerTubeParser.parseSongInfo(
                videoId: videoId,
                next: nextJSON,
                player: playerJSON,
                related: relatedJSON
            )
        }
    }

    /// The artist and album pages a track links out to. Search rows carry them, but home cards and
    /// anything sitting in a queue often don't; a track's own watch queue entry always names both.
    public func trackLinks(videoId: String) async throws -> Song {
        try await call("links:\(videoId)") {
            guard
                let song = InnerTubeParser.parseWatchQueue(try await self.client.next(videoId: videoId)).first(where: {
                    $0.videoId == videoId
                })
            else {
                throw InnerTubeError.missingData("no watch entry for \(videoId)")
            }
            return song
        }
    }

    /// The lyrics YouTube Music's Lyrics tab shows for exactly this video: `next` → the Lyrics tab's
    /// browse id → `browse`. Plain lines (the tab is untimed); nil when the track has no lyrics, the
    /// id isn't a YouTube video id, or any step fails — a lyrics source answers "none", it doesn't
    /// throw.
    public func lyrics(videoId: String) async -> YouTubeMusicLyrics? {
        guard Self.youtubeVideoId.matches(videoId) else { return nil }
        guard let next = try? await client.next(videoId: videoId),
            let endpoint = InnerTubeParser.lyricsEndpoint(next),
            let page = try? await client.browse(endpoint.browseId, params: endpoint.params),
            let lines = InnerTubeParser.parseLyrics(page)
        else { return nil }
        return YouTubeMusicLyrics(lines: lines, source: InnerTubeParser.parseLyricsSource(page))
    }

    /// Timed caption cues for the video, a last-resort lyrics source; nil when there are none or the
    /// request fails.
    public func transcriptLyrics(videoId: String) async -> [InnerTubeTranscriptCue]? {
        guard Self.youtubeVideoId.matches(videoId),
            let response = try? await client.transcript(videoId: videoId)
        else { return nil }
        return InnerTubeParser.parseTranscript(response)
    }

    // MARK: - Writes

    /// The account's own state for one track — rating and library membership. A lookup rather than
    /// something cached with the song: the feedback tokens are per-row, and a queued track carries
    /// an id and little else. Fetched when a menu is opened, the only moment the answer is looked at.
    public func songMenu(videoId: String) async throws -> SongMenu {
        try await call("menu:\(videoId)") {
            guard
                let menu = InnerTubeParser.parseSongMenu(try await self.client.next(videoId: videoId), videoId: videoId)
            else {
                throw InnerTubeError.missingData("no menu for \(videoId)")
            }
            return menu
        }
    }

    public func rate(videoId: String, status: LikeStatus) async throws {
        try await call("rate:\(videoId)") { try await self.client.rate(videoId: videoId, status: status) }
    }

    /// Adds or removes a track from the library; `token` (from ``SongMenu``) says which.
    public func setLibraryStatus(token: String) async throws {
        try await call("library:feedback") { try await self.client.sendFeedback(token: token) }
    }

    /// Saves an album or playlist to the library, or removes it. `playlistId` is the one the page
    /// named — see ``LibraryState``.
    public func setSaved(playlistId: String, saved: Bool) async throws {
        try await call("library:\(playlistId)") {
            try await self.client.ratePlaylist(playlistId: playlistId, saved: saved)
        }
    }

    /// Subscribes to an artist's channel, or unsubscribes. `channelId` is the one the page's own
    /// subscribe button named — see ``SubscriptionState``.
    public func setSubscribed(channelId: String, subscribed: Bool) async throws {
        try await call("subscription:\(channelId)") {
            try await self.client.setSubscribed(channelId: channelId, subscribed: subscribed)
        }
    }

    /// Creates a playlist, optionally seeded with `videoIds`; returns its id.
    public func createPlaylist(
        title: String, privacy: PlaylistPrivacy, videoIds: [String] = []
    ) async throws -> String {
        try await call("playlist:create") {
            try await self.client.createPlaylist(title: title, privacy: privacy, videoIds: videoIds)
        }
    }

    /// Adds tracks to a playlist; returns video id → the set-video-id YouTube minted, for splicing
    /// the row into a playlist on screen (its "remove" needs it).
    @discardableResult
    public func addToPlaylist(playlistId: String, videoIds: [String]) async throws -> [String: String] {
        try await call("playlist:add") {
            try await self.client.addToPlaylist(playlistId: playlistId, videoIds: videoIds)
        }
    }

    public func removeFromPlaylist(playlistId: String, entries: [PlaylistEntryRef]) async throws {
        try await call("playlist:remove") {
            try await self.client.removeFromPlaylist(playlistId: playlistId, entries: entries)
        }
    }

    public func renamePlaylist(playlistId: String, title: String) async throws {
        try await call("playlist:rename") { try await self.client.renamePlaylist(playlistId: playlistId, title: title) }
    }

    public func deletePlaylist(playlistId: String) async throws {
        try await call("playlist:delete") { try await self.client.deletePlaylist(playlistId: playlistId) }
    }

    // MARK: - Plumbing

    func call<T: Sendable>(_ label: String, _ block: @Sendable () async throws -> T) async throws -> T {
        do {
            let value = try await block()
            DebugLog.d(Self.log, "\(label) ok")
            return value
        } catch let error as InnerTubeError where error.isAuthRejection {
            // Context cookies can rotate while the app is alive. Refresh once and retry.
            guard await client.isSignedIn else {
                DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)")
                throw error
            }
            DebugLog.w(Self.log, "\(label) rejected; refreshing active session context once")
            await client.refreshSessionScope()
            do {
                return try await block()
            } catch {
                DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)")
                throw error
            }
        } catch {
            if !(error is CancellationError) { DebugLog.w(Self.log, "\(label) failed: \(error.localizedDescription)") }
            throw error
        }
    }
}

/// The Lyrics tab's text for one video.
public struct YouTubeMusicLyrics: Hashable, Sendable {
    /// Non-blank lines, in order. The tab is untimed.
    public var lines: [String]
    /// The credit line under the lyrics ("Source: Musixmatch"), when present.
    public var source: String?

    public init(lines: [String], source: String?) {
        self.lines = lines
        self.source = source
    }
}

/// The repository's in-memory caches, behind an actor so concurrent screens can share them.
actor RepositoryCaches {
    var moodGenreShelves: [String: [HomeShelf]] = [:]
    /// Includes unchanged video fallbacks as well as matches: the queue prefetcher asks before a
    /// track becomes current, and remembering its answer makes the player switch use the exact
    /// rendition whose bytes were warmed.
    private var audioVersions: [String: Song] = [:]
    /// Video lookups from audio tracks; a stored nil means "no video found".
    private var videoVersions: [String: VideoLookup] = [:]

    struct VideoLookup { let song: Song? }

    func moodGenre(_ key: String) -> [HomeShelf]? { moodGenreShelves[key] }
    func storeMoodGenre(_ shelves: [HomeShelf], for key: String) {
        if moodGenreShelves[key] == nil { moodGenreShelves[key] = shelves }
    }
    func audioVersion(_ id: String) -> Song? { audioVersions[id] }
    func storeAudioVersion(_ song: Song, for id: String) { audioVersions[id] = song }
    func videoVersion(_ id: String) -> VideoLookup? { videoVersions[id] }
    func storeVideoVersion(_ song: Song?, for id: String) { videoVersions[id] = VideoLookup(song: song) }
}
