import Lyrics
import SwiftUI
import UIKit

extension LyricLineUIView {

    // MARK: Drawing

    private var origin: CGPoint { CGPoint(x: style.room, y: style.room) }

    /// The dim copy: every word, lifted where the singing has lifted it.
    func drawDim(in context: CGContext) {
        guard let layout = currentLayout else { return }
        drawText(layout, in: context, position: positionMs, revealed: nil)
    }

    /// The lit copy, clipped to what has been sung.
    func drawLit(in context: CGContext) {
        guard let layout = currentLayout, let frame = drawnFrame, frame.revealed > 0 else { return }
        let position = positionMs
        let revealed = min(frame.revealed, Float(layout.length))
        if style.feather, style.letterByLetter, revealed < Float(layout.length) {
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            drawText(layout, in: context, position: position, revealed: revealed)
            featherEdge(layout, in: context, revealed: revealed)
            context.endTransparencyLayer()
        } else {
            drawText(layout, in: context, position: position, revealed: revealed)
        }
    }

    /// Softens the sweep's cut into a wavefront: the row holding the boundary is erased over the
    /// last `wipeFeather` points before it.
    private func featherEdge(_ layout: LyricTextLayout, in context: CGContext, revealed: Float) {
        guard
            let index = layout.rows.firstIndex(where: {
                Float($0.characters.upperBound) > revealed && Float($0.characters.lowerBound) < revealed
            })
        else { return }
        let row = layout.rows[index]
        let edge = layout.sweepEdge(revealed: revealed, row: index) + origin.x
        let rtl = layout.rightToLeftText
        // Narrowed over the row's last stretch, so the sweep itself lights the row's last letter.
        // At full width it held that letter part dark until the row was done, then
        // lit it in one frame, as the line handed over or wrapped. Android draws the same pop.
        // A row cut for an ellipsis keeps its full soft edge: the sweep waits at the ellipsis
        // while the hidden words are sung (the strip over the scrubber). Throughout, not only
        // once the edge is there, or it would sharpen on the way in and pop soft again.
        let feather =
            row.truncatedFrom != nil
            ? wipeFeather : min(wipeFeather, abs((rtl ? row.left : row.right) + origin.x - edge))
        let start = rtl ? min(edge + feather, row.right + origin.x) : max(edge - feather, row.left + origin.x)
        // On past the edge by a device pixel, cleared by the gradient's end. Stopping
        // exactly at the edge, where the lit copy's clip stops too, left the pixel the edge cuts
        // only part erased, and it shone through the letter being sung as a thin line. Android's
        // erase isn't clipped at the edge at all.
        let pixel = 1 / max(abs(context.userSpaceToDeviceSpaceTransform.a), 1)
        let end = rtl ? edge - pixel : edge + pixel
        let band = CGRect(
            x: min(start, end),
            y: row.top + origin.y - wordRise * growHeadroom,
            width: abs(end - start),
            height: row.bottom - row.top + wordRise * growHeadroom
        )
        guard start != edge,
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [UIColor.white.cgColor, UIColor.white.withAlphaComponent(0).cgColor] as CFArray,
                locations: [0, 1]
            )
        else { return }
        context.saveGState()
        context.clip(to: band)
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(
            gradient, start: CGPoint(x: start, y: band.midY), end: CGPoint(x: edge, y: band.midY),
            options: .drawsAfterEndLocation)
        context.restoreGState()
    }

    /// The bloom behind held notes: each swelling letter's own light, masked to its brightness.
    /// Drawn as a shadow cast from a copy far off to the side, so only the halo lands here.
    func drawGlow(in context: CGContext) {
        guard let position = drawnFrame?.glowingAt, let layout = currentLayout else { return }
        // The layout draws into UIKit's current context; a layer's drawer has none until pushed
        // (on a Mac the font dereferences the missing context and the app stops).
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        let fontSize = layout.typeface.size
        let shadowOffset: CGFloat = 10_000
        let deviceScale = abs(context.userSpaceToDeviceSpaceTransform.a)
        let spans = line.wordSpans
        let characters = line.timedCharacters
        for word in line.growingWords {
            guard let span = spans.kGetSafe(word.index), span.upperBound <= layout.length else { continue }
            let fall = CGFloat(line.wordFall(word.index, position))
            let release = word.releaseBloom(at: position)
            let moveCharacters = style.letterByLetter && layout.canMoveCharactersIndependently(span)

            func drawHalo(_ range: Range<Int>, rowIndex: Int, growth: CharGrowth) {
                guard growth.bloom > 0.01 else { return }
                let center = center(of: range, row: rowIndex, layout: layout)
                context.saveGState()
                // Shadow offset and blur are in device space, unaffected by the CTM.
                context.setShadow(
                    offset: CGSize(width: shadowOffset * deviceScale, height: 0), blur: glowRadius * 2 * deviceScale,
                    color: UIColor.white.withAlphaComponent(CGFloat(growth.bloom)).cgColor)
                context.translateBy(
                    x: CGFloat(growth.shift) * fontSize - shadowOffset, y: -CGFloat(growth.rise) * wordRise)
                context.translateBy(x: center.x, y: center.y)
                context.scaleBy(x: CGFloat(growth.scale), y: CGFloat(growth.scale))
                context.translateBy(x: -center.x, y: -center.y)
                layout.draw(layout.glyphs(for: range), at: origin)
                context.restoreGState()
            }

            if moveCharacters && position >= word.startMs && position <= word.restsAtMs {
                for (index, character) in characters[word.index].enumerated() {
                    guard let row = layout.row(ofCharacter: character.range.lowerBound) else { continue }
                    var growth = word.sample(index, position)
                    growth.bloom = max(growth.bloom, release)
                    growth.rise *= Float(fall)
                    drawHalo(character.range, rowIndex: row, growth: growth)
                }
            } else if release > 0.01 {
                for (rowIndex, row) in layout.rows.enumerated() where row.characters.overlaps(span) {
                    let range = span.clamped(to: row.characters)
                    drawHalo(
                        range, rowIndex: rowIndex,
                        growth: CharGrowth(rise: line.wordLift(word.index, position), bloom: release))
                }
            }
        }
    }

    private func center(of range: Range<Int>, row index: Int, layout: LyricTextLayout) -> CGPoint {
        let (start, end) = layout.span(range, row: index)
        let row = layout.rows[index]
        return CGPoint(x: (start + end) / 2 + origin.x, y: (row.top + row.bottom) / 2 + origin.y)
    }

    /// Draws the line, cut at word boundaries so each piece can sit at its own height, optionally
    /// clipped to the first `revealed` characters (the sweep). Pieces with nothing happening to
    /// them go down as one run.
    private func drawText(_ layout: LyricTextLayout, in context: CGContext, position: Int, revealed: Float?) {
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        let lifted = drawnFrame?.liftingAt != nil
        let spans = lifted ? line.wordSpans : []
        let characters = lifted && style.letterByLetter ? line.timedCharacters : []
        let fontSize = layout.typeface.size
        for (rowIndex, row) in layout.rows.enumerated() {
            if let revealed, revealed <= Float(row.characters.lowerBound) { break }
            context.saveGState()
            if let revealed {
                clipToSweep(layout, row: rowIndex, revealed: revealed, in: context)
            } else {
                // Each row keeps to its own band, so a lifted piece never redraws the one above.
                context.clip(
                    to: CGRect(
                        x: -bounds.width, y: row.top + origin.y - wordRise * growHeadroom, width: bounds.width * 3,
                        height: row.bottom - row.top + wordRise * growHeadroom))
            }
            guard lifted else {
                layout.draw(row.glyphs, at: origin)
                context.restoreGState()
                continue
            }
            var characterCursor = row.characters.lowerBound
            for (index, span) in spans.enumerated() {
                let start = max(span.lowerBound, row.characters.lowerBound)
                let end = min(span.upperBound, row.characters.upperBound)
                guard start < end else { continue }
                let lift = CGFloat(line.wordLift(index, position))
                let held =
                    style.letterByLetter
                    ? line.growingAt(index).flatMap {
                        position >= $0.startMs && position <= $0.restsAtMs ? $0 : nil
                    } : nil
                if held == nil && lift <= 0.01 { continue }
                if start > characterCursor { layout.draw(layout.glyphs(for: characterCursor..<start), at: origin) }
                if style.letterByLetter, span.upperBound <= layout.length, layout.canMoveCharactersIndependently(span) {
                    let fall = CGFloat(line.wordFall(index, position))
                    var flatStart = start
                    for (characterIndex, character) in characters[index].enumerated()
                    where (start..<end).overlaps(character.range) {
                        let growth = held?.sample(characterIndex, position)
                        let rise =
                            growth.map { CGFloat($0.rise) * fall }
                            ?? CGFloat(character.lift(at: position, wordEndMs: line.words[index].endMs))
                        if rise <= 0.01, growth == nil || (growth?.scale == 1 && growth?.shift == 0) { continue }
                        if flatStart < character.range.lowerBound {
                            layout.draw(layout.glyphs(for: flatStart..<character.range.lowerBound), at: origin)
                        }
                        context.saveGState()
                        context.translateBy(x: CGFloat(growth?.shift ?? 0) * fontSize, y: -rise * wordRise)
                        if let growth, growth.scale != 1 {
                            let center = center(of: character.range, row: rowIndex, layout: layout)
                            context.translateBy(x: center.x, y: center.y)
                            context.scaleBy(x: CGFloat(growth.scale), y: CGFloat(growth.scale))
                            context.translateBy(x: -center.x, y: -center.y)
                        }
                        layout.draw(layout.glyphs(for: character.range), at: origin)
                        context.restoreGState()
                        flatStart = character.range.upperBound
                    }
                    if flatStart < end { layout.draw(layout.glyphs(for: flatStart..<end), at: origin) }
                } else {
                    context.saveGState()
                    context.translateBy(x: 0, y: -lift * wordRise)
                    layout.draw(layout.glyphs(for: start..<end), at: origin)
                    context.restoreGState()
                }
                characterCursor = end
            }
            if characterCursor < row.characters.upperBound {
                layout.draw(layout.glyphs(for: characterCursor..<row.characters.upperBound), at: origin)
            }
            context.restoreGState()
        }
    }

    /// Clips to the part of `row` the sweep has reached: whole rows before the boundary, the
    /// boundary row up to the edge.
    private func clipToSweep(_ layout: LyricTextLayout, row index: Int, revealed: Float, in context: CGContext) {
        let row = layout.rows[index]
        let top = row.top + origin.y - wordRise * growHeadroom
        let height = row.bottom - row.top + wordRise * growHeadroom
        // Generous horizontal slack past the row's ends: letters that swell or lean reach beyond
        // the inked box and must not be shaved.
        let slack: CGFloat = 40
        if revealed >= Float(row.characters.upperBound) {
            context.clip(
                to: CGRect(
                    x: row.left + origin.x - slack, y: top, width: row.right - row.left + slack * 2, height: height))
            return
        }
        let edge = layout.sweepEdge(revealed: revealed, row: index) + origin.x
        if layout.rightToLeftText {
            context.clip(to: CGRect(x: edge, y: top, width: row.right + origin.x + slack - edge, height: height))
        } else {
            context.clip(
                to: CGRect(
                    x: row.left + origin.x - slack, y: top, width: edge - (row.left + origin.x - slack), height: height)
            )
        }
    }
}

