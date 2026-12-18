import BitChordCore
import MediaPlayer
import PlaybackPolicy
import SwiftUI

// MARK: - Volume

/// The system volume between its two speaker glyphs. iOS lets an app move the volume only through
/// MPVolumeView, so the bar is the system's slider, drawn thin, with no knob of its own — Android's
/// ThinSlider (ui/player/ThinSlider.kt) and the song bar above draw the same way.
struct PlayerVolumeRow: View {
    var onDraggingChange: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
            PlayerSystemVolumeSlider(onDraggingChange: onDraggingChange)
                .frame(height: 32)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.footnote)
        .foregroundStyle(.white.opacity(0.5))
        .accessibilityElement(children: .contain)
    }
}

struct PlayerSystemVolumeSlider: UIViewRepresentable {
    /// A finger landed on the bar (true) or let go of it (false).
    var onDraggingChange: (Bool) -> Void = { _ in }

    func makeUIView(context: Context) -> CentredVolumeView {
        let view = CentredVolumeView(frame: .zero)
        view.onDraggingChange = onDraggingChange
        view.tintColor = .white
        view.setMinimumVolumeSliderImage(Self.track(alpha: 0.92), for: .normal)
        view.setMaximumVolumeSliderImage(Self.track(alpha: 0.26), for: .normal)
        view.setVolumeThumbImage(Self.thumb(), for: .normal)
        return view
    }

    func updateUIView(_ view: CentredVolumeView, context: Context) {
        view.onDraggingChange = onDraggingChange
    }

    /// Taken off screen mid-touch, the slider never reports the touch ending: let go for it.
    static func dismantleUIView(_ view: CentredVolumeView, coordinator: ()) {
        view.onDraggingChange(false)
    }

    /// A 6 pt capsule, stretchable across its middle.
    static func track(alpha: CGFloat) -> UIImage {
        let size = CGSize(width: 7, height: 6)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            UIColor.white.withAlphaComponent(alpha).setFill()
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3).fill()
        }
        return image.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: 3, bottom: 0, right: 3))
    }

    /// No knob at all: a 1×1 clear point. UISlider ends the fill at the thumb's frame, so the old
    /// dot's transparent inset showed a dark gap between the fill and the dot at full volume.
    static func thumb() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    }
}

/// MPVolumeView lays its slider at the top of its bounds, at the slider's own height, so in the
/// 32 pt row the bar rode above the speaker glyphs' centre. The slider's place is the
/// view's documented override point; here it moves to the vertical centre.
final class CentredVolumeView: MPVolumeView {
    var onDraggingChange: (Bool) -> Void = { _ in }

    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        Self.centred(super.volumeSliderRect(forBounds: bounds), in: bounds)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // MPVolumeView builds its own slider, and builds it again on a route change, so every
        // slider it holds is asked on every layout to report its touches, once.
        for slider in subviews.compactMap({ $0 as? UISlider }) where !slider.allTargets.contains(self) {
            slider.addTarget(self, action: #selector(touchBegan), for: .touchDown)
            slider.addTarget(self, action: #selector(touchEnded), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
    }

    /// A slider rebuilt from under the finger never reports the touch ending: let go for it.
    override func willRemoveSubview(_ subview: UIView) {
        super.willRemoveSubview(subview)
        if (subview as? UISlider)?.isTracking == true { onDraggingChange(false) }
    }

    @objc private func touchBegan() { onDraggingChange(true) }
    @objc private func touchEnded() { onDraggingChange(false) }

    /// `rect` moved up or down until its centre sits on `bounds`' centre line; x and size kept.
    static func centred(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        rect.offsetBy(dx: 0, dy: bounds.midY - rect.midY)
    }
}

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
        Image(systemName: symbol)
            .font(.callout.weight(.semibold))
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(
                Circle().fill(
                    Color.white.opacity(colorSchemeContrast == .increased ? max(baseOpacity, 0.45) : baseOpacity))
            )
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

    var body: some View {
        HStack {
            BottomGlyph(
                symbol: AppSymbol.lyricsQuote, highlighted: panes.lyricsOpen,
                label: panes.lyricsOpen ? tr(.closeLyrics) : tr(.openLyrics)
            ) {
                Haptics.shared.play(.tap)
                onToggleLyrics()
            }
            .accessibilityIdentifier("nowPlaying.lyrics")
            Spacer(minLength: 8)
            ZStack {
                if panes.queueOpen {
                    queueModes.transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    outputPill.transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.82), value: panes.queueOpen)
            Spacer(minLength: 8)
            BottomGlyph(symbol: AppSymbol.queue, highlighted: panes.queueOpen, label: tr(.upNext)) {
                Haptics.shared.play(panes.queueOpen ? .tap : .expand)
                onToggleQueue()
            }
            .accessibilityIdentifier("nowPlaying.queue")
        }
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
                symbol: "headphones", highlighted: false, width: showsParty ? 64 : 76, label: tr(.audioOutput)
            ) {
                Haptics.shared.play(.tap)
                onOpenOutput()
            }
            .accessibilityIdentifier("nowPlaying.output")
            if showsParty {
                PillDivider()
                PillSegment(
                    symbol: "person.fill", highlighted: party.inParty, width: 64,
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

private struct BottomGlyph: View {
    let symbol: String
    var highlighted = false
    let label: String
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3.weight(.medium))
                .foregroundStyle(
                    .white.opacity(highlighted ? 1 : AppTheme.foregroundOpacity(0.75, contrast: colorSchemeContrast))
                )
                .frame(width: 44, height: 44)
                .background(Circle().fill(Color.white.opacity(highlighted ? 0.2 : 0)))
                .contentShape(Circle())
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
        HStack(spacing: 0) { content }
            .frame(height: 44)
            .background(Capsule().fill(Color.white.opacity(0.12)))
            .clipShape(Capsule())
    }
}

private struct PillDivider: View {
    var body: some View {
        Rectangle().fill(Color.white.opacity(0.2)).frame(width: 1, height: 44)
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
                .white.opacity(highlighted ? 1 : AppTheme.foregroundOpacity(0.75, contrast: colorSchemeContrast))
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
