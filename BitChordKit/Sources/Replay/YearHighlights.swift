import BitChordCore
import Foundation

// Ports the pure annual Replay model from Android's ui/replay/year/ReplayYearModel.kt,
// ReplayYearMotion.kt (haptic beats), and the clip-length / playback-handoff rules for annual
// Replay stories. Keeps all deterministic data, slide eligibility, clip planning, clip clamping,
// and late-clip / playback-restoration state transitions in BitChordKit (depending only on
// BitChordCore).

// MARK: - Clip bounds & timing

public enum YearHighlights {
    /// Maximum length of an annual Replay clip, in milliseconds (15 seconds).
    public static let maxClipLengthMs = 15_000

    /// Length of each annual Replay story card, in milliseconds.
    public static let pageDurationMs = 15_000

    /// Clamps a clip starting at `startMs` in a track of `durationMs` to at most 15 seconds,
    /// returning 0 when the duration is unknown/empty or the start is at or past the end.
    public static func clipLengthMs(startMs: Int, durationMs: Int) -> Int {
        guard durationMs > 0 else { return 0 }
        let clampedStart = max(0, startMs)
        guard clampedStart < durationMs else { return 0 }
        return min(maxClipLengthMs, durationMs - clampedStart)
    }

    /// Computes where a slide's clip should start so the song's highlight lands on `slide.revealAtMs`
    /// (matching Android's `max(0, best.startMs + 250 - slide.revealAtMs)`).
    public static func clipStartMs(highlightStartMs: Int64, slide: YearSlide) -> Int64 {
        max(0, highlightStartMs + 250 - slide.revealAtMs)
    }
}

// MARK: - Slides & Listening Personality

/// Every card the annual Replay story can show, in presentation order.
public enum YearSlide: Int, CaseIterable, Hashable, Sendable, Identifiable {
    case opener = 0
    case minutes = 1
    case busiestDay = 2
    case clock = 3
    case genres = 4
    case artistReveal = 5
    case topArtists = 6
    case songReveal = 7
    case topSongs = 8
    case albums = 9
    case months = 10
    case discovery = 11
    case summary = 12

    public var id: Int { rawValue }

    /// When the card's subject lands on screen (ms from card start), so the clip can aim its
    /// highlight at that beat.
    public var revealAtMs: Int64 {
        switch self {
        case .artistReveal: return 3_400
        case .songReveal: return 3_000
        case .opener: return 1_200
        default: return 1_600
        }
    }

    /// Per-card hue rotation around the colour wheel (degrees).
    public var hue: Double {
        switch self {
        case .opener: return 0
        case .minutes: return 40
        case .busiestDay: return 75
        case .clock: return 120
        case .genres: return 160
        case .artistReveal: return 205
        case .topArtists: return 235
        case .songReveal: return 270
        case .topSongs: return 300
        case .albums: return 330
        case .months: return 20
        case .discovery: return 100
        case .summary: return 180
        }
    }
}

/// What the 24-hour listening curve says about a listener.
public enum ListeningPersonality: String, CaseIterable, Hashable, Sendable {
    case nightOwl
    case earlyBird
    case goldenHour
    case daytime
    case allDay

    /// Classifies `hourOfDay` (24 entries, ms per local hour 0...23). Returns nil when nothing was
    /// listened to.
    public static func of(hourOfDay hours: [Int64]) -> ListeningPersonality? {
        let total = hours.reduce(0.0) { $0 + Double(max(0, $1)) }
        guard total > 0 else { return nil }
        func share(_ range: ClosedRange<Int>) -> Double {
            let sum = range.reduce(Int64(0)) { acc, hour in
                guard hours.indices.contains(hour) else { return acc }
                return acc + max(0, hours[hour])
            }
            return Double(sum) / total
        }
        let night = share(22...23) + share(0...3)
        let morning = share(5...9)
        let evening = share(17...21)
        let daytime = share(10...16)
        if night >= 0.30 { return .nightOwl }
        if morning >= 0.30 { return .earlyBird }
        if evening >= 0.40 { return .goldenHour }
        if daytime >= 0.50 { return .daytime }
        return .allDay
    }
}

