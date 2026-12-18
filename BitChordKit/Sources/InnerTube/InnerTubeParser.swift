import BitChordCore
import Foundation

// Ports data/innertube/InnertubeParser.kt.

/// Turns Innertube responses into the app's models.
///
/// Innertube responses are deeply nested and their shape drifts between layouts (single-column vs
/// two-column browse, shelf vs carousel). Rather than hard-coding every path, structured parsing is
/// used where the layout is stable (search, home) and a recursive scan where it is not (playlists,
/// library) — see ``collectSongsDeep(_:)``.
public enum InnerTubeParser {

    static let libraryIcons = ["LIBRARY_ADD", "LIBRARY_REMOVE", "LIBRARY_SAVED"]

    static let ownerIcons: Set<String> = ["DELETE", "EDIT"]

    /// Playlist-id prefixes nothing can be added to: `LM` is Liked Music (a song joins it by being
    /// liked), `SE` is Episodes for Later, `RD` is a generated radio mix, and `OLAK`/`MPRE` are
    /// albums wearing a playlist id.
    static let notEditable = ["LM", "SE", "RD", "OLAK", "MPRE"]

    /// Header words that mark a page as a release, whose rows share its credit.
    static let releaseWords: Set<String> = ["album", "single", "ep"]
    static let headerRenderers = ["musicResponsiveHeaderRenderer", "musicDetailHeaderRenderer"]
    /// Header lines that name the artist, in either header shape.
    static let headerCreditLines = ["straplineTextOne", "subtitle"]
    static let typeWords: Set<String> = [
        "song", "video", "album", "single", "ep", "artist", "playlist", "podcast", "episode"
    ]

}

extension InnerTubeParser {

    // MARK: - Search

    /// One page of search rows, plus the token for the next page if YouTube offers one.
    public struct SearchPage: Hashable, Sendable {
        public var rows: [SearchResult]
        public var continuation: String?

        public init(rows: [SearchResult], continuation: String?) {
            self.rows = rows
            self.continuation = continuation
        }
    }

    static func parseSearchSongs(_ response: InnerTubeJSON) -> [Song] {
        parseSearch(response).compactMap { result in
            if case .track(let song) = result { return song }
            return nil
        }
    }

    /// Search results are heterogeneous: songs carry a videoId, while albums, artists and playlists
    /// carry a browseId plus a page type. Both arrive as `musicResponsiveListItemRenderer`, so each
    /// row is classified on the way out.
    static func parseSearch(_ response: InnerTubeJSON) -> [SearchResult] {
        parseSearchPage(response).rows
    }

    static func parseSearchPage(
        _ response: InnerTubeJSON,
        includeVideos: Bool = false,
        uploads: PrivateUploadContext = .empty
    ) -> SearchPage {
        let cards = collectRenderers(response, "musicCardShelfRenderer")
        // The "All" tab spreads results across several shelf types (card shelf for the top result,
        // then one shelf per category). Its promoted top result lives on the card itself, not in a
        // responsive row, so read it first before walking the ordinary result rows.
        let topResults: [SearchResult] =
            includeVideos
            ? []
            : cards.compactMap { card in
                if let song = parseCardShelfSong(card, uploads: uploads) { return .topTrack(song) }
                if let item = parseCardShelfBrowse(card) { return .browse(item) }
                return nil
            }
        // The rows tucked inside an artist's promoted card carry the credit that card bills them
        // to — see cardShelfCredit. Android matched them by object identity against the card's own
        // rows; here each row is collected together with the credit of the card it sits in.
        let rows = collectRowsWithCardCredit(response, includeCardCredit: !includeVideos)

        var seen = Set<String>()
        var parsed: [SearchResult] = []
        for result in topResults {
            switch result {
            case .topTrack(let song):
                // The mixed All page stays music-only; music-video uploads belong exclusively to
                // the dedicated Videos tab.
                if !song.isVideo, seen.insert("v:\(song.videoId)").inserted { parsed.append(result) }
            case .browse(let item):
                if seen.insert("b:\(item.browseId)").inserted { parsed.append(result) }
            case .track:
                break
            }
        }
        for (renderer, cardCredit) in rows {
            // Browse rows are tested first: an album row also carries a "play album" videoId in its
            // overlay, so checking for a track first would misread every album as a single song.
            if let browse = parseBrowseItem(renderer) {
                if seen.insert("b:\(browse.browseId)").inserted { parsed.append(.browse(browse)) }
            } else if let song = parseResponsiveListItem(
                renderer, fallback: cardCredit ?? Credits(), uploads: uploads)
            {
                // The mixed All page stays music-only; the dedicated Videos filter is the one place
                // music-video uploads belong.
                if song.isVideo == includeVideos, seen.insert("v:\(song.videoId)").inserted {
                    parsed.append(.track(song))
                }
            }
        }
        return SearchPage(rows: parsed, continuation: continuationToken(response))
    }

