import BitChordCore
import Foundation

// Ports data/spotify/SpotifyImporter.kt and data/model/SpotifyMatch.kt.
// Public Spotify playlist import is intentionally independent of Canvas (`spotifySpdcToken`) and
// any Spotify account OAuth session.

/// Errors surfaced while validating or loading a public Spotify playlist link.
public enum SpotifyImportError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case playlistNotFound
    case playlistPrivateOrUnavailable
    case httpStatus(Int)
    case networkError(String)
    case unparseableResponse
    case emptyPlaylist

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Enter a valid public Spotify playlist URL or spotify:playlist: link."
        case .playlistNotFound:
            return "That Spotify playlist could not be found."
        case .playlistPrivateOrUnavailable:
            return "That Spotify playlist is private or requires login."
        case .httpStatus(let code):
            return "Spotify returned HTTP \(code)."
        case .networkError(let message):
            return message.isEmpty ? "Network request failed." : message
        case .unparseableResponse:
            return "Could not read playlist tracks from Spotify."
        case .emptyPlaylist:
            return "This Spotify playlist has no tracks."
        }
    }
}

/// Validated public Spotify playlist link and normalized URLs.
public struct SpotifyPlaylistLink: Hashable, Sendable {
    public let playlistId: String
    public let canonicalURL: URL
    public let embedURL: URL
}

/// One track parsed from a public Spotify playlist page.
public struct SpotifyTrack: Hashable, Sendable, Codable, Identifiable {
    public var position: Int
    public var spotifyTrackId: String?
    public var title: String
    public var artist: String
    public var artists: [String]
    public var album: String?
    public var durationMillis: Int?
    public var isExplicit: Bool?
    public var thumbnailUrl: String?

    public var id: String {
        let suffix = spotifyTrackId.flatMap { $0.isEmpty ? nil : $0 } ?? title
        return "\(position):\(suffix)"
    }

    public var durationSeconds: Int? {
        guard let durationMillis, durationMillis > 0 else { return nil }
        return durationMillis / 1_000
    }

    public var durationText: String? {
        guard let durationMillis, durationMillis > 0 else { return nil }
        return DurationText.format(millis: durationMillis)
    }

    public init(
        position: Int,
        spotifyTrackId: String? = nil,
        title: String,
        artist: String,
        artists: [String] = [],
        album: String? = nil,
        durationMillis: Int? = nil,
        isExplicit: Bool? = nil,
        thumbnailUrl: String? = nil
    ) {
        self.position = position
        self.spotifyTrackId = spotifyTrackId
        self.title = title
        self.artist = artist
        let normalizedArtists = artists.map { $0.trimmedText }.filter { !$0.isEmpty }
        if !normalizedArtists.isEmpty {
            self.artists = normalizedArtists
        } else if !artist.trimmedText.isEmpty {
            self.artists = [artist.trimmedText]
        } else {
            self.artists = []
        }
        self.album = album?.trimmedText.isEmpty == true ? nil : album?.trimmedText
        self.durationMillis = durationMillis
        self.isExplicit = isExplicit
        self.thumbnailUrl = thumbnailUrl
    }
}

/// Public Spotify playlist metadata and parsed tracks, including any partial-page warning.
public struct SpotifyPublicPlaylist: Hashable, Sendable {
    public var id: String
    public var sourceURL: URL
    public var title: String
    public var subtitle: String
    public var thumbnailUrl: String?
    public var tracks: [SpotifyTrack]
    public var totalTrackCount: Int?
    public var isPartial: Bool
    public var partialWarning: String?

    public init(
        id: String,
        sourceURL: URL,
        title: String,
        subtitle: String = "",
        thumbnailUrl: String? = nil,
        tracks: [SpotifyTrack],
        totalTrackCount: Int? = nil,
        isPartial: Bool = false,
        partialWarning: String? = nil
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.title = title
        self.subtitle = subtitle
        self.thumbnailUrl = thumbnailUrl
        self.tracks = tracks
        self.totalTrackCount = totalTrackCount
        self.isPartial = isPartial
        self.partialWarning = partialWarning
    }
}

/// Reason a Spotify track could not be matched to a YouTube Music catalogue track.
public enum SpotifyUnmatchedReason: Hashable, Sendable {
    case noResults
    case lowConfidence
    case timedOut
    case lookupFailed(String)
}

/// Match outcome for a single Spotify track against YouTube Music catalogue search candidates.
public enum SpotifyMatchStatus: Hashable, Sendable {
    case matched(Song, score: Int)
    case ambiguous([Song], topScore: Int)
    case unmatched(SpotifyUnmatchedReason)
}

/// One row of a Spotify import preview, keeping source position and user confirmation state.
public struct SpotifyMatchedTrack: Hashable, Sendable, Identifiable {
    public var id: String { source.id }
    public let index: Int
    public let source: SpotifyTrack
    public let status: SpotifyMatchStatus
    public var selectedSong: Song?

    public init(index: Int, source: SpotifyTrack, status: SpotifyMatchStatus, selectedSong: Song? = nil) {
        self.index = index
        self.source = source
        self.status = status
        if let selectedSong {
            self.selectedSong = selectedSong
        } else if case .matched(let song, _) = status {
            self.selectedSong = song
        } else {
            self.selectedSong = nil
        }
    }

