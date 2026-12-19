import BitChordCore
import MediaPlayer
import PlaybackPolicy
import SwiftUI

// Ports ui/player/PlayerThinSlider.kt (Apple Music's hairline scrubber) and PlayerControls.kt: the
// scrubber with its times and quality badge, the transport, the volume row, the round glyphs, the
// lyrics / output / queue row with its capsules, the output caption, the marquee credits. The
// player is drawn in white alphas over its artwork-coloured backdrop whatever the app's theme, as
// on Android and in Apple Music.

// MARK: - Thin slider

/// A hairline capsule with no thumb that thickens under the finger and settles back on release.
/// One gesture takes taps and drags alike.
struct PlayerThinSlider: View {
    var value: Double
    var onChange: (Double) -> Void
    var onEnd: () -> Void = {}
    /// The drag was taken away (a system gesture, the view covered) without a release.
    var onCancel: () -> Void = {}
    /// A travelling sheen across the whole bar while a version switch fetches and measures the
    /// other cut: a wait with no fraction to draw, shown on the bar itself rather than beside it.
    var loading = false
    /// The span, as fractions of the track, the next Automix transition is planned to occupy —
    /// drawn as a brighter stretch of the unplayed bar.
    var transitionWindow: ClosedRange<Double>?
    var idleHeight: CGFloat = 7
    var activeHeight: CGFloat = 12

    @State private var dragging = false
    /// Resets on its own when the system takes the touch away, which `onEnded` never hears about.
    @GestureState private var touching = false
    @Environment(\.prefersReducedMotion) var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let height = dragging ? activeHeight : idleHeight
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.26))
                if let window = transitionWindow, window.upperBound > window.lowerBound {
                    let from = width * min(max(window.lowerBound, 0), 1)
                    let destination = width * min(max(window.upperBound, 0), 1)
                    Capsule().fill(Color.white.opacity(0.5))
                        .frame(width: max(destination - from, 0))
                        .offset(x: from)
                }
                let filled = width * min(max(value, 0), 1)
                if filled > 0 && !loading {
                    Capsule().fill(Color.white.opacity(0.92))
                        .frame(width: min(max(filled, height), width))
                        .transition(.opacity)
                }
                if loading {
                    SliderSheen(reduceMotion: reduceMotion)
                        .clipShape(Capsule())
                        .transition(.opacity)
                }
            }
            .frame(height: height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, touching, _ in touching = true }
                    .onChanged { gesture in
                        dragging = true
                        onChange(min(max(gesture.location.x / width, 0), 1))
                    }
                    .onEnded { _ in
                        dragging = false
                        onEnd()
                    }
            )
            .onChange(of: touching) { _, now in
                guard !now, dragging else { return }
                dragging = false
                onCancel()
            }
        }
        // Drawn and read left to right whatever the language, as Android's canvas-drawn bar is:
        // mirrored, the fill grew from the right while the finger was still read from the left.
        .environment(\.layoutDirection, .leftToRight)
        .frame(height: activeHeight + 22)
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.6), value: dragging)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: loading)
    }
}

/// A band at the progress fill's brightness sweeping the bar about once a second, reversing at each
/// end rather than jumping back to the start.
private struct SliderSheen: View {
    @Environment(\.scenePhase) private var scenePhase
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || scenePhase != .active)) { context in
            GeometryReader { proxy in
                let band = proxy.size.width * 0.34
                let cycle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2)
                // Held still in the middle under Reduce Motion: a paused sweep froze wherever the
                // clock happened to be, sometimes off the end of the bar.
                let progress = reduceMotion ? 0.5 : (cycle < 1 ? cycle : 2 - cycle)
                let horizontal = -band + progress * (proxy.size.width + band)
                LinearGradient(
                    colors: [.clear, .white.opacity(0.92), .clear], startPoint: .leading, endPoint: .trailing
                )
                .frame(width: band)
                .offset(x: horizontal)
            }
        }
    }
}

// MARK: - Scrubber