    /// The typeahead queries out of a `music/get_search_suggestions` response.
    ///
    /// Two sections come back. The first is what this reads: query strings, as
    /// `searchSuggestionRenderer`. The second — present signed in, and for some terms signed out —
    /// is entity rows for songs and artists. Those are deliberately ignored: what the field is being
    /// filled in with is a query, and a row that navigates straight to a track instead is a
    /// different feature with a different tap target.
    ///
    /// `searchEndpoint.query` is preferred over the display text because the display text arrives
    /// split into runs purely so the typed prefix can be bold-faced, with no separator of its own to
    /// rejoin on.
    static func parseSearchSuggestions(_ response: InnerTubeJSON) -> [String] {
        collectRenderers(response, "searchSuggestionRenderer")
            .compactMap { renderer -> String? in
                let query =
                    renderer.o("navigationEndpoint").o("searchEndpoint").s("query")
                    ?? renderer.o("suggestion").runs()
                return query.isBlankText ? nil : query
            }
            .distinctElements()
    }

    /// Depth-first collection of a named renderer, preserving document order.
    static func collectRenderers(_ root: InnerTubeJSON, _ name: String) -> [InnerTubeJSON] {
        var out: [InnerTubeJSON] = []
        func walk(_ node: InnerTubeJSON) {
            switch node {
            case .object(let object):
                if let found = object[name], case .object = found { out.append(found) }
                for value in object.values { walk(value) }
            case .array(let array):
                for value in array { walk(value) }
            default:
                break
            }
        }
        walk(root)
        return out
    }

    static func collectRenderers(_ root: InnerTubeJSON?, _ name: String) -> [InnerTubeJSON] {
        guard let root else { return [] }
        return collectRenderers(root, name)
    }

    /// Every `musicResponsiveListItemRenderer` in document order, each paired with the credit of the
    /// outermost artist card it sits inside (nil outside one).
    private static func collectRowsWithCardCredit(
        _ root: InnerTubeJSON,
        includeCardCredit: Bool
    ) -> [(InnerTubeJSON, Credits?)] {
        var out: [(InnerTubeJSON, Credits?)] = []
        func walk(_ node: InnerTubeJSON, credit: Credits?) {
            switch node {
            case .object(let object):
                var inherited = credit
                if let row = object["musicResponsiveListItemRenderer"], case .object = row {
                    out.append((row, credit))
                }
                // A card's own key is walked with its credit in force, so its rows pick it up.
                for (key, value) in object.entries {
                    if key == "musicCardShelfRenderer", case .object = value, includeCardCredit {
                        inherited = credit ?? cardShelfCredit(value)
                        walk(value, credit: inherited)
                        inherited = credit
                    } else {
                        walk(value, credit: inherited)
                    }
                }
            case .array(let array):
                for value in array { walk(value, credit: credit) }
            default:
                break
            }
        }
        walk(root, credit: nil)
        return out
    }

    static func parseBrowseItem(_ renderer: InnerTubeJSON) -> BrowseItem? {
        guard let endpoint = renderer.o("navigationEndpoint").o("browseEndpoint"),
            let browseId = endpoint.s("browseId")
        else { return nil }
        let pageType = pageTypeOf(endpoint)

        let columns = renderer.a("flexColumns") ?? []
        let title = columns.first.o("musicResponsiveListItemFlexColumnRenderer").o("text").runs()
        if title.isBlankText { return nil }

        let subtitle = columns.element(at: 1).o("musicResponsiveListItemFlexColumnRenderer").o("text").runs()
        // A playlist/album billed as a video chart/compilation — "N videos" in the subtitle, or
        // "video" right in the title, e.g. "Daily Top Music Videos" — would have every row dropped by
        // parseResponsiveListItem anyway, so skip the dead-end card rather than link to an empty page.
        if Patterns.videoWord.containsMatch(in: title) || Patterns.videoWord.containsMatch(in: subtitle) { return nil }

        return BrowseItem(
            browseId: browseId,
            title: title,
            subtitle: subtitle,
            thumbnailUrl: renderer.o("thumbnail").o("musicThumbnailRenderer").o("thumbnail").a("thumbnails")
                .bestThumbnail(),
            type: browseType(forPageType: pageType)
        )
    }

    static func browseType(forPageType pageType: String) -> BrowseType {
        if pageType.contains("ALBUM") { return .album }
        if pageType.contains("ARTIST") { return .artist }
        if pageType.contains("PLAYLIST") { return .playlist }
        return .other
    }

    static func pageTypeOf(_ browseEndpoint: InnerTubeJSON?) -> String {
        browseEndpoint.o("browseEndpointContextSupportedConfigs")
            .o("browseEndpointContextMusicConfig").s("pageType") ?? ""
    }
}
