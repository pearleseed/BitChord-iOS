import BitChordCore
import Replay
import SwiftUI
import Theming
import UIKit

// Ports ui/replay/ReplayPoster.kt: the Replay as one 1080 × 1920 picture, drawn rather than
// screenshotted. A story card is one fact and a screenshot would carry the status bar and the
// progress segments; the poster is the whole year (or, from a card's share button, that card),
// laid out at fixed positions on a canvas — so it is drawn with Core Graphics at Android's own
// coordinates, text placed by its baseline as Android's `drawText` places it.

enum ReplayPoster {
    static let width: CGFloat = CGFloat(replayPosterWidth)
    static let height: CGFloat = CGFloat(replayPosterHeight)
    static let margin: CGFloat = 72
    static let contentWidth = width - margin * 2
    static let headlineSize: CGFloat = 88
    static let headlineLeading: CGFloat = 108
    static let cardRows = 5
    static let columnGap: CGFloat = 36
    static let rowHeight: CGFloat = 116
    static let art: CGFloat = 84
    static let accent = UIColor(red: 0xFA / 255, green: 0x2D / 255, blue: 0x48 / 255, alpha: 1)
    static let posterRows = replayPosterSongRows
    static let posterAlbums = replayPosterAlbumCount
    static let posterGenres = replayPosterGenreCount

}

extension ReplayPoster {

    /// Everything the poster shows, gathered once so the drawing is a pure function of it.
    struct Content {
        var summary: ReplaySummary
        var periodLabel: String
        var holder: String
        var memberSince: String?
        /// The story card, or nil for the whole Replay.
        var page: ReplayStoryPage?
        /// Covers by artwork URL (as they appear on the rows).
        var covers: [String: UIImage]
    }

    /// Loads the dozen covers the poster needs (together, so a cold cache is one round trip rather
    /// than twelve), then draws it.
    static func render(
        summary: ReplaySummary, periodLabel: String, holder: String, memberSince: String?,
        page: ReplayStoryPage?, loader: @escaping @Sendable (String) async -> UIImage? = ReplayPoster.loadCover
    ) async -> UIImage {
        let urls = artworkURLs(summary: summary, page: page)
        var covers: [String: UIImage] = [:]
        await withTaskGroup(of: (String, UIImage?).self) { group in
            for url in urls { group.addTask { (url, await loader(url)) } }
            for await (url, image) in group { if let image { covers[url] = image } }
        }
        let content = Content(
            summary: summary, periodLabel: periodLabel, holder: holder,
            memberSince: memberSince, page: page, covers: covers)
        return await Task.detached(priority: .userInitiated) { draw(content) }.value
    }

    static func artworkURLs(summary: ReplaySummary, page: ReplayStoryPage?) -> [String] {
        // The Top Albums card draws five rows; the whole poster only three.
        let albumRows = page == .albums ? cardRows : posterAlbums
        let rows =
            replaySongRows(for: summary, limit: posterRows) + replayArtistRows(for: summary, limit: posterRows)
            + replayAlbumRows(for: summary, limit: albumRows)
        var urls: [String] = []
        for url in rows.compactMap(\.artworkUrl) where !urls.contains(url) { urls.append(url) }
        let (covers, faces) = ReplayCollage.pieces(summary)
        for url in covers + faces where !urls.contains(url) { urls.append(url) }
        if let page, let lit = replayStoryArtwork(for: summary, page: page), !urls.contains(lit) { urls.append(lit) }
        return urls
    }

    @Sendable static func loadCover(_ raw: String) async -> UIImage? {
        guard let url = Artwork.resized(raw, to: ArtworkSize.card).flatMap(URL.init(string:)) else { return nil }
        return await ArtworkImageCache.shared.image(for: url)
    }

    // MARK: Drawing

