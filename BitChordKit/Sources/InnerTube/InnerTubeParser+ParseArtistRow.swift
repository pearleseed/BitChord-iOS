import BitChordCore
import Foundation

extension InnerTubeParser {

    /// A chart row that names an artist rather than a track — "Top artists" on the Charts page lists
    /// 40 of them with no song attached, so there is no `videoId` for parseResponsiveListItem to key
    /// off. Read here off the row's own `navigationEndpoint` instead and pointed at the artist page
    /// rather than dropped.
    static func parseArtistRow(_ renderer: InnerTubeJSON?) -> ShelfItem? {
        guard let renderer else { return nil }
        let endpoint = renderer.o("navigationEndpoint").o("browseEndpoint")
        guard pageTypeOf(endpoint).contains("ARTIST"), let browseId = endpoint.s("browseId") else { return nil }
        let columns = renderer.a("flexColumns") ?? []
        let title = columns.first.o("musicResponsiveListItemFlexColumnRenderer").o("text").runs()
        if title.isBlankText { return nil }
        let subtitle = columns.element(at: 1).o("musicResponsiveListItemFlexColumnRenderer").o("text").runs()
        return ShelfItem(
            title: title,
            subtitle: subtitle,
            thumbnailUrl: renderer.o("thumbnail").o("musicThumbnailRenderer").o("thumbnail").a("thumbnails")
                .bestThumbnail(),
            videoId: nil,
            browseId: browseId
        )
    }

    /// The artist / album pages a run list links out to, and their names.
    struct Credits: Hashable, Sendable {
        var artistId: String?
        var artistName: String?
        var albumId: String?
        var albumName: String?
    }

    static func creditsOf(_ runs: [InnerTubeJSON]) -> Credits {
        var credits = Credits()
        for run in runs {
            let browse = run.o("navigationEndpoint").o("browseEndpoint")
            guard let id = browse.s("browseId") else { continue }
            let pageType = pageTypeOf(browse)
            if pageType.contains("ARTIST"), credits.artistId == nil {
                credits.artistId = id
                credits.artistName = run.s("text")
            } else if pageType.contains("ALBUM"), credits.albumId == nil {
                credits.albumId = id
                credits.albumName = run.s("text")
            }
        }
        return credits
    }

    /// Every name in the artist segment, including names without a browse link. YouTube alternates
    /// name and separator runs inside a bullet-delimited segment, but only some names are guaranteed
    /// to carry an artist endpoint.
    static func artistNamesFromRuns(_ runs: [InnerTubeJSON]) -> String? {
        var groups: [[InnerTubeJSON]] = [[]]
        for run in runs {
            if run.s("text")?.trimmedText == "•" {
                groups.append([])
            } else {
                groups[groups.count - 1].append(run)
            }
        }
        guard
            let artistGroup = groups.first(where: { group in
                group.contains { pageTypeOf($0.o("navigationEndpoint").o("browseEndpoint")).contains("ARTIST") }
            })
        else { return nil }
        let names = artistGroup.enumerated().compactMap { index, run -> String? in
            guard index % 2 == 0, let text = run.s("text")?.trimmedText, !text.isBlankText else { return nil }
            return text
        }.distinctElements()
        let joined = names.joined(separator: ", ")
        return joined.isBlankText ? nil : joined
    }