// MARK: - Annual Replay Data & Story Plan

/// One month's most-played song in an annual Replay.
public struct ReplayMonthTop: Hashable, Sendable {
    public var month: ReplayMonth
    public var song: ReplayRankedSong

    public init(month: ReplayMonth, song: ReplayRankedSong) {
        self.month = month
        self.song = song
    }
}

/// Raw aggregated facts for a single fixed calendar year (`YYYY-01`..`YYYY-12`).
public struct ReplayYearData: Hashable, Sendable {
    public var year: Int
    public var summary: ReplaySummary
    /// Milliseconds played per day (`YYYY-MM-DD`).
    public var dayMs: [String: Int64]
    /// Each month's top song, sorted January through December.
    public var monthTops: [ReplayMonthTop]
    /// Most-played song on `summary.busiestDay`, when known.
    public var busiestDaySong: Song?

    public init(
        year: Int,
        summary: ReplaySummary,
        dayMs: [String: Int64] = [:],
        monthTops: [ReplayMonthTop] = [],
        busiestDaySong: Song? = nil
    ) {
        self.year = year
        self.summary = summary
        self.dayMs = dayMs
        self.monthTops = monthTops
        self.busiestDaySong = busiestDaySong
    }

    public var isEmpty: Bool { summary.isEmpty }
    public var busiestDay: String? { summary.busiestDay }
    public var busiestDayMs: Int64 { summary.busiestDayMs }
    public var hourOfDay: [Int64] { summary.hourOfDay }
}

/// Prepared annual Replay story: eligible slides, listening personality, and per-slide soundtrack.
public struct ReplayYear: Hashable, Sendable {
    public static let topReserved = 5

    public let year: Int
    public let summary: ReplaySummary
    public let dayMs: [String: Int64]
    public let monthTops: [ReplayMonthTop]
    public let busiestDaySong: Song?
    public let personality: ListeningPersonality?
    public let slides: [YearSlide]
    public let clips: [YearSlide: Song]

    public init(data: ReplayYearData, genresForArtist: (String) -> [String] = { _ in [] }) {
        self.init(
            year: data.year,
            summary: data.summary,
            dayMs: data.dayMs,
            monthTops: data.monthTops,
            busiestDaySong: data.busiestDaySong,
            genresForArtist: genresForArtist)
    }

    public init(
        year: Int,
        summary: ReplaySummary,
        dayMs: [String: Int64],
        monthTops: [ReplayMonthTop],
        busiestDaySong: Song?,
        genresForArtist: (String) -> [String] = { _ in [] }
    ) {
        self.year = year
        self.summary = summary
        self.dayMs = dayMs
        self.monthTops = monthTops
        self.busiestDaySong = busiestDaySong
        let resolvedPersonality = ListeningPersonality.of(hourOfDay: summary.hourOfDay)
        self.personality = resolvedPersonality
        let eligibleSlides = YearSlide.allCases.filter {
            Self.eligible($0, summary: summary, monthTops: monthTops, personality: resolvedPersonality)
        }
        self.slides = eligibleSlides
        self.clips = Self.planClips(
            slides: eligibleSlides,
            summary: summary,
            monthTops: monthTops,
            busiestDaySong: busiestDaySong,
            genresForArtist: genresForArtist)
    }

    /// Which year's Home entry button should show on `today` — December 1–31 only, else nil.
    public static func yearShown(today: Date, calendar: Calendar = .current) -> Int? {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        guard gregorian.component(.month, from: today) == 12 else { return nil }
        return gregorian.component(.year, from: today)
    }

