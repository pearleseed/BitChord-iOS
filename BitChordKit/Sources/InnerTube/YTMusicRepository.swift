import BitChordCore
import Foundation

// Ports data/YtMusicRepository.kt.

/// Finds a track's other version — the catalogue audio of a music video, or the video of a catalogue
/// track — among search candidates.
///
/// Android does this with `TrackMatcher` from the Sources module; InnerTube can't depend on that
/// module, so the app passes its matcher in.
public protocol SongVersionMatching: Sendable {
    /// The search queries to try, most specific first.
    func searchQueries(for song: Song) -> [String]
    /// The candidate that is really `song` (same recording), or nil.
    func bestMatch(among candidates: [Song], for song: Song) -> Song?
    /// The official catalogue audio for a music video when only runtime disagrees (videos carry
    /// visual intros and outros), or nil.
    func bestOfficialAudio(forVideo song: Song, among candidates: [Song]) -> Song?
}

extension SongVersionMatching {
    public func bestOfficialAudio(forVideo song: Song, among candidates: [Song]) -> Song? { nil }
}

/// The YouTube Music API as the app uses it: feeds, search, pages, library and account writes.
///
/// Android returned `Result<T>` from every call so the UI could show a real error; here calls are
/// `async throws` (``InnerTubeError`` for Innertube's own failures, `URLError` for transport), and
/// cancellation propagates as `CancellationError` rather than being reported as a failure. A call
/// whose session is rejected (HTTP 401/403) refreshes the session scope once and retries — cookies
/// rotate while the app is alive — but never loops and never signs the listener out.
public final class YTMusicRepository: Sendable {
    public let client: InnerTubeClient
    let likeState: LikeState?
    let caches = RepositoryCaches()
    static let log = "InnerTube"

    /// - Parameters:
    ///   - client: the Innertube session to call through.
    ///   - likeState: where liked ids are seeded; nil means ``LikeState/shared``.
    public init(client: InnerTubeClient = .shared, likeState: LikeState? = nil) {
        self.client = client
        self.likeState = likeState
    }

    public static let homeSupplementBrowseIds = ["FEmusic_new_releases", "FEmusic_explore"]

    static let historyBrowseId = "FEmusic_history"
    static let recentTitle = "Recents"
    /// Enough to scroll through, short of turning the shelf into the history page.
    static let recentLimit = 20

    // MARK: - Library

    /// Liked Music: the `LM` auto-playlist, addressed as a playlist browse id. Also the page a track
    /// has to disappear from the moment it stops being liked.
    public static let likedMusicBrowseId = "VLLM"
    /// Songs explicitly added to the library — distinct from Liked Music.
    static let librarySongsBrowseId = "FEmusic_liked_videos"
    /// Saved and own playlists; also what the "add to playlist" picker lists.
    static let libraryPlaylistsBrowseId = "FEmusic_liked_playlists"
    /// What the playlists shelf is called in a ``LibraryPage`` — the one shelf anything else looks for
    /// by name (the create tile leads it; rename and delete reach into it).
    public static let playlistsShelfTitle = "Playlists"
    /// Library shelves in display order.
    public static let libraryFeeds: [(title: String, browseId: String)] = [
        (playlistsShelfTitle, libraryPlaylistsBrowseId),
        ("Albums", "FEmusic_liked_albums"),
        ("Artists", "FEmusic_library_corpus_track_artists"),
        ("Subscriptions", "FEmusic_library_corpus_artists"),
        ("Podcasts", "FEmusic_library_non_music_audio_list")
    ]
    /// A runaway feed can't hold a background load open forever.
    public static let maxPages = 10

    /// A YouTube video id, as opposed to anything else that can be a media id (a local file's URI, a
    /// source's own key).
    static let youtubeVideoId = TextPattern(#"[A-Za-z0-9_-]{11}"#)

    // MARK: - Public Spotify playlist import

    /// Searches YouTube Music catalogue songs for playlist import matching.
    public func searchSongsForImport(query: String) async throws -> [Song] {
        try await search(query: query, filter: .songs).compactMap { result in
            switch result {
            case .track(let song), .topTrack(let song):
                return song.isVideo ? nil : song
            case .browse:
                return nil
            }
        }
    }

    /// Concurrently matches a public Spotify playlist's tracks against YouTube Music while strictly
    /// preserving source track order.
    public func importPreview(
        for playlist: SpotifyPublicPlaylist,
        maxConcurrency: Int = 4,
        perTrackTimeout: Duration = .seconds(8)
    ) async throws -> SpotifyImportPreview {
        let rows = try await SpotifyImport.matchTracks(
            playlist.tracks,
            maxConcurrency: maxConcurrency,
            perTrackTimeout: perTrackTimeout
        ) { [self] query in
            try await self.searchSongsForImport(query: query)
        }
        return SpotifyImportPreview(playlist: playlist, rows: rows)
    }

}
