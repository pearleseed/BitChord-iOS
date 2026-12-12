import BitChordCore
import Foundation

// Ports the data side of ui/replay/*: ReplayModel.kt fully, and the computations inside
// ReplayCard.kt, ReplayStories.kt, ReplayPoster.kt and ReplayShareSheet.kt — not the drawing.
//
// Everything here is a pure function over a `ReplaySummary`: rankings, the 8 story cards' content,
// the poster's content, and the "Play your Replay" queue. The app (SwiftUI) draws them; the share
// sheet renders them into an image with `ShareLink`/`PHPhotoLibrary` (see PORTING.md §4).
//
// Strings are English, matching res/values/strings.xml. The app localizes them; the sentence
// shapes (which run is emphasised, what a card carries) live here because the on-screen card and
// the shared picture must say the same thing.

// MARK: Story pages

/// Which page of the story view something opens onto. Raw values are the card order and double as
/// the artwork-pool rotation index (see `replayStoryArtwork`).
public enum ReplayStoryPage: Int, Codable, Hashable, Sendable, CaseIterable {
    case intro = 0
    case minutes = 1
    case artists = 2
    case songs = 3
    case albums = 4
    case genres = 5
    case habits = 6
    case summary = 7

    public static var ordered: [ReplayStoryPage] { allCases }
}

/// The pages a story run actually shows: a category with nothing in it has no card, since an
/// empty page in the middle of a story reads as the app having lost something.
public func replayStoryPages(for summary: ReplaySummary) -> [ReplayStoryPage] {
    ReplayStoryPage.ordered.filter { page in
        switch page {
        case .albums: return !summary.albums.isEmpty
        case .genres: return !summary.genres.isEmpty
        default: return true
        }
    }
}

/// How long a card holds before moving on (Android: `PAGE_MILLIS`), unless held.
public let replayStoryPageDurationMs = 14_000

/// How far a card's palette is turned around the colour wheel.
///
/// The mesh is sampled from artwork, and a Replay is frequently four covers by two artists with
/// the same art direction — a run of eight cards in one shade of blue. Rotating the hue per card
/// is what makes the story *look* like a story; only the hue moves, so the saturation and
/// lightness the mesh was tuned for are untouched and no card comes out muddy or blown out. The
/// steps are irregular rather than an even eighth of the wheel: an even walk reads as a
/// colour-picker demo.
public func replayStoryHue(_ page: ReplayStoryPage) -> Double {
    switch page {
    case .intro: return 0
    case .minutes: return 40
    case .songs: return 95
    case .artists: return 145
    case .albums: return 195
    case .genres: return 240
    case .habits: return 285
    case .summary: return 325
    }
}

/// Which cover a card is washed in: the three cards that are *about* something take that thing's
/// artwork; the rest walk a pool of everything on the Replay, so a run of eight cards is lit by
/// eight different records rather than by the top song eight times.
public func replayStoryArtwork(for summary: ReplaySummary, page: ReplayStoryPage) -> String? {
    let pool =
        (summary.songs.map { $0.song.thumbnailUrl }
        + summary.artists.map { $0.artworkUrl }
        + summary.albums.map { $0.artworkUrl }).compactMap { $0 }
        .reduce(into: [String]()) { acc, url in if !acc.contains(url) { acc.append(url) } }
    let pinned: String?
    switch page {
    case .songs: pinned = summary.songs.first?.song.thumbnailUrl
    case .artists: pinned = summary.artists.first?.artworkUrl
    case .albums: pinned = summary.albums.first?.artworkUrl
    default: pinned = nil
    }
    if let pinned { return pinned }
    if pool.isEmpty { return nil }
    return pool[page.rawValue % pool.count]
}

// MARK: Headlines

/// One run of a card's headline, and whether it is the emphasised part.
///
/// The sentence lives here rather than in the story that draws it because it is drawn twice —
/// once on screen and once into the picture the share button produces — and a card that says
/// something different in the version people send is worse than no picture at all.
public struct ReplayHeadlineRun: Hashable, Sendable {
    public var text: String
    public var bold: Bool

