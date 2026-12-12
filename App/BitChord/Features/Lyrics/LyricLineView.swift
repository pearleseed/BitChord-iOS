import Lyrics
import SwiftUI
import UIKit

// Ports SweptLyricLine, sweepTo, riseWith, growEach, glowGrown and lyricParticles from
// ui/player/PlayerLyrics.kt.
//
// A lyric line with the sung part lit, the rest dimmed, and the boundary travelling across the
// words in time with the vocal. Three copies of the same layout, stacked as layers: the dim text,
// the bloom behind held notes, and the lit text clipped to whatever has been sung. Same layout, so
// the lit copy lands exactly on the dim one. SwiftUI's Text can only colour whole runs, which
// turns a sweep into a flicker, so the copies are drawn with TextKit (see LyricTextLayout).
//
// The dim copy's brightness and the bloom's strength are layer opacities, so Core Animation
// fades them; only what moves with the clock (the sweep, the lift, the swell) is redrawn per frame,
// and only on lines the clock is actually inside.

/// How far the sung text lifts off the line (WORD_RISE).
let wordRise: CGFloat = 2
/// Extra room above a row holding a swelling letter, in rises (GROW_HEADROOM).
let growHeadroom: CGFloat = 3
/// The sweep's leading edge fades over this rather than ending on a cut (WIPE_FEATHER).
let wipeFeather: CGFloat = 30
/// How far the bloom spreads off a letter (GLOW_RADIUS).
let glowRadius: CGFloat = 6

/// What the line view needs to draw one voice.
struct LyricVoiceStyle: Equatable {
    var typeface: LyricTypeface
    /// Right-hand duet voice: right-aligned (in a left-to-right layout).
    var alignEnd = false
    /// Room inside the view for the bloom and the lift to spread into (GLOW_ROOM).
    var room: CGFloat = 0
    /// Word-synced lines sweep; others light whole.
    var sweeps = true
    var letterByLetter = true
    /// Words lift and held notes swell (off with Reduce Motion).
    var rises = true
    /// The sweep's edge is feathered (only on the line being sung).
    var feather = false
    /// The answering voice fades at its own start and end.
    var fadesBacking = false
    /// At most this many rows, ending in "…" (0: wrap freely). The strip over the scrubber is one.
    var maxLines = 0
    /// Takes only the width the words need rather than all it's offered (Compose's
    /// `weight(1f, fill = false)` slot), so what follows the line sits right after it.
    var hugs = false
}

/// The UIKit side: the three layers and the arithmetic that fills them.
final class LyricLineUIView: UIView, LyricClockListener {
    var line = LyricLine(timeMs: 0, text: "")
    var style = LyricVoiceStyle(typeface: .synced)
    var rightToLeftLayout = false
    var layout: LyricTextLayout?
    private var previousLayout: LyricTextLayout?
    private var textLength = 0
    weak var clock: LyricFrameClock?

    private let dimLayer = LyricDrawingLayer()
    private let glowLayer = LyricDrawingLayer()
    private let litLayer = LyricDrawingLayer()
    private let particleLayer = LyricDrawingLayer()

    /// What the last frame drew, so a line nobody is singing isn't redrawn every frame.
    var drawnFrame: RenderedFrame?
    var positionMs = 0
    /// The particle pass (0…1) while a translation toggle is resolving, nil otherwise.
    var particlesStartedAt: CFTimeInterval?
    static let particleDuration: CFTimeInterval = 0.54

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        clipsToBounds = false
        isUserInteractionEnabled = false
        for sublayer in [dimLayer, glowLayer, litLayer, particleLayer] {
            sublayer.contentsScale = UIScreen.main.scale
            sublayer.masksToBounds = false
            sublayer.needsDisplayOnBoundsChange = true
            layer.addSublayer(sublayer)
        }
        dimLayer.drawer = { [weak self] context in self?.drawDim(in: context) }
        glowLayer.drawer = { [weak self] context in self?.drawGlow(in: context) }
        litLayer.drawer = { [weak self] context in self?.drawLit(in: context) }
        particleLayer.drawer = { [weak self] context in self?.drawParticles(in: context) }
        // Opacity changes are the line's own crossfades (tail, bloom), so leave the layers'
        // default actions alone and let configure() add each fade with its own endpoints.
        dimLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        glowLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        litLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        particleLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard dimLayer.frame != bounds else { return }
        _ = textLayout(forWidth: bounds.width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sublayer in [dimLayer, glowLayer, litLayer, particleLayer] {
            sublayer.frame = bounds
        }
        CATransaction.commit()
        redraw(force: true)
    }

}

extension LyricLineUIView {

    struct RenderedFrame: Equatable {
        let revealed: Float
        let liftingAt: Int?
        let glowingAt: Int?
        let backingOpacity: Float
    }

    // MARK: Configuration

    func configure(
        line: LyricLine,
        style: LyricVoiceStyle,
        rightToLeftLayout: Bool,
        dimAlpha: Double,
        glowAlpha: CGFloat,
        clock: LyricFrameClock?,
        animated: Bool
    ) {
        let relayout =
            line.text != self.line.text || style.typeface != self.style.typeface
            || style.alignEnd != self.style.alignEnd || rightToLeftLayout != self.rightToLeftLayout
            || style.room != self.style.room || style.maxLines != self.style.maxLines
        let changed = relayout || line != self.line || style != self.style
        self.line = line
        self.style = style
        self.rightToLeftLayout = rightToLeftLayout
        if relayout {
            layout = nil
            previousLayout = nil
            textLength = line.text.utf16.count
        }
        if self.clock !== clock {
            self.clock?.removeListener(self)
            self.clock = clock
            clock?.addListener(self)
        }
        positionMs = clock?.positionMs ?? positionMs
        Self.setOpacity(dimLayer, Float(dimAlpha), animated: animated, spring: true)
        Self.setOpacity(glowLayer, Float(glowAlpha), animated: animated, spring: false)
        if relayout { setNeedsLayout() }
        redraw(force: changed)
    }

