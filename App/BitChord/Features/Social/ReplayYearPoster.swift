import BitChordCore
import Replay
import SwiftUI
import UIKit

// Renders any annual Replay story slide (or the annual summary card) as a crisp 1080 × 1920 (9:16)
// UIImage for saving to Photos or handing off to the system share sheet.

enum ReplayYearPoster {
    static let width = ReplayPoster.width
    static let height = ReplayPoster.height
    static let margin: CGFloat = 72
    static let contentWidth = width - margin * 2

    /// Renders `slide` (or `.summary` when nil) at 1080 × 1920 (9:16).
    static func render(
        year: ReplayYear,
        slide: YearSlide? = nil,
        loader: @escaping @Sendable (String) async -> UIImage? = ReplayPoster.loadCover
    ) async -> UIImage {
        let targetSlide = slide ?? .summary
        let artURL = artworkURL(for: year, slide: targetSlide)
        let cover: UIImage? = if let artURL { await loader(artURL) } else { nil }
        return await Task.detached(priority: .userInitiated) {
            draw(year: year, slide: targetSlide, cover: cover)
        }.value
    }

    private static func artworkURL(for year: ReplayYear, slide: YearSlide) -> String? {
        switch slide {
        case .artistReveal: return year.summary.artists.first?.artworkUrl ?? year.summary.songs.first?.song.thumbnailUrl
        case .songReveal, .summary: return year.summary.songs.first?.song.thumbnailUrl
        case .albums: return year.summary.albums.first?.artworkUrl ?? year.summary.songs.first?.song.thumbnailUrl
        default: return year.clips[slide]?.thumbnailUrl ?? year.summary.songs.first?.song.thumbnailUrl
        }
    }

