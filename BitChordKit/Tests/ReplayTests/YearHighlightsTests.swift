import BitChordCore
import Foundation
import Replay
import XCTest

final class YearHighlightsTests: XCTestCase {

    // MARK: - Clip length clamping

    func testShortClip() {
        XCTAssertEqual(YearHighlights.clipLengthMs(startMs: 9000, durationMs: 12000), 3000)
    }

    func testClipLengthCappedAtFifteenSecondsAndGuardsBounds() {
        XCTAssertEqual(YearHighlights.clipLengthMs(startMs: 10_000, durationMs: 180_000), 15_000)
        XCTAssertEqual(YearHighlights.clipLengthMs(startMs: -5_000, durationMs: 10_000), 10_000)
        XCTAssertEqual(YearHighlights.clipLengthMs(startMs: 0, durationMs: 15_000), 15_000)
        XCTAssertEqual(YearHighlights.clipLengthMs(startMs: 12_000, durationMs: 12_000), 0)
        XCTAssertEqual(YearHighlights.clipLengthMs(startMs: 14_000, durationMs: 12_000), 0)
        XCTAssertEqual(YearHighlights.clipLengthMs(startMs: 0, durationMs: 0), 0)
        XCTAssertEqual(YearHighlights.clipLengthMs(startMs: 0, durationMs: -1_000), 0)
    }

    // MARK: - Fixed listening years & local midnight boundary