    /// Most-played song by `artist` whose `videoId` is not in `avoid`, matched by lead artist.
    public static func topSongBy(_ songs: [ReplayRankedSong], artist: String, avoid: Set<String> = []) -> Song? {
        let want = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !want.isEmpty else { return nil }
        return songs.first { ranked in
            guard !avoid.contains(ranked.song.videoId) else { return false }
            let lead = (replayLeadArtist(of: ranked.song.artist) ?? ranked.song.artist)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            return lead == want
        }?.song
    }

    /// Whether `slide` has enough data to appear in the annual story. Summary is always eligible.
    public static func eligible(
        _ slide: YearSlide,
        summary: ReplaySummary,
        monthTops: [ReplayMonthTop],
        personality: ListeningPersonality?
    ) -> Bool {
        switch slide {
        case .busiestDay: return summary.busiestDay != nil && summary.busiestDayMs > 0
        case .clock: return personality != nil && summary.peakHour != nil
        case .genres: return !summary.genres.isEmpty
        case .artistReveal: return !summary.artists.isEmpty
        case .topArtists: return summary.artists.count >= 3
        case .topSongs: return summary.songs.count >= 3
        case .albums: return summary.albums.count >= 3
        case .months: return monthTops.count >= 2
        case .opener, .minutes, .songReveal, .discovery, .summary: return true
        }
    }

    /// Assigns each eligible slide a soundtrack clip while reserving the top five songs for their
    /// reveal cards and keeping the #1 song strictly for `.songReveal` and `.summary`.
    public static func planClips(
        slides: [YearSlide],
        summary: ReplaySummary,
        monthTops: [ReplayMonthTop],
        busiestDaySong: Song?,
        genresForArtist: (String) -> [String] = { _ in [] }
    ) -> [YearSlide: Song] {
        let songs = summary.songs
        let first = songs.first?.song
        let topIds = Set(songs.prefix(topReserved).map(\.song.videoId))
        var used: Set<String> = []
        if let first { used.insert(first.videoId) }

        func claim(_ song: Song?) -> Song? {
            guard let song else { return nil }
            used.insert(song.videoId)
            return song
        }

        func byArtist(_ artist: String?) -> Song? {
            guard let artist else { return nil }
            return topSongBy(songs, artist: artist, avoid: used) ?? topSongBy(songs, artist: artist, avoid: [])
        }

        let artistReveal = claim(byArtist(summary.artists.first?.title))
        let topArtists = claim(byArtist(summary.artists.dropFirst().first?.title))
        let topSongs = claim(songs.dropFirst().prefix(topReserved - 1).first { !used.contains($0.song.videoId) }?.song)

        let rest: [Song] =
            songs.dropFirst(topReserved).map(\.song)
            + songs.dropFirst().prefix(topReserved - 1).reversed().map(\.song)

        func free(_ song: Song?) -> Song? {
            guard let song, !used.contains(song.videoId), !topIds.contains(song.videoId) else { return nil }
            return song
        }

        func nextFree() -> Song? {
            claim(rest.first { !used.contains($0.videoId) })
        }

        func prefer(_ song: Song?) -> Song? {
            claim(free(song)) ?? nextFree()
        }

        let genreArtist: String? = summary.genres.first.flatMap { topGenre in
            summary.artists.first { artist in
                genresForArtist(artist.title).contains { $0.caseInsensitiveCompare(topGenre.title) == .orderedSame }
            }?.title
        }
        let topAlbum = summary.albums.first?.title

        func byOutsideTop(_ artist: String?) -> Song? {
            guard let artist else { return nil }
            return topSongBy(songs, artist: artist, avoid: used.union(topIds))
        }

        var planned: [YearSlide: Song] = [:]
        if let first {
            planned[.songReveal] = first
            planned[.summary] = first
        }
        if let artistReveal { planned[.artistReveal] = artistReveal }
        if let topArtists { planned[.topArtists] = topArtists }
        if let topSongs { planned[.topSongs] = topSongs }

        if slides.contains(.busiestDay), let clip = prefer(busiestDaySong) {
            planned[.busiestDay] = clip
        }
        if slides.contains(.genres), let clip = prefer(byOutsideTop(genreArtist)) {
            planned[.genres] = clip
        }
        if slides.contains(.albums) {
            let albumSong = songs.first { ranked in
                ranked.song.albumName == topAlbum && free(ranked.song) != nil
            }?.song
            if let clip = prefer(albumSong) { planned[.albums] = clip }
        }
        if slides.contains(.months) {
            let monthSong = monthTops.reversed().first { free($0.song.song) != nil }?.song.song
            if let clip = prefer(monthSong) { planned[.months] = clip }
        }

        for slide in slides where planned[slide] == nil {
            if let clip = nextFree() {
                planned[slide] = clip
            }
        }

        var result: [YearSlide: Song] = [:]
        for slide in slides {
            if let clip = planned[slide] {
                result[slide] = clip
            }
        }
        return result
    }
}