    /// Candidate songs available for selection in preview UI.
    public var candidates: [Song] {
        switch status {
        case .matched(let song, _): return [song]
        case .ambiguous(let songs, _): return songs
        case .unmatched: return []
        }
    }
}

/// Complete preview model ready for user review, candidate selection, cancellation, or save.
public struct SpotifyImportPreview: Hashable, Sendable {
    public let playlist: SpotifyPublicPlaylist
    public var rows: [SpotifyMatchedTrack]

    public init(playlist: SpotifyPublicPlaylist, rows: [SpotifyMatchedTrack]) {
        self.playlist = playlist
        self.rows = rows
    }

    /// Confirmed YouTube Music tracks in exact source playlist order.
    public var confirmedSongs: [Song] {
        rows.compactMap(\.selectedSong)
    }

    /// Confirmed YouTube video IDs in exact source playlist order.
    public var confirmedVideoIDs: [String] {
        SpotifyImport.matchedIDs(inOrder: rows.map { $0.selectedSong?.videoId })
    }

    public var matchedCount: Int {
        rows.filter {
            if case .matched = $0.status { return true }
            return false
        }.count
    }

    public var ambiguousCount: Int {
        rows.filter {
            if case .ambiguous = $0.status { return true }
            return false
        }.count
    }

    public var unmatchedCount: Int {
        rows.filter {
            if case .unmatched = $0.status { return true }
            return false
        }.count
    }
}

/// Public Spotify playlist link parsing, unauthenticated page fetching, and order-preserving
/// concurrent YouTube Music catalogue matching.
public enum SpotifyImport {
    static let log = "InnerTube"
    static let playlistIDPattern = TextPattern(#"[A-Za-z0-9]{1,64}"#)
    static let initialStatePattern = TextPattern(
        #"<script[^>]*\bid=["']initialState["'][^>]*>([\s\S]*?)</script>"#, caseInsensitive: true)
    static let nextDataPattern = TextPattern(
        #"<script[^>]*\bid=["']__NEXT_DATA__["'][^>]*>([\s\S]*?)</script>"#, caseInsensitive: true)
    static let ogTitlePattern = TextPattern(
        #"<meta[^>]*\bproperty=["']og:title["'][^>]*\bcontent=["']([^"']+)["']"#, caseInsensitive: true)
    static let ogImagePattern = TextPattern(
        #"<meta[^>]*\bproperty=["']og:image["'][^>]*\bcontent=["']([^"']+)["']"#, caseInsensitive: true)

    /// Filters nil unmatched slots while strictly preserving input order.
    public static func matchedIDs(inOrder: [String?]) -> [String] {
        inOrder.compactMap { $0 }
    }

    /// Extracts and validates a public Spotify playlist ID from a web URL or `spotify:playlist:` URI.
    public static func extractPlaylistID(from input: String) -> String? {
        parsePlaylistLink(input)?.playlistId
    }

    /// Parses a public Spotify playlist URL (`open.spotify.com/playlist/<id>`,
    /// `open.spotify.com/intl-*/playlist/<id>`, `open.spotify.com/embed/playlist/<id>`,
    /// `open.spotify.com/user/*/playlist/<id>`) or URI (`spotify:playlist:<id>`).
    public static func parsePlaylistLink(_ input: String) -> SpotifyPlaylistLink? {
        let trimmed = input.trimmedText
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("spotify:playlist:") {
            let rawID = String(trimmed.dropFirst("spotify:playlist:".count))
                .substring(before: "?")
                .substring(before: "#")
                .trimmedText
            return makeLink(playlistId: rawID)
        }

        guard let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = url.host(percentEncoded: false)?.lowercased(),
            host == "open.spotify.com" || host == "play.spotify.com"
        else { return nil }

        let segments = url.path(percentEncoded: true)
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.removingPercentEncoding ?? String($0) }

        let playlistId: String?
        if segments.count >= 2, segments[0].lowercased() == "playlist" {
            playlistId = segments[1]
        } else if segments.count >= 3,
            segments[0].lowercased().hasPrefix("intl-") || segments[0].lowercased() == "embed",
            segments[1].lowercased() == "playlist"
        {
            playlistId = segments[2]
        } else if segments.count >= 4, segments[0].lowercased() == "user", segments[2].lowercased() == "playlist" {
            playlistId = segments[3]
        } else {
            playlistId = nil
        }

        guard let playlistId else { return nil }
        return makeLink(playlistId: playlistId)
    }

    private static func makeLink(playlistId: String) -> SpotifyPlaylistLink? {
        let trimmed = playlistId.trimmedText
        guard playlistIDPattern.matches(trimmed),
            let canonical = URL(string: "https://open.spotify.com/playlist/\(trimmed)"),
            let embed = URL(string: "https://open.spotify.com/embed/playlist/\(trimmed)")
        else { return nil }
        return SpotifyPlaylistLink(playlistId: trimmed, canonicalURL: canonical, embedURL: embed)
    }
}
