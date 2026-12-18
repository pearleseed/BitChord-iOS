import BitChordCore
import Replay
import SwiftUI
import Theming
import UIKit

extension ReplayPoster {

    static func drawGenres(_ summary: ReplaySummary, top: CGFloat) {
        let genres = replayGenreRows(for: summary, limit: posterGenres)
        guard !genres.isEmpty else { return }
        text(
            tr(.topGenres).uppercased(with: ReplayText.locale), x: margin, baseline: top, font: label(28),
            color: white(0xB3), tracking: 0.16)
        let font = body(32, bold: true)
        var originX = margin
        let originY = top + 44
        for genre in genres {
            let chipWidth = measure(genre.title, font: font) + 44
            if originX + chipWidth > width - margin { return }
            UIColor(white: 1, alpha: 0x26 / 255).setFill()
            UIBezierPath(roundedRect: CGRect(x: originX, y: originY, width: chipWidth, height: 62), cornerRadius: 31)
                .fill()
            text(genre.title, x: originX + 22, baseline: originY + 42, font: font, color: .white)
            originX += chipWidth + 14
        }
    }

    static func drawFooter() {
        text(
            tr(.countedOnDeviceWithBitchord), x: margin, baseline: height - 64, font: label(24), color: white(0x73),
            tracking: 0.08)
    }

    // MARK: One story card

    /// The card's content under its headline — the same sentence, hero and runners-up as on screen.
    static func drawCard(_ page: ReplayStoryPage, content: Content, top: CGFloat) {
        let summary = content.summary
        switch page {
        case .intro, .minutes: drawCollage(summary, covers: content.covers, top: top)
        case .songs:
            drawLeaderboard(
                replaySongRows(for: summary, limit: cardRows), covers: content.covers, top: top, circular: false)
        case .artists:
            drawLeaderboard(
                replayArtistRows(for: summary, limit: cardRows), covers: content.covers, top: top, circular: true)
        case .albums:
            drawLeaderboard(
                replayAlbumRows(for: summary, limit: cardRows), covers: content.covers, top: top, circular: false)
        case .genres: drawBigList(replayGenreRows(for: summary, limit: cardRows), top: top)
        case .habits: drawHabits(summary, top: top)
        case .summary: drawRecap(summary, top: top)
        }
    }

    private static func drawLeaderboard(_ rows: [ReplayRow], covers: [String: UIImage], top: CGFloat, circular: Bool) {
        guard let lead = rows.first else { return }
        let hero: CGFloat = 348
        drawArtwork(
            lead.artworkUrl.flatMap { covers[$0] }, fallback: lead.title, x: margin, y: top, size: hero,
            circular: circular)
        let textX = margin + hero + 48
        let textWidth = width - margin - textX
        let titleFont = heading(78)
        text(
            ellipsised(lead.title, font: titleFont, width: textWidth), x: textX, baseline: top + 86, font: titleFont,
            color: .white)
        var originY = top + 86
        if let subtitle = lead.subtitle {
            let subFont = body(50)
            originY += 62
            text(
                ellipsised(subtitle, font: subFont, width: textWidth), x: textX, baseline: originY, font: subFont,
                color: white(0xB3))
        }
        text(
            "\(ReplayText.listening(lead.milliseconds)) · \(ReplayText.plays(lead.plays))", x: textX,
            baseline: originY + 62,
            font: body(44), color: white(0x8C))

        var rowY = top + hero + 90
        for row in rows.dropFirst() {
            text("\(row.rank)", x: margin, baseline: rowY + 72, font: heading(44), color: white(0x73))
            let artX = margin + 62
            drawArtwork(
                row.artworkUrl.flatMap { covers[$0] }, fallback: row.title, x: artX, y: rowY, size: 108,
                circular: circular)
            let nameFont = body(48, bold: true)
            let nameX = artX + 108 + 28
            let statFont = body(38)
            let stat = ReplayText.listening(row.milliseconds)
            let statWidth = measure(stat, font: statFont)
            text(
                ellipsised(row.title, font: nameFont, width: width - margin - nameX - statWidth - 32), x: nameX,
                baseline: rowY + 72, font: nameFont, color: .white)
            text(stat, x: width - margin, baseline: rowY + 72, font: statFont, color: white(0x80), alignRight: true)
            rowY += 148
        }
    }

