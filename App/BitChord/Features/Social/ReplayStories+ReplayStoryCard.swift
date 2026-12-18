import BitChordCore
import Observation
import Replay
import SwiftUI

// MARK: - One card

/// Every card is the same three bands: a sentence with its number set bold, the thing the sentence
/// is about, and the share button (on every card, since the card somebody wants to send is
/// whichever one surprised them; it sends that card).
struct ReplayStoryCard: View {
    let page: ReplayStoryPage
    let summary: ReplaySummary
    let periodLabel: String
    let onShare: () -> Void

    /// Room the chrome takes above a card's content (it is drawn over the pager and pushes nothing).
    static let chromeHeight: CGFloat = 96

    @ScaledMetric(relativeTo: .largeTitle) private var genreHeroSize: CGFloat = 60
    @ScaledMetric(relativeTo: .title2) private var leadTitleSize: CGFloat = 26

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                let headline = ReplayText.headline(page, summary: summary, periodLabel: periodLabel)
                switch page {
                case .intro: intro(headline)
                case .minutes: minutes(headline)
                case .songs: leaderboard(headline, rows: replaySongRows(for: summary), circular: false)
                case .artists: leaderboard(headline, rows: replayArtistRows(for: summary), circular: true)
                case .albums: leaderboard(headline, rows: replayAlbumRows(for: summary), circular: false)
                case .genres: genres(headline)
                case .habits: habits(headline)
                case .summary: recap(headline)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack {
                Spacer()
                Button(action: onShare) {
                    let glyph = Image(systemName: "square.and.arrow.up")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                    if #available(iOS 26.0, *) {
                        glyph
                            .modifier(
                                ControlSurface(
                                    shape: Circle(),
                                    legacy: .ultraThinMaterial,
                                    interactive: true,
                                    glassStyle: .clear,
                                    clearBackdropOpacity: 0.30
                                )
                            )
                            .contentShape(Circle())
                    } else {
                        glyph.background(Circle().fill(.white.opacity(0.18)))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr(.shareMyReplay))
                .accessibilityIdentifier("replay.stories.share")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, Self.chromeHeight)
        .padding(.bottom, 18)
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
    }

    // MARK: Cards

