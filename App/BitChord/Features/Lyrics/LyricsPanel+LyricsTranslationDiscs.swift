import BitChordCore
import Lyrics
import SwiftUI

// MARK: - Translate and romanize

/// The romanize disc at the foot's leading corner and the translate disc at its trailing one,
/// floated over the lyrics rather than laid out under them so they cost the page no line. They
/// ride on the player's controls: away when the controls are.
struct LyricsTranslationDiscs: View {
    let translation: LyricsTranslationController
    let hasLyrics: Bool
    let shown: Bool
    @Namespace private var glassNamespace
    @Environment(\.prefersReducedMotion) private var reduceMotion

    var body: some View {
        HStack {
            LyricsTranslationDisc(
                kind: .romanize,
                state: translation.romanizationState,
                showing: translation.showingRomanization,
                enabled: shown && hasLyrics
            ) { toggle(translation.romanizationState) { translation.toggleRomanization() } }
            .adaptiveGlassID("romanize", in: glassNamespace)
            .adaptiveGlassTransition(.materialize)
            Spacer()
            LyricsTranslationDisc(
                kind: .translate,
                state: translation.translationState,
                showing: translation.showingTranslation,
                enabled: shown && hasLyrics
            ) { toggle(translation.translationState) { translation.toggleTranslation() } }
            .adaptiveGlassID("translate", in: glassNamespace)
            .adaptiveGlassTransition(.materialize)
        }
        .modifier(GlassControlGroup(spacing: 10))
        .opacity(shown ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: shown ? 0.22 : 0.16), value: shown)
        .allowsHitTesting(shown)
        .onChange(of: readyCount) { old, new in
            if new > old { Haptics.shared.play(.toggleOn) }
        }
    }

    /// How many versions have come back, so arriving at one plays the "on" haptic.
    private var readyCount: Int {
        [translation.translationState, translation.romanizationState].filter {
            if case .ready = $0 { return true }
            return false
        }.count
    }

    func toggle(_ state: LyricsTranslationController.State, _ action: () -> Void) {
        if case .ready = state { Haptics.shared.play(.select) } else if state != .loading { Haptics.shared.play(.tap) }
        action()
    }
}

/// One disc, sized and lit like every other in the player; a request in flight takes the icon's
/// place.
struct LyricsTranslationDisc: View {
    enum Kind {
        case translate
        case romanize

        var symbol: String { self == .translate ? "translate" : "globe" }
    }

    let kind: Kind
    let state: LyricsTranslationController.State
    let showing: Bool
    let enabled: Bool
    let action: () -> Void
    @Environment(\.prefersReducedMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let loading = state == .loading
        let active = showing || loading
        let tint: Double = (!enabled || state == .sameLanguage) ? 0.42 : (active ? 1 : 0.78)
        Button(action: action) {
            ZStack {
                if loading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white.opacity(tint))
                } else {
                    Image(systemName: kind.symbol)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white.opacity(tint))
                }
            }
            .frame(width: 34, height: 34)
            .modifier(DiscSurfaceModifier(active: active, contrast: colorSchemeContrast))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: active)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(kind == .translate ? "lyrics.translate" : "lyrics.romanize")
    }

    var label: String {
        if showing { return tr(.showOriginalLyrics) }
        return kind == .translate ? tr(.translateLyrics) : tr(.romanizeLyrics)
    }
}

private struct DiscSurfaceModifier: ViewModifier {
    let active: Bool
    let contrast: ColorSchemeContrast

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.modifier(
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
            let alpha = contrast == .increased ? (active ? 0.48 : 0.32) : (active ? 0.34 : 0.18)
            content.background(Circle().fill(.white.opacity(alpha)))
        }
    }
}