    static func draw(_ content: Content) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.image { context in
            let graphics = context.cgContext
            let summary = content.summary
            let songs = replaySongRows(for: summary, limit: posterRows)
            let artists = replayArtistRows(for: summary, limit: posterRows)
            let albums = replayAlbumRows(for: summary, limit: posterAlbums)
            // The same cover and turn of the wheel the card on screen was drawn with.
            let lit = content.page.flatMap { replayStoryArtwork(for: summary, page: $0) } ?? songs.first?.artworkUrl
            drawBackdrop(graphics, lead: lit.flatMap { content.covers[$0] }, hue: content.page.map(replayStoryHue) ?? 0)
            var originY = drawHeader(content)
            if let page = content.page {
                originY = drawRuns(
                    ReplayText.headline(page, summary: summary, periodLabel: content.periodLabel), x: margin,
                    top: originY,
                    maxWidth: contentWidth)
                drawCard(page, content: content, top: originY + 56)
            } else {
                originY = drawTotals(summary, top: originY)
                originY = drawColumns(songs: songs, artists: artists, covers: content.covers, top: originY)
                originY = drawAlbums(albums, covers: content.covers, top: originY)
                drawGenres(summary, top: originY)
            }
            drawFooter()
        }
    }

    // MARK: Background

    /// The mesh, by hand: four wide radial gradients off the sleeve's own colours over a dark base,
    /// flattened under a vertical ink weighted to the foot.
    ///
    /// `height` is the canvas it is being drawn on: the poster passes the full frame, a card that
    /// grows with its own contents passes whatever it turned out to be. The anchors are fractions of
    /// it, so a short card gets the same composition squeezed into its rows rather than the bottom
    /// half of a poster left blank.
    static func drawBackdrop(
        _ graphics: CGContext, lead: UIImage?, hue: Double, height: CGFloat = ReplayPoster.height
    ) {
        let palette = (lead?.cgImage.flatMap(MeshPalette.init(image:)) ?? .fallback).rotated(degrees: Float(hue))
        let colors = MeshGradientColors(palette: palette)
        graphics.setFillColor(colors.base.cgColor)
        graphics.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let anchors: [CGPoint] = [
            CGPoint(x: 0.20, y: 0.16), CGPoint(x: 0.84, y: 0.22), CGPoint(x: 0.76, y: 0.66), CGPoint(x: 0.18, y: 0.78)
        ]
        let space = CGColorSpaceCreateDeviceRGB()
        for (index, color) in colors.blobs.prefix(4).enumerated() {
            let center = CGPoint(x: width * anchors[index].x, y: height * anchors[index].y)
            let radius = width * 0.95
            let stops = [color.withAlpha(210.0 / 255).cgColor, color.withAlpha(0).cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: space, colors: stops, locations: [0, 1]) {
                graphics.drawRadialGradient(
                    gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
            }
        }
        let ink =
            [
                UIColor(white: 0, alpha: 0x8C / 255).cgColor, UIColor(white: 0, alpha: 0x59 / 255).cgColor,
                UIColor(white: 0, alpha: 0xCC / 255).cgColor
            ] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: ink, locations: [0, 0.42, 1]) {
            graphics.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        }
    }

    // MARK: Bands

    private static func drawHeader(_ content: Content) -> CGFloat {
        text(
            ReplayText.title(periodLabel: content.periodLabel), x: margin, baseline: 132, font: heading(46),
            color: .white)
        let brand = "BitChord"
        let brandFont = heading(46)
        text(brand, x: width - margin, baseline: 132, font: brandFont, color: white(0xE6), alignRight: true)
        // The mark to the left of the word, as the story header and the card carry it.
        let wordWidth = measure(brand, font: brandFont)
        drawLogo(right: width - margin - wordWidth - 20, baseline: 132)
        let credit = [
            content.holder.isEmpty ? tr(.defaultReplayHolder) : content.holder,
            content.memberSince.map({ tr(.memberSinceValue($0)) })
        ].compactMap { $0 }.joined(separator: " · ")
        text(
            credit.uppercased(with: ReplayText.locale), x: margin, baseline: 182, font: label(24), color: white(0x8C),
            tracking: 0.10)
        return 300
    }

    private static func drawTotals(_ summary: ReplaySummary, top: CGFloat) -> CGFloat {
        text(ReplayText.minutes(summary.totalMs), x: margin, baseline: top + 120, font: heading(148), color: .white)
        text(
            tr(.minutesListened).uppercased(with: ReplayText.locale), x: margin, baseline: top + 176, font: label(30),
            color: white(0xB3), tracking: 0.14)
        let totals =
            """
            \(ReplayText.plays(summary.totalPlays)) · \(ReplayText.songs(summary.distinctSongs)) ·\
             \(ReplayText.artists(summary.distinctArtists))
            """
        text(totals, x: margin, baseline: top + 232, font: body(30), color: white(0x99))
        return top + 320
    }

    /// Songs on the left, artists on the right as circles.
    private static func drawColumns(
        songs: [ReplayRow], artists: [ReplayRow], covers: [String: UIImage], top: CGFloat
    ) -> CGFloat {
        let columnWidth = (width - margin * 2 - columnGap) / 2
        let right = margin + columnWidth + columnGap
        text(
            tr(.topSongs).uppercased(with: ReplayText.locale), x: margin, baseline: top, font: label(28),
            color: white(0xB3), tracking: 0.16)
        text(
            tr(.topArtists).uppercased(with: ReplayText.locale), x: right, baseline: top, font: label(28),
            color: white(0xB3), tracking: 0.16)
        var originY = top + 54
        for index in 0..<max(songs.count, artists.count) {
            if index < songs.count {
                drawRow(songs[index], covers: covers, x: margin, y: originY, width: columnWidth, circular: false)
            }
            if index < artists.count {
                drawRow(artists[index], covers: covers, x: right, y: originY, width: columnWidth, circular: true)
            }
            originY += rowHeight
        }
        return originY + 40
    }

    private static func drawRow(
        _ row: ReplayRow, covers: [String: UIImage], x originX: CGFloat, y originY: CGFloat, width: CGFloat,
        circular: Bool
    ) {
        text(
            "\(row.rank)", x: originX, baseline: originY + art * 0.68, font: heading(34),
            color: row.rank == 1 ? accent : white(0x73))
        let artX = originX + 44
        drawArtwork(
            row.artworkUrl.flatMap { covers[$0] }, fallback: row.title, x: artX, y: originY, size: art,
            circular: circular)
        let textX = artX + art + 20
        let textWidth = width - (textX - originX)
        let titleFont = body(30, bold: true)
        text(
            ellipsised(row.title, font: titleFont, width: textWidth), x: textX, baseline: originY + 36, font: titleFont,
            color: .white)
        let subFont = body(25)
        let detail = [row.subtitle, ReplayText.listening(row.milliseconds)].compactMap { $0 }.joined(separator: " · ")
        text(
            ellipsised(detail, font: subFont, width: textWidth), x: textX, baseline: originY + 72, font: subFont,
            color: white(0x99))
    }

    private static func drawAlbums(_ albums: [ReplayRow], covers: [String: UIImage], top: CGFloat) -> CGFloat {
        guard !albums.isEmpty else { return top }
        text(
            tr(.topAlbums).uppercased(with: ReplayText.locale), x: margin, baseline: top, font: label(28),
            color: white(0xB3), tracking: 0.16)
        let size: CGFloat = 200
        let count = CGFloat(posterAlbums)
        let gap = (width - margin * 2 - size * count) / (count - 1)
        let originY = top + 40
        for (index, album) in albums.prefix(posterAlbums).enumerated() {
            let originX = margin + CGFloat(index) * (size + gap)
            drawArtwork(
                album.artworkUrl.flatMap { covers[$0] }, fallback: album.title, x: originX, y: originY, size: size,
                circular: false)
            let nameFont = body(25, bold: true)
            text(
                ellipsised(album.title, font: nameFont, width: size), x: originX, baseline: originY + size + 38,
                font: nameFont,
                color: .white)
            let subFont = body(22)
            text(
                ellipsised(album.subtitle ?? ReplayText.listening(album.milliseconds), font: subFont, width: size),
                x: originX,
                baseline: originY + size + 70, font: subFont, color: white(0x8C))
        }
        return originY + size + 130
    }
}