    /// Who a release page is billed to, off its own header.
    ///
    /// An album or single doesn't repeat the credit on every track — it says "Single • Dhanda
    /// Nyoliwala" once at the top and then lists bare titles, so every row read on its own comes back
    /// as "Unknown artist". The header is that missing credit, and carries the artist's browse id
    /// with it, so the long-press menu can still open the artist page from those rows.
    ///
    /// Only releases, never playlists: a playlist's header names whoever put it together, which is
    /// not what its tracks are by. Playlist rows carry their own credits anyway.
    static func pageCredit(_ root: InnerTubeJSON) -> Credits {
        guard let header = headerRenderer(root) else { return Credits() }
        // The current header hangs the artist off a strapline above the title; the older one packs
        // it into the subtitle, "Album • Artist • 2024".
        let lines = headerCreditLines.map { header.o($0).a("runs") ?? [] }
        // Split per line, not across them: the strapline and the subtitle are separate sentences,
        // and running them together would weld the artist onto the word that says this is a release.
        let parts = lines.flatMap { line in
            line.map { $0.s("text") ?? "" }.joined().splitText(anyOf: [" • ", " · "]).map(\.trimmedText)
        }
        if !parts.contains(where: { releaseWords.contains($0.lowercased()) }) { return Credits() }

        var credits = creditsOf(lines.flatMap { $0 })
        if let creditedArtists = lines.lazy.compactMap({ artistNamesFromRuns($0) }).first {
            credits.artistName = creditedArtists
            return credits
        }
        // An artist YouTube has no page for is named in the same line without a link to follow,
        // leaving the name as the only thing to go on.
        credits.artistName = parts.first {
            !$0.isBlankText && !typeWords.contains($0.lowercased()) && !Patterns.tally.matches($0)
                && !Patterns.year.matches($0) && !Patterns.duration.matches($0)
        }
        return credits
    }

    private static func headerRenderer(_ root: InnerTubeJSON) -> InnerTubeJSON? {
        headerRenderers.lazy.compactMap { collectRenderers(root, $0).first }.first
    }

    /// How an album or playlist page bills itself, off its own header.
    public struct BrowseHeader: Hashable, Sendable {
        public var title: String
        /// The line under it — "Album • Artist • 2024", or a playlist's blurb.
        public var subtitle: String
        public var thumbnailUrl: String?

        public init(title: String, subtitle: String, thumbnailUrl: String?) {
            self.title = title
            self.subtitle = subtitle
            self.thumbnailUrl = thumbnailUrl
        }
    }

    /// What a release or playlist page calls itself.
    ///
    /// Every other way into a detail page comes from a card that already carried the name and the
    /// cover. A YouTube Music link tapped outside the app carries a browse id and nothing else — see
    /// ``MusicLink`` — and a page with a blank title over a track list reads as half-loaded.
    static func parseBrowseHeader(_ root: InnerTubeJSON) -> BrowseHeader? {
        guard let header = headerRenderer(root) else { return nil }
        let title = header.o("title").runs()
        if title.isBlankText { return nil }
        // Current headers split the artist and release details across these two lines: the
        // strapline has the artist, while the subtitle holds "Album • 2024". Keep both; taking only
        // the first silently loses the release year on album pages.
        let subtitle =
            headerCreditLines
            .map { header.o($0).runs() }
            .filter { !$0.isBlankText }
            .distinctElements()
            .joined(separator: " • ")
        return BrowseHeader(
            title: title,
            subtitle: subtitle,
            // Header shapes drift — a cropped square here, a plain thumbnail there — so the first
            // image under the header is the cover.
            thumbnailUrl: collectRenderers(header, "musicThumbnailRenderer").first.o("thumbnail").a("thumbnails")
                .bestThumbnail()
        )
    }

    /// The playlist that contains a catalogue album's complete track listing.
    ///
    /// Album browse pages can expose only a short preview even though their header reports the
    /// release's full song count. The play action points at the playlist that backs the release,
    /// which is the authoritative listing. The search stays scoped to the page header:
    /// recommendation shelves contain play actions for other releases too.
    static func parseAlbumPlaylistId(_ root: InnerTubeJSON) -> String? {
        if let header = headerRenderer(root) {
            if let id = collectRenderers(header, "musicPlayButtonRenderer").lazy.compactMap(playlistIdFromPlayAction)
                .first
            {
                return id
            }
            if let id = collectRenderers(header, "buttonRenderer").lazy.compactMap(playlistIdFromPlayAction).first {
                return id
            }
        }
        // Some album layouts omit the header play button but repeat the same playlist in the
        // canonical album URL.
        guard let canonical = root.o("microformat").o("microformatDataRenderer").s("urlCanonical") else { return nil }
        let id = canonical.substring(after: "list=", missing: "").substring(before: "&")
        return id.isBlankText ? nil : id
    }

