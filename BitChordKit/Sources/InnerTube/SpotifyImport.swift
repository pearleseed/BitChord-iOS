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
    private static let log = "InnerTube"
    private static let playlistIDPattern = TextPattern(#"[A-Za-z0-9]{1,64}"#)
    private static let initialStatePattern = TextPattern(
        #"<script[^>]*\bid=["']initialState["'][^>]*>([\s\S]*?)</script>"#, caseInsensitive: true)
    private static let nextDataPattern = TextPattern(
        #"<script[^>]*\bid=["']__NEXT_DATA__["'][^>]*>([\s\S]*?)</script>"#, caseInsensitive: true)
    private static let ogTitlePattern = TextPattern(
        #"<meta[^>]*\bproperty=["']og:title["'][^>]*\bcontent=["']([^"']+)["']"#, caseInsensitive: true)
    private static let ogImagePattern = TextPattern(
        #"<meta[^>]*\bproperty=["']og:image["'][^>]*\bcontent=["']([^"']+)["']"#, caseInsensitive: true)

    // MARK: - Test boundary interface

    /// Filters nil unmatched slots while strictly preserving input order.
    public static func matchedIDs(inOrder: [String?]) -> [String] {
        inOrder.compactMap { $0 }
    }

    // MARK: - URL Validation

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

    // MARK: - Public Page Fetching & Pagination

    /// Fetches a public Spotify playlist without cookies, Canvas `sp_dc`, or Spotify OAuth.
    ///
    /// Follows pagination links/offsets up to `maxPages`. When page 1 succeeds and a later page
    /// fails or is missing, preserves already-loaded tracks and surfaces a partial-page warning.
    public static func fetchPublicPlaylist(
        from input: String,
        session: URLSession = BitChordHTTP.session,
        maxPages: Int = 20
    ) async throws -> SpotifyPublicPlaylist {
        guard let link = parsePlaylistLink(input) else { throw SpotifyImportError.invalidURL }
        let pageLimit = max(1, maxPages)

        let firstPage = try await fetchInitialPage(link: link, session: session)
        guard !firstPage.tracks.isEmpty else { throw SpotifyImportError.emptyPlaylist }

        var title = firstPage.title ?? "Spotify Playlist"
        var subtitle = firstPage.subtitle ?? ""
        var thumbnailUrl = firstPage.thumbnailUrl
        var totalCount = firstPage.totalTrackCount
        var anonymousToken = firstPage.anonymousToken
        var collected = firstPage.tracks
        var seenURLs: Set<String> = [firstPage.fetchedURL.absoluteString]
        var nextRequestURL = nextURL(
            explicitNext: firstPage.nextURL,
            playlistId: link.playlistId,
            loadedCount: collected.count,
            totalCount: totalCount,
            pageSize: firstPage.tracks.count,
            anonymousToken: anonymousToken
        )

        var pageCount = 1
        var isPartial = false
        var partialWarning: String?

        while let next = nextRequestURL {
            try Task.checkCancellation()
            guard pageCount < pageLimit else {
                isPartial = true
                partialWarning = partialMessage(loaded: collected.count, total: totalCount)
                break
            }
            guard seenURLs.insert(next.absoluteString).inserted else {
                if let totalCount, collected.count < totalCount {
                    isPartial = true
                    partialWarning = partialMessage(loaded: collected.count, total: totalCount)
                }
                break
            }
            pageCount += 1

            do {
                let parsed = try await fetchAndParsePage(
                    url: next,
                    playlistId: link.playlistId,
                    bearerToken: anonymousToken,
                    session: session
                )
                if let pageTitle = parsed.title, title == "Spotify Playlist" { title = pageTitle }
                if let pageSub = parsed.subtitle, subtitle.isEmpty { subtitle = pageSub }
                if thumbnailUrl == nil { thumbnailUrl = parsed.thumbnailUrl }
                if let pageTotal = parsed.totalTrackCount { totalCount = pageTotal }
                if let token = parsed.anonymousToken, anonymousToken == nil { anonymousToken = token }

                // Guard against non-advancing offset pages returning the same leading slice.
                if parsed.tracks.isEmpty || isDuplicateSlice(parsed.tracks, against: collected) {
                    if let totalCount, collected.count < totalCount {
                        isPartial = true
                        partialWarning = partialMessage(loaded: collected.count, total: totalCount)
                    }
                    break
                }

                collected.append(contentsOf: parsed.tracks)
                nextRequestURL = self.nextURL(
                    explicitNext: parsed.nextURL,
                    playlistId: link.playlistId,
                    loadedCount: collected.count,
                    totalCount: totalCount,
                    pageSize: parsed.tracks.count,
                    anonymousToken: anonymousToken
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                DebugLog.w(
                    log,
                    "spotify import partial page \(pageCount) failed for \(link.playlistId): \(error.localizedDescription)"
                )
                isPartial = true
                partialWarning = partialMessage(loaded: collected.count, total: totalCount)
                break
            }
        }

        if !isPartial, let totalCount, collected.count < totalCount {
            isPartial = true
            partialWarning = partialMessage(loaded: collected.count, total: totalCount)
        }

        let reindexed = collected.enumerated().map { index, track -> SpotifyTrack in
            var copy = track
            copy.position = index
            return copy
        }

        return SpotifyPublicPlaylist(
            id: link.playlistId,
            sourceURL: link.canonicalURL,
            title: title,
            subtitle: subtitle,
            thumbnailUrl: thumbnailUrl,
            tracks: reindexed,
            totalTrackCount: isPartial ? totalCount : (totalCount ?? reindexed.count),
            isPartial: isPartial,
            partialWarning: partialWarning
        )
    }

    private struct ParsedPage {
        var fetchedURL: URL
        var title: String?
        var subtitle: String?
        var thumbnailUrl: String?
        var tracks: [SpotifyTrack]
        var totalTrackCount: Int?
        var nextURL: URL?
        var anonymousToken: String?
    }

    private static func fetchInitialPage(link: SpotifyPlaylistLink, session: URLSession) async throws -> ParsedPage {
        do {
            let primary = try await fetchAndParsePage(
                url: link.canonicalURL,
                playlistId: link.playlistId,
                bearerToken: nil,
                session: session
            )
            if !primary.tracks.isEmpty { return primary }
        } catch let error as SpotifyImportError {
            switch error {
            case .playlistNotFound, .playlistPrivateOrUnavailable:
                throw error
            case .unparseableResponse, .emptyPlaylist:
                break
            default:
                break
            }
        }
        return try await fetchAndParsePage(
            url: link.embedURL,
            playlistId: link.playlistId,
            bearerToken: nil,
            session: session
        )
    }

    private static func fetchAndParsePage(
        url: URL,
        playlistId: String,
        bearerToken: String?,
        session: URLSession
    ) async throws -> ParsedPage {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        // Public import never sends cookies or Canvas/user Spotify credentials.
        request.httpShouldHandleCookies = false
        request.setValue(BitChordHTTP.UserAgent.chromeDesktop, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let bearerToken, url.host()?.lowercased() == "api.spotify.com" {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            throw SpotifyImportError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else { throw SpotifyImportError.unparseableResponse }
        switch http.statusCode {
        case 200..<300:
            break
        case 401, 403:
            throw SpotifyImportError.playlistPrivateOrUnavailable
        case 404, 410:
            throw SpotifyImportError.playlistNotFound
        default:
            throw SpotifyImportError.httpStatus(http.statusCode)
        }

        return try parsePublicPageData(data, fetchedURL: url, playlistId: playlistId)
    }

    private static func parsePublicPageData(_ data: Data, fetchedURL: URL, playlistId: String) throws -> ParsedPage {
        if let json = try? InnerTubeJSON.parse(data),
            let parsed = parseSpotifyJSON(json, fetchedURL: fetchedURL, playlistId: playlistId)
        {
            return parsed
        }
        let html = String(repairingUTF8: data)
        if let encodedInitial = initialStatePattern.firstGroup(in: html)?.trimmedText,
            let decodedData = Data(base64Encoded: encodedInitial),
            let json = try? InnerTubeJSON.parse(decodedData),
            let parsed = parseSpotifyJSON(json, fetchedURL: fetchedURL, playlistId: playlistId)
        {
            return enrichWithOpenGraph(parsed, html: html)
        }
        if let nextJSON = nextDataPattern.firstGroup(in: html)?.trimmedText,
            let json = try? InnerTubeJSON.parse(nextJSON),
            let parsed = parseSpotifyJSON(json, fetchedURL: fetchedURL, playlistId: playlistId)
        {
            return enrichWithOpenGraph(parsed, html: html)
        }
        throw SpotifyImportError.unparseableResponse
    }

    private static func enrichWithOpenGraph(_ page: ParsedPage, html: String) -> ParsedPage {
        var copy = page
        if copy.title == nil || copy.title?.isEmpty == true, let ogTitle = ogTitlePattern.firstGroup(in: html) {
            copy.title = decodeHTMLEntities(ogTitle).trimmedText
        }
        if copy.thumbnailUrl == nil, let ogImage = ogImagePattern.firstGroup(in: html) {
            copy.thumbnailUrl = decodeHTMLEntities(ogImage).trimmedText
        }
        return copy
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    private static func parseSpotifyJSON(
        _ root: InnerTubeJSON,
        fetchedURL: URL,
        playlistId: String
    ) -> ParsedPage? {
        // 1. __NEXT_DATA__ (open.spotify.com/embed/playlist/<id>)
        let state = root.o("props").o("pageProps").o("state")
        if let entity = state.o("data").o("entity") {
            let tracks = (entity.a("trackList") ?? []).enumerated().compactMap { index, item in
                parseEmbedTrack(item, position: index)
            }
            let token = state.o("settings").o("session").s("accessToken")
            let total = intValue(entity.s("totalCount")) ?? intValue(entity.o("pagingInfo").s("totalCount"))
            let nextURL = entity.s("next").flatMap(URL.init(string:))
            let title = nonEmpty(entity.s("name")) ?? nonEmpty(entity.s("title"))
            let subtitle = nonEmpty(entity.s("subtitle"))
            let art = entity.o("coverArt").a("sources").bestThumbnail() ?? entity.a("images").bestThumbnail()
            return ParsedPage(
                fetchedURL: fetchedURL,
                title: title,
                subtitle: subtitle,
                thumbnailUrl: art,
                tracks: tracks,
                totalTrackCount: total,
                nextURL: nextURL,
                anonymousToken: token
            )
        }

        // 2. Web Player initialState (`entities.items["spotify:playlist:<id>"]`)
        if let itemsMap = root.o("entities").o("items")?.objectValue {
            let key = "spotify:playlist:\(playlistId)"
            let playlistNode =
                itemsMap[key]
                ?? itemsMap.values.first(where: { $0.o("content").a("items") != nil })
            if let playlistNode {
                return parsePathfinderPlaylistNode(
                    playlistNode,
                    fetchedURL: fetchedURL,
                    anonymousToken: root.o("session").s("accessToken")
                )
            }
        }

        // 3. Pathfinder GraphQL (`data.playlistV2`)
        if let playlistV2 = root.o("data").o("playlistV2") {
            return parsePathfinderPlaylistNode(playlistV2, fetchedURL: fetchedURL, anonymousToken: nil)
        }

        // 4. Spotify Web API playlist object (`{ name, owner, tracks: { items, next, total } }`)
        if let tracksObj = root.o("tracks"), tracksObj.a("items") != nil {
            let parsedTracks = parseRestTrackItems(tracksObj.a("items") ?? [])
            let owner = nonEmpty(root.o("owner").s("display_name")) ?? nonEmpty(root.s("description"))
            return ParsedPage(
                fetchedURL: fetchedURL,
                title: nonEmpty(root.s("name")),
                subtitle: owner ?? "",
                thumbnailUrl: root.a("images").bestThumbnail(),
                tracks: parsedTracks,
                totalTrackCount: intValue(tracksObj.s("total")),
                nextURL: tracksObj.s("next").flatMap(URL.init(string:)),
                anonymousToken: nil
            )
        }

        // 5. Spotify Web API paging object (`{ items, next, total }`)
        if let items = root.a("items") {
            let parsedTracks = parseRestTrackItems(items)
            return ParsedPage(
                fetchedURL: fetchedURL,
                title: nil,
                subtitle: nil,
                thumbnailUrl: nil,
                tracks: parsedTracks,
                totalTrackCount: intValue(root.s("total")),
                nextURL: root.s("next").flatMap(URL.init(string:)),
                anonymousToken: nil
            )
        }

        return nil
    }

    private static func parsePathfinderPlaylistNode(
        _ node: InnerTubeJSON,
        fetchedURL: URL,
        anonymousToken: String?
    ) -> ParsedPage {
        let content = node.o("content")
        let rawItems = content.a("items") ?? []
        let tracks = rawItems.enumerated().compactMap { index, entry -> SpotifyTrack? in
            let item = entry.o("itemV2").o("data") ?? entry.o("item").o("data") ?? entry.o("track") ?? entry
            guard let title = nonEmpty(item.s("name")) ?? nonEmpty(item.s("title")) else { return nil }
            let artists = (item.o("artists").a("items") ?? []).compactMap { artistItem -> String? in
                nonEmpty(artistItem.o("profile").s("name")) ?? nonEmpty(artistItem.s("name"))
            }
            let artistString = artists.joined(separator: ", ")
            let album = nonEmpty(item.o("albumOfTrack").s("name")) ?? nonEmpty(item.o("album").s("name"))
            let durationMs =
                intValue(item.o("trackDuration").s("totalMilliseconds"))
                ?? intValue(item.o("duration").s("totalMilliseconds"))
                ?? intValue(item.s("duration_ms"))
            let explicit =
                item.o("contentRating").s("label")?.uppercased() == "EXPLICIT"
                ? true : boolValue(item.s("explicit"))
            let uri = item.s("uri")
            let trackId = nonEmpty(item.s("id")) ?? uri.flatMap { spotifyID(fromURI: $0) }
            let cover = item.o("albumOfTrack").o("coverArt").a("sources").bestThumbnail()
            return SpotifyTrack(
                position: index,
                spotifyTrackId: trackId,
                title: title,
                artist: artistString,
                artists: artists,
                album: album,
                durationMillis: durationMs,
                isExplicit: explicit,
                thumbnailUrl: cover
            )
        }
        let owner = nonEmpty(node.o("ownerV2").o("data").s("name")) ?? nonEmpty(node.s("description"))
        let cover =
            node.o("images").a("items")?.first?.a("sources").bestThumbnail()
            ?? node.a("images").bestThumbnail()
        let total = intValue(content.s("totalCount")) ?? intValue(content.o("pagingInfo").s("totalCount"))
        let nextURL = content.s("next").flatMap(URL.init(string:)) ?? node.s("next").flatMap(URL.init(string:))
        return ParsedPage(
            fetchedURL: fetchedURL,
            title: nonEmpty(node.s("name")),
            subtitle: owner ?? "",
            thumbnailUrl: cover,
            tracks: tracks,
            totalTrackCount: total,
            nextURL: nextURL,
            anonymousToken: anonymousToken
        )
    }

    private static func parseEmbedTrack(_ item: InnerTubeJSON, position: Int) -> SpotifyTrack? {
        guard let title = nonEmpty(item.s("title")) ?? nonEmpty(item.s("name")) else { return nil }
        let subtitle = nonEmpty(item.s("subtitle")) ?? ""
        let artists = splitArtists(subtitle)
        let uri = item.s("uri")
        let trackId = nonEmpty(item.s("id")) ?? uri.flatMap { spotifyID(fromURI: $0) }
        let album = nonEmpty(item.s("album")) ?? nonEmpty(item.o("album").s("name"))
        let durationMs = intValue(item.s("duration")) ?? intValue(item.s("duration_ms"))
        let explicit = boolValue(item.s("isExplicit")) ?? boolValue(item.s("explicit"))
        return SpotifyTrack(
            position: position,
            spotifyTrackId: trackId,
            title: title,
            artist: subtitle,
            artists: artists,
            album: album,
            durationMillis: durationMs,
            isExplicit: explicit,
            thumbnailUrl: nil
        )
    }

    private static func parseRestTrackItems(_ items: [InnerTubeJSON]) -> [SpotifyTrack] {
        items.enumerated().compactMap { index, entry -> SpotifyTrack? in
            let track = entry.o("track") ?? entry
            guard let title = nonEmpty(track.s("name")) ?? nonEmpty(track.s("title")) else { return nil }
            let artists = (track.a("artists") ?? []).compactMap { nonEmpty($0.s("name")) }
            let artistString = artists.isEmpty ? (nonEmpty(track.s("subtitle")) ?? "") : artists.joined(separator: ", ")
            let album = nonEmpty(track.o("album").s("name")) ?? nonEmpty(track.s("album"))
            let durationMs = intValue(track.s("duration_ms")) ?? intValue(track.s("duration"))
            let explicit = boolValue(track.s("explicit"))
            let uri = track.s("uri")
            let trackId = nonEmpty(track.s("id")) ?? uri.flatMap { spotifyID(fromURI: $0) }
            let cover = track.o("album").a("images").bestThumbnail()
            return SpotifyTrack(
                position: index,
                spotifyTrackId: trackId,
                title: title,
                artist: artistString,
                artists: artists,
                album: album,
                durationMillis: durationMs,
                isExplicit: explicit,
                thumbnailUrl: cover
            )
        }
    }

    private static func nextURL(
        explicitNext: URL?,
        playlistId: String,
        loadedCount: Int,
        totalCount: Int?,
        pageSize: Int,
        anonymousToken: String?
    ) -> URL? {
        if let explicitNext { return explicitNext }
        guard let totalCount, loadedCount < totalCount else { return nil }
        let limit = max(pageSize, 1)
        if anonymousToken != nil {
            return URL(
                string: "https://api.spotify.com/v1/playlists/\(playlistId)/tracks?offset=\(loadedCount)&limit=\(limit)"
            )
        }
        return URL(string: "https://open.spotify.com/playlist/\(playlistId)?offset=\(loadedCount)&limit=\(limit)")
    }

    private static func isDuplicateSlice(_ page: [SpotifyTrack], against existing: [SpotifyTrack]) -> Bool {
        guard !page.isEmpty, existing.count >= page.count else { return false }
        return matchesSlice(page, existing.prefix(page.count)) || matchesSlice(page, existing.suffix(page.count))
    }

    private static func matchesSlice(_ page: [SpotifyTrack], _ slice: ArraySlice<SpotifyTrack>) -> Bool {
        zip(slice, page).allSatisfy { lhs, rhs in
            if let lid = lhs.spotifyTrackId, let rid = rhs.spotifyTrackId {
                return lid == rid
            }
            return lhs.title == rhs.title && lhs.artist == rhs.artist
        }
    }

    private static func partialMessage(loaded: Int, total: Int?) -> String {
        if let total, total > loaded {
            return "Loaded \(loaded) of \(total) tracks. Remaining pages could not be loaded."
        }
        return "Loaded \(loaded) tracks. Some playlist pages could not be loaded."
    }

    // MARK: - Concurrent Matching (Strict Order Preserved)

    /// Search queries ordered from most specific to fallback for a Spotify track.
    public static func searchQueries(for track: SpotifyTrack) -> [String] {
        let titleParts = parseTitle(track.title, artist: track.artist)
        let cleanTitle = (titleParts.displayWords + titleParts.versions).joined(separator: " ").trimmedText
        let queryTitle = cleanTitle.isEmpty ? track.title.trimmedText : cleanTitle
        guard !queryTitle.isEmpty else { return [] }

        let primaryArtist = (track.artists.first ?? splitArtists(track.artist).first ?? "").trimmedText
        if primaryArtist.isEmpty {
            return [queryTitle]
        }
        return ["\(queryTitle) \(primaryArtist)", queryTitle]
    }

    /// Concurrently searches YouTube Music for every track in `tracks`, enforcing `perTrackTimeout`
    /// and strictly preserving input order `0..<tracks.count` regardless of completion order or timeouts.
    public static func matchTracks(
        _ tracks: [SpotifyTrack],
        maxConcurrency: Int = 4,
        perTrackTimeout: Duration = .seconds(8),
        search: @escaping @Sendable (String) async throws -> [Song]
    ) async throws -> [SpotifyMatchedTrack] {
        guard !tracks.isEmpty else { return [] }
        let concurrency = max(1, min(maxConcurrency, tracks.count))
        var ordered = [SpotifyMatchedTrack?](repeating: nil, count: tracks.count)

        try await withThrowingTaskGroup(of: (Int, SpotifyMatchedTrack).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < tracks.count else { return }
                let index = nextIndex
                let track = tracks[index]
                nextIndex += 1
                group.addTask {
                    try Task.checkCancellation()
                    let row = await matchSingleTrack(
                        index: index,
                        track: track,
                        timeout: perTrackTimeout,
                        search: search
                    )
                    try Task.checkCancellation()
                    return (index, row)
                }
            }

            for _ in 0..<concurrency {
                enqueueNext()
            }

            while let (index, row) = try await group.next() {
                ordered[index] = row
                enqueueNext()
            }
        }

        return ordered.enumerated().map { index, row in
            row ?? SpotifyMatchedTrack(index: index, source: tracks[index], status: .unmatched(.noResults))
        }
    }

    private static func matchSingleTrack(
        index: Int,
        track: SpotifyTrack,
        timeout: Duration,
        search: @escaping @Sendable (String) async throws -> [Song]
    ) async -> SpotifyMatchedTrack {
        let queries = searchQueries(for: track)
        guard !queries.isEmpty else {
            return SpotifyMatchedTrack(index: index, source: track, status: .unmatched(.noResults))
        }

        enum RaceOutcome: Sendable {
            case completed(SpotifyMatchStatus)
            case timedOut
            case parentCancelled
        }

        let outcome = await withTaskGroup(of: RaceOutcome.self) { group in
            group.addTask {
                do {
                    var candidates: [Song] = []
                    for query in queries {
                        try Task.checkCancellation()
                        let found = try await search(query)
                        if !found.isEmpty {
                            candidates = found
                            break
                        }
                    }
                    return .completed(classifyMatch(for: track, among: candidates))
                } catch is CancellationError {
                    return .parentCancelled
                } catch {
                    return .completed(.unmatched(.lookupFailed(error.localizedDescription)))
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                    return .timedOut
                } catch {
                    return .parentCancelled
                }
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }

        switch outcome {
        case .completed(let status):
            return SpotifyMatchedTrack(index: index, source: track, status: status)
        case .timedOut:
            return SpotifyMatchedTrack(index: index, source: track, status: .unmatched(.timedOut))
        case .parentCancelled:
            return SpotifyMatchedTrack(index: index, source: track, status: .unmatched(.noResults))
        }
    }

    // MARK: - Scoring & Classification

    private static let minimumCandidateScore = 45
    private static let confidentScoreThreshold = 70
    private static let ambiguityScoreMargin = 8

    /// Scores YouTube Music `candidates` on title, artist, duration, and album, classifying into
    /// `.matched`, `.ambiguous`, or `.unmatched`.
    public static func classifyMatch(for track: SpotifyTrack, among candidates: [Song]) -> SpotifyMatchStatus {
        guard !candidates.isEmpty else { return .unmatched(.noResults) }

        var bestByID: [String: (song: Song, score: Int, order: Int)] = [:]
        for (order, candidate) in candidates.enumerated() {
            guard !LocalBrowseID.isLocal(candidate.videoId),
                let score = scoreCandidate(candidate, for: track),
                score >= minimumCandidateScore
            else { continue }
            if let existing = bestByID[candidate.videoId] {
                if score > existing.score {
                    bestByID[candidate.videoId] = (candidate, score, existing.order)
                }
            } else {
                bestByID[candidate.videoId] = (candidate, score, order)
            }
        }

        let ranked = bestByID.values.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.order < rhs.order
        }

        guard let top = ranked.first else {
            return .unmatched(.lowConfidence)
        }

        if top.score < confidentScoreThreshold {
            return .ambiguous(Array(ranked.prefix(5).map(\.song)), topScore: top.score)
        }

        if ranked.count >= 2, (top.score - ranked[1].score) <= ambiguityScoreMargin {
            let close = ranked.filter { (top.score - $0.score) <= ambiguityScoreMargin }.prefix(5).map(\.song)
            return .ambiguous(Array(close), topScore: top.score)
        }

        return .matched(top.song, score: top.score)
    }

    /// Computes a composite score for `candidate` against `track` using title, artist, duration,
    /// album, and explicit metadata; returns nil when title/version or duration plainly disagree.
    public static func scoreCandidate(_ candidate: Song, for track: SpotifyTrack) -> Int? {
        let wantedTitle = parseTitle(track.title, artist: track.artist)
        let gotTitle = parseTitle(candidate.title, artist: candidate.artist)
        guard !wantedTitle.core.isEmpty, !gotTitle.core.isEmpty else { return nil }
        guard wantedTitle.versions == gotTitle.versions else { return nil }

        let titleScore: Int
        if wantedTitle.core == gotTitle.core {
            titleScore = 45
        } else {
            let wantSet = Set(wantedTitle.words)
            let gotSet = Set(gotTitle.words)
            if wantSet.isSubset(of: gotSet) || gotSet.isSubset(of: wantSet) {
                titleScore = 25
            } else {
                let unionCount = wantSet.union(gotSet).count
                let overlap = unionCount > 0 ? Double(wantSet.intersection(gotSet).count) / Double(unionCount) : 0
                guard overlap >= 0.5 else { return nil }
                titleScore = 15
            }
        }

        let artistPoints = scoreArtists(wanted: track.artists, fallbackCredit: track.artist, got: candidate.artist)

        let durationPoints: Int
        if let wantSec = track.durationSeconds, candidate.durationMillis > 0 {
            let gotSec = candidate.durationMillis / 1_000
            let diff = abs(wantSec - gotSec)
            if diff <= 3 {
                durationPoints = 25
            } else if diff <= 10 {
                durationPoints = 15
            } else if diff <= 30 {
                durationPoints = 5
            } else if diff <= 60 {
                durationPoints = -15
            } else if diff <= 90, wantedTitle.core == gotTitle.core, artistPoints >= 20 {
                durationPoints = -25
            } else {
                return nil
            }
        } else {
            durationPoints = 0
        }

        let albumPoints = scoreAlbums(track.album, candidate.albumName)
        let explicitPoints: Int
        if let wantExplicit = track.isExplicit, let gotExplicit = candidate.isExplicit {
            explicitPoints = wantExplicit == gotExplicit ? 5 : -5
        } else {
            explicitPoints = 0
        }

        return titleScore + artistPoints + durationPoints + albumPoints + explicitPoints
    }

    // MARK: - Normalization Helpers

    private static let bracketedPattern = TextPattern(#"[(\[]([^()\[\]]*)[)\]]"#)
    private static let dashPattern = TextPattern(#"\s+[-–—|]+\s+"#)
    private static let mainTitleFeaturingPattern = TextPattern(#"\b(feat|ft|featuring)\b.*"#, caseInsensitive: true)
    private static let segmentFeaturingPattern = TextPattern(#"\b(feat|ft|featuring|with)\b.*"#, caseInsensitive: true)
    private static let artistSplitRegex = try? NSRegularExpression(
        pattern: #"\s*(?:[,&/;·|]|\band\b|\bx\b|\bvs\.?\b|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)\s*"#,
        options: [.caseInsensitive]
    )

    private static let versionWords: Set<String> = [
        "remix", "remixes", "rmx", "refix", "flip", "bootleg", "mashup", "medley",
        "live", "concert", "unplugged", "acoustic", "instrumental", "karaoke",
        "vocals", "vocal", "acapella", "acappella", "backing", "stems", "stem",
        "cover", "demo", "reprise", "remake", "rework", "extended", "edit",
        "version", "mix", "dub", "vip", "session", "sessions",
        "sped", "slowed", "reverb", "nightcore", "lofi", "orchestral", "symphonic"
    ]

    private static let neutralSegments: Set<String> = [
        "albumversion", "originalversion", "originalmix", "singleversion",
        "radioversion", "radioedit", "stereoversion", "monoversion",
        "studioversion", "fullversion", "standardversion", "explicitversion",
        "deluxeversion", "originaltrack", "remaster", "remastered"
    ]

    private static let trailingNoise: Set<String> = [
        "official", "video", "audio", "lyrics", "lyric", "lyrical", "remaster", "remastered"
    ]

    private static let albumNoiseWords: Set<String> = [
        "album", "deluxe", "edition", "expanded", "remaster", "remastered",
        "version", "explicit", "clean", "bonus", "anniversary", "soundtrack"
    ]

    private struct TitleParts {
        var displayWords: [String]
        var words: [String]
        var core: String
        var versions: [String]
    }

    private static func parseTitle(_ raw: String, artist: String) -> TitleParts {
        var versions = Set<String>()
        var text = raw

        for _ in 0..<3 {
            guard let inner = bracketedPattern.firstGroup(in: text),
                let full = bracketedPattern.firstMatch(in: text)
            else { break }
            classifySegment(normalizedFolded(inner), into: &versions)
            text = text.replacingOccurrences(of: full, with: " ")
        }
        if let open = text.firstIndex(where: { $0 == "(" || $0 == "[" }) {
            classifySegment(normalizedFolded(String(text[open...])), into: &versions)
            text = String(text[..<open])
        }

        for _ in 0..<3 {
            guard let separator = dashPattern.firstMatch(in: text),
                let range = text.range(of: separator)
            else { break }
            let head = String(text[..<range.lowerBound])
            let tail = String(text[range.upperBound...])
            if isArtistHead(normalizedFolded(head), artist: artist) {
                classifySegment(normalizedFolded(head), into: &versions)
                text = tail
            } else {
                classifySegment(normalizedFolded(tail), into: &versions)
                text = head
            }
        }

        if let feat = mainTitleFeaturingPattern.firstMatch(in: text) {
            text = text.replacingOccurrences(of: feat, with: " ")
        }
        var displayWords =
            text
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .map { $0.trimmedText }
            .filter { !$0.isEmpty }
        while displayWords.count > 1, let last = displayWords.last,
            trailingNoise.contains(normalizedFolded(last.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)))
        {
            displayWords.removeLast()
        }
        let foldedForCore = normalizedFolded(text).replacingOccurrences(of: "&", with: " and ")
        var words = alphanumericWords(in: foldedForCore).filter { $0 != "and" }
        while words.count > 1, let last = words.last, trailingNoise.contains(last) {
            words.removeLast()
        }
        return TitleParts(
            displayWords: displayWords,
            words: words,
            core: words.joined(),
            versions: versions.sorted()
        )
    }

    private static func classifySegment(_ segment: String, into versions: inout Set<String>) {
        // Split compound parentheticals (e.g. "Radio Edit - feat. ...") so neutral phrases and
        // featuring credits do not bleed into version classification.
        let subsegments = segment.components(separatedBy: CharacterSet(charactersIn: "-–—,|/"))
        for rawPiece in subsegments {
            var piece = rawPiece
            if let feat = segmentFeaturingPattern.firstMatch(in: piece) {
                piece = piece.replacingOccurrences(of: feat, with: " ")
            }
            let words = alphanumericWords(in: piece)
            guard !words.isEmpty else { continue }
            if neutralSegments.contains(words.joined()) { continue }
            if words.allSatisfy({ neutralSegments.contains($0) || $0.allSatisfy(\.isNumber) }) { continue }

            var filteredWords: [String] = []
            var index = 0
            while index < words.count {
                if index + 1 < words.count && neutralSegments.contains(words[index] + words[index + 1]) {
                    index += 2
                    continue
                }
                filteredWords.append(words[index])
                index += 1
            }

            for word in filteredWords where versionWords.contains(word) {
                versions.insert(word)
            }
        }
    }

    private static func isArtistHead(_ text: String, artist: String) -> Bool {
        let headWords = alphanumericWords(in: text)
        let artistWords = Set(alphanumericWords(in: normalizedFolded(artist)))
        guard !headWords.isEmpty, !artistWords.isEmpty else { return false }
        return headWords.allSatisfy { artistWords.contains($0) }
    }

    private static func scoreArtists(wanted: [String], fallbackCredit: String, got: String) -> Int {
        let wantNames = artistTokens(from: wanted.isEmpty ? splitArtists(fallbackCredit) : wanted)
        let gotNames = artistTokens(from: splitArtists(got))
        if wantNames.isEmpty || gotNames.isEmpty { return 0 }
        if wantNames == gotNames { return 30 }
        if wantNames.contains(where: { want in gotNames.contains(where: { sameArtistName(want, $0) }) }) {
            return 20
        }
        let wantWords = Set(wantNames.flatMap { $0 })
        let gotWords = Set(gotNames.flatMap { $0 })
        if !wantWords.isDisjoint(with: gotWords) { return 5 }
        return -25
    }

    private static func artistTokens(from names: [String]) -> Set<[String]> {
        Set(names.map { alphanumericWords(in: normalizedFolded($0)) }.filter { !$0.isEmpty })
    }

    private static func sameArtistName(_ lhs: [String], _ rhs: [String]) -> Bool {
        lhs == rhs || containsSubsequence(lhs, rhs) || containsSubsequence(rhs, lhs)
    }

    private static func containsSubsequence(_ outer: [String], _ inner: [String]) -> Bool {
        guard !inner.isEmpty, inner.count <= outer.count else { return false }
        return (0...(outer.count - inner.count)).contains { Array(outer[$0..<($0 + inner.count)]) == inner }
    }

    private static func scoreAlbums(_ wanted: String?, _ got: String?) -> Int {
        guard let want = normalizeAlbum(wanted), let have = normalizeAlbum(got) else { return 0 }
        if want == have { return 20 }
        if want.contains(have) || have.contains(want) { return 10 }
        return 0
    }

    private static func normalizeAlbum(_ value: String?) -> String? {
        guard let value = nonEmpty(value) else { return nil }
        var text = normalizedFolded(value)
        for _ in 0..<3 {
            guard let full = bracketedPattern.firstMatch(in: text) else { break }
            text = text.replacingOccurrences(of: full, with: " ")
        }
        let words = alphanumericWords(in: text).filter { !albumNoiseWords.contains($0) }
        return words.isEmpty ? nil : words.joined()
    }

    private static func splitArtists(_ value: String) -> [String] {
        guard !value.isBlankText else { return [] }
        return
            value
            .components(separatedBy: CharacterSet(charactersIn: ",&/;·|"))
            .flatMap { piece in
                splitArtistPiece(piece)
            }
            .map { $0.trimmedText }
            .filter { !$0.isEmpty }
    }

    private static func splitArtistPiece(_ text: String) -> [String] {
        guard let regex = artistSplitRegex else { return [text] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [text] }
        var pieces: [String] = []
        var cursor = 0
        for match in matches {
            pieces.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            cursor = match.range.location + match.range.length
        }
        pieces.append(ns.substring(from: cursor))
        return pieces
    }

    private static func normalizedFolded(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    private static func alphanumericWords(in text: String) -> [String] {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func spotifyID(fromURI uri: String) -> String? {
        let parts = uri.split(separator: ":")
        guard parts.count == 3 else { return nil }
        return String(parts[2])
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmedText, !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func intValue(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        return Int(raw)
    }

    private static func boolValue(_ raw: String?) -> Bool? {
        switch raw {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }
}