    @ViewBuilder
    func intro(_ headline: [ReplayHeadlineRun]) -> some View {
        ReplayHeadline(runs: headline)
        Spacer(minLength: 8)
        ReplayCollage(summary: summary)
        Spacer(minLength: 8)
        Text(tr(.replayPrivateCounting))
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.5))
    }

    @ViewBuilder
    private func minutes(_ headline: [ReplayHeadlineRun]) -> some View {
        ReplayHeadline(runs: headline)
        Spacer(minLength: 8)
        ReplayCollage(summary: summary)
        Spacer(minLength: 8)
        Text(ReplayText.minutesDetail(summary))
            .font(.body)
            .foregroundStyle(.white.opacity(0.62))
    }

    /// A number one with its runners-up: the hero is the answer, the list is the evidence.
    @ViewBuilder
    private func leaderboard(_ headline: [ReplayHeadlineRun], rows: [ReplayRow], circular: Bool) -> some View {
        if let lead = rows.first {
            ReplayHeadline(runs: headline)
            HStack(spacing: 16) {
                cover(lead, size: 116, circular: circular, pixels: ArtworkSize.header, elevated: true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(lead.title)
                        .font(.system(size: leadTitleSize, weight: .heavy))
                        .lineLimit(3)
                        .minimumScaleFactor(0.8)
                    if let subtitle = lead.subtitle {
                        Text(subtitle)
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                    Text("\(ReplayText.listening(lead.milliseconds)) · \(ReplayText.plays(lead.plays))")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.top, 4)
                }
            }
            .padding(.top, 18)
            Spacer(minLength: 8)
            ForEach(rows.dropFirst(), id: \.key) { row in
                HStack(spacing: 0) {
                    ReplayRankBadge(rank: row.rank)
                    cover(row, size: 36, circular: circular, pixels: ArtworkSize.row, elevated: false)
                    Text(row.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .padding(.leading, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(ReplayText.listening(row.milliseconds))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private func genres(_ headline: [ReplayHeadlineRun]) -> some View {
        let rows = replayGenreRows(for: summary)
        if let lead = rows.first {
            ReplayHeadline(runs: headline)
            Spacer(minLength: 8)
            Text(lead.title)
                .font(.system(size: genreHeroSize, weight: .heavy))
                .lineLimit(2)
                .minimumScaleFactor(0.5)
            Text(ReplayText.listening(lead.milliseconds))
                .font(.headline.weight(.regular))
                .foregroundStyle(.white.opacity(0.6))
                .padding(.bottom, 22)
            ForEach(rows.dropFirst(), id: \.key) { row in
                HStack(spacing: 0) {
                    ReplayRankBadge(rank: row.rank)
                    Text(row.title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(ReplayText.listening(row.milliseconds))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.vertical, 5)
                .accessibilityElement(children: .combine)
            }
            Spacer().frame(height: 8)
        }
    }

    @ViewBuilder
    private func habits(_ headline: [ReplayHeadlineRun]) -> some View {
        ReplayHeadline(runs: headline)
        Spacer(minLength: 8)
        ForEach(ReplayText.habitStats(summary), id: \.label) { stat in
            VStack(alignment: .leading, spacing: 0) {
                Text(stat.value).font(.largeTitle.weight(.heavy))
                Text(stat.label).font(.subheadline).foregroundStyle(.white.opacity(0.58))
            }
            .padding(.bottom, 22)
            .accessibilityElement(children: .combine)
        }
        Spacer().frame(height: 8)
    }

    @ViewBuilder
    private func recap(_ headline: [ReplayHeadlineRun]) -> some View {
        ReplayHeadline(runs: headline)
        Spacer().frame(height: 20)
        ForEach(Array(ReplayText.recapLines(summary).enumerated()), id: \.offset) { _, line in
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(line.label)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: 96, alignment: .leading)
                Text(line.value)
                    .font(.headline.weight(.bold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 9)
            .accessibilityElement(children: .combine)
        }
        Spacer(minLength: 8)
        Text(tr(.tapShareForPicture))
            .font(.body)
            .foregroundStyle(.white.opacity(0.55))
    }

    @ViewBuilder
    private func cover(_ row: ReplayRow, size: CGFloat, circular: Bool, pixels: Int, elevated: Bool) -> some View {
        if circular {
            ReplayCover(
                url: row.artworkUrl, fallbackText: row.title, size: size, shape: Circle(), pixels: pixels,
                elevated: elevated)
        } else {
            ReplayCover(
                url: row.artworkUrl, fallbackText: row.title, size: size,
                // One shape for the lead and its runners-up, as Android's Leaderboard.
                shape: RoundedRectangle(cornerRadius: 10, style: .continuous), pixels: pixels, elevated: elevated)
        }
    }
}

/// The sentence at the top of every card: two weights in one line, so the number is the loud
/// part of an ordinary sentence.
struct ReplayHeadline: View {
    let runs: [ReplayHeadlineRun]

    var body: some View {
        runs.reduce(Text(verbatim: "")) { text, run in
            text
                + Text(verbatim: run.text)
                .font(.title.weight(run.bold ? .heavy : .semibold))
                .foregroundColor(run.bold ? .white : .white.opacity(0.62))
        }
        .lineSpacing(3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The scatter of covers and faces the opening cards are built around: hand-placed as fractions
/// of the box, so the pile keeps its shape at any size; releases square, artists round.
struct ReplayCollage: View {
    let summary: ReplaySummary

    nonisolated static func pieces(_ summary: ReplaySummary) -> (covers: [String], faces: [String]) {
        var covers: [String] = []
        for url in summary.songs.compactMap(\.song.thumbnailUrl) where !covers.contains(url) {
            covers.append(url)
            if covers.count == 3 { break }
        }
        var faces: [String] = []
        for url in summary.artists.compactMap(\.artworkUrl) where !covers.contains(url) && !faces.contains(url) {
            faces.append(url)
            if faces.count == 3 { break }
        }
        return (covers, faces)
    }

    static let squares: [(x: CGFloat, y: CGFloat, size: CGFloat, angle: Double)] = [
        (0.26, 0.34, 168, -3), (0.05, 0.10, 88, -9), (0.62, 0.04, 72, 7)
    ]
    private static let circles: [(x: CGFloat, y: CGFloat, size: CGFloat)] = [
        (0.02, 0.62, 62), (0.70, 0.34, 76), (0.44, 0.78, 66)
    ]

    var body: some View {
        let (covers, faces) = Self.pieces(summary)
        if !covers.isEmpty || !faces.isEmpty {
            GeometryReader { proxy in
                let viewWidth = proxy.size.width
                let viewHeight = proxy.size.height
                // Scaled down with a short frame so every piece stays inside the box.
                let scale = min(1, viewHeight / 300)
                ZStack(alignment: .topLeading) {
                    ForEach(Array(covers.enumerated()), id: \.offset) { index, url in
                        let spot = Self.squares[index]
                        ReplayCover(
                            url: url, fallbackText: "", size: spot.size * scale,
                            shape: RoundedRectangle(cornerRadius: 4, style: .continuous), pixels: ArtworkSize.card,
                            elevated: true
                        )
                        .rotationEffect(.degrees(spot.angle))
                        .offset(x: viewWidth * spot.x, y: viewHeight * spot.y)
                    }
                    ForEach(Array(faces.enumerated()), id: \.offset) { index, url in
                        let spot = Self.circles[index]
                        ReplayCover(
                            url: url, fallbackText: "", size: spot.size * scale, shape: Circle(),
                            pixels: ArtworkSize.card, elevated: true
                        )
                        .offset(x: viewWidth * spot.x, y: viewHeight * spot.y)
                    }
                }
                .frame(width: viewWidth, height: viewHeight, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 300)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
        }
    }
}
