import BitChordCore
import Foundation

/// A role and the deduplicated people or entities credited under it.
public struct CreditGroup: Hashable, Sendable {
    public var role: String
    public var names: [String]

    public init(role: String, names: [String]) {
        self.role = role
        self.names = names
    }
}

/// Editorial metadata, engagement counts, and credits fetched on demand for a track.
///
/// Kept strictly separate from technical playback stream telemetry (`NerdStats`).
public struct SongInfo: Hashable, Sendable {
    public var videoId: String
    public var title: String
    public var artist: String
    public var album: String?
    public var releaseDate: String?
    public var viewCount: Int?
    public var likeCount: Int?
    public var commentCount: Int?
    public var creditGroups: [CreditGroup]

    public init(
        videoId: String,
        title: String = "",
        artist: String = "",
        album: String? = nil,
        releaseDate: String? = nil,
        viewCount: Int? = nil,
        likeCount: Int? = nil,
        commentCount: Int? = nil,
        creditGroups: [CreditGroup] = []
    ) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.album = album
        self.releaseDate = releaseDate
        self.viewCount = viewCount
        self.likeCount = likeCount
        self.commentCount = commentCount
        self.creditGroups = creditGroups
    }
}

/// Formatting and metric helpers for read-only song facts.
public enum SongFacts {
    private static let usLocale = Locale(identifier: "en_US")

    /// Formats an engagement metric count while distinguishing missing values (`nil`) from `0`.
    public static func metricLabel(count: Int?, unavailable: String) -> String {
        metricLabel(count: count, unavailable: unavailable, locale: usLocale)
    }