// MARK: - Haptic Beats

/// Haptic cue intensity for annual story card choreography.
public enum YearHaptic: Int, Comparable, Hashable, Sendable {
    case soft = 1
    case bump = 2
    case climax = 3

    public static func < (lhs: YearHaptic, rhs: YearHaptic) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Deterministic haptic beat schedule per slide (ported from ReplayYearMotion / ReplayYearHapticsTest).
public enum YearHapticBeats {
    /// Sorted `(timestampMs, haptic)` cues for `slide`.
    public static func beats(for slide: YearSlide) -> [(Int64, YearHaptic)] {
        switch slide {
        case .opener:
            return [(500, .soft), (1_200, .bump)]
        case .minutes:
            return [(450, .soft), (1_600, .bump), (2_400, .soft)]
        case .busiestDay:
            return [(500, .soft), (1_600, .bump)]
        case .clock:
            return [(600, .soft), (1_600, .bump)]
        case .genres:
            return [(450, .soft), (1_200, .soft), (1_600, .bump)]
        case .artistReveal:
            return [(600, .soft), (1_600, .soft), (2_500, .bump), (3_400, .climax)]
        case .topArtists:
            return [(500, .soft), (1_600, .bump)]
        case .songReveal:
            return [(600, .soft), (1_500, .soft), (2_200, .bump), (3_000, .climax)]
        case .topSongs:
            return [(500, .soft), (1_600, .bump)]
        case .albums:
            return [(500, .soft), (1_600, .bump)]
        case .months:
            return [(500, .soft), (1_600, .bump)]
        case .discovery:
            return [(500, .soft), (1_600, .bump)]
        case .summary:
            return [(500, .soft), (1_600, .bump)]
        }
    }

    /// Beats whose timestamp lies strictly after `prevMs` and at or before `nowMs`.
    /// Never fires when `nowMs <= prevMs`.
    public static func crossed(
        from prevMs: Int64,
        to nowMs: Int64,
        in beats: [(Int64, YearHaptic)]
    ) -> [YearHaptic] {
        guard nowMs > prevMs else { return [] }
        return beats.compactMap { timestamp, haptic in
            (timestamp > prevMs && timestamp <= nowMs) ? haptic : nil
        }
    }
}

// MARK: - Playback Handoff, Interruption & Late-Clip Guard

/// Snapshot of main playback captured when the annual Replay story opens.
public struct YearPlaybackSnapshot: Equatable, Sendable {
    public var songs: [Song]
    public var currentIndex: Int
    public var positionMs: Int64
    public var wasPlaying: Bool

    public init(songs: [Song], currentIndex: Int, positionMs: Int64, wasPlaying: Bool) {
        self.songs = songs
        self.currentIndex = currentIndex
        self.positionMs = positionMs
        self.wasPlaying = wasPlaying
    }
}

/// Token bound to a single clip request so late completions after slide change, story exit,
/// interruption, or a newer user playback command are discarded.
public struct YearClipTicket: Hashable, Sendable {
    public let sessionId: UInt64
    public let slide: YearSlide
    public let clipToken: UInt64
    public let playbackEpoch: UInt64