extension LyricLineUIView {

    /// A field of tiny glyph-like particles resolving into the new text (LyricsTranslationMotion).
    func drawParticles(in context: CGContext) {
        guard let started = particlesStartedAt, let layout = currentLayout else { return }
        let value = CGFloat((CACurrentMediaTime() - started) / Self.particleDuration)
        guard value > 0, value < 1 else { return }
        let nsString = layout.text as NSString
        var candidates: [Int] = []
        for index in 0..<nsString.length {
            if let scalar = UnicodeScalar(nsString.character(at: index)), CharacterSet.alphanumerics.contains(scalar) {
                candidates.append(index)
            }
        }
        var generator = SeededGenerator(seed: UInt64(bitPattern: Int64(layout.text.hashValue)))
        candidates.shuffle(using: &generator)
        for index in candidates.prefix(18) {
            let glyph = layout.box(ofCharacter: index)
            let anchor = CGPoint(x: glyph.midX + origin.x, y: glyph.midY + origin.y)
            let drift = CGPoint(
                x: (CGFloat.random(in: 0...1, using: &generator) - 0.5) * 12,
                y: -(5 + CGFloat.random(in: 0...1, using: &generator) * 11))
            let radius = 0.65 + CGFloat.random(in: 0...1, using: &generator) * 0.65
            let delay = 0.16 * CGFloat(index) / CGFloat(max(nsString.length, 1))
            let progress = min(max((value - delay) / 0.84, 0), 1)
            let envelope = sin(.pi * progress)
            let ease = 1 - (1 - progress) * (1 - progress)
            let center = CGPoint(x: anchor.x + drift.x * ease, y: anchor.y + drift.y * ease + 3 * progress * progress)
            context.setFillColor(UIColor.white.withAlphaComponent(envelope * 0.07).cgColor)
            context.fillEllipse(
                in: CGRect(
                    x: center.x - radius * 2.7, y: center.y - radius * 2.7, width: radius * 5.4, height: radius * 5.4))
            context.setFillColor(UIColor.white.withAlphaComponent(envelope * 0.58).cgColor)
            context.fillEllipse(
                in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        }
    }

    private var currentLayout: LyricTextLayout? {
        bounds.width > 0 ? textLayout(forWidth: bounds.width) : nil
    }
}

/// A layer that hands its drawing to a closure (a CALayer delegate without the UIView baggage).
final class LyricDrawingLayer: CALayer {
    var drawer: ((CGContext) -> Void)?

    override func draw(in ctx: CGContext) {
        drawer?(ctx)
    }
}

/// Deterministic randomness, so a line's particles are the same field every time it resolves.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

extension Array {
    fileprivate func kGetSafe(_ index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
