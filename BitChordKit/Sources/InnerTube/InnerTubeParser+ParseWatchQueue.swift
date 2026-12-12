import BitChordCore
import Foundation

extension InnerTubeParser {

    // MARK: - Watch queue

    /// Tracks of a watch queue (`next` response) — the AutoPlay radio mix.
    static func parseWatchQueue(_ root: InnerTubeJSON) -> [Song] {
        var order: [String] = []
        var byId: [String: Song] = [:]
        for renderer in collectRenderers(root, "playlistPanelVideoRenderer") {
            guard let videoId = renderer.s("videoId") else { continue }
            let title = renderer.o("title").runs()
            if title.isBlankText { continue }
            // The byline packs artist, views and likes into one run list; only the leading runs
            // before the first bullet are the credit.
            let bylineRuns = renderer.o("longBylineText").a("runs") ?? []
            let byline = bylineRuns.map { $0.s("text") ?? "" }
            let artist = byline.prefix { !$0.contains("•") }.joined().trimmedText
            // Those same runs link out to the artist and album pages, which is how a track started
            // from the queue knows where it came from.
            let credits = creditsOf(bylineRuns)
            let length = renderer.o("lengthText").runs()
            let song = Song(
                videoId: videoId,
                title: title,
                artist: artist,
                thumbnailUrl: renderer.o("thumbnail").a("thumbnails").bestThumbnail(),
                durationText: length.isBlankText ? nil : length,
                artistId: credits.artistId,
                albumId: credits.albumId,
                albumName: credits.albumName,
                // A catalogue track is credited "Artist • Album • Year"; the matching music video is
                // "Artist • 417M views • 2.4M likes".
                isVideo: byline.contains { $0.range(of: "views", options: .caseInsensitive) != nil },
                isExplicit: hasExplicitBadge(renderer)
            )
            let previous = byId.updateValue(song, forKey: videoId)
            if previous == nil { order.append(videoId) }
        }
        return order.compactMap { byId[$0] }
    }

    /// The account's own state for one track, read off the watch queue's row menu: the thumbs rating,
    /// and the tokens that toggle library membership.
    ///
    /// Read from `next` because there is nowhere cheaper — no endpoint answers "is this liked" on its
    /// own, and library membership is only ever expressed as a pair of opaque tokens attached to a
    /// rendered row. Scoped to `videoId`'s row: reading the first `likeButtonRenderer` in the
    /// response would answer for whichever track happened to be rendered first.
    static func parseSongMenu(_ root: InnerTubeJSON, videoId: String) -> SongMenu? {
        guard
            let row = collectRenderers(root, "playlistPanelVideoRenderer").first(where: { $0.s("videoId") == videoId })
        else {
            return nil
        }
        // Nil, not .indifferent, for anything this row doesn't actually say — see
        // SongMenu.likeStatus. A missing like button and a stated "no rating" are different answers.
        let likeStatus: LikeStatus?
        switch collectRenderers(row, "likeButtonRenderer").first.s("likeStatus") {
        case "LIKE": likeStatus = .like
        case "DISLIKE": likeStatus = .dislike
        case "INDIFFERENT": likeStatus = .indifferent
        default: likeStatus = nil
        }

        // A row's menu carries several toggles that all hang a feedback token off the same endpoint
        // — "Don't recommend this", "Remove from history". Only the one wearing a library icon is
        // this one; taking the first token that turned up meant reading a stranger's state.
        let toggle = collectRenderers(row, "toggleMenuServiceItemRenderer").first {
            feedbackToken($0, "defaultServiceEndpoint") != nil && isLibraryToggle($0)
        }
        // A toggle states the action available *now* as its default and the way back as its toggled
        // half, so which icon leads also says whether the track is in the library already.
        let defaultAdds = toggle.o("defaultIcon").s("iconType") == "LIBRARY_ADD"
        let defaultToken = toggle.flatMap { feedbackToken($0, "defaultServiceEndpoint") }
        let toggledToken = toggle.flatMap { feedbackToken($0, "toggledServiceEndpoint") }
        return SongMenu(
            likeStatus: likeStatus,
            inLibrary: toggle != nil && !defaultAdds,
            addToLibraryToken: defaultAdds ? defaultToken : toggledToken,
            removeFromLibraryToken: defaultAdds ? toggledToken : defaultToken
        )
    }

    private static func feedbackToken(_ element: InnerTubeJSON, _ endpoint: String) -> String? {
        element.o(endpoint).o("feedbackEndpoint").s("feedbackToken")
    }

