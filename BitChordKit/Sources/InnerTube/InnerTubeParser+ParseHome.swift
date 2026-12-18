import BitChordCore
import Foundation

extension InnerTubeParser {

    // MARK: - Home feed

    static func parseHome(_ response: InnerTubeJSON) -> [HomeShelf] {
        sectionListContents(response).compactMap { section in
            if let carousel = section.o("musicCarouselShelfRenderer"), let shelf = carouselShelf(carousel) {
                return shelf
            }
            if let plain = section.o("musicShelfRenderer") { return plainShelf(plain) }
            return nil
        }
    }

    /// `contents.singleColumnBrowseResultsRenderer.tabs[0].tabRenderer.content.sectionListRenderer.contents`.
    private static func sectionListContents(_ response: InnerTubeJSON) -> [InnerTubeJSON] {
        response.o("contents").o("singleColumnBrowseResultsRenderer").a("tabs")?.first
            .o("tabRenderer").o("content").o("sectionListRenderer").a("contents") ?? []
    }

    /// The Moods & genres browse page is a set of navigation-button grids, not a normal carousel.
    /// Keep the browse params on every button: they select the playlist shelves that belong to that
    /// exact mood or genre.
    static func parseMoodAndGenres(_ response: InnerTubeJSON) -> [MoodGenreSection] {
        sectionListContents(response).compactMap { section in
            guard let grid = section.o("gridRenderer") else { return nil }
            let title = grid.o("header").o("gridHeaderRenderer").o("title").runs()
            let items: [MoodGenre] = (grid.a("items") ?? []).compactMap { item in
                guard let button = item.o("musicNavigationButtonRenderer"),
                    let endpoint = button.o("clickCommand").o("browseEndpoint")
                        ?? button.o("navigationEndpoint").o("browseEndpoint"),
                    let browseId = endpoint.s("browseId")
                else { return nil }
                let label = button.o("buttonText").runs()
                if label.isBlankText { return nil }
                return MoodGenre(title: label, browseId: browseId, params: endpoint.s("params"))
            }
            if title.isBlankText || items.isEmpty { return nil }
            return MoodGenreSection(title: title, items: items)
        }
    }