    /// The genre card: one word, big, then the rest as a ranked list.
    private static func drawBigList(_ rows: [ReplayRow], top: CGFloat) {
        guard let lead = rows.first else { return }
        let word = heading(150)
        text(
            ellipsised(lead.title, font: word, width: contentWidth), x: margin, baseline: top + 120, font: word,
            color: .white)
        text(
            ReplayText.listening(lead.milliseconds), x: margin, baseline: top + 186, font: body(46), color: white(0x99))
        var originY = top + 300
        for row in rows.dropFirst() {
            text("\(row.rank)", x: margin, baseline: originY, font: heading(48), color: white(0x73))
            text(row.title, x: margin + 80, baseline: originY, font: body(52, bold: true), color: .white)
            text(
                ReplayText.listening(row.milliseconds), x: width - margin, baseline: originY, font: body(38),
                color: white(0x80),
                alignRight: true)
            originY += 106
        }
    }

    private static func drawHabits(_ summary: ReplaySummary, top: CGFloat) {
        var originY = top + 40
        for stat in ReplayText.habitStats(summary) {
            text(stat.value, x: margin, baseline: originY, font: heading(84), color: .white)
            text(stat.label, x: margin, baseline: originY + 56, font: body(42), color: white(0x99))
            originY += 176
        }
    }

    private static func drawRecap(_ summary: ReplaySummary, top: CGFloat) {
        var originY = top + 40
        for line in ReplayText.recapLines(summary) {
            text(line.label, x: margin, baseline: originY, font: body(42), color: white(0x80))
            let valueFont = body(52, bold: true)
            text(
                ellipsised(line.value, font: valueFont, width: contentWidth - 320), x: margin + 320, baseline: originY,
                font: valueFont, color: .white)
            originY += 96
        }
    }

    /// The scatter of covers the opening cards are built around.
    private static func drawCollage(_ summary: ReplaySummary, covers: [String: UIImage], top: CGFloat) {
        let (squares, faces) = ReplayCollage.pieces(summary)
        let squareAt: [(CGFloat, CGFloat, CGFloat)] = [(0.22, 0.30, 500), (0.02, 0.06, 260), (0.66, 0.00, 215)]
        let faceAt: [(CGFloat, CGFloat, CGFloat)] = [(0.00, 0.62, 185), (0.72, 0.32, 225), (0.46, 0.76, 200)]
        let boxHeight: CGFloat = 900
        for (index, url) in squares.enumerated() {
            let (fractionX, fractionY, size) = squareAt[index]
            drawArtwork(
                covers[url], fallback: "", x: margin + contentWidth * fractionX, y: top + boxHeight * fractionY,
                size: size,
                circular: false)
        }
        for (index, url) in faces.enumerated() {
            let (fractionX, fractionY, size) = faceAt[index]
            drawArtwork(
                covers[url], fallback: "", x: margin + contentWidth * fractionX, y: top + boxHeight * fractionY,
                size: size,
                circular: true)
        }
    }

    /// A card's sentence, wrapped greedily word by word, each word keeping the weight of the run it
    /// came from (flattened first, so a run ending mid-word doesn't grow a space). Returns the
    /// bottom of the last line.
    static func drawRuns(_ runs: [ReplayHeadlineRun], x originX: CGFloat, top: CGFloat, maxWidth: CGFloat) -> CGFloat {
        let bold = heading(headlineSize)
        let plain = body(headlineSize, bold: true)
        var characters: [Character] = []
        var weights: [Bool] = []
        for run in runs {
            characters.append(contentsOf: run.text)
            weights.append(contentsOf: Array(repeating: run.bold, count: run.text.count))
        }
        var lineX = originX
        var originY = top + headlineSize
        var index = 0
        while index < characters.count {
            if characters[index].isWhitespace {
                index += 1
                continue
            }
            var end = index
            while end < characters.count, !characters[end].isWhitespace { end += 1 }
            let word = String(characters[index..<end])
            let isBold = weights[index]
            let font = isBold ? bold : plain
            let wordWidth = measure(word + " ", font: font)
            if lineX + wordWidth - originX > maxWidth, lineX > originX {
                lineX = originX
                originY += headlineLeading
            }
            text(word, x: lineX, baseline: originY, font: font, color: isBold ? .white : white(0x9E))
            lineX += wordWidth
            index = end
        }
        return originY + 24
    }

