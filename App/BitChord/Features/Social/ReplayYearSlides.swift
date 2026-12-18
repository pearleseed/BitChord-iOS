import BitChordCore
import Replay
import SwiftUI
import os

// Ports Android's ui/replay/year/ReplayYearSlides.kt: all 13 annual story cards including the
// busiest-day 12x31 year grid, 24-hour listening personality clock, reveals, top lists, monthly
// ribbon, discovery totals, and the closing annual summary poster card.

enum ReplayYearText {
    static func personalityTitle(_ personality: ListeningPersonality) -> String {
        switch personality {
        case .nightOwl: return tr(.replayYearNightOwl)
        case .earlyBird: return tr(.replayYearEarlyBird)
        case .goldenHour: return tr(.replayYearGoldenHour)
        case .daytime: return tr(.replayYearDaytime)
        case .allDay: return tr(.replayYearAllDay)
        }
    }

    static func personalityDetail(_ personality: ListeningPersonality) -> String {
        switch personality {
        case .nightOwl: return tr(.replayYearNightOwlDetail)
        case .earlyBird: return tr(.replayYearEarlyBirdDetail)
        case .goldenHour: return tr(.replayYearGoldenHourDetail)
        case .daytime: return tr(.replayYearDaytimeDetail)
        case .allDay: return tr(.replayYearAllDayDetail)
        }
    }

    static func minutesNumber(_ milliseconds: Int64) -> String {
        replayGrouped(max(0, milliseconds / 60_000))
    }

    /// Days when >= 24h (one decimal), otherwise hours.
    static func daysOrHoursLine(_ milliseconds: Int64) -> (prefix: String, value: String, suffix: String) {
        let hours = Double(max(0, milliseconds)) / 3_600_000
        let value: String
        if hours >= 24 {
            let days = hours / 24
            let formatted = String(format: "%.1f", locale: ReplayText.locale, days)
            value = tr(.replayYearMinutesDaysValue(formatted))
        } else {
            let formatted = String(format: "%.1f", locale: ReplayText.locale, max(0.1, hours))
            value = tr(.replayYearMinutesHoursValue(formatted))
        }
        return (tr(.replayYearMinutesDaysStart), value, tr(.replayYearMinutesDaysEnd))
    }

    private static let shortMonthsByLocale = OSAllocatedUnfairLock(initialState: [String: [String]]())

    static func shortMonth(_ month: ReplayMonth) -> String {
        let locale = ReplayText.locale
        let symbols: [String] = shortMonthsByLocale.withLock { cache in
            if let cached = cache[locale.identifier] { return cached }
            let formatter = DateFormatter()
            formatter.locale = locale
            let resolved = formatter.shortMonthSymbols ?? []
            cache[locale.identifier] = resolved
            return resolved
        }
        let idx = month.month - 1
        return symbols.indices.contains(idx) ? symbols[idx] : String(format: "%02d", month.month)
    }

    static func accentColor(for slide: YearSlide) -> Color {
        Color(hue: (slide.hue.truncatingRemainder(dividingBy: 360)) / 360, saturation: 0.72, brightness: 0.96)
    }
}

/// Renders one annual Replay card inside the 9:16 frame.
struct ReplayYearSlideView: View {
    let year: ReplayYear
    let slide: YearSlide

    @ScaledMetric(relativeTo: .largeTitle) private var openerYearSize: CGFloat = 72
    @ScaledMetric(relativeTo: .largeTitle) private var minutesHeroSize: CGFloat = 64
    @ScaledMetric(relativeTo: .largeTitle) private var clockHeroSize: CGFloat = 46
    @ScaledMetric(relativeTo: .largeTitle) private var busiestHeroSize: CGFloat = 40
    @ScaledMetric(relativeTo: .title) private var summaryMinutesSize: CGFloat = 38
    @ScaledMetric(relativeTo: .title) private var artistHeroSize: CGFloat = 36
    @ScaledMetric(relativeTo: .title) private var summaryTitleSize: CGFloat = 34
    @ScaledMetric(relativeTo: .title2) private var songHeroSize: CGFloat = 30

