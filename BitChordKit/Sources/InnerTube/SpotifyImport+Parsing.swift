import BitChordCore
import Foundation

extension SpotifyImport {
    static func parsePublicPageData(_ data: Data, fetchedURL: URL, playlistId: String) throws -> ParsedPage {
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

        if let playlistV2 = root.o("data").o("playlistV2") {
            return parsePathfinderPlaylistNode(playlistV2, fetchedURL: fetchedURL, anonymousToken: nil)
        }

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
        let artists = TrackMatchScoring.splitArtists(subtitle)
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

    private static func spotifyID(fromURI uri: String) -> String? {
        let parts = uri.split(separator: ":")
        guard parts.count == 3 else { return nil }
        return String(parts[2])
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmedText, !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func intValue(_ raw: String?) -> Int? {
        raw.flatMap(Int.init)
    }

    private static func boolValue(_ raw: String?) -> Bool? {
        switch raw {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }
}