    /// More Home shelves off a continuation response.
    ///
    /// Unlike the first page, a continuation envelope doesn't repeat the tabs/section-list wrapper
    /// ``parseHome(_:)`` reads off a fixed path — so the shelves are walked out wherever they land
    /// instead, the same tradeoff ``collectSongsDeep(_:)`` makes for song rows. Preserves the order
    /// they were found in, since a carousel and a plain shelf never share a parent node.
    static func parseHomeContinuation(_ root: InnerTubeJSON) -> [HomeShelf] {
        var out: [HomeShelf] = []
        func walk(_ node: InnerTubeJSON) {
            switch node {
            case .object(let object):
                if let carousel = object["musicCarouselShelfRenderer"], case .object = carousel,
                    let shelf = carouselShelf(carousel)
                {
                    out.append(shelf)
                }
                if let plain = object["musicShelfRenderer"], case .object = plain, let shelf = plainShelf(plain) {
                    out.append(shelf)
                }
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

    private static func carouselShelf(_ carousel: InnerTubeJSON) -> HomeShelf? {
        let header = carousel.o("header").o("musicCarouselShelfBasicHeaderRenderer")
        let title = header.o("title").runs()
        let strapline = header.o("strapline").runs()
        // Whole shelves like "Video charts" carry nothing but video compilations — each card would
        // fail its own video check on the way to a dead-end page, so the shelf is dropped outright.
        if Patterns.videoWord.containsMatch(in: title) { return nil }
        let items: [ShelfItem] = (carousel.a("contents") ?? []).compactMap { item in
            if let card = parseTwoRowItem(item.o("musicTwoRowItemRenderer")) { return card }
            if let song = parseResponsiveListItem(item.o("musicResponsiveListItemRenderer")), !song.isVideo {
                return ShelfItem(
                    title: song.title, subtitle: song.artist, thumbnailUrl: song.thumbnailUrl, videoId: song.videoId,
                    browseId: nil)
            }
            // A chart row with nothing to play — "Top artists" lists the artist alone, no track —
            // falls through parseResponsiveListItem (it demands a videoId) and used to drop the
            // whole shelf.
            return parseArtistRow(item.o("musicResponsiveListItemRenderer"))
        }
        if items.isEmpty { return nil }
        return HomeShelf(title: title.isBlankText ? "For you" : title, items: items, subtitle: strapline)
    }

    private static func plainShelf(_ shelf: InnerTubeJSON) -> HomeShelf? {
        let title = shelf.o("title").runs()
        if Patterns.videoWord.containsMatch(in: title) { return nil }
        let items = (shelf.a("contents") ?? [])
            .compactMap { parseResponsiveListItem($0.o("musicResponsiveListItemRenderer")) }
            .filter { !$0.isVideo }
            .map {
                ShelfItem(
                    title: $0.title, subtitle: $0.artist, thumbnailUrl: $0.thumbnailUrl, videoId: $0.videoId,
                    browseId: nil)
            }
        if items.isEmpty { return nil }
        return HomeShelf(title: title.isBlankText ? "For you" : title, items: items)
    }

    // MARK: - Artist page

    /// Artist landing page: a "Top songs" shelf (only ~5 rows, but its header links to a playlist
    /// with the full list) plus carousels for Albums, Singles & EPs and friends.
    static func parseArtistPage(
        _ response: InnerTubeJSON, uploads: PrivateUploadContext = .empty
    ) -> ArtistPage {
        var songs: [Song] = []
        var moreSongs: String?
        var shelves: [HomeShelf] = []
        let header = response["header"]
        // "Top songs" rows are billed by the page they sit on: the subtitle beside them counts plays
        // where a search row names the artist.
        let credit = Credits(artistName: artistName(header))

        for section in sectionListContents(response) {
            if let shelf = section.o("musicShelfRenderer") {
                for row in shelf.a("contents") ?? [] {
                    if let song = parseResponsiveListItem(
                        row.o("musicResponsiveListItemRenderer"), fallback: credit, uploads: uploads)
                    {
                        songs.append(song)
                    }
                }
                if moreSongs == nil {
                    moreSongs = shelf.o("title").a("runs")?.first
                        .o("navigationEndpoint").o("browseEndpoint").s("browseId")
                }
            }
            if let carousel = section.o("musicCarouselShelfRenderer") {
                let carouselHeader = carousel.o("header").o("musicCarouselShelfBasicHeaderRenderer")
                let title = carouselHeader.o("title").runs()
                if Patterns.videoWord.containsMatch(in: title) { continue }
                let items = (carousel.a("contents") ?? [])
                    .compactMap { parseTwoRowItem($0.o("musicTwoRowItemRenderer")) }
                    .filter { $0.browseId != nil }
                let moreEndpoint: InnerTubeJSON? =
                    carouselHeader.o("title").a("runs")?.lazy.compactMap {
                        $0.o("navigationEndpoint").o("browseEndpoint")
                    }.first
                    ?? carouselHeader.o("moreContentButton").o("buttonRenderer").o("navigationEndpoint").o(
                        "browseEndpoint")
                    ?? carouselHeader.o("moreContentButton").o("musicMoreContentButtonRenderer").o("navigationEndpoint")
                    .o("browseEndpoint")
                    ?? carouselHeader.a("endIcons")?.lazy.compactMap {
                        $0.o("musicNavigationButtonRenderer").o("clickCommand").o("browseEndpoint")
                            ?? $0.o("musicNavigationButtonRenderer").o("navigationEndpoint").o("browseEndpoint")
                    }.first
                    ?? carouselHeader.o("navigationEndpoint").o("browseEndpoint")
                if !title.isBlankText, !items.isEmpty {
                    shelves.append(
                        HomeShelf(
                            title: title,
                            items: items,
                            moreBrowseId: moreEndpoint.s("browseId"),
                            moreParams: moreEndpoint.s("params")
                        ))
                }
            }
        }
        return ArtistPage(
            songs: songs,
            moreSongsBrowseId: moreSongs,
            sections: shelves,
            thumbnailUrl: artistThumbnail(header),
            name: credit.artistName,
            description: parseDescription(response),
            subscriberCountText: subscriberCount(header),
            monthlyListenerCount: monthlyListeners(header),
            subscription: subscription(header)
        )
    }

    /// The header's subscribe button, as state rather than as a label — see ``SubscriptionState``.
    ///
    /// Same two shapes ``subscriberCount(_:)`` has to cope with, read in the same order. The channel
    /// id is taken off the button rather than off the browse id the page was fetched with: they are
    /// usually the same `UC…`, but a page reached through one of YouTube's aliases is the case where
    /// they aren't, and the button is the side that knows what it would act on.
    private static func subscription(_ header: InnerTubeJSON?) -> SubscriptionState? {
        guard let immersive = header.o("musicImmersiveHeaderRenderer") else { return nil }
        // Both shapes are tried rather than the first one found being trusted: the newer button is
        // sometimes only the count, and a page that ships both is one where the state is on the
        // other one.
        let buttons = [
            immersive.o("subscriptionButton2").o("subscribeButtonRenderer"),
            immersive.o("subscriptionButton").o("subscribeButtonRenderer")
        ].compactMap { $0 }
        for button in buttons {
            // Absent on a signed-out response, where the button is only ever an invitation to sign
            // in and toggling it would be a write with nothing behind it.
            // Kotlin reads this with JsonPrimitive.booleanOrNull, which also accepts the
            // string-encoded "true"/"false" YouTube sometimes ships, so the string form is
            // accepted here too (case-insensitively, like kotlinx.serialization).
            let subscribed: Bool
            if case .bool(let flag)? = button["subscribed"] {
                subscribed = flag
            } else if let raw = button["subscribed"]?.primitiveContent?.lowercased(),
                raw == "true" || raw == "false"
            {
                subscribed = raw == "true"
            } else {
                continue
            }
            let channelId =
                button.s("channelId")
                ?? button.a("serviceEndpoints")?.lazy.compactMap {
                    $0.o("subscribeEndpoint").a("channelIds")?.first?.primitiveContent
                }.first
            guard let channelId else { continue }
            return SubscriptionState(channelId: channelId, subscribed: subscribed)
        }
        return nil
    }

    /// "1.2M subscribers" off the artist header's subscribe button — YouTube ships two shapes of it
    /// depending on how the page was served, and the button carries the count under one of three
    /// keys across those shapes.
    private static func subscriberCount(_ header: InnerTubeJSON?) -> String? {
        guard let immersive = header.o("musicImmersiveHeaderRenderer") else { return nil }
        let button2 = immersive.o("subscriptionButton2").o("subscribeButtonRenderer")
        let button1 = immersive.o("subscriptionButton").o("subscribeButtonRenderer")
        return button2.o("subscriberCountWithSubscribeText").firstRunText()
            ?? button1.o("longSubscriberCountText").firstRunText()
            ?? button1.o("shortSubscriberCountText").firstRunText()
    }

    /// "3.4M monthly listeners", off the same header as ``subscriberCount(_:)``.
    private static func monthlyListeners(_ header: InnerTubeJSON?) -> String? {
        header.o("musicImmersiveHeaderRenderer").o("monthlyListenerCount").firstRunText()
    }

    /// The name the page bills itself under. A track credited to a trio hands its callers all three
    /// names at once, so the page's own header is what says which of them is actually open.
    static func artistName(_ header: InnerTubeJSON?) -> String? {
        guard let renderer = header.o("musicImmersiveHeaderRenderer") ?? header.o("musicVisualHeaderRenderer") else {
            return nil
        }
        let title = renderer.o("title").runs()
        return title.isBlankText ? nil : title
    }

    /// The artist's own picture, off whichever header shape came back — the immersive header serves
    /// it as `thumbnail`, the visual header as `foregroundThumbnail` over a banner. Callers that
    /// arrive from a track only know that track's cover art, so this is what a page is meant to
    /// show instead.
    private static func artistThumbnail(_ header: InnerTubeJSON?) -> String? {
        guard let header else { return nil }
        let immersive = header.o("musicImmersiveHeaderRenderer")
        let visual = header.o("musicVisualHeaderRenderer")
        let renderer =
            (immersive.o("thumbnail") ?? visual.o("foregroundThumbnail") ?? visual.o("thumbnail"))
            .o("musicThumbnailRenderer")
            // Header shapes drift; fall back to the first image anywhere under the header rather
            // than to the caller's album art.
            ?? collectRenderers(header, "musicThumbnailRenderer").first
        return renderer.o("thumbnail").a("thumbnails").bestThumbnail()
    }
}