/// The seek bar, with elapsed and remaining under it and the quality badge pinned between them.
/// Its own view: the position ticks four times a second and only this should redraw with it.
struct PlayerScrubberView: View {
    let scrub: PlayerScrub
    var loading = false
    var badge: PlaybackQualityBadge?
    var showTotalTime = false

    @Environment(PlayerController.self) var player
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let duration = max(player.duration, 0)
        let shown = scrub.shown(position: player.position, duration: duration)
        let labels = PlayerTime.labels(fraction: shown, duration: duration)
        let trailing = PlayerPreferences.trailingLabel(duration: duration, fraction: shown, showTotal: showTotalTime)
        let window = scrub.scrubbing ? nil : player.engine.transitionWindow.map { $0.start...$0.end }
        VStack(spacing: 0) {
            PlayerThinSlider(
                value: shown,
                onChange: { scrub.drag(to: $0) },
                onEnd: {
                    // On release only: ticking the whole way along the bar turns a scrub into a
                    // rattle, and the beat that matters is where the playhead landed.
                    let fraction = scrub.release()
                    Haptics.shared.play(.select)
                    player.seek(to: fraction * max(player.duration, 0))
                },
                onCancel: { scrub.cancel() },
                loading: loading,
                transitionWindow: window
            )
            ZStack {
                HStack {
                    Text(labels.elapsed)
                    Spacer()
                    Text(trailing)
                }
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(.white.opacity(AppTheme.foregroundOpacity(0.82, contrast: colorSchemeContrast)))
                if let badge {
                    PlayerQualityBadgeView(badge: badge, isPlaying: player.playWhenReady)
                        .padding(.horizontal, 44)
                }
            }
            .offset(y: -9)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge.map { "\(tr(.nowPlaying)), \($0.playerLabel)" } ?? tr(.nowPlaying))
        .accessibilityValue(Text(verbatim: "\(labels.elapsed), \(trailing)"))
        .accessibilityAdjustableAction { direction in
            let step: TimeInterval = 10
            let target = direction == .increment ? player.position + step : max(player.position - step, 0)
            player.seek(to: min(target, duration))
        }
        .accessibilityIdentifier("nowPlaying.scrubber")
        .onChange(of: player.position) { _, position in
            scrub.positionDidChange(position, duration: duration)
        }
        .onChange(of: player.currentSong?.id) {
            scrub.trackDidChange()
        }
    }
}

/// "Lossless", "Hi-Res Lossless", "Dolby Atmos" shimmer — confirmed, not claimed; the rest are
/// plain labels.
struct PlayerQualityBadgeView: View {
    let badge: PlaybackQualityBadge
    var isPlaying = true
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let symbolAlpha = AppTheme.foregroundOpacity(badge.shimmers ? 0.7 : 0.45, contrast: colorSchemeContrast)
        let textAlpha = AppTheme.foregroundOpacity(0.45, contrast: colorSchemeContrast)
        HStack(spacing: 4) {
            Image(systemName: badge.playerSymbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(symbolAlpha))
            if badge.shimmers {
                PlayerShimmerText(
                    text: badge.playerLabel,
                    font: .caption.weight(.semibold),
                    baseAlpha: AppTheme.foregroundOpacity(0.55, contrast: colorSchemeContrast),
                    active: isPlaying
                )
            } else {
                Text(badge.playerLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(textAlpha))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityElement(children: .combine)
    }
}

/// A highlight band sweeping the text every three seconds.
struct PlayerShimmerText: View {
    let text: String
    var font: Font = .caption.weight(.semibold)
    var baseAlpha: Double = 0.55
    var active = true