    // MARK: Pieces

    /// A cover cropped square and rounded, or the lettered stand-in where one never loaded.
    static func drawArtwork(
        _ image: UIImage?, fallback: String, x originX: CGFloat, y originY: CGFloat, size: CGFloat, circular: Bool
    ) {
        let bounds = CGRect(x: originX, y: originY, width: size, height: size)
        let radius = circular ? size / 2 : size * 0.10
        let path = UIBezierPath(roundedRect: bounds, cornerRadius: radius)
        if let image {
            let context = UIGraphicsGetCurrentContext()
            context?.saveGState()
            path.addClip()
            let scale = size / min(image.size.width, image.size.height)
            let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(
                in: CGRect(
                    x: originX - (drawn.width - size) / 2, y: originY - (drawn.height - size) / 2, width: drawn.width,
                    height: drawn.height))
            context?.restoreGState()
        } else {
            UIColor(Color(replayHue: replayInitialTileHue(for: fallback) / 360, saturation: 0.55, lightness: 0.45))
                .setFill()
            path.fill()
        }
    }

    static func drawLogo(right: CGFloat, baseline: CGFloat) {
        let logoWidth: CGFloat = 66
        let logoHeight: CGFloat = 44
        let configuration = UIImage.SymbolConfiguration(pointSize: logoHeight, weight: .semibold)
        guard
            let symbol = UIImage(systemName: ReplayLogo.symbol, withConfiguration: configuration)?
                .withTintColor(white(0xE6), renderingMode: .alwaysOriginal)
        else { return }
        let fitted = min(logoWidth / symbol.size.width, logoHeight / symbol.size.height)
        let size = CGSize(width: symbol.size.width * fitted, height: symbol.size.height * fitted)
        symbol.draw(
            in: CGRect(x: right - size.width, y: baseline - size.height, width: size.width, height: size.height))
    }
}

extension ReplayPoster {

    // MARK: Type

    static func heading(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .heavy) }
    static func body(_ size: CGFloat, bold: Bool = false) -> UIFont {
        .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    }
    static func label(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .semibold) }

    static func white(_ alpha: Int) -> UIColor { UIColor(white: 1, alpha: CGFloat(alpha) / 255) }

    private static func attributes(
        _ font: UIFont, _ color: UIColor, tracking: CGFloat
    ) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: color, .kern: tracking * font.pointSize]
    }

    static func measure(_ string: String, font: UIFont, tracking: CGFloat = 0) -> CGFloat {
        (string as NSString).size(withAttributes: attributes(font, .white, tracking: tracking)).width
    }

    /// Draws `string` with its baseline at `baseline` (Android's `Canvas.drawText`).
    static func text(
        _ string: String, x originX: CGFloat, baseline: CGFloat, font: UIFont, color: UIColor,
        tracking: CGFloat = 0, alignRight: Bool = false
    ) {
        let attrs = attributes(font, color, tracking: tracking)
        let drawX = alignRight ? originX - measure(string, font: font, tracking: tracking) : originX
        (string as NSString).draw(at: CGPoint(x: drawX, y: baseline - font.ascender), withAttributes: attrs)
    }

    /// Trims `string` to `width` with an ellipsis, the way a single-line row would.
    static func ellipsised(_ string: String, font: UIFont, width: CGFloat) -> String {
        if measure(string, font: font) <= width { return string }
        var end = string.count
        while end > 1, measure(String(string.prefix(end)) + "…", font: font) > width { end -= 1 }
        return String(string.prefix(end)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