    /// Locale-aware engagement metric formatting while distinguishing missing values (`nil`) from `0`.
    public static func metricLabel(count: Int?, unavailable: String, locale: Locale) -> String {
        guard let count else { return unavailable }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: count)) ?? String(count)
    }

    static func parseCount(_ text: String?) -> Int? {
        guard let trimmed = text?.trimmedText, !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower == "no views" || lower == "no likes" || lower == "no comments" { return 0 }

        if let compact = Patterns.compactCount.firstMatch(in: trimmed) {
            let numberPart = Patterns.compactNumber.firstMatch(in: compact)?
                .replacingOccurrences(of: ",", with: "")
            let suffix = compact.last.map { String($0).uppercased() }
            if let value = numberPart.flatMap(Double.init), let suffix {
                let multiplier: Double
                switch suffix {
                case "K": multiplier = 1_000
                case "M": multiplier = 1_000_000
                case "B": multiplier = 1_000_000_000
                default: multiplier = 1
                }
                let scaled = (value * multiplier).rounded()
                guard scaled >= 0, let integer = Int(exactly: scaled) else { return nil }
                return integer
            }
        }

        if let token = Patterns.plainCount.firstMatch(in: trimmed) {
            let digits = token.replacingOccurrences(of: ",", with: "")
                .replacingOccurrences(of: "\u{00A0}", with: "")
            if let value = Int(digits), value >= 0 { return value }
        }

        return nil
    }

    private enum Patterns {
        static let compactCount = TextPattern(#"\d[\d,]*\.?\d*\s*[KMB]\b"#, caseInsensitive: true)
        static let compactNumber = TextPattern(#"\d[\d,]*\.?\d*"#)
        static let plainCount = TextPattern("\\d+(?:[,\u{00A0}]\\d{3})*|\\d+")
    }
}

extension InnerTubeParser {

    /// The Related tab's browse endpoint in a `next` response (`MPTRt_...`), when present.
    static func relatedEndpoint(_ next: InnerTubeJSON) -> (browseId: String, params: String?)? {
        let tabs = objectsNamed(next, "tabRenderer")
        let endpoint =
            tabs.first { tab in
                let browse = objectsNamed(tab, "browseEndpoint").first
                let pageType = pageTypeOf(browse)
                if pageType == "MUSIC_PAGE_TYPE_TRACK_RELATED" { return true }
                if let id = browse.s("browseId"), id.hasPrefix("MPTRt_") { return true }
                return youtubeStrings(tab).contains { $0.caseInsensitiveCompare("Related") == .orderedSame }
            }
            .flatMap { objectsNamed($0, "browseEndpoint").first }
        guard let browseId = endpoint.s("browseId") else { return nil }
        return (browseId, endpoint.s("params"))
    }

    /// Parses editorial song facts, engagement metrics, and grouped role credits from `next`, `player`,
    /// and optional `related` browse responses.
    public static func parseSongInfo(
        videoId: String,
        next: InnerTubeJSON? = nil,
        player: InnerTubeJSON? = nil,
        related: InnerTubeJSON? = nil
    ) -> SongInfo {
        var accumulator = SongInfoAccumulator(videoId: videoId)
        if let player { accumulator.ingestPlayer(player) }
        if let next { accumulator.ingestNext(next) }
        if let related { accumulator.ingestBrowse(related) }
        return accumulator.build()
    }
}

private struct SongInfoAccumulator {
    let videoId: String
    private var title = ""
    private var artist = ""
    private var album: String?
    private var releaseDate: String?
    private var viewCount: Int?
    private var likeCount: Int?
    private var commentCount: Int?
    private var fallbackViewCount: Int?
    private var fallbackLikeCount: Int?
    private var creditOrder: [String] = []
    private var creditMap: [String: (role: String, names: [String], seen: Set<String>)] = [:]

    init(videoId: String) {
        self.videoId = videoId
    }

    mutating func build() -> SongInfo {
        let groups = creditOrder.compactMap { key -> CreditGroup? in
            guard let entry = creditMap[key], !entry.names.isEmpty else { return nil }
            return CreditGroup(role: entry.role, names: entry.names)
        }
        return SongInfo(
            videoId: videoId,
            title: title,
            artist: artist,
            album: album,
            releaseDate: releaseDate,
            viewCount: viewCount ?? fallbackViewCount,
            likeCount: likeCount ?? fallbackLikeCount,
            commentCount: commentCount,
            creditGroups: groups
        )
    }

    mutating func ingestPlayer(_ player: InnerTubeJSON) {
        if let details = player.o("videoDetails") {
            let detailsId = details.s("videoId")
            if detailsId == nil || detailsId == videoId {
                setTitle(details.s("title"))
                setArtist(details.s("author"))
                setViewCount(SongFacts.parseCount(details.s("viewCount")))
            }
        }
        let microformat =
            player.o("microformat").o("playerMicroformatRenderer")
            ?? player.o("microformat").o("microformatDataRenderer")
        if let microformat {
            setTitle(microformat.o("title").s("simpleText") ?? microformat.o("title").runs())
            setArtist(microformat.s("ownerChannelName"))
            preferDate(microformat.s("publishDate") ?? microformat.s("uploadDate"))
            setViewCount(SongFacts.parseCount(microformat.s("viewCount")))
        }
    }

    mutating func ingestNext(_ next: InnerTubeJSON) {
        if let panelRow = InnerTubeParser.collectRenderers(next, "playlistPanelVideoRenderer")
            .first(where: { $0.s("videoId") == videoId })
        {
            ingestPlaylistPanelRow(panelRow)
        }

        for primary in InnerTubeParser.collectRenderers(next, "videoPrimaryInfoRenderer") {
            setTitle(primary.o("title").runs())
            let viewRenderer = primary.o("viewCount").o("videoViewCountRenderer")
            setViewCount(
                SongFacts.parseCount(viewRenderer.s("originalViewCount"))
                    ?? SongFacts.parseCount(viewRenderer.o("viewCount").s("simpleText"))
                    ?? SongFacts.parseCount(viewRenderer.o("viewCount").runs())
                    ?? SongFacts.parseCount(viewRenderer.o("shortViewCount").s("simpleText"))
                    ?? SongFacts.parseCount(viewRenderer.o("shortViewCount").runs())
            )
            preferDate(primary.o("dateText").s("simpleText") ?? primary.o("dateText").runs())
            ingestLikeControls(primary.o("videoActions") ?? primary)
        }

        for secondary in InnerTubeParser.collectRenderers(next, "videoSecondaryInfoRenderer") {
            setArtist(secondary.o("owner").o("videoOwnerRenderer").o("title").runs())
            for row in InnerTubeParser.collectRenderers(secondary, "metadataRowRenderer") {
                ingestMetadataRow(row)
            }
            let desc =
                secondary.o("attributedDescription").s("content")
                ?? secondary.o("description").runs()
            ingestDescriptionText(desc)
        }

        for header in InnerTubeParser.collectRenderers(next, "videoDescriptionHeaderRenderer") {
            setTitle(header.o("title").s("simpleText") ?? header.o("title").runs())
            setArtist(header.o("channel").s("simpleText") ?? header.o("channel").runs())
            setViewCount(
                SongFacts.parseCount(header.o("views").s("simpleText"))
                    ?? SongFacts.parseCount(header.o("views").runs())
            )
            preferDate(header.o("publishDate").s("simpleText") ?? header.o("publishDate").runs())
            for factoid in header.a("factoid") ?? [] {
                ingestFactoid(factoid.o("factoidRenderer") ?? factoid)
            }
        }

        for factoid in InnerTubeParser.collectRenderers(next, "factoidRenderer") {
            ingestFactoid(factoid)
        }

        for body in InnerTubeParser.collectRenderers(next, "expandableVideoDescriptionBodyRenderer") {
            let desc =
                body.o("attributedDescriptionBodyText").s("content")
                ?? body.o("descriptionBodyText").runs()
            ingestDescriptionText(desc)
        }

        for infoRow in InnerTubeParser.collectRenderers(next, "infoRowRenderer") {
            ingestInfoRow(infoRow)
        }

        for card in InnerTubeParser.collectRenderers(next, "videoAttributeViewModel") {
            setTitle(card.s("title"))
            setArtist(card.s("subtitle"))
            setAlbum(card.o("secondarySubtitle").s("content"))
        }

        ingestComments(next)
        ingestDescriptionShelves(next)
    }

    mutating func ingestBrowse(_ browse: InnerTubeJSON) {
        ingestDescriptionShelves(browse)
        for infoRow in InnerTubeParser.collectRenderers(browse, "infoRowRenderer") {
            ingestInfoRow(infoRow)
        }
        for row in InnerTubeParser.collectRenderers(browse, "metadataRowRenderer") {
            ingestMetadataRow(row)
        }
    }

    private mutating func ingestPlaylistPanelRow(_ row: InnerTubeJSON) {
        setTitle(row.o("title").runs())
        let bylineRuns = row.o("longBylineText").a("runs") ?? row.o("shortBylineText").a("runs") ?? []
        let bylineParts = bylineRuns.map { $0.s("text") ?? "" }
        let bylineArtist = bylineParts.prefix { !$0.contains("•") }.joined().trimmedText
        setArtist(bylineArtist)
        let credits = InnerTubeParser.creditsOf(bylineRuns)
        setAlbum(credits.albumName)

        for text in bylineParts {
            let trimmed = text.trimmedText
            if Self.yearPattern.matches(trimmed) {
                preferDate(trimmed)
            } else if Self.viewCountBylinePattern.matches(trimmed) {
                if fallbackViewCount == nil { fallbackViewCount = SongFacts.parseCount(trimmed) }
            } else if Self.likeCountBylinePattern.matches(trimmed) {
                if fallbackLikeCount == nil { fallbackLikeCount = SongFacts.parseCount(trimmed) }
            }
        }
    }

    private mutating func ingestLikeControls(_ root: InnerTubeJSON) {
        for vm in InnerTubeParser.collectRenderers(root, "segmentedLikeDislikeButtonViewModel") {
            let button =
                vm.o("likeButtonViewModel").o("likeButtonViewModel")
                .o("toggleButtonViewModel").o("toggleButtonViewModel")
                .o("defaultButtonViewModel").o("buttonViewModel")
            setLikeCount(
                SongFacts.parseCount(button.s("accessibilityText"))
                    ?? SongFacts.parseCount(button.s("title"))
            )
            let countEntity = vm.o("likeButtonViewModel").o("likeCountEntity")
            setLikeCount(
                SongFacts.parseCount(countEntity.s("likeCountIfIndifferent"))
                    ?? SongFacts.parseCount(countEntity.s("likeCountIfLiked"))
            )
        }
        for toggle in InnerTubeParser.collectRenderers(root, "toggleButtonRenderer") {
            let iconType = toggle.o("defaultIcon").s("iconType") ?? ""
            let targetId = toggle.s("targetId") ?? ""
            guard iconType == "LIKE" || iconType == "THUMBS_UP_OUTLINE" || targetId == "watch-like" else {
                continue
            }
            let candidates = [
                toggle.o("defaultText").o("accessibility").o("accessibilityData").s("label"),
                toggle.o("defaultText").s("simpleText"),
                toggle.o("defaultText").runs(),
                toggle.o("toggledText").o("accessibility").o("accessibilityData").s("label"),
                toggle.o("toggledText").s("simpleText"),
                toggle.o("toggledText").runs()
            ]
            for text in candidates {
                if let count = SongFacts.parseCount(text) {
                    setLikeCount(count)
                    break
                }
            }
        }
    }

    private mutating func ingestFactoid(_ factoid: InnerTubeJSON) {
        let label = (factoid.o("label").s("simpleText") ?? factoid.o("label").runs()).trimmedText
        let value = (factoid.o("value").s("simpleText") ?? factoid.o("value").runs()).trimmedText
        let a11y = factoid.s("accessibilityText")?.trimmedText
        let context = (label.isEmpty ? (a11y ?? "") : label).lowercased()
        let parsed = SongFacts.parseCount(a11y) ?? SongFacts.parseCount(value)

        if context.contains("view") || context.contains("play") {
            setViewCount(parsed)
        } else if context.contains("like") {
            setLikeCount(parsed)
        } else if context.contains("comment") {
            setCommentCount(parsed)
        } else if context.contains("release") || context.contains("date") || context.contains("year") {
            preferDate(value.isEmpty ? a11y : value)
        }
    }

    private mutating func ingestComments(_ root: InnerTubeJSON) {
        for header in InnerTubeParser.collectRenderers(root, "commentsEntryPointHeaderRenderer") {
            setCommentCount(
                SongFacts.parseCount(header.o("commentCount").s("simpleText"))
                    ?? SongFacts.parseCount(header.o("commentCount").runs())
            )
        }
        for header in InnerTubeParser.collectRenderers(root, "commentsHeaderRenderer") {
            setCommentCount(
                SongFacts.parseCount(header.o("countText").s("simpleText"))
                    ?? SongFacts.parseCount(header.o("countText").runs())
                    ?? SongFacts.parseCount(header.o("commentsCount").s("simpleText"))
                    ?? SongFacts.parseCount(header.o("commentsCount").runs())
            )
        }
        for panel in InnerTubeParser.collectRenderers(root, "engagementPanelSectionListRenderer") {
            let identifier = (panel.s("panelIdentifier") ?? panel.s("targetId") ?? "").lowercased()
            guard identifier.contains("comment") else { continue }
            let info = panel.o("header").o("engagementPanelTitleHeaderRenderer").o("contextualInfo")
            setCommentCount(SongFacts.parseCount(info.s("simpleText")) ?? SongFacts.parseCount(info.runs()))
        }
    }

    private mutating func ingestDescriptionShelves(_ root: InnerTubeJSON) {
        for shelf in InnerTubeParser.collectRenderers(root, "musicDescriptionShelfRenderer") {
            if let description = shelf["description"] {
                let text = InnerTubeParser.youtubeStrings(description).joined()
                ingestDescriptionText(text)
            }
        }
    }

    private mutating func ingestMetadataRow(_ row: InnerTubeJSON) {
        let label = row.o("title").s("simpleText") ?? row.o("title").runs()
        let values = (row.a("contents") ?? []).compactMap { element -> String? in
            let text = element.s("simpleText") ?? element.runs()
            return text.isBlankText ? nil : text.trimmedText
        }
        applyField(label: label, values: values)
    }

    private mutating func ingestInfoRow(_ row: InnerTubeJSON) {
        let label = row.o("title").s("simpleText") ?? row.o("title").runs()
        let candidates = [
            row.o("expandedMetadata").s("simpleText"),
            row.o("expandedMetadata").runs(),
            row.o("defaultMetadata").s("simpleText"),
            row.o("defaultMetadata").runs()
        ]
        if let value = candidates.compactMap({ $0?.trimmedText }).first(where: { !$0.isEmpty }) {
            applyField(label: label, values: [value])
        }
    }

    private mutating func ingestDescriptionText(_ text: String?) {
        guard let text, !text.isBlankText else { return }
        for rawLine in text.components(separatedBy: CharacterSet.newlines) {
            let line = rawLine.trimmedText
            guard !line.isEmpty,
                !line.lowercased().hasPrefix("http"),
                !line.contains("://"),
                let colon = line.firstIndex(of: ":")
            else { continue }
            let left = String(line[..<colon]).trimmedText
            let right = String(line[line.index(after: colon)...]).trimmedText
            guard !left.isEmpty, !right.isEmpty,
                left.count <= 40,
                !left.allSatisfy(\.isNumber),
                !left.contains("/")
            else { continue }
            applyField(label: left, values: [right])
        }
    }

    private mutating func applyField(label: String, values: [String]) {
        let trimmedLabel = label.trimmedText
        guard !trimmedLabel.isEmpty, !values.isEmpty else { return }
        let lower = trimmedLabel.lowercased()
        switch lower {
        case "album":
            setAlbum(values.joined(separator: ", "))
        case "release date", "released", "released on":
            preferDate(values.joined(separator: ", "))
        case "song", "track":
            setTitle(values.first)
        case "license", "licenses":
            break
        default:
            if lower.hasPrefix("licensed to youtube") || lower.hasPrefix("provided to youtube") {
                break
            }
            for value in values {
                addCredits(role: trimmedLabel, rawNames: value)
            }
        }
    }

    private mutating func addCredits(role: String, rawNames: String) {
        let parts = rawNames.splitText(anyOf: [",", "\n", "•"]).map(\.trimmedText).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return }
        let key = role.lowercased()
        if creditMap[key] == nil {
            creditOrder.append(key)
            creditMap[key] = (role: role, names: [], seen: [])
        }
        for name in parts {
            let normalized = name.lowercased()
            if creditMap[key]?.seen.insert(normalized).inserted == true {
                creditMap[key]?.names.append(name)
            }
        }
    }

    private mutating func setTitle(_ candidate: String?) {
        guard title.isEmpty, let text = candidate?.trimmedText, !text.isEmpty else { return }
        title = text
    }

    private mutating func setArtist(_ candidate: String?) {
        guard artist.isEmpty, let text = candidate?.trimmedText, !text.isEmpty else { return }
        artist = text
    }

    private mutating func setAlbum(_ candidate: String?) {
        guard album == nil, let text = candidate?.trimmedText, !text.isEmpty else { return }
        album = text
    }

    private mutating func preferDate(_ candidate: String?) {
        guard let text = candidate?.trimmedText, !text.isEmpty else { return }
        guard let current = releaseDate else {
            releaseDate = text
            return
        }
        // Replace a bare 4-digit year from a byline with a fuller release date when one arrives.
        if Self.yearPattern.matches(current), !Self.yearPattern.matches(text) {
            releaseDate = text
        }
    }

    private mutating func setViewCount(_ candidate: Int?) {
        guard viewCount == nil, let candidate, candidate >= 0 else { return }
        viewCount = candidate
    }

    private mutating func setLikeCount(_ candidate: Int?) {
        guard likeCount == nil, let candidate, candidate >= 0 else { return }
        likeCount = candidate
    }

    private mutating func setCommentCount(_ candidate: Int?) {
        guard commentCount == nil, let candidate, candidate >= 0 else { return }
        commentCount = candidate
    }

    private static let yearPattern = TextPattern(#"\d{4}"#)
    private static let viewCountBylinePattern = TextPattern(
        #"(?:no|\d[\d,\u00A0]*\.?\d*\s*[KMB]?)\s+views?"#,
        caseInsensitive: true
    )
    private static let likeCountBylinePattern = TextPattern(
        #"(?:no|\d[\d,\u00A0]*\.?\d*\s*[KMB]?)\s+likes?"#,
        caseInsensitive: true
    )
}
