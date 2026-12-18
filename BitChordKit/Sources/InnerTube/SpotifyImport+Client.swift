import BitChordCore
import Foundation

extension SpotifyImport {
    struct ParsedPage {
        var fetchedURL: URL
        var title: String?
        var subtitle: String?
        var thumbnailUrl: String?
        var tracks: [SpotifyTrack]
        var totalTrackCount: Int?
        var nextURL: URL?
        var anonymousToken: String?
    }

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
}