    private var summary: ReplaySummary { year.summary }
    private var accent: Color { ReplayYearText.accentColor(for: slide) }

    private var backdropArtwork: String? {
        switch slide {
        case .artistReveal: return summary.artists.first?.artworkUrl ?? summary.songs.first?.song.thumbnailUrl
        case .songReveal, .summary: return summary.songs.first?.song.thumbnailUrl
        case .albums: return summary.albums.first?.artworkUrl ?? summary.songs.first?.song.thumbnailUrl
        default: return year.clips[slide]?.thumbnailUrl ?? summary.songs.first?.song.thumbnailUrl
        }
    }

    var body: some View {
        ZStack {
            ReplayMeshBackground(artwork: backdropArtwork, hue: slide.hue)
            LinearGradient(
                colors: [.black.opacity(0.24), .black.opacity(0.45), .black.opacity(0.74)],
                startPoint: .top,
                endPoint: .bottom)
            slideContent
                .padding(.horizontal, 24)
                .padding(.top, 64)
                .padding(.bottom, 76)
        }
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("replayYear.slide.\(slide.rawValue)")
    }

    @ViewBuilder
    private var slideContent: some View {
        switch slide {
        case .opener: openerSlide
        case .minutes: minutesSlide
        case .busiestDay: busiestDaySlide
        case .clock: clockSlide
        case .genres: genresSlide
        case .artistReveal: artistRevealSlide
        case .topArtists: topArtistsSlide
        case .songReveal: songRevealSlide
        case .topSongs: topSongsSlide
        case .albums: albumsSlide
        case .months: monthsSlide
        case .discovery: discoverySlide
        case .summary: summarySlide
        }
    }

    // MARK: - Slides