    /// Whether a toggle menu item is the library one, told by its icons rather than by its label —
    /// the label is localised, the icon type never is.
    private static func isLibraryToggle(_ element: InnerTubeJSON) -> Bool {
        libraryIcons.contains {
            element.o("defaultIcon").s("iconType") == $0 || element.o("toggledIcon").s("iconType") == $0
        }
    }

    // MARK: - Library state and ownership

    /// Whether the album or playlist a browse response describes is in the library, and the id that
    /// would change that — see ``LibraryState``.
    ///
    /// A release's save control is a `toggleButtonRenderer` wearing YouTube's bookmark icons, *not* a
    /// like button: every track row on the page carries a `likeButtonRenderer` aimed at its own
    /// video, and the release carries none at all.
    ///
    /// The id is read from the header's *play* button, because it isn't the browse id the page was
    /// fetched with: an `MPREb…` album is backed by an `OLAK5uy_…` playlist. Scoped to the header
    /// rather than walked for: an album page's "more from this artist" carousel is full of *other*
    /// releases' playlist ids, ahead of the header in document order.
    ///
    /// Nil when the header has no save button to read: a continuation, a signed-out page, an
    /// auto-playlist, or a release YouTube marks unsaveable.
    static func parseLibraryState(_ root: InnerTubeJSON) -> LibraryState? {
        let buttons = collectRenderers(root, "musicResponsiveHeaderRenderer").first.a("buttons") ?? []
        guard
            let save = buttons.lazy.compactMap({ button -> InnerTubeJSON? in
                guard let toggle = button.o("toggleButtonRenderer"), isSaveToggle(toggle) else { return nil }
                return toggle
            }).first
        else { return nil }
        if save.s("isDisabled") == "true" { return nil }
        // A play button states the release as a playlist, which is the one thing on the page that
        // names what saving would act on.
        let play = buttons.lazy.compactMap { $0.o("musicPlayButtonRenderer").o("playNavigationEndpoint") }.first
        guard
            let playlistId = play.o("watchPlaylistEndpoint").s("playlistId") ?? play.o("watchEndpoint").s("playlistId")
        else {
            return nil
        }
        // The toggle carries the answer directly: a button that is *shown* toggled is one whose
        // release is already saved.
        return LibraryState(playlistId: playlistId, saved: save.s("isToggled") == "true")
    }

    /// Whether a header toggle is the save-to-library one rather than the description's expander,
    /// told by its icons. Bookmarks, not the `LIBRARY_*` icons a track's menu uses.
    private static func isSaveToggle(_ element: InnerTubeJSON?) -> Bool {
        element.o("defaultIcon").s("iconType") == "BOOKMARK_BORDER"
            || element.o("toggledIcon").s("iconType") == "BOOKMARK"
    }

    /// Whether a playlist page is one the account *made*, rather than one it merely saved — nil when
    /// the response doesn't say either way.
    ///
    /// The library feed lists a stranger's playlist this account saved in exactly the same shape as
    /// one it created, which is how Rename and Delete came to be offered on someone else's playlist.
    /// The page answers three ways over:
    ///  - An own playlist's header comes wrapped in `musicEditablePlaylistDetailHeaderRenderer`.
    ///  - Its header menu carries the Edit and Delete rows (read by icon, not label).
    ///  - Its header carries no save bookmark, and a saved playlist's always does.
    ///
    /// Any one of the three is enough: reading "saved" as "own" offers a Delete the edit endpoint
    /// then refuses, while reading "own" as "saved" silently takes Rename and Delete away.
    static func parsePlaylistOwned(_ root: InnerTubeJSON) -> Bool? {
        if !collectRenderers(root, "musicEditablePlaylistDetailHeaderRenderer").isEmpty { return true }
        // Scoped to the header, not walked for: every track row carries its own menu, and a row's
        // "Remove from playlist" would answer for the row rather than for the playlist.
        guard let header = collectRenderers(root, "musicResponsiveHeaderRenderer").first else { return nil }
        if collectRenderers(header, "menuNavigationItemRenderer").contains(where: {
            ownerIcons.contains($0.o("icon").s("iconType") ?? "")
        }) {
            return true
        }
        return !(header.a("buttons") ?? []).contains { isSaveToggle($0.o("toggleButtonRenderer")) }
    }

    /// The playlists the account can be asked to add a track to.
    ///
    /// `FEmusic_liked_playlists` also carries the "New playlist" tile (no browse id), the Liked Music
    /// auto-playlist and YouTube's own generated mixes — none of which take an edit. Filtered by
    /// exclusion rather than by requiring a `PL` prefix: a list that quietly drops the user's own
    /// playlist is worse than one that offers a playlist the edit endpoint then refuses. Ownership
    /// isn't decided here — see ``parsePlaylistOwned(_:)``.
    static func parseUserPlaylists(_ root: InnerTubeJSON) -> [UserPlaylist] {
        parseUserPlaylists(parseLibraryItems(root))
    }