    public init(_ text: String, bold: Bool) {
        self.text = text
        self.bold = bold
    }

    /// The sentence as plain text.
    public static func plain(_ runs: [ReplayHeadlineRun]) -> String {
        runs.map(\.text).joined()
    }
}

/// The sentence at the top of `page`.
public func replayStoryHeadline(for summary: ReplaySummary, page: ReplayStoryPage) -> [ReplayHeadlineRun] {
    switch page {
    case .intro:
        return [.init("Your ", bold: false), .init("Replay", bold: true), .init(" is ready.", bold: false)]
    case .minutes:
        return [
            .init("You spent ", bold: false), .init(replayFormatMinutes(summary.totalMs), bold: true),
            .init(" with music.", bold: false)
        ]
    case .songs:
        return [
            .init("In total, ", bold: false),
            .init(replayCount(summary.totalPlays, one: "song", other: "songs"), bold: true),
            .init(" filled your month.", bold: false)
        ]
    case .artists:
        return [
            .init("All month, ", bold: false), .init("One artist", bold: true), .init(" kept coming back.", bold: false)
        ]
    case .albums:
        return [
            .init("This time, ", bold: false), .init("One album", bold: true),
            .init(" held your attention.", bold: false)
        ]
    case .genres:
        return [
            .init("Together, ", bold: false), .init("Your genres", bold: true),
            .init(" shaped your sound.", bold: false)
        ]
    case .habits:
        return [
            .init("You explored ", bold: false),
            .init(replayCount(summary.distinctSongs, one: "song", other: "songs"), bold: true),
            .init(" from ", bold: false),
            .init(replayCount(summary.distinctArtists, one: "artist", other: "artists"), bold: true),
            .init(".", bold: false)
        ]
    case .summary:
        return [.init("Your listening had a ", bold: false), .init(summary.label, bold: true), .init(".", bold: false)]
    }
}

// MARK: Rows and cards

/// One line of one chart, with the four categories flattened onto a common shape.
///
/// `rank` is carried on the row rather than derived from its index because the same row is drawn
/// in three places — the page, a story, the shared poster — and only one of them has an index to
/// hand.
public struct ReplayRow: Hashable, Sendable {
    public var key: String
    public var rank: Int
    public var title: String
    public var subtitle: String?
    public var artworkUrl: String?
    public var milliseconds: Int64
    public var plays: Int

    public init(
        key: String, rank: Int, title: String, subtitle: String? = nil, artworkUrl: String? = nil,
        ms milliseconds: Int64 = 0,
        plays: Int = 0
    ) {
        self.key = key
        self.rank = rank
        self.title = title
        self.subtitle = subtitle
        self.artworkUrl = artworkUrl
        self.milliseconds = milliseconds
        self.plays = plays
    }
}

/// How far down a chart a story card goes, and how far the Replay page goes: five. Ten was the
/// first guess and it made the page a scroll of forty rows whose second half nobody has an opinion
/// about — a top five is a result, and a top ten is a list.
public let replayStoryRowCount = 5

public func replaySongRows(for summary: ReplaySummary, limit: Int = replayStoryRowCount) -> [ReplayRow] {
    summary.songs.prefix(limit).enumerated().map { index, entry in
        ReplayRow(
            key: entry.song.videoId, rank: index + 1,
            title: entry.song.title,
            subtitle: entry.song.artist.isEmpty ? nil : entry.song.artist,
            artworkUrl: entry.song.thumbnailUrl, ms: entry.milliseconds, plays: entry.plays
        )
    }
}

public func replayArtistRows(for summary: ReplaySummary, limit: Int = replayStoryRowCount) -> [ReplayRow] {
    summary.artists.prefix(limit).enumerated().map { index, entry in
        ReplayRow(
            key: entry.title, rank: index + 1, title: entry.title, subtitle: nil,
            artworkUrl: entry.artworkUrl, ms: entry.milliseconds, plays: entry.plays
        )
    }
}

