import BitChordCore
import PlaybackPolicy
import SwiftUI

// MARK: - Lyrics / output / queue row

/// The row both layouts end on: lyrics, a capsule, the queue. The capsule is where the sound goes
/// (output and party) normally, and how the queue plays (shuffle, repeat, AutoPlay) while the
/// queue is up — that's when those are what you're about to reach for.
struct PlayerActionRow: View {
    let panes: PlayerPaneState
    var shuffleEnabled: Bool
    var repeatMode: RepeatMode
    var autoplayEnabled: Bool
    var party: PlayerPartyBadge
    var showPartyShortcut = true
    var onToggleLyrics: () -> Void
    var onToggleQueue: () -> Void
    var onToggleShuffle: () -> Void
    var onCycleRepeat: () -> Void
    var onToggleAutoplay: () -> Void
    var onOpenOutput: () -> Void
    var onParty: () -> Void

    @State private var shuffleTaps = PlayerTapThrottle(window: PlayerTapThrottle.shuffle)
    @State private var autoplayTaps = PlayerTapThrottle(window: PlayerTapThrottle.autoplay)
    @Namespace private var glassNamespace
    @Environment(\.prefersReducedMotion) private var reduceMotion

    var body: some View {
        HStack {
            BottomGlyph(
                symbol: AppSymbol.lyricsQuote, highlighted: panes.lyricsOpen,
                label: panes.lyricsOpen ? tr(.closeLyrics) : tr(.openLyrics)
            ) {
                Haptics.shared.play(.tap)
                onToggleLyrics()
            }
            .adaptiveGlassID("lyrics", in: glassNamespace)
            .accessibilityIdentifier("nowPlaying.lyrics")
            Spacer(minLength: 8)
            ZStack {
                if panes.queueOpen {
                    queueModes
                        .adaptiveGlassID("pill.queue", in: glassNamespace)
                        .adaptiveGlassTransition(.matchedGeometry)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    outputPill
                        .adaptiveGlassID("pill.output", in: glassNamespace)
                        .adaptiveGlassTransition(.matchedGeometry)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: panes.queueOpen)
            Spacer(minLength: 8)
            BottomGlyph(symbol: AppSymbol.queue, highlighted: panes.queueOpen, label: tr(.upNext)) {
                Haptics.shared.play(panes.queueOpen ? .tap : .expand)
                onToggleQueue()
            }
            .adaptiveGlassID("queue", in: glassNamespace)
            .accessibilityIdentifier("nowPlaying.queue")
        }
        .modifier(GlassControlGroup(spacing: 12))
    }

    private var queueModes: some View {
        Pill {
            PillSegment(
                symbol: AppSymbol.shuffle, highlighted: shuffleEnabled, width: 52,
                label: shuffleEnabled ? tr(.shuffleOn) : tr(.shuffleOff)
            ) {
                guard shuffleTaps.allow() else { return }
                Haptics.shared.play(shuffleEnabled ? .toggleOff : .toggleOn)
                onToggleShuffle()
            }
            .accessibilityIdentifier("nowPlaying.shuffle")
            PillDivider()
            PillSegment(
                symbol: repeatMode == .one ? AppSymbol.repeatOne : AppSymbol.repeatAll,
                highlighted: repeatMode != .off, width: 52, label: PlayerRepeatText.label(repeatMode)
            ) {
                // Three states, so the buzz tracks the edges of the cycle.
                switch repeatMode {
                case .off: Haptics.shared.play(.toggleOn)
                case .one: Haptics.shared.play(.toggleOff)
                case .all: Haptics.shared.play(.select)
                }
                onCycleRepeat()
            }
            .accessibilityIdentifier("nowPlaying.repeat")
            PillDivider()
            PillSegment(
                symbol: AppSymbol.infinity, highlighted: autoplayEnabled, width: 52,
                label: autoplayEnabled ? tr(.autoplayOn) : tr(.autoplayOff)
            ) {
                guard autoplayTaps.allow() else { return }
                Haptics.shared.play(autoplayEnabled ? .toggleOff : .toggleOn)
                onToggleAutoplay()
            }
            .accessibilityIdentifier("nowPlaying.autoplay")
        }
    }

    private var outputPill: some View {
        let showsParty = PlayerPreferences.showsPartyShortcut(setting: showPartyShortcut, inParty: party.inParty)
        return Pill {
            PillSegment(
                symbol: "headphones", highlighted: false, width: showsParty ? 60 : 76, label: tr(.audioOutput)
            ) {
                Haptics.shared.play(.tap)
                onOpenOutput()
            }
            .accessibilityIdentifier("nowPlaying.output")
            if showsParty {
                PillDivider()
                PillSegment(
                    symbol: "person.fill", highlighted: party.inParty, width: 60,
                    trailing: party.inParty ? "\(party.members)" : nil,
                    label: party.inParty ? tr(.listenTogetherOpenCount(party.members)) : tr(.listenTogetherOpen)
                ) {
                    Haptics.shared.play(.tap)
                    onParty()
                }
                .accessibilityIdentifier("nowPlaying.party")
            }
        }
    }
}

enum PlayerRepeatText {
    static func label(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: return tr(.repeatOff)
        case .all: return tr(.repeatAll)
        case .one: return tr(.repeatOne)
        }
    }
}