    static func parseUserPlaylists(_ items: [ShelfItem]) -> [UserPlaylist] {
        items.compactMap { item in
            guard let browseId = item.browseId, browseId.hasPrefix("VL") else { return nil }
            if notEditable.contains(where: { browseId.hasPrefix("VL\($0)") }) { return nil }
            return UserPlaylist(
                playlistId: browseId.removingPrefix("VL"), title: item.title, subtitle: item.subtitle,
                thumbnailUrl: item.thumbnailUrl)
        }
    }

    static func parseTwoRowItem(_ renderer: InnerTubeJSON?) -> ShelfItem? {
        guard let renderer else { return nil }
        let title = renderer.o("title").runs()
        if title.isBlankText { return nil }
        let endpoint = renderer.o("navigationEndpoint")
        let browseId = endpoint.o("browseEndpoint").s("browseId")
        // History/"Listen again" cards for tracks YouTube never catalogued as a proper Song carry no
        // watchEndpoint at all — just a browseId to a "non-music audio track page" prefixed
        // MPED<videoId>. That's the actual video id, not a real browsable page.
        let videoId =
            endpoint.o("watchEndpoint").s("videoId")
            ?? browseId.flatMap { $0.hasPrefix("MPED") ? $0.removingPrefix("MPED") : nil }
        let resolvedBrowseId = browseId.flatMap { $0.hasPrefix("MPED") ? nil : $0 }
        let thumbnails = renderer.o("thumbnailRenderer").o("musicThumbnailRenderer").o("thumbnail").a("thumbnails")
        let subtitle = renderer.o("subtitle").runs()
        // A card with no browse target is a playable track; widescreen art on one of those means
        // it's a music-video upload rather than the catalogue track — drop it.
        if resolvedBrowseId == nil, videoId != nil, thumbnails.isNotSquare() { return nil }
        // An album/playlist billed as a video chart/compilation is the same dead-end as in
        // parseBrowseItem. A plain track card is exempt: a song can legitimately be titled "Video
        // Games" without being a music-video upload.
        if let resolvedBrowseId,
            !resolvedBrowseId.hasPrefix("VL"), !resolvedBrowseId.hasPrefix("PL"),
            !resolvedBrowseId.hasPrefix("MPRE"), !resolvedBrowseId.hasPrefix("UC"),
            Patterns.videoWord.containsMatch(in: title) || Patterns.videoWord.containsMatch(in: subtitle)
        {
            return nil
        }
        return ShelfItem(
            title: title, subtitle: subtitle, thumbnailUrl: thumbnails.bestThumbnail(), videoId: videoId,
            browseId: resolvedBrowseId)
    }

    /// The credit out of a shelf card's subtitle, which reads "Song • Chelsea Wolfe" rather than just
    /// the artist. The card keeps the whole line because it shows it as billed, but starting a radio
    /// off the card and carrying that line into ``Song/artist`` would print the label everywhere the
    /// field is read afterwards: the player, a shared link, a scrobble.
    public static func artistFromSubtitle(_ subtitle: String) -> String {
        let parts = subtitle.splitText(" • ").map(\.trimmedText).filter { !$0.isBlankText }
        return parts.first {
            !typeWords.contains($0.lowercased()) && !Patterns.tally.matches($0) && !Patterns.duration.matches($0)
        } ?? subtitle
    }

    /// YouTube nests this badge differently across search, album and queue renderers. Nil (not
    /// false) when absent: several renderer shapes simply omit badges, which is no proof of a clean
    /// edition.
    static func hasExplicitBadge(_ element: InnerTubeJSON?) -> Bool? {
        func contains(_ node: InnerTubeJSON) -> Bool {
            switch node {
            case .string(let text): return text == "MUSIC_EXPLICIT_BADGE"
            case .array(let array): return array.contains(where: contains)
            case .object(let object): return object.values.contains(where: contains)
            default: return false
            }
        }
        guard let element, contains(element) else { return nil }
        return true
    }
}

extension InnerTubeParser {

    // MARK: - Lyrics