    @Environment(\.prefersReducedMotion) var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var shouldAnimate: Bool { active && !reduceMotion && scenePhase == .active }

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(.white.opacity(baseAlpha))
            .overlay {
                if shouldAnimate {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        GeometryReader { proxy in
                            let width = proxy.size.width
                            let band = width * 0.6
                            let progress =
                                context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3) / 3
                            let center = -band + progress * (width + 2 * band)
                            LinearGradient(
                                stops: [
                                    .init(color: .white.opacity(baseAlpha), location: 0),
                                    .init(color: .white, location: 0.5),
                                    .init(color: .white.opacity(baseAlpha), location: 1)
                                ],
                                startPoint: .leading, endPoint: .trailing
                            )
                            .frame(width: band * 2)
                            .offset(x: center - band)
                        }
                        .mask(Text(text).font(font))
                    }
                }
            }
    }
}

// MARK: - Transport

/// Previous, play/pause, next. `compact` is the landscape player on a phone.
struct PlayerTransportRow: View {
    var isPlaying: Bool
    /// While the stream resolves and buffers, the play glyph would be a lie.
    var isLoading: Bool
    var previousEnabled: Bool
    var nextEnabled: Bool
    var compact = false
    var onPrevious: () -> Void
    var onPlayPause: () -> Void
    var onNext: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @ScaledMetric(relativeTo: .largeTitle) private var compactSkip: CGFloat = 30
    @ScaledMetric(relativeTo: .largeTitle) private var regularSkip: CGFloat = 32
    @ScaledMetric(relativeTo: .largeTitle) private var compactPlay: CGFloat = 40
    @ScaledMetric(relativeTo: .largeTitle) private var regularPlay: CGFloat = 48

    var body: some View {
        let skip: CGFloat = compact ? compactSkip : regularSkip
        let play: CGFloat = compact ? compactPlay : regularPlay
        let touch: CGFloat = compact ? 64 : 80
        let disabledAlpha = colorSchemeContrast == .increased ? 0.55 : 0.3
        HStack(spacing: 0) {
            Button {
                Haptics.shared.play(.skipPrevious)
                onPrevious()
            } label: {
                Image(systemName: AppSymbol.previous).font(.system(size: skip)).frame(
                    width: touch * 0.75, height: touch)
            }
            .disabled(!previousEnabled)
            .opacity(previousEnabled ? 1 : disabledAlpha)
            .accessibilityLabel(tr(.widgetPrevious))
            .accessibilityIdentifier("nowPlaying.previous")
            Spacer(minLength: 0)
            ZStack {
                if isLoading {
                    ProgressView().controlSize(.large).tint(.white)
                } else {
                    Button {
                        Haptics.shared.play(isPlaying ? .pause : .resume)
                        onPlayPause()
                    } label: {
                        Image(systemName: isPlaying ? AppSymbol.pause : AppSymbol.play)
                            .font(.system(size: play))
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                            .frame(width: touch, height: touch)
                    }
                    .accessibilityLabel(isPlaying ? tr(.pause) : tr(.play))
                    .accessibilityIdentifier("nowPlaying.playPause")
                }
            }
            .frame(width: touch, height: touch)
            Spacer(minLength: 0)
            Button {
                Haptics.shared.play(.skipNext)
                onNext()
            } label: {
                Image(systemName: AppSymbol.next).font(.system(size: skip)).frame(width: touch * 0.75, height: touch)
            }
            .disabled(!nextEnabled)
            .opacity(nextEnabled ? 1 : disabledAlpha)
            .accessibilityLabel(tr(.widgetNext))
            .accessibilityIdentifier("nowPlaying.next")
        }
        // Two 108 pt center intervals plus the two outer half-buttons.
        .frame(maxWidth: 216 + touch * 0.75)
        .buttonStyle(PlayerGlyphButtonStyle())
        .foregroundStyle(.white)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: previousEnabled)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: nextEnabled)
    }
}

/// A glyph that dips when pressed, with a soft disc behind it, as Apple Music's transport does.
struct PlayerGlyphButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Circle()
                    .fill(Color.white.opacity(configuration.isPressed ? 0.12 : 0))
                    .padding(6)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.86 : 1)
            .animation(
                reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.6), value: configuration.isPressed
            )
            .contentShape(Rectangle())
    }
}
