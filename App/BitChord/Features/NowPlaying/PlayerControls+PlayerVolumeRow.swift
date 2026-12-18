import BitChordCore
import PlaybackPolicy
import SwiftUI

// MARK: - Round glyphs

/// The translucent disc used for the like control and the menu. `active` brightens the disc rather
/// than only the glyph: it sits on artwork of any colour, and a white icon on a white-ish sleeve
/// has no tint change left to make.
struct PlayerCircleGlyph: View {
    let symbol: String
    var active = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let baseOpacity = active ? 0.34 : 0.18
        let label = Image(systemName: symbol)
            .font(.callout.weight(.semibold))
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
        Group {
            if #available(iOS 26.0, *) {
                label.modifier(
                    ControlSurface(
                        shape: Circle(),
                        legacy: .ultraThinMaterial,
                        interactive: true,
                        glassStyle: .clear,
                        tint: active ? Color.white.opacity(0.28) : nil,
                        clearBackdropOpacity: active ? 0.24 : 0.14
                    )
                )
            } else {
                label.background(
                    Circle().fill(
                        Color.white.opacity(colorSchemeContrast == .increased ? max(baseOpacity, 0.45) : baseOpacity))
                )
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(Circle())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: active)
    }
}

// MARK: - Tap windows

/// Drops a tap that lands inside the window of the last one. Toggling shuffle replaces the upcoming
/// stretch of the queue, and AutoPlay's work is heavier still: one tap is all a toggle can usefully
/// mean in that window, so the rest are dropped, haptic included (PlayerControls.kt).
struct PlayerTapThrottle {
    static let shuffle: TimeInterval = 0.4
    static let autoplay: TimeInterval = 0.7

    let window: TimeInterval
    private var last: Date?

    init(window: TimeInterval) {
        self.window = window
    }

    mutating func allow(now: Date = Date()) -> Bool {
        if let last, now.timeIntervalSince(last) < window { return false }
        last = now
        return true
    }
}
