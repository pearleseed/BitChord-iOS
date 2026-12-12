import BitChordCore
import Foundation

// MARK: Story card bodies

/// The subline under the minutes headline: hours when there is at least one ("That's 0 hours" is
/// what an unconditional hours line says for the first afternoon of listening, and it reads as the
/// page failing to count), otherwise the plays alone — plus the peak hour when one exists.
///
/// Note: Android concatenates these pieces without the joining words ("21 hours12 plays. ,
/// mostly around …"). That is reproduced here as the evidently intended sentence ("21 hours
/// across 12 plays, mostly around …") instead; every element is the same.
public func replayMinutesDetail(for summary: ReplaySummary) -> String {
    var text: String
    if summary.hours >= 1 {
        text = "\(replayGrouped(summary.hours)) hours across "
    } else {
        text = " across "
    }
    text += replayCount(summary.totalPlays, one: "play", other: "plays")
    if let peak = summary.peakHour {
        text += ", mostly around \(replayFormatHour(peak))"
    }
    return text + "."
}

/// One big fact on the habits card.
public struct ReplayHabitStat: Hashable, Sendable {
    public var value: String
    public var label: String

    public init(value: String, label: String) {
        self.value = value
        self.label = label
    }
}

/// Labels for the habits card and recap, in English. The app passes localized ones.
public struct ReplaySectionLabels: Hashable, Sendable {
    public var differentAlbums: String
    public var yourBiggestDay: String
    public var whenYouListenMost: String
    public var minutes: String
    public var topSong: String
    public var topArtist: String
    public var topAlbum: String
    public var topGenre: String

    public init(
        differentAlbums: String = "Different albums",
        yourBiggestDay: String = "Your biggest day: %@",
        whenYouListenMost: String = "When you listen most",
        minutes: String = "Minutes",
        topSong: String = "Top song",
        topArtist: String = "Top artist",
        topAlbum: String = "Top album",
        topGenre: String = "Top genre"
    ) {
        self.differentAlbums = differentAlbums
        self.yourBiggestDay = yourBiggestDay
        self.whenYouListenMost = whenYouListenMost
        self.minutes = minutes
        self.topSong = topSong
        self.topArtist = topArtist
        self.topAlbum = topAlbum
        self.topGenre = topGenre
    }
}

public func replayHabitStats(
    for summary: ReplaySummary, labels: ReplaySectionLabels = ReplaySectionLabels()
) -> [ReplayHabitStat] {
    var stats: [ReplayHabitStat] = []
    if summary.distinctAlbums > 0 {
        stats.append(
            ReplayHabitStat(value: replayGrouped(Int64(summary.distinctAlbums)), label: labels.differentAlbums))
    }
    if let day = summary.busiestDay {
        stats.append(
            ReplayHabitStat(
                value: replayFormatDay(day),
                label: labels.yourBiggestDay.replacingOccurrences(
                    of: "%@", with: replayFormatListening(summary.busiestDayMs))
            ))
    }
    if let peak = summary.peakHour {
        stats.append(ReplayHabitStat(value: replayFormatHour(peak), label: labels.whenYouListenMost))
    }
    return stats
}

/// The recap card: one line per category that has anything in it.
public func replayRecapLines(for summary: ReplaySummary, labels: ReplaySectionLabels = ReplaySectionLabels()) -> [(
    label: String, value: String
)] {
    var lines: [(label: String, value: String)] = [(labels.minutes, replayFormatMinutes(summary.totalMs))]
    if let top = summary.songs.first { lines.append((labels.topSong, top.song.title)) }
    if let top = summary.artists.first { lines.append((labels.topArtist, top.title)) }
    if let top = summary.albums.first { lines.append((labels.topAlbum, top.title)) }
    if let top = summary.genres.first { lines.append((labels.topGenre, top.title)) }
    return lines
}

// MARK: Poster content

/// The shared picture is 1080 × 1920: exactly the 9:16 the story cards are held to, so what gets
/// shared is the shape of what was being looked at, and the size every messaging app and story
/// surface expects.
public let replayPosterWidth = 1080
public let replayPosterHeight = 1920

/// How far down a chart the whole-Replay picture goes (songs/artists), and the album/genre counts.
public let replayPosterSongRows = 5
public let replayPosterAlbumCount = 3
public let replayPosterGenreCount = 4