    private static func playlistIdFromPlayAction(_ element: InnerTubeJSON) -> String? {
        let endpoint = element.o("playNavigationEndpoint") ?? element.o("navigationEndpoint") ?? element
        return endpoint.o("watchPlaylistEndpoint").s("playlistId") ?? endpoint.o("watchEndpoint").s("playlistId")
    }

    /// The editorial blurb YouTube Music writes for a release or an artist — "About the album" /
    /// "About the artist" on the web player.
    ///
    /// It arrives as its own shelf (`musicDescriptionShelfRenderer`) on a current-layout page, but
    /// the field also turns up directly on the header on some responses, so both are tried. Absent
    /// from a playlist page, which is why callers only surface it for albums and artists.
    static func parseDescription(_ root: InnerTubeJSON) -> String? {
        let shelf = collectRenderers(root, "musicDescriptionShelfRenderer").first.o("description").runs()
        if !shelf.isBlankText { return shelf }
        for name in headerRenderers + ["musicImmersiveHeaderRenderer"] {
            let onHeader = collectRenderers(root, name).first.o("description").runs()
            if !onHeader.isBlankText { return onHeader }
        }
        return nil
    }

    // MARK: - Account

    /// The account header buried in the `account_menu` popup. Not every client gets an `email` back
    /// — some return only the @handle — so whichever is present is used as the secondary line.
    static func parseAccount(_ response: InnerTubeJSON) -> Account? {
        guard let header = collectRenderers(response, "activeAccountHeaderRenderer").first else { return nil }
        let name = header.o("accountName").runs()
        if name.isBlankText { return nil }
        var email = header.o("email").runs()
        if email.isBlankText { email = header.o("email").s("simpleText") ?? "" }
        if email.isBlankText { email = header.o("channelHandle").runs() }
        return Account(name: name, email: email, thumbnailUrl: header.o("accountPhoto").a("thumbnails").bestThumbnail())
    }

    /// The channels a switcher response offers, in the order YouTube lists them.
    ///
    /// Read by scanning for `accountItem` rather than by walking a fixed path: the two endpoints that
    /// produce this list (`account/accounts_list` and `getAccountSwitcherEndpoint`) wrap the same
    /// item renderer in different envelopes.
    ///
    /// The two tokens are likewise found by name anywhere inside the item. They arrive as a list of
    /// single-key objects under `supportedTokens`, in no promised order and alongside tokens meant
    /// for other purposes, so a positional read of that list would be a guess.
    ///
    /// An entry with neither token is dropped: there would be nothing to send for it, and offering a
    /// channel that silently keeps the current one is worse than not listing it.
    static func parseAccountChannels(_ root: InnerTubeJSON) -> [AccountChannel] {
        collectRenderers(root, "accountItem").compactMap { item -> AccountChannel? in
            var name = item.o("accountName").runs()
            if name.isBlankText { name = item.o("accountName").s("simpleText") ?? "" }
            if name.isBlankText { return nil }
            let pageId = item.findString("pageId")
            let dataSyncId = YouTubeWebLogin.normalizeDataSyncId(item.findString("datasyncIdToken"))
            if pageId == nil && dataSyncId == nil { return nil }
            var subtitle = item.o("channelHandle").runs()
            if subtitle.isBlankText { subtitle = item.o("channelHandle").s("simpleText") ?? "" }
            if subtitle.isBlankText { subtitle = item.o("accountByline").runs() }
            if subtitle.isBlankText { subtitle = item.o("accountByline").s("simpleText") ?? "" }
            return AccountChannel(
                name: name,
                subtitle: subtitle,
                thumbnailUrl: item.o("accountPhoto").a("thumbnails").bestThumbnail(),
                pageId: pageId,
                dataSyncId: dataSyncId,
                activeOnWeb: item["isSelected"]?.primitiveContent == "true"
            )
        }.distinct(by: \.key)
    }
}
