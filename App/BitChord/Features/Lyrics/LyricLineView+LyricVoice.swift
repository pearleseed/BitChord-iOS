import Lyrics
import SwiftUI
import UIKit

// MARK: - SwiftUI

/// One voice of a lyric row, drawn by ``LyricLineUIView`` off the panel's frame clock.
struct LyricVoice: UIViewRepresentable {
    let line: LyricLine
    let style: LyricVoiceStyle
    /// The dim copy's brightness: the unsung tail, or the whole line when it doesn't sweep.
    let dimAlpha: Double
    let glowAlpha: CGFloat
    let clock: LyricFrameClock?
    /// Bumped to play the translation particles over this voice.
    var particleTrigger = 0
    /// Whether the line's own crossfades are disabled.
    var reduceMotion = false

    @Environment(\.layoutDirection) private var layoutDirection

    final class Coordinator {
        var particleTrigger = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> LyricLineUIView {
        let view = LyricLineUIView()
        context.coordinator.particleTrigger = particleTrigger
        configure(view, animated: false)
        return view
    }

    func updateUIView(_ view: LyricLineUIView, context: Context) {
        configure(view, animated: !reduceMotion)
        if particleTrigger != context.coordinator.particleTrigger {
            context.coordinator.particleTrigger = particleTrigger
            if particleTrigger > 0 { view.playParticles() }
        }
    }

    func configure(_ view: LyricLineUIView, animated: Bool) {
        view.configure(
            line: line,
            style: style,
            rightToLeftLayout: layoutDirection == .rightToLeft,
            dimAlpha: dimAlpha,
            glowAlpha: glowAlpha,
            clock: clock,
            animated: animated
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LyricLineUIView, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        guard width.isFinite, width > 0 else { return nil }
        configure(uiView, animated: false)
        return uiView.fittingSize(forWidth: width)
    }

    static func dismantleUIView(_ view: LyricLineUIView, coordinator: Coordinator) {
        view.detach()
    }
}