/// The whole-Replay picture's content: totals, two charts side by side (songs left, artists
/// right as circles), the albums, and the genre chips. The app draws it; this is what it draws.
public struct ReplayPosterContent: Hashable, Sendable {
    public var title: String
    public var creditLine: String
    public var minutesValue: String
    public var minutesLabel: String
    public var totalsLine: String
    public var songs: [ReplayRow]
    public var artists: [ReplayRow]
    public var albums: [ReplayRow]
    public var genres: [ReplayRow]
    public var footer: String

    public init(
        title: String, creditLine: String, minutesValue: String, minutesLabel: String,
        totalsLine: String, songs: [ReplayRow], artists: [ReplayRow], albums: [ReplayRow],
        genres: [ReplayRow], footer: String
    ) {
        self.title = title
        self.creditLine = creditLine
        self.minutesValue = minutesValue
        self.minutesLabel = minutesLabel
        self.totalsLine = totalsLine
        self.songs = songs
        self.artists = artists
        self.albums = albums
        self.genres = genres
        self.footer = footer
    }
}

/// The header title: "Replay'26" for a year, which is the shape everyone knows this by. A month
/// or "All time" has no two-digit form and is spelt out rather than truncated into nonsense.
public func replayPosterTitle(periodLabel label: String) -> String {
    if label.count == 4 && label.allSatisfy(\.isNumber) {
        return "Replay'\(label.suffix(2))"
    }
    return "Replay · \(label)"
}

/// "HOLDER · Member since MM/YY", uppercased — the cardholder line that makes the card *yours*.
/// Falls back to the listener label when there is no signed-in account to name.
public func replayPosterCredit(holder: String, memberSince: String?) -> String {
    let name = holder.isEmpty ? "BitChord listener" : holder
    var parts = [name]
    if let memberSince { parts.append("Member since \(memberSince)") }
    return parts.joined(separator: " · ").uppercased()
}

public func replayPosterContent(
    for summary: ReplaySummary,
    holder: String,
    memberSince: String?,
    minutesLabel: String = "Minutes listened",
    footer: String = "Counted on this device with BitChord"
) -> ReplayPosterContent {
    ReplayPosterContent(
        title: replayPosterTitle(periodLabel: summary.label),
        creditLine: replayPosterCredit(holder: holder, memberSince: memberSince),
        minutesValue: replayFormatMinutes(summary.totalMs),
        minutesLabel: minutesLabel,
        totalsLine: "\(replayCount(summary.totalPlays, one: "play", other: "plays")) · "
            + "\(replayCount(summary.distinctSongs, one: "song", other: "songs")) · "
            + "\(replayCount(summary.distinctArtists, one: "artist", other: "artists"))",
        songs: replaySongRows(for: summary, limit: replayPosterSongRows),
        artists: replayArtistRows(for: summary, limit: replayPosterSongRows),
        albums: replayAlbumRows(for: summary, limit: replayPosterAlbumCount),
        genres: replayGenreRows(for: summary, limit: replayPosterGenreCount),
        footer: footer
    )
}

/// One story card's share picture: the same sentence, the same hero, the same four runners-up, in
/// the same order as the card on screen. Somebody who sends a card and somebody who saw it are
/// looking at the same facts. (A card's share button sends the card — the whole-Replay picture is
/// what the Replay page's own button produces.)
public enum ReplayPosterCard: Hashable, Sendable {
    /// The scatter of covers (squares) and faces (circles) the opening cards are built around.
    case collage(squares: [String], faces: [String])
    /// The number one, large, with its runners-up under it. Artists draw circular.
    case leaderboard(rows: [ReplayRow], circular: Bool)
    /// One word, big, then the rest as a ranked list.
    case genreList(rows: [ReplayRow])
    case habits(stats: [ReplayHabitStat])
    case recap(lines: [(label: String, value: String)])