    static func draw(year: ReplayYear, slide: YearSlide, cover: UIImage?) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { context in
            let cg = context.cgContext
            ReplayPoster.drawBackdrop(cg, lead: cover, hue: slide.hue)
            let accent = UIColor(
                hue: CGFloat(slide.hue.truncatingRemainder(dividingBy: 360)) / 360,
                saturation: 0.72, brightness: 0.96, alpha: 1)

            // Header badge
            let badge = "REPLAY'\(String(year.year).suffix(2))"
            drawText(
                badge,
                at: CGPoint(x: margin, y: 96),
                font: .systemFont(ofSize: 34, weight: .black),
                color: accent,
                maxWidth: contentWidth)

            var y: CGFloat = 190
            let heading = slideHeading(year: year, slide: slide)
            y = drawText(
                heading,
                at: CGPoint(x: margin, y: y),
                font: .systemFont(ofSize: 78, weight: .heavy),
                color: .white,
                maxWidth: contentWidth)
            y += 36

            if let cover, slide == .songReveal || slide == .artistReveal || slide == .opener || slide == .summary {
                let side: CGFloat = slide == .summary ? 260 : 420
                let rect = CGRect(x: margin, y: y, width: side, height: side)
                cg.saveGState()
                let clipPath =
                    slide == .artistReveal
                    ? UIBezierPath(ovalIn: rect)
                    : UIBezierPath(roundedRect: rect, cornerRadius: 32)
                clipPath.addClip()
                cover.draw(in: rect)
                cg.restoreGState()
                y += side + 44
            }

            let lines = slideBodyLines(year: year, slide: slide)
            if slide == .months, lines.count > 6 {
                let gap: CGFloat = 36
                let columnWidth = (contentWidth - gap) / 2
                let rowFont = UIFont.systemFont(ofSize: 34, weight: .semibold)
                let rowColor = UIColor.white.withAlphaComponent(0.92)
                for rowStart in stride(from: 0, to: lines.count, by: 2) {
                    let leftBottom = drawText(
                        lines[rowStart],
                        at: CGPoint(x: margin, y: y),
                        font: rowFont,
                        color: rowStart == 0 ? accent : rowColor,
                        maxWidth: columnWidth,
                        maxHeight: 110)
                    let rightBottom: CGFloat
                    if rowStart + 1 < lines.count {
                        rightBottom = drawText(
                            lines[rowStart + 1],
                            at: CGPoint(x: margin + columnWidth + gap, y: y),
                            font: rowFont,
                            color: rowColor,
                            maxWidth: columnWidth,
                            maxHeight: 110)
                    } else {
                        rightBottom = leftBottom
                    }
                    y = max(leftBottom, rightBottom) + 22
                    if y > height - 180 { break }
                }
            } else {
                for (idx, line) in lines.enumerated() {
                    let isHero = idx == 0
                    y = drawText(
                        line,
                        at: CGPoint(x: margin, y: y),
                        font: .systemFont(ofSize: isHero ? 56 : 42, weight: isHero ? .bold : .semibold),
                        color: isHero ? accent : UIColor.white.withAlphaComponent(0.92),
                        maxWidth: contentWidth)
                    y += isHero ? 26 : 18
                    if y > height - 180 { break }
                }
            }

            // Footer wordmark
            drawText(
                "BitChord",
                at: CGPoint(x: margin, y: height - 118),
                font: .systemFont(ofSize: 32, weight: .bold),
                color: UIColor.white.withAlphaComponent(0.55),
                maxWidth: contentWidth)
        }
    }

    @discardableResult
    private static func drawText(
        _ text: String,
        at origin: CGPoint,
        font: UIFont,
        color: UIColor,
        maxWidth: CGFloat,
        maxHeight: CGFloat = 600
    ) -> CGFloat {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: text, attributes: attrs)
        let bounds = attributed.boundingRect(
            with: CGSize(width: maxWidth, height: maxHeight),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil)
        let drawnHeight = min(ceil(bounds.height), maxHeight)
        attributed.draw(in: CGRect(x: origin.x, y: origin.y, width: maxWidth, height: drawnHeight))
        return origin.y + drawnHeight
    }

    private static func slideHeading(year: ReplayYear, slide: YearSlide) -> String {
        switch slide {
        case .opener:
            return "\(L10n.replayYearOpenerStart) \(year.year) \(L10n.replayYearOpenerEnd)"
        case .minutes:
            return L10n.replayYearMinutesStart
        case .busiestDay:
            return L10n.replayYearBusiestStart
        case .clock:
            return L10n.replayYearClockStart
        case .genres:
            return L10n.replayYearGenresStart
        case .artistReveal:
            return L10n.replayYearArtistStart
        case .topArtists:
            return L10n.replayYearTopArtists
        case .songReveal:
            return L10n.replayYearSongStart
        case .topSongs:
            return L10n.replayYearTopSongs
        case .albums:
            return L10n.replayYearAlbums
        case .months:
            return L10n.replayYearMonths
        case .discovery:
            return L10n.replayYearDiscoveryStart
        case .summary:
            return L10n.replayYearSummaryTitle(String(year.year))
        }
    }

    static func slideBodyLines(year: ReplayYear, slide: YearSlide) -> [String] {
        let summary = year.summary
        switch slide {
        case .opener:
            return [L10n.replayYearOpenerDetail]
        case .minutes:
            let mins = ReplayYearText.minutesNumber(summary.totalMs)
            let word = L10n.replayYearMinutesWord(Int(max(0, summary.minutes)))
            let line = ReplayYearText.daysOrHoursLine(summary.totalMs)
            return ["\(mins) \(word)", "\(line.prefix) \(line.value) \(line.suffix)"]
        case .busiestDay:
            var out: [String] = []
            if let day = summary.busiestDay { out.append(ReplayText.day(day)) }
            out.append(L10n.replayYearBusiestMinutes(ReplayYearText.minutesNumber(summary.busiestDayMs)))
            if let song = year.busiestDaySong { out.append(L10n.replayYearBusiestSong(song.title)) }
            return out
        case .clock:
            let peak = summary.peakHour.map(ReplayText.hour) ?? ""
            let personality = year.personality ?? .allDay
            return [peak, ReplayYearText.personalityTitle(personality), ReplayYearText.personalityDetail(personality)]
        case .genres:
            return summary.genres.prefix(5).enumerated().map { "#\($0.offset + 1) \($0.element.title)" }
        case .artistReveal:
            guard let top = summary.artists.first else { return [] }
            return [top.title, L10n.replayYearMinutesTogether(ReplayYearText.minutesNumber(top.milliseconds))]
        case .topArtists:
            return summary.artists.prefix(5).enumerated().map { "\($0.offset + 1). \($0.element.title)" }
        case .songReveal:
            guard let top = summary.songs.first else { return [] }
            return [
                top.song.title,
                top.song.artist,
                L10n.replayYearPlayedTimes(top.plays, formatted: replayGrouped(Int64(top.plays)))
            ]
        case .topSongs:
            return summary.songs.dropFirst().prefix(4).enumerated().map {
                "\($0.offset + 2). \($0.element.song.title) — \($0.element.song.artist)"
            }
        case .albums:
            return summary.albums.prefix(4).enumerated().map { "\($0.offset + 1). \($0.element.title)" }
        case .months:
            return year.monthTops.prefix(12).map {
                "\(ReplayYearText.shortMonth($0.month)): \($0.song.song.title)"
            }
        case .discovery:
            var lines = [
                "\(replayGrouped(Int64(summary.distinctSongs))) \(L10n.replayYearSongsWord(summary.distinctSongs))",
                "\(replayGrouped(Int64(summary.distinctArtists))) \(L10n.replayYearArtistsWord(summary.distinctArtists))"
            ]
            if summary.distinctAlbums > 0 {
                lines.append(
                    "\(replayGrouped(Int64(summary.distinctAlbums))) \(L10n.replayYearAlbumsWord(summary.distinctAlbums))"
                )
            }
            return lines
        case .summary:
            var lines: [String] = []
            lines.append(
                "\(L10n.replayYearSummaryMinutes): \(ReplayYearText.minutesNumber(summary.totalMs))")
            if !summary.artists.isEmpty {
                lines.append(
                    "\(L10n.replayYearSummaryArtists): "
                        + summary.artists.prefix(3).map(\.title).joined(separator: ", "))
            }
            if !summary.songs.isEmpty {
                lines.append(
                    "\(L10n.replayYearSummarySongs): "
                        + summary.songs.prefix(3).map(\.song.title).joined(separator: ", "))
            }
            return lines
        }
    }
}