/// Keep symbols inside the glass effect so the glass never refracts the icons behind it.
private struct ActionGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    var highlighted = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(AppSettings.self) private var settings: AppSettings?

    func body(content: Content) -> some View {
        let strong = highlighted || contrast == .increased || reduceTransparency || settings?.reduceDynamicBlur == true
        content
            .modifier(
                ControlSurface(
                    shape: shape, legacy: .ultraThinMaterial, interactive: true, glassStyle: .clear,
                    tint: highlighted ? Color.white.opacity(0.28) : nil,
                    clearBackdropOpacity: highlighted ? 0.22 : 0.12
                )
            )
            .opacity(strong ? 1 : 0.8)
    }
}

private struct BottomGlyph: View {
    let symbol: String
    var highlighted = false
    let label: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        Button(action: action) {
            let icon = Image(systemName: symbol)
                .font(.title3.weight(.medium))
                .foregroundStyle(
                    .white.opacity(highlighted ? 1 : AppTheme.foregroundOpacity(0.94, contrast: colorSchemeContrast))
                )
                .frame(width: 44, height: 44)
            if #available(iOS 26.0, *) {
                icon
                    .modifier(ActionGlass(shape: Circle(), highlighted: highlighted))
                    .contentShape(Circle())
            } else {
                icon
                    .background(Circle().fill(Color.white.opacity(highlighted ? 0.2 : 0)))
                    .contentShape(Circle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: highlighted)
    }
}

/// Several controls joined into one capsule by hairlines: the shape the player uses for a set of
/// choices that answer the same question.
private struct Pill<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let row = HStack(spacing: 0) { content }
            .frame(height: 44)
        if #available(iOS 26.0, *) {
            row
                .clipShape(Capsule())
                .modifier(ActionGlass(shape: Capsule()))
        } else {
            row
                .background(Capsule().fill(Color.white.opacity(0.12)))
                .clipShape(Capsule())
        }
    }
}

private struct PillDivider: View {
    var body: some View {
        if #available(iOS 26.0, *) {
            Rectangle().fill(Color.white.opacity(0.16)).frame(width: 1, height: 18)
        } else {
            Rectangle().fill(Color.white.opacity(0.2)).frame(width: 1, height: 44)
        }
    }
}

private struct PillSegment: View {
    let symbol: String
    var highlighted: Bool
    var width: CGFloat
    var trailing: String?
    let label: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.title3.weight(.medium))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                if let trailing {
                    Text(trailing).font(.footnote.weight(.bold))
                }
            }
            .foregroundStyle(
                .white.opacity(highlighted ? 1 : AppTheme.foregroundOpacity(0.94, contrast: colorSchemeContrast))
            )
            .frame(width: width, height: 44)
            .background(Color.white.opacity(highlighted ? 0.14 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: highlighted)
    }
}