    public static func == (lhs: ReplayPosterCard, rhs: ReplayPosterCard) -> Bool {
        switch (lhs, rhs) {
        case (.collage(let first, let second), .collage(let component, let decimal)):
            return first == component && second == decimal
        case (.leaderboard(let first, let second), .leaderboard(let component, let decimal)):
            return first == component && second == decimal
        case (.genreList(let first), .genreList(let component)): return first == component
        case (.habits(let first), .habits(let component)): return first == component
        case (.recap(let first), .recap(let component)):
            return first.elementsEqual(component) { $0.label == $1.label && $0.value == $1.value }
        default: return false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .collage(let squares, let faces):
            hasher.combine(0)
            hasher.combine(squares)
            hasher.combine(faces)
        case .leaderboard(let rows, let circular):
            hasher.combine(1)
            hasher.combine(rows)
            hasher.combine(circular)
        case .genreList(let rows):
            hasher.combine(2)
            hasher.combine(rows)
        case .habits(let stats):
            hasher.combine(3)
            hasher.combine(stats)
        case .recap(let lines):
            hasher.combine(4)
            hasher.combine(lines.map { $0.label })
            hasher.combine(lines.map { $0.value })
        }
    }
}

public func replayPosterCard(
    for summary: ReplaySummary,
    page: ReplayStoryPage,
    labels: ReplaySectionLabels = ReplaySectionLabels()
) -> ReplayPosterCard {
    switch page {
    case .intro, .minutes:
        let squares = summary.songs.compactMap { $0.song.thumbnailUrl }
            .reduce(into: [String]()) { acc, url in if !acc.contains(url) { acc.append(url) } }.prefix(3).map { $0 }
        let faces = summary.artists.compactMap { $0.artworkUrl }
            .filter { !squares.contains($0) }
            .reduce(into: [String]()) { acc, url in if !acc.contains(url) { acc.append(url) } }.prefix(3).map { $0 }
        return .collage(squares: squares, faces: faces)
    case .songs:
        return .leaderboard(rows: replaySongRows(for: summary), circular: false)
    case .artists:
        return .leaderboard(rows: replayArtistRows(for: summary), circular: true)
    case .albums:
        return .leaderboard(rows: replayAlbumRows(for: summary), circular: false)
    case .genres:
        return .genreList(rows: replayGenreRows(for: summary))
    case .habits:
        return .habits(stats: replayHabitStats(for: summary, labels: labels))
    case .summary:
        return .recap(lines: replayRecapLines(for: summary, labels: labels))
    }
}

// MARK: "Play your Replay"

/// The ordered song list to queue when the user taps "Play your Replay": their top songs, best
/// first, each carrying the whole row so playback can start immediately.
public func replayQueueSongs(for summary: ReplaySummary) -> [Song] {
    summary.songs.map(\.song)
}

// MARK: Formatting

/// Thousands-grouped, US style ("1,284"), matching Android's `grouped` (`String.format(US, "%,d")`).
public func replayGrouped(_ value: Int64) -> String {
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.numberStyle = .decimal
    return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
}

/// Listening time, in the largest unit that still says something: minutes up to an hour, then
/// "21h 5m".
public func replayFormatListening(_ milliseconds: Int64) -> String {
    let minutes = milliseconds / 60_000
    if minutes < 60 { return "\(minutes) min" }
    if minutes < 1_440 { return "\(minutes / 60)h \(minutes % 60)m" }
    return "\(replayGrouped(minutes)) min"
}

/// The headline figure on the minutes card: always minutes, always grouped.
public func replayFormatMinutes(_ milliseconds: Int64) -> String {
    replayGrouped(milliseconds / 60_000)
}

/// "3 PM", "midnight" — an hour of the day said the way anyone would say it.
public func replayFormatHour(_ hour: Int) -> String {
    switch hour {
    case 0: return "midnight"
    case 12: return "midday"
    case 1..<12: return "\(hour) AM"
    default: return "\(hour - 12) PM"
    }
}

/// `2026-08-14` as "14 August", in `locale`.
public func replayFormatDay(_ iso: String, locale: Locale = .current) -> String {
    let parser = DateFormatter()
    parser.locale = Locale(identifier: "en_US_POSIX")
    parser.timeZone = TimeZone(secondsFromGMT: 0)
    parser.dateFormat = "yyyy-MM-dd"
    guard let date = parser.date(from: iso) else { return iso }
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "d MMMM"
    return formatter.string(from: date)
}

/// A grouped count with its noun ("1 song", "12 plays").
public func replayCount(_ count: Int, one: String, other: String) -> String {
    "\(replayGrouped(Int64(count))) \(count == 1 ? one : other)"
}