public func replayAlbumRows(for summary: ReplaySummary, limit: Int = replayStoryRowCount) -> [ReplayRow] {
    summary.albums.prefix(limit).enumerated().map { index, entry in
        ReplayRow(
            key: entry.title + "|" + (entry.subtitle ?? ""), rank: index + 1,
            title: entry.title, subtitle: entry.subtitle,
            artworkUrl: entry.artworkUrl, ms: entry.milliseconds, plays: entry.plays
        )
    }
}

/// Genres, with the artwork deliberately dropped: the cover of whichever artist happened to lead
/// the genre is not a picture of the genre, and putting it there makes a row of five look like
/// five artists mislabelled. The app draws an initial tile instead.
public func replayGenreRows(for summary: ReplaySummary, limit: Int = replayStoryRowCount) -> [ReplayRow] {
    summary.genres.prefix(limit).enumerated().map { index, entry in
        ReplayRow(
            key: entry.title, rank: index + 1, title: entry.title, subtitle: nil,
            artworkUrl: nil, ms: entry.milliseconds, plays: entry.plays
        )
    }
}

/// A stand-in tile's hue for a word with no artwork (a genre): the word's own hue, so the same
/// genre is the same colour every time the page is opened.
public func replayInitialTileHue(for text: String) -> Double {
    let hash = text.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
    return Double(((hash % 360) + 360) % 360)
}

/// One of the Replay headline cards: minutes, top song, top artist, top album, in that order.
/// Minutes leads because it is the one figure that needs no context to mean something. A category
/// with nothing in it is left out rather than shown empty.
public struct ReplayHeroCard: Hashable, Sendable {
    public var label: String
    public var value: String
    public var detail: String?
    public var artworkUrl: String?
    public var page: ReplayStoryPage

    public init(label: String, value: String, detail: String? = nil, artworkUrl: String? = nil, page: ReplayStoryPage) {
        self.label = label
        self.value = value
        self.detail = detail
        self.artworkUrl = artworkUrl
        self.page = page
    }
}

/// Labels for the hero cards, in English. The app passes localized ones.
public struct ReplayHeroCardLabels: Hashable, Sendable {
    public var minutesListened: String
    public var topSong: String
    public var topArtist: String
    public var topAlbum: String

    public init(
        minutesListened: String = "Minutes listened", topSong: String = "Top song", topArtist: String = "Top artist",
        topAlbum: String = "Top album"
    ) {
        self.minutesListened = minutesListened
        self.topSong = topSong
        self.topArtist = topArtist
        self.topAlbum = topAlbum
    }
}

public func replayHeroCards(
    for summary: ReplaySummary,
    labels: ReplayHeroCardLabels = ReplayHeroCardLabels()
) -> [ReplayHeroCard] {
    var cards: [ReplayHeroCard] = [
        ReplayHeroCard(
            label: labels.minutesListened,
            value: replayFormatMinutes(summary.totalMs),
            detail: "\(replayCount(summary.totalPlays, one: "play", other: "plays")) · \(summary.label)",
            artworkUrl: summary.songs.first?.song.thumbnailUrl,
            page: .minutes
        )
    ]
    if let top = summary.songs.first {
        cards.append(
            ReplayHeroCard(
                label: labels.topSong, value: top.song.title,
                detail: "\(top.song.artist) · \(replayCount(top.plays, one: "play", other: "plays"))",
                artworkUrl: top.song.thumbnailUrl, page: .songs
            ))
    }
    if let top = summary.artists.first {
        cards.append(
            ReplayHeroCard(
                label: labels.topArtist, value: top.title,
                detail:
                    """
                    \(replayFormatListening(top.milliseconds)) ·\
                     \(replayCount(top.plays, one: "play", other: "plays"))
                    """,
                artworkUrl: top.artworkUrl, page: .artists
            ))
    }
    if let top = summary.albums.first {
        cards.append(
            ReplayHeroCard(
                label: labels.topAlbum, value: top.title,
                detail: [top.subtitle, replayFormatListening(top.milliseconds)].compactMap { $0 }.joined(
                    separator: " · "),
                artworkUrl: top.artworkUrl, page: .albums
            ))
    }
    return cards
}