    func testFixedListeningYearRespectsLocalJanuaryFirstMidnightBoundary() throws {
        // America/Los_Angeles is UTC-8 in winter:
        // 2025-12-31 23:59:59 PST == 2026-01-01 07:59:59 UTC (already 2026 in UTC, still 2025 locally!)
        // 2026-01-01 00:00:00 PST == 2026-01-01 08:00:00 UTC (2026 locally)
        let laZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = laZone

        let lastSecondOf2025 = try XCTUnwrap(
            cal.date(from: DateComponents(year: 2025, month: 12, day: 31, hour: 23, minute: 59, second: 59)))
        let firstSecondOf2026 = try XCTUnwrap(
            cal.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 0, minute: 0, second: 0)))

        let song2025 = Song(videoId: "nye25", title: "Midnight Eve", artist: "Artist 25")
        let song2026 = Song(videoId: "nyd26", title: "New Year Dawn", artist: "Artist 26")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("year-midnight-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stats = ReplayListeningStats(
            store: JSONFileStore(directory: dir),
            now: { firstSecondOf2026 },
            calendar: cal)

        stats.record(song2025, playedMs: 180_000, countsAsPlay: true, at: lastSecondOf2025)
        stats.record(song2026, playedMs: 240_000, countsAsPlay: true, at: firstSecondOf2026)

        let y2025 = stats.year(2025)
        let y2026 = stats.year(2026)

        XCTAssertEqual(y2025.year, 2025)
        XCTAssertEqual(y2025.summary.songs.map(\.song.videoId), ["nye25"])
        XCTAssertEqual(y2025.summary.totalMs, 180_000)
        XCTAssertEqual(y2025.busiestDay, "2025-12-31")
        XCTAssertEqual(y2025.busiestDayMs, 180_000)
        XCTAssertEqual(y2025.busiestDaySong?.videoId, "nye25")
        XCTAssertEqual(y2025.dayMs["2025-12-31"], 180_000)
        XCTAssertNil(y2025.dayMs["2026-01-01"])
        XCTAssertEqual(y2025.hourOfDay[23], 180_000)
        XCTAssertEqual(y2025.hourOfDay[0], 0)

        XCTAssertEqual(y2026.year, 2026)
        XCTAssertEqual(y2026.summary.songs.map(\.song.videoId), ["nyd26"])
        XCTAssertEqual(y2026.summary.totalMs, 240_000)
        XCTAssertEqual(y2026.busiestDay, "2026-01-01")
        XCTAssertEqual(y2026.busiestDayMs, 240_000)
        XCTAssertEqual(y2026.busiestDaySong?.videoId, "nyd26")
        XCTAssertEqual(y2026.dayMs["2026-01-01"], 240_000)
        XCTAssertNil(y2026.dayMs["2025-12-31"])
        XCTAssertEqual(y2026.hourOfDay[0], 240_000)
        XCTAssertEqual(y2026.hourOfDay[23], 0)
    }

    func testFixedYearProducesMonthTopsAndBusiestDaySong() throws {
        let tokyoZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tokyoZone

        let jan10 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 1, day: 10, hour: 9)))
        let mar15 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 22)))
        let mar16 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 3, day: 16, hour: 22)))

        let songA = Song(videoId: "a", title: "Winter", artist: "Alpha", albumName: "Seasons")
        let songB = Song(videoId: "b", title: "Spring Rush", artist: "Beta", albumName: "Bloom")
        let songC = Song(videoId: "c", title: "Day Anthem", artist: "Gamma", albumName: "Pulse")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("year-data-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir), now: { mar16 }, calendar: cal)

        stats.record(songA, playedMs: 300_000, countsAsPlay: true, at: jan10)
        stats.record(songB, playedMs: 200_000, countsAsPlay: true, at: mar15)
        stats.record(songC, playedMs: 500_000, countsAsPlay: true, at: mar15)
        stats.record(songB, playedMs: 400_000, countsAsPlay: true, at: mar16)

        let data = stats.year(2026)
        XCTAssertEqual(data.monthTops.map(\.month.key), ["2026-01", "2026-03"])
        XCTAssertEqual(data.monthTops[0].song.song.videoId, "a")
        XCTAssertEqual(data.monthTops[1].song.song.videoId, "b")
        XCTAssertEqual(data.busiestDay, "2026-03-15")
        XCTAssertEqual(data.busiestDayMs, 700_000)
        XCTAssertEqual(data.busiestDaySong?.videoId, "c")
    }

    // MARK: - Listening personality & December button (ported from ReplayYearModelTest.kt)

    func testNightOwlWhenThirtyPercentOrMoreAfterTenPm() {
        var hours = Array(repeating: Int64(0), count: 24)
        hours[23] = 2_000
        hours[1] = 2_000
        hours[14] = 6_000
        XCTAssertEqual(ListeningPersonality.of(hourOfDay: hours), .nightOwl)
    }

    func testEarlyBirdWhenMorningDominates() {
        var hours = Array(repeating: Int64(0), count: 24)
        hours[7] = 4_000
        hours[15] = 6_000
        XCTAssertEqual(ListeningPersonality.of(hourOfDay: hours), .earlyBird)
    }

    func testGoldenHourInTheEvening() {
        var hours = Array(repeating: Int64(0), count: 24)
        hours[19] = 5_000
        hours[13] = 5_000
        XCTAssertEqual(ListeningPersonality.of(hourOfDay: hours), .goldenHour)
    }

    func testAllDayWhenSpreadAcrossEveryBand() {
        var hours = Array(repeating: Int64(0), count: 24)
        hours[8] = 2_500
        hours[13] = 2_500
        hours[19] = 2_500
        hours[23] = 2_500
        XCTAssertEqual(ListeningPersonality.of(hourOfDay: hours), .allDay)
    }

    func testButtonOnlyAppearsInDecember() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let nov30 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 11, day: 30)))
        let dec1 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let dec31 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 31)))
        let jan1 = try XCTUnwrap(cal.date(from: DateComponents(year: 2027, month: 1, day: 1)))

        XCTAssertNil(ReplayYear.yearShown(today: nov30, calendar: cal))
        XCTAssertEqual(ReplayYear.yearShown(today: dec1, calendar: cal), 2026)
        XCTAssertEqual(ReplayYear.yearShown(today: dec31, calendar: cal), 2026)
        XCTAssertNil(ReplayYear.yearShown(today: jan1, calendar: cal))
    }

    // MARK: - Slide eligibility & clip planning (ported from ReplayYearModelTest.kt)

    func testSparseYearDropsThinCardsAndKeepsSummaryLast() {
        let only = song("s1", "One Track", "Solo")
        let summary = ReplaySummary(
            period: .thisYear,
            label: "2026",
            totalMs: 200_000,
            totalPlays: 1,
            songs: [ReplayRankedSong(song: only, ms: 200_000, plays: 1)],
            artists: [ReplayRankedEntry(title: "Solo", ms: 200_000, plays: 1)],
            albums: [],
            genres: [],
            hourOfDay: Array(repeating: 0, count: 24),
            busiestDay: nil,
            busiestDayMs: 0,
            distinctSongs: 1,
            distinctArtists: 1,
            distinctAlbums: 0,
            since: "2026-12"
        )
        let year = ReplayYear(year: 2026, summary: summary, dayMs: [:], monthTops: [], busiestDaySong: nil)

        XCTAssertFalse(year.slides.contains(.busiestDay))
        XCTAssertFalse(year.slides.contains(.clock))
        XCTAssertFalse(year.slides.contains(.genres))
        XCTAssertFalse(year.slides.contains(.topArtists))
        XCTAssertFalse(year.slides.contains(.topSongs))
        XCTAssertFalse(year.slides.contains(.albums))
        XCTAssertFalse(year.slides.contains(.months))
        XCTAssertEqual(year.slides.last, .summary)
    }

    func testNumberOneSongIsKeptForTheSongRevealAndSummary() {
        let year = fullYear()
        let numberOne = year.summary.songs.first?.song.videoId
        XCTAssertEqual(year.clips[.songReveal]?.videoId, numberOne)
        XCTAssertEqual(year.clips[.summary]?.videoId, numberOne)
        for (slide, clip) in year.clips where slide != .songReveal && slide != .summary {
            XCTAssertNotEqual(clip.videoId, numberOne, "number-one song leaked onto \(slide)")
        }
    }

    func testTopFiveSongsDoNotPlayBeforeTheirReveals() {
        let year = fullYear()
        let reserved = Set(year.summary.songs.prefix(5).map(\.song.videoId))
        for slide: YearSlide in [.opener, .minutes, .busiestDay, .clock, .genres] {
            if let clip = year.clips[slide] {
                XCTAssertFalse(reserved.contains(clip.videoId), "\(slide) spoiled a top-5 track (\(clip.videoId))")
            }
        }
    }

    func testNoTwoNeighbouringSlidesShareASong() {
        let year = fullYear()
        for idx in 1..<year.slides.count {
            let prev = year.clips[year.slides[idx - 1]]?.videoId
            let curr = year.clips[year.slides[idx]]?.videoId
            if let prev, let curr {
                XCTAssertNotEqual(prev, curr, "\(year.slides[idx - 1]) and \(year.slides[idx]) share \(curr)")
            }
        }
    }

    // MARK: - Haptic beats (ported from ReplayYearHapticsTest.kt)

    func testHapticCrossedFiresOnceAndNeverRewinds() {
        let beats: [(Int64, YearHaptic)] = [(300, .soft), (800, .bump), (1_500, .climax)]
        XCTAssertEqual(YearHapticBeats.crossed(from: 0, to: 400, in: beats), [.soft])
        XCTAssertEqual(YearHapticBeats.crossed(from: 400, to: 1_600, in: beats), [.bump, .climax])
        XCTAssertTrue(YearHapticBeats.crossed(from: 1_600, to: 2_000, in: beats).isEmpty)
        XCTAssertTrue(YearHapticBeats.crossed(from: 800, to: 800, in: beats).isEmpty)
        XCTAssertTrue(YearHapticBeats.crossed(from: 1_000, to: 500, in: beats).isEmpty)
    }

    func testHapticCrossedIncludesExactEndpointNotStartpoint() {
        let beats: [(Int64, YearHaptic)] = [(500, .bump)]
        XCTAssertEqual(YearHapticBeats.crossed(from: 0, to: 500, in: beats), [.bump])
        XCTAssertTrue(YearHapticBeats.crossed(from: 500, to: 1_000, in: beats).isEmpty)
    }

    func testRevealSlidesEndOnAClimaxNearRevealMs() {
        for slide: YearSlide in [.artistReveal, .songReveal] {
            let beats = YearHapticBeats.beats(for: slide)
            XCTAssertFalse(beats.isEmpty)
            let last = beats.last!
            XCTAssertEqual(last.1, .climax)
            XCTAssertTrue(
                abs(last.0 - slide.revealAtMs) <= 600,
                "\(slide) climax at \(last.0)ms far from revealAtMs \(slide.revealAtMs)ms")
        }
    }

    func testEverySlideBeatsAreSortedAndWithinCardLength() {
        for slide in YearSlide.allCases {
            let times = YearHapticBeats.beats(for: slide).map(\.0)
            XCTAssertEqual(times, times.sorted(), "\(slide) beats out of order")
            XCTAssertTrue(times.allSatisfy { $0 >= 0 && $0 < Int64(YearHighlights.pageDurationMs) })
        }
    }

    // MARK: - Playback handoff, interruption & late-clip guard

    func testCleanStoryOpenAndCloseRestoresPriorPlaybackSnapshot() {
        var guardState = YearStoryPlaybackGuard()
        let prior = YearPlaybackSnapshot(
            songs: [song("q1", "Queue One", "A"), song("q2", "Queue Two", "B")],
            currentIndex: 1,
            positionMs: 42_000,
            wasPlaying: true)

        XCTAssertTrue(guardState.beginStory(snapshot: prior))
        let ticket = guardState.issueClipRequest(for: .opener)
        XCTAssertNotNil(ticket)
        XCTAssertTrue(guardState.shouldApplyClipCompletion(ticket!))

        let restored = guardState.endStory()
        XCTAssertEqual(restored, prior)
        // Late clip arriving after exit is rejected.
        XCTAssertFalse(guardState.shouldApplyClipCompletion(ticket!))
    }

    func testLateClipAfterNewerPlaybackRequestIsDiscardedAndOldQueueIsNotRestored() {
        var guardState = YearStoryPlaybackGuard()
        let prior = YearPlaybackSnapshot(
            songs: [song("old1", "Old Song", "Old Artist")],
            currentIndex: 0,
            positionMs: 15_000,
            wasPlaying: true)

        XCTAssertTrue(guardState.beginStory(snapshot: prior))
        let pendingClip = guardState.issueClipRequest(for: .minutes)!
        XCTAssertTrue(guardState.shouldApplyClipCompletion(pendingClip))

        // A newer user playback request takes over while the clip is still loading.
        guardState.noteUserPlaybackCommand()

        // The late clip completion MUST be discarded.
        XCTAssertFalse(guardState.shouldApplyClipCompletion(pendingClip))
        // No new clip can start once superseded.
        XCTAssertNil(guardState.issueClipRequest(for: .busiestDay))
        // Closing the story MUST NOT restore the old queue over the user's new choice.
        XCTAssertNil(guardState.endStory())
    }

    func testInterruptionAndSlideChangeInvalidateLateClipCompletions() {
        var guardState = YearStoryPlaybackGuard()
        let prior = YearPlaybackSnapshot(
            songs: [song("q1", "Queue One", "A")],
            currentIndex: 0,
            positionMs: 5_000,
            wasPlaying: false)

        XCTAssertFalse(guardState.beginStory(snapshot: prior))
        let firstTicket = guardState.issueClipRequest(for: .opener)!
        let secondTicket = guardState.issueClipRequest(for: .minutes)!
        XCTAssertFalse(guardState.shouldApplyClipCompletion(firstTicket))
        XCTAssertTrue(guardState.shouldApplyClipCompletion(secondTicket))

        // Audio interruption starts -> in-flight clip invalidated, new requests blocked until interruption ends.
        guardState.noteAudioInterruption(began: true)
        XCTAssertFalse(guardState.shouldApplyClipCompletion(secondTicket))
        XCTAssertNil(guardState.issueClipRequest(for: .minutes))

        // Interruption ends without a new playback command -> story can play clips again and still restore on exit.
        guardState.noteAudioInterruption(began: false)
        XCTAssertFalse(guardState.shouldApplyClipCompletion(secondTicket))
        let resumedTicket = guardState.issueClipRequest(for: .minutes)!
        XCTAssertTrue(guardState.shouldApplyClipCompletion(resumedTicket))
        XCTAssertEqual(guardState.endStory(), prior)
    }

    // MARK: - Fixture helpers

    private func song(_ id: String, _ title: String, _ artist: String, album: String? = nil) -> Song {
        Song(videoId: id, title: title, artist: artist, albumName: album)
    }

    private func fullYear() -> ReplayYear {
        let artists = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta", "Iota", "Kappa"]
        var songs: [ReplayRankedSong] = []
        for idx in 1...14 {
            let artist = artists[(idx - 1) % artists.count]
            let album = "Album \((idx - 1) % 5 + 1)"
            let ms = Int64((15 - idx) * 600_000)
            songs.append(
                ReplayRankedSong(song: song("s\(idx)", "Track \(idx)", artist, album: album), ms: ms, plays: 15 - idx))
        }
        let rankedArtists = artists.enumerated().map { idx, name in
            ReplayRankedEntry(title: name, ms: Int64((10 - idx) * 800_000), plays: 20 - idx)
        }
        let rankedAlbums = (1...5).map { idx in
            ReplayRankedEntry(
                title: "Album \(idx)", subtitle: artists[idx - 1], ms: Int64((6 - idx) * 700_000), plays: 10 - idx)
        }
        let rankedGenres = [
            ReplayRankedEntry(title: "Electronic", ms: 4_000_000, plays: 20),
            ReplayRankedEntry(title: "Indie", ms: 2_500_000, plays: 12),
            ReplayRankedEntry(title: "Pop", ms: 1_200_000, plays: 6)
        ]
        var hours = Array(repeating: Int64(0), count: 24)
        hours[23] = 5_000_000
        hours[14] = 3_000_000

        let summary = ReplaySummary(
            period: .thisYear,
            label: "2026",
            totalMs: songs.reduce(0) { $0 + $1.milliseconds },
            totalPlays: songs.reduce(0) { $0 + $1.plays },
            songs: songs,
            artists: rankedArtists,
            albums: rankedAlbums,
            genres: rankedGenres,
            hourOfDay: hours,
            busiestDay: "2026-07-14",
            busiestDayMs: 3_600_000,
            distinctSongs: songs.count,
            distinctArtists: rankedArtists.count,
            distinctAlbums: rankedAlbums.count,
            since: "2026-01"
        )
        let monthTops = (1...6).map { month in
            ReplayMonthTop(month: ReplayMonth(year: 2026, month: month), song: songs[(month + 5) % songs.count])
        }
        return ReplayYear(
            year: 2026,
            summary: summary,
            dayMs: ["2026-07-14": 3_600_000],
            monthTops: monthTops,
            busiestDaySong: songs[7].song,
            genresForArtist: { name in name == "Alpha" ? ["Electronic"] : ["Indie"] }
        )
    }
}