    /// The Lyrics tab's browse endpoint out of a `next` response, if the track has one.
    ///
    /// Found by the tab's title rather than its position (the tabs are Up next, Lyrics, Related),
    /// falling back to the first browse endpoint on any tab after the first.
    static func lyricsEndpoint(_ next: InnerTubeJSON) -> (browseId: String, params: String?)? {
        let tabs = objectsNamed(next, "tabRenderer")
        let endpoint =
            tabs.first { tab in youtubeStrings(tab).contains { $0.caseInsensitiveCompare("Lyrics") == .orderedSame } }
            .flatMap { objectsNamed($0, "browseEndpoint").first }
            ?? tabs.dropFirst().lazy.compactMap { objectsNamed($0, "browseEndpoint").first }.first
        guard let browseId = endpoint.s("browseId") else { return nil }
        return (browseId, endpoint.s("params"))
    }

    /// Objects stored under `name` anywhere in the tree, each yielded where its key sits among its
    /// siblings (the lyrics code's walk, which differs from ``collectRenderers(_:_:)`` only in that
    /// ordering detail).
    static func objectsNamed(_ root: InnerTubeJSON, _ name: String) -> [InnerTubeJSON] {
        var out: [InnerTubeJSON] = []
        func walk(_ node: InnerTubeJSON) {
            switch node {
            case .object(let object):
                for (key, value) in object.entries {
                    if key == name, case .object = value { out.append(value) }
                    walk(value)
                }
            case .array(let array):
                for value in array { walk(value) }
            default:
                break
            }
        }
        walk(root)
        return out
    }

    /// The plain lyrics text on a Lyrics-tab browse page, one entry per non-blank line; nil when the
    /// page says "Lyrics not available".
    static func parseLyrics(_ page: InnerTubeJSON) -> [String]? {
        guard let shelf = objectsNamed(page, "musicDescriptionShelfRenderer").first,
            let description = shelf["description"]
        else { return nil }
        let text = youtubeStrings(description).joined().trimmedText
        let lines = text.components(separatedBy: CharacterSet(charactersIn: "\r\n")).map(\.trimmedText).filter {
            !$0.isEmpty
        }
        return lines.isEmpty ? nil : lines
    }

    /// The source line under a lyrics page ("Source: Musixmatch"), when it names one.
    static func parseLyricsSource(_ page: InnerTubeJSON) -> String? {
        let footer = objectsNamed(page, "musicDescriptionShelfRenderer").first.o("footer").runs()
        return footer.isBlankText ? nil : footer
    }

    /// Timed caption cues out of a `get_transcript` response, sorted by start.
    static func parseTranscript(_ response: InnerTubeJSON) -> [InnerTubeTranscriptCue]? {
        let cues = objectsNamed(response, "transcriptCueRenderer").compactMap { cue -> InnerTubeTranscriptCue? in
            guard let start = cue.s("startOffsetMs").flatMap({ Int64($0) }) else { return nil }
            let text = cue["cue"].map { youtubeStrings($0).joined() } ?? ""
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " \n♪"))
            return trimmed.isEmpty ? nil : InnerTubeTranscriptCue(startMs: start, text: trimmed)
        }.sorted { $0.startMs < $1.startMs }
        return cues.isEmpty ? nil : cues
    }

    /// Every text a subtree says: an object's own `text`/`simpleText` when it has one, else its
    /// children's, in order.
    static func youtubeStrings(_ element: InnerTubeJSON) -> [String] {
        switch element {
        case .string, .number, .bool:
            return element.primitiveContent.map { [$0] } ?? []
        case .null:
            return []
        case .array(let array):
            return array.flatMap(youtubeStrings)
        case .object(let object):
            if let direct = object["text"]?.primitiveContent ?? object["simpleText"]?.primitiveContent {
                return [direct]
            }
            return object.values.flatMap(youtubeStrings)
        }
    }

    // MARK: - Patterns and word lists

    enum Patterns {
        static let duration = TextPattern(#"\d+:\d{2}"#)
        static let year = TextPattern(#"\d{4}"#)
        /// A counted quantity rather than a name — "12.4M plays", "13 songs", "1 hour, 4 minutes".
        /// Deliberately narrow: it has to leave "21 Savage" and "50 Cent" alone, so a number only
        /// disqualifies a segment when it is counting one of the words YouTube counts with.
        static let tally = TextPattern(
            #"[\d.,]+\s*[KMB]?\s+(plays|views|likes|songs|tracks|subscribers|hours?|minutes?|seconds?)\b.*"#,
            caseInsensitive: true
        )
        /// Flags a browse card as video content: "50 videos" in a subtitle (instead of "50 songs"),
        /// or the word right in a title like "Daily Top Music Videos".
        static let videoWord = TextPattern(#"\bvideos?\b"#, caseInsensitive: true)
    }
}
