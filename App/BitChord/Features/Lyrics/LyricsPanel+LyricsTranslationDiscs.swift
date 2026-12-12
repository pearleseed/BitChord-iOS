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

    var body: some View {
        HStack {
            LyricsTranslationDisc(
                kind: .romanize,
                state: translation.romanizationState,
                showing: translation.showingRomanization,
                enabled: shown && hasLyrics
            ) { toggle(translation.romanizationState) { translation.toggleRomanization() } }
            Spacer()
            LyricsTranslationDisc(
                kind: .translate,
                state: translation.translationState,
                showing: translation.showingTranslation,
                enabled: shown && hasLyrics
            ) { toggle(translation.translationState) { translation.toggleTranslation() } }
        }
        .opacity(shown ? 1 : 0)
        .animation(.easeOut(duration: shown ? 0.22 : 0.16), value: shown)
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

    var body: some View {
        let loading = state == .loading
        let active = showing || loading
        let tint: Double = (!enabled || state == .sameLanguage) ? 0.42 : (active ? 1 : 0.78)
        Button(action: action) {
            ZStack {
                Circle().fill(.white.opacity(active ? 0.34 : 0.18))
                if loading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white.opacity(tint))
                } else {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(tint))
                }
            }
            .frame(width: 34, height: 34)
            .animation(.easeOut(duration: 0.2), value: active)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(kind == .translate ? "lyrics.translate" : "lyrics.romanize")
    }

    var label: String {
        if showing { return L10n.showOriginalLyrics }
        return kind == .translate ? L10n.translateLyrics : L10n.romanizeLyrics
    }
}