/// Modal share sheet for an annual Replay card or summary poster.
/// Reuses `ReplayShareModel` and `ReplayPhotos.live` (injectable for Photos granted/denied tests).
struct ReplayYearShareSheet: View {
    let slide: YearSlide?
    @State private var model: ReplayShareModel

    init(
        year: ReplayYear,
        slide: YearSlide? = nil,
        saver: @escaping ReplayPhotoSaver = ReplayPhotos.live,
        loader: @escaping @Sendable (String) async -> UIImage? = ReplayPoster.loadCover
    ) {
        self.slide = slide
        _model = State(
            initialValue: ReplayShareModel(
                draw: { await ReplayYearPoster.render(year: year, slide: slide, loader: loader) },
                saver: saver))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.shareMyReplay)
                .font(.title.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 4)
            Text(
                slide == nil || slide == .summary ? L10n.replayShareSummaryDescription : L10n.replayShareCardDescription
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)

            preview
                .padding(.top, 16)

            HStack(spacing: 12) {
                ShareActionButton(
                    title: model.saved ? L10n.saved : L10n.save,
                    symbol: model.saved ? "checkmark" : "square.and.arrow.down",
                    accent: false,
                    enabled: model.canSave
                ) {
                    Task { await model.save() }
                }
                .accessibilityIdentifier("replayYearShare.save")
                if let poster = model.poster {
                    ShareLink(
                        item: Image(uiImage: poster),
                        preview: SharePreview(L10n.shareYourReplay, image: Image(uiImage: poster))
                    ) {
                        ShareActionLabel(title: L10n.share, symbol: "square.and.arrow.up", accent: true, enabled: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("replayYearShare.share")
                } else {
                    ShareActionButton(title: L10n.share, symbol: "square.and.arrow.up", accent: true, enabled: false) {}
                }
            }
            .padding(.top, 22)
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 20)
        .task { await model.render() }
        .fittedSheet()
    }

    private var preview: some View {
        Color.clear
            .aspectRatio(9 / 16, contentMode: .fit)
            .containerRelativeFrame(.horizontal) { length, _ in length * 0.42 }
            .overlay {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemFill))
                    if let poster = model.poster {
                        Image(uiImage: poster)
                            .resizable()
                            .scaledToFit()
                            .accessibilityLabel(L10n.yourReplay)
                            .accessibilityIdentifier("replayYearShare.poster")
                    } else if model.failed {
                        Text(L10n.couldntDrawPicture)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding()
                    } else {
                        ProgressView()
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .frame(maxWidth: .infinity)
    }
}