    private var openerSlide: some View {
        let covers = Array(
            summary.songs.compactMap(\.song.thumbnailUrl)
                .reduce(into: [String]()) { acc, url in if !acc.contains(url) { acc.append(url) } }
                .prefix(4))
        return VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 0)
            if !covers.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(Array(covers.enumerated()), id: \.offset) { idx, url in
                        let title = summary.songs.indices.contains(idx) ? summary.songs[idx].song.title : ""
                        cover(url: url, fallbackText: title, size: 120)
                            .frame(maxWidth: .infinity)
                            .aspectRatio(1, contentMode: .fit)
                    }
                }
                .frame(maxWidth: 256)
            }
            Text(tr(.replayYearOpenerStart))
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(String(year.year))
                .font(.system(size: openerYearSize, weight: .black, design: .rounded))
                .foregroundStyle(.white)
            Text(tr(.replayYearOpenerEnd))
                .font(.title2.weight(.bold))
                .foregroundStyle(accent)
            Text(tr(.replayYearOpenerDetail))
                .font(.body)
                .foregroundStyle(.white.opacity(0.76))
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var minutesSlide: some View {
        let count = Int(max(0, summary.minutes))
        let line = ReplayYearText.daysOrHoursLine(summary.totalMs)
        return VStack(alignment: .leading, spacing: 14) {
            Spacer(minLength: 0)
            Text(tr(.replayYearMinutesStart))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(ReplayYearText.minutesNumber(summary.totalMs))
                .font(.system(size: minutesHeroSize, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
            Text(tr(.replayYearMinutesWord(count: count)))
                .font(.title.weight(.bold))
                .foregroundStyle(accent)
            Text("\(line.prefix) \(line.value) \(line.suffix)")
                .font(.title3.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.top, 8)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var busiestDaySlide: some View {
        let dayISO = summary.busiestDay ?? ""
        let formattedDay = dayISO.isEmpty ? "" : ReplayText.day(dayISO)
        let mins = ReplayYearText.minutesNumber(summary.busiestDayMs)
        return VStack(alignment: .leading, spacing: 16) {
            Text(tr(.replayYearBusiestStart))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(formattedDay)
                .font(.system(size: busiestHeroSize, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.7)
            Text(tr(.replayYearBusiestMinutes(mins)))
                .font(.headline.weight(.semibold))
                .foregroundStyle(accent)
            YearHeatmapGrid(year: year.year, dayMs: year.dayMs, highlightDay: summary.busiestDay, accent: accent)
                .frame(height: 170)
                .padding(.vertical, 8)
            if let song = year.busiestDaySong {
                HStack(spacing: 12) {
                    cover(url: song.thumbnailUrl, fallbackText: song.title, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr(.replayYearBusiestSong(song.title)))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(song.artist)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var clockSlide: some View {
        let peak = summary.peakHour ?? 0
        let personality = year.personality ?? .allDay
        return VStack(alignment: .leading, spacing: 14) {
            Text(tr(.replayYearClockStart))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(ReplayText.hour(peak))
                .font(.system(size: clockHeroSize, weight: .black, design: .rounded))
                .foregroundStyle(.white)
            YearRadialClock(hours: summary.hourOfDay, peakHour: peak, accent: accent)
                .frame(maxWidth: .infinity)
                .frame(height: 210)
            Text(ReplayYearText.personalityTitle(personality))
                .font(.title.weight(.heavy))
                .foregroundStyle(accent)
            Text(ReplayYearText.personalityDetail(personality))
                .font(.body)
                .foregroundStyle(.white.opacity(0.84))
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var genresSlide: some View {
        let genres = Array(summary.genres.prefix(5))
        let topMs = max(Int64(1), genres.first?.milliseconds ?? 1)
        return VStack(alignment: .leading, spacing: 16) {
            Text(tr(.replayYearGenresStart))
                .font(.title2.weight(.heavy))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(genres.enumerated()), id: \.offset) { idx, genre in
                    let fraction = max(0.18, Double(genre.milliseconds) / Double(topMs))
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("#\(idx + 1) \(genre.title)")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text(ReplayText.listening(genre.milliseconds))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        GeometryReader { proxy in
                            Capsule()
                                .fill(idx == 0 ? accent : .white.opacity(0.35))
                                .frame(width: proxy.size.width * fraction, height: 10)
                        }
                        .frame(height: 10)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var artistRevealSlide: some View {
        let top = summary.artists.first
        return VStack(spacing: 18) {
            Text(tr(.replayYearArtistStart))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.82))
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if let top {
                cover(url: top.artworkUrl, fallbackText: top.title, size: 210, circular: true)
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
                Text(top.title)
                    .font(.system(size: artistHeroSize, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text(tr(.replayYearMinutesTogether(ReplayYearText.minutesNumber(top.milliseconds))))
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(accent)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    private var topArtistsSlide: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr(.replayYearTopArtists))
                .font(.title2.weight(.heavy))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            VStack(spacing: 12) {
                ForEach(Array(summary.artists.prefix(5).enumerated()), id: \.offset) { idx, artist in
                    rankedRow(
                        rank: idx + 1,
                        title: artist.title,
                        subtitle: ReplayText.listening(artist.milliseconds),
                        artworkUrl: artist.artworkUrl,
                        circular: true)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var songRevealSlide: some View {
        let top = summary.songs.first
        return VStack(spacing: 16) {
            Text(tr(.replayYearSongStart))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.82))
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if let top {
                cover(url: top.song.thumbnailUrl, fallbackText: top.song.title, size: 220)
                    .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                Text(top.song.title)
                    .font(.system(size: songHeroSize, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text(top.song.artist)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
                Text(tr(.replayYearPlayedTimes(replayGrouped(Int64(top.plays)), count: top.plays)))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(accent)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    private var topSongsSlide: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr(.replayYearTopSongs))
                .font(.title2.weight(.heavy))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            VStack(spacing: 12) {
                ForEach(Array(summary.songs.dropFirst().prefix(4).enumerated()), id: \.offset) { idx, item in
                    rankedRow(
                        rank: idx + 2,
                        title: item.song.title,
                        subtitle: item.song.artist,
                        artworkUrl: item.song.thumbnailUrl,
                        circular: false)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var albumsSlide: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(tr(.replayYearAlbums))
                .font(.title2.weight(.heavy))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            VStack(spacing: 12) {
                ForEach(Array(summary.albums.prefix(4).enumerated()), id: \.offset) { idx, album in
                    rankedRow(
                        rank: idx + 1,
                        title: album.title,
                        subtitle: album.subtitle ?? ReplayText.listening(album.milliseconds),
                        artworkUrl: album.artworkUrl,
                        circular: false)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var monthsSlide: some View {
        let items = Array(year.monthTops.prefix(12))
        return VStack(alignment: .leading, spacing: 14) {
            Text(tr(.replayYearMonths))
                .font(.title2.weight(.heavy))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            if items.count > 6 {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 8) {
                            cover(url: item.song.song.thumbnailUrl, fallbackText: item.song.song.title, size: 32)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ReplayYearText.shortMonth(item.month).uppercased(with: ReplayText.locale))
                                    .font(.caption2.weight(.black))
                                    .foregroundStyle(accent)
                                Text(item.song.song.title)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(item.song.song.artist)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.72))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 12) {
                            Text(ReplayYearText.shortMonth(item.month).uppercased(with: ReplayText.locale))
                                .font(.caption.weight(.black))
                                .foregroundStyle(accent)
                                .frame(width: 40, alignment: .leading)
                            cover(url: item.song.song.thumbnailUrl, fallbackText: item.song.song.title, size: 42)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.song.song.title)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(item.song.song.artist)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.72))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var discoverySlide: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(tr(.replayYearDiscoveryStart))
                .font(.title2.weight(.heavy))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            discoveryMetric(
                value: replayGrouped(Int64(summary.distinctSongs)),
                label: tr(.replayYearSongsWord(count: summary.distinctSongs)))
            discoveryMetric(
                value: replayGrouped(Int64(summary.distinctArtists)),
                label: tr(.replayYearArtistsWord(count: summary.distinctArtists)))
            if summary.distinctAlbums > 0 {
                discoveryMetric(
                    value: replayGrouped(Int64(summary.distinctAlbums)),
                    label: tr(.replayYearAlbumsWord(count: summary.distinctAlbums)))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summarySlide: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(tr(.replayYearSummaryTitle(String(year.year))))
                    .font(.system(size: summaryTitleSize, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                Spacer()
                ReplayLogo(height: 22)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr(.replayYearSummaryArtists))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)
                    ForEach(Array(summary.artists.prefix(5).enumerated()), id: \.offset) { idx, artist in
                        Text("\(idx + 1). \(artist.title)")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 6) {
                    Text(tr(.replayYearSummarySongs))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)
                    ForEach(Array(summary.songs.prefix(5).enumerated()), id: \.offset) { idx, item in
                        Text("\(idx + 1). \(item.song.title)")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 4) {
                Text(tr(.replayYearSummaryMinutes))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.75))
                Text(ReplayYearText.minutesNumber(summary.totalMs))
                    .font(.system(size: summaryMinutesSize, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Helpers

    private func rankedRow(rank: Int, title: String, subtitle: String, artworkUrl: String?, circular: Bool) -> some View
    {
        HStack(spacing: 12) {
            Text("\(rank)")
                .font(.headline.weight(.black))
                .foregroundStyle(accent)
                .frame(width: 24)
            cover(url: artworkUrl, fallbackText: title, size: 48, circular: circular)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func cover(url: String?, fallbackText: String, size: CGFloat, circular: Bool = false) -> some View {
        if circular {
            ReplayCover(url: url, fallbackText: fallbackText, size: size, shape: Circle())
        } else {
            ReplayCover(
                url: url, fallbackText: fallbackText, size: size,
                shape: RoundedRectangle(cornerRadius: max(8, size * 0.14), style: .continuous))
        }
    }

    private func discoveryMetric(value: String, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(value)
                .font(.system(size: clockHeroSize, weight: .black, design: .rounded))
                .foregroundStyle(.white)
            Text(label)
                .font(.title2.weight(.bold))
                .foregroundStyle(accent)
        }
    }
}

/// 12×31 year grid lighting up each day by listening intensity, with the busiest day accented.
struct YearHeatmapGrid: View {
    let year: Int
    let dayMs: [String: Int64]
    let highlightDay: String?
    let accent: Color

    private static let gregorianCalendar = Calendar(identifier: .gregorian)

    static func daysInMonth(_ month: Int, year: Int) -> Int {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = 1
        guard let date = gregorianCalendar.date(from: components),
            let range = gregorianCalendar.range(of: .day, in: .month, for: date)
        else { return 0 }
        return range.count
    }

    var body: some View {
        Canvas { context, size in
            let maxMs = max(Int64(1), dayMs.values.max() ?? 1)
            let cols = 31
            let rows = 12
            let gap: CGFloat = 3
            let cellW = max(2, (size.width - CGFloat(cols - 1) * gap) / CGFloat(cols))
            let cellH = max(2, (size.height - CGFloat(rows - 1) * gap) / CGFloat(rows))
            let side = min(cellW, cellH)

            for month in 1...rows {
                let days = Self.daysInMonth(month, year: year)
                guard days > 0 else { continue }
                for day in 1...days {
                    let key = String(format: "%04d-%02d-%02d", year, month, day)
                    let value = dayMs[key] ?? 0
                    let x = CGFloat(day - 1) * (side + gap)
                    let y = CGFloat(month - 1) * (side + gap)
                    let rect = CGRect(x: x, y: y, width: side, height: side)
                    let path = Path(roundedRect: rect, cornerRadius: side * 0.25)
                    let color: Color
                    if key == highlightDay {
                        color = accent
                    } else if value > 0 {
                        let intensity = 0.28 + 0.62 * (Double(value) / Double(maxMs))
                        color = .white.opacity(intensity)
                    } else {
                        color = .white.opacity(0.10)
                    }
                    context.fill(path, with: .color(color))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// 24-hour radial listening clock with the peak hour highlighted.
struct YearRadialClock: View {
    let hours: [Int64]
    let peakHour: Int
    let accent: Color

    var body: some View {
        Canvas { context, size in
            let maxMs = max(Int64(1), hours.max() ?? 1)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outerRadius = min(size.width, size.height) / 2 - 8
            let innerRadius = outerRadius * 0.34

            for hour in 0..<24 {
                let value = hour < hours.count ? max(0, hours[hour]) : 0
                let ratio = Double(value) / Double(maxMs)
                let angle = (Double(hour) / 24.0) * 2 * .pi - .pi / 2
                let barEnd = innerRadius + (outerRadius - innerRadius) * (0.14 + 0.86 * ratio)
                var path = Path()
                path.move(
                    to: CGPoint(
                        x: center.x + CGFloat(cos(angle)) * innerRadius,
                        y: center.y + CGFloat(sin(angle)) * innerRadius))
                path.addLine(
                    to: CGPoint(
                        x: center.x + CGFloat(cos(angle)) * barEnd,
                        y: center.y + CGFloat(sin(angle)) * barEnd))
                let color: Color = hour == peakHour ? accent : .white.opacity(value > 0 ? 0.72 : 0.18)
                context.stroke(
                    path,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: hour == peakHour ? 7 : 5, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}