    /// Stops listening to the clock (the row scrolled out of the lazy list).
    func detach() {
        clock?.removeListener(self)
        clock = nil
    }

    /// The line's own crossfade (the tail, the whole-copy lit state, the bloom): the fade is
    /// added with its endpoints rather than left to the layer's action — an action with no
    /// start or end animates nothing, so the new brightness would land in one frame.
    private static func setOpacity(_ layer: CALayer, _ value: Float, animated: Bool, spring: Bool) {
        guard value != layer.opacity else { return }
        let fade: CAAnimation?
        if animated {
            let from = layer.presentation()?.opacity ?? layer.opacity
            if spring {
                // Compose's default spring for the text's own brightness (damping ratio 1,
                // stiffness 1500: PlayerLyrics.kt's animateFloatAsState on the unsung tail).
                let spring = CASpringAnimation(keyPath: "opacity")
                spring.mass = 1
                spring.stiffness = 1500
                spring.damping = 2 * (1500 as CGFloat).squareRoot()
                spring.duration = spring.settlingDuration
                spring.fromValue = from
                spring.toValue = value
                fade = spring
            } else {
                // The bloom's 420 ms FastOutSlowIn (PlayerLyrics.kt's glow tween).
                let tween = CABasicAnimation(keyPath: "opacity")
                tween.duration = 0.42
                tween.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
                tween.fromValue = from
                tween.toValue = value
                fade = tween
            }
        } else {
            fade = nil
        }
        // The model value lands with actions disabled, so only the animation above fades.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = value
        CATransaction.commit()
        if let fade {
            layer.add(fade, forKey: "fade")
        } else {
            layer.removeAnimation(forKey: "fade")
        }
    }

    /// Starts the translation particles over this line's letters.
    func playParticles() {
        particlesStartedAt = CACurrentMediaTime()
        clock?.animate(for: Self.particleDuration)
        particleLayer.setNeedsDisplay()
    }

    // MARK: Layout

    func textLayout(forWidth width: CGFloat) -> LyricTextLayout {
        let inner = max(width - style.room * 2, 1)
        if let layout, abs(layout.container.size.width - inner) < 0.5 { return layout }
        if let previousLayout, abs(previousLayout.container.size.width - inner) < 0.5 { return previousLayout }
        let fresh = LyricTextLayout(
            text: line.text, typeface: style.typeface, width: inner, alignEnd: style.alignEnd,
            rightToLeftLayout: rightToLeftLayout, maxLines: style.maxLines)
        // A one-line strip can be measured at the offered width and drawn at its narrower width.
        previousLayout = layout
        layout = fresh
        return fresh
    }

    func fittingSize(forWidth width: CGFloat) -> CGSize {
        let measured = textLayout(forWidth: width)
        guard style.hugs else { return CGSize(width: width, height: measured.size.height + style.room * 2) }
        // The inked width, rounded up so laying out again at exactly that width wraps (or cuts)
        // at the same place.
        let hugged = min(ceil(measured.inkedWidth) + 1 + style.room * 2, width)
        return CGSize(width: hugged, height: measured.size.height + style.room * 2)
    }

    // MARK: Clock

    func lyricClockDidTick(_ positionMs: Int) {
        self.positionMs = positionMs
        redraw(force: false)
    }

    func frame(at position: Int) -> RenderedFrame {
        let words = line.words
        let rising = style.rises && line.timingSource == nil
        let lifting = rising && line.isLifted(position, letterByLetter: style.letterByLetter)
        let glowing =
            lifting && glowLayer.opacity > 0
            && line.growingWords.contains {
                (style.letterByLetter && $0.startMs <= position && position <= $0.restsAtMs)
                    || $0.releaseBloom(at: position) > 0.01
            }
        let reveal: Float
        if !style.sweeps || position < line.timeMs {
            reveal = 0
        } else if position >= (words.last?.endMs ?? line.endMs) {
            reveal = Float(textLength)
        } else {
            reveal = line.revealedChars(position, letterByLetter: style.letterByLetter)
        }
        return RenderedFrame(
            revealed: reveal,
            liftingAt: lifting ? position : nil,
            glowingAt: glowing ? position : nil,
            backingOpacity: style.fadesBacking ? LyricRowStyle.backingOpacity(line: line, positionMs: position) : 1
        )
    }

    private func redraw(force: Bool) {
        let frame = frame(at: positionMs)
        if let started = particlesStartedAt {
            particleLayer.setNeedsDisplay()
            if CACurrentMediaTime() - started >= Self.particleDuration { particlesStartedAt = nil }
        }
        let previous = drawnFrame
        guard force || frame != previous else { return }
        drawnFrame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let liftChanged = previous?.liftingAt != frame.liftingAt
        if force || liftChanged { dimLayer.setNeedsDisplay() }
        if force || previous?.revealed != frame.revealed || (liftChanged && frame.revealed > 0) {
            litLayer.setNeedsDisplay()
        }
        // Forced too: a row handed a new line keeps the last line's bloom until the glow is redrawn.
        if force || previous?.glowingAt != frame.glowingAt { glowLayer.setNeedsDisplay() }
        if layer.opacity != frame.backingOpacity { layer.opacity = frame.backingOpacity }
        CATransaction.commit()
    }
}