    public init(sessionId: UInt64, slide: YearSlide, clipToken: UInt64, playbackEpoch: UInt64) {
        self.sessionId = sessionId
        self.slide = slide
        self.clipToken = clipToken
        self.playbackEpoch = playbackEpoch
    }
}

/// Coordinates annual Replay clip playback with main playback so:
/// 1. Opening a story captures the prior queue/position/play state and pauses main playback.
/// 2. Closing a story restores the prior state ONLY if no newer user playback command took over.
/// 3. Any late clip load/completion arriving after exit, slide change, interruption, or a newer
///    playback command is rejected and can never override newer playback or reinstate the old queue.
public struct YearStoryPlaybackGuard: Sendable {
    public private(set) var isActive = false
    public private(set) var sessionId: UInt64 = 0
    public private(set) var clipToken: UInt64 = 0
    public private(set) var playbackEpoch: UInt64 = 0
    public private(set) var priorSnapshot: YearPlaybackSnapshot?
    public private(set) var supersededByNewPlayback = false
    public private(set) var interrupted = false

    public init() {}

    /// Starts an annual story session, storing `snapshot`. Returns `true` when main playback was
    /// playing and should be paused while the story runs.
    @discardableResult
    public mutating func beginStory(snapshot: YearPlaybackSnapshot?) -> Bool {
        sessionId &+= 1
        clipToken &+= 1
        isActive = true
        priorSnapshot = snapshot
        supersededByNewPlayback = false
        interrupted = false
        return snapshot?.wasPlaying == true
    }

    /// Mints a ticket for loading/playing `slide`'s clip, or nil if the story is inactive,
    /// interrupted, or already superseded by a newer user playback command.
    public mutating func issueClipRequest(for slide: YearSlide) -> YearClipTicket? {
        guard isActive, !supersededByNewPlayback, !interrupted else { return nil }
        clipToken &+= 1
        return YearClipTicket(
            sessionId: sessionId,
            slide: slide,
            clipToken: clipToken,
            playbackEpoch: playbackEpoch)
    }

    /// Returns true ONLY when `ticket` still belongs to the active story session, current slide
    /// request, and current playback epoch without interruption or user takeover.
    public func shouldApplyClipCompletion(_ ticket: YearClipTicket) -> Bool {
        isActive
            && !supersededByNewPlayback
            && !interrupted
            && ticket.sessionId == sessionId
            && ticket.clipToken == clipToken
            && ticket.playbackEpoch == playbackEpoch
    }

    /// Invalidates any in-flight clip request (for example when muted, held, or stopping).
    public mutating func invalidateClips() {
        clipToken &+= 1
    }

    /// Records that a newer user playback command occurred (play/jump/next/previous/queue replace).
    /// Invalidates all pending clips and clears the saved restoration snapshot so exiting the story
    /// cannot restore the old queue over the user's new choice.
    public mutating func noteUserPlaybackCommand() {
        playbackEpoch &+= 1
        clipToken &+= 1
        if isActive {
            supersededByNewPlayback = true
            priorSnapshot = nil
        }
    }

    /// Handles an audio session interruption boundary (`began == true` suspends clips and invalidates
    /// in-flight loads; `began == false` allows fresh clip requests while still rejecting stale ones).
    public mutating func noteAudioInterruption(began: Bool) {
        interrupted = began
        clipToken &+= 1
    }

    /// Ends the active story session and returns the prior playback snapshot to restore, or nil if
    /// nothing was saved or a newer playback command superseded it.
    public mutating func endStory() -> YearPlaybackSnapshot? {
        isActive = false
        interrupted = false
        clipToken &+= 1
        let snapshot = supersededByNewPlayback ? nil : priorSnapshot
        priorSnapshot = nil
        return snapshot
    }
}
