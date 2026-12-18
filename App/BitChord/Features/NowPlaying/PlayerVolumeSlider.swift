import AVFoundation
import MediaPlayer
import Observation
import SwiftUI

// MARK: - Model

/// The phone's media volume, as a value the player can draw itself.
///
/// iOS lets an app move the system volume only through `MPVolumeView`'s own slider, so that view
/// stays on screen, invisible, as the driver: this model sets its slider and reads the level back
/// from `AVAudioSession.outputVolume` (the hardware buttons) and from the slider (AirPlay routes).
@MainActor
@Observable
final class PlayerVolumeModel {
    /// The level shown, 0 ... 1.
    private(set) var level: Double
    /// A finger is on the bar; the level then follows the finger, not the system.
    private(set) var dragging = false

    @ObservationIgnored private weak var slider: UISlider?
    @ObservationIgnored private var sliderObservation: NSKeyValueObservation?
    @ObservationIgnored private var outputObservation: NSKeyValueObservation?
    @ObservationIgnored private var edge: Edge?

    private enum Edge { case low, high }

    /// What one VoiceOver increment moves the volume by, as the system's own steps do.
    static let accessibilityStep = 1.0 / 16

    init(session: AVAudioSession = .sharedInstance()) {
        level = Self.clamped(Double(session.outputVolume))
        outputObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            Task { @MainActor in self?.systemChanged(Double(value)) }
        }
    }

    static func clamped(_ value: Double) -> Double { min(max(value, 0), 1) }

    /// The driver view built (or rebuilt, on a route change) its slider.
    func attach(_ slider: UISlider?) {
        guard slider !== self.slider else { return }
        self.slider = slider
        sliderObservation = slider?.observe(\.value, options: [.new]) { [weak self] _, change in
            guard let value = change.newValue else { return }
            Task { @MainActor in self?.systemChanged(Double(value)) }
        }
        if let slider { systemChanged(Double(slider.value)) }
    }

    /// The system volume moved on its own. Ignored mid-drag, or the bar would fight the finger.
    func systemChanged(_ value: Double) {
        guard !dragging else { return }
        level = Self.clamped(value)
    }

    /// The finger is at `fraction` of the bar.
    func drag(to fraction: Double) {
        dragging = true
        let target = Self.clamped(fraction)
        let reached: Edge? = target <= 0 ? .low : (target >= 1 ? .high : nil)
        if let reached, reached != edge { Haptics.shared.play(.tick) }
        edge = reached
        apply(target)
    }

    func endDrag() {
        dragging = false
        edge = nil
    }

    /// One accessibility increment (or decrement) up or down.
    func step(by delta: Double) {
        apply(Self.clamped(level + delta))
    }

    private func apply(_ value: Double) {
        level = value
        guard let slider else { return }
        slider.value = Float(value)
        slider.sendActions(for: .valueChanged)
    }
}

// MARK: - Bar

/// The volume bar: the scrubber's own hairline capsule, thickening under the finger, so the two
/// bars on the player read as one design. The system volume view that does the actual work sits
/// invisibly behind it.
struct PlayerVolumeSlider: View {
    let model: PlayerVolumeModel
    var idleHeight: CGFloat = 7
    /// A finger landed on the bar (true) or let go of it (false).
    var onDraggingChange: (Bool) -> Void = { _ in }

    var body: some View {
        PlayerThinSlider(
            value: model.level,
            onChange: { fraction in
                let began = !model.dragging
                model.drag(to: fraction)
                if began { onDraggingChange(true) }
            },
            onEnd: finish,
            onCancel: finish,
            idleHeight: idleHeight
        )
        .background {
            PlayerVolumeDriver(model: model)
                .frame(width: 44, height: 44)
                .opacity(0.011)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onDisappear {
            if model.dragging { finish() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr(.audioVolume))
        .accessibilityValue(model.level.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.step(by: PlayerVolumeModel.accessibilityStep)
            case .decrement: model.step(by: -PlayerVolumeModel.accessibilityStep)
            @unknown default: break
            }
        }
    }

    private func finish() {
        model.endDrag()
        onDraggingChange(false)
    }
}

/// The system's volume view, kept on screen at near-zero opacity: its slider only drives the real
/// volume while it lives in a window, and the view also keeps the system volume HUD from covering
/// the player while the bar is in use.
private struct PlayerVolumeDriver: UIViewRepresentable {
    let model: PlayerVolumeModel

    func makeUIView(context: Context) -> PlayerVolumeDriverView {
        let view = PlayerVolumeDriverView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        view.onSliderChange = { [weak model] slider in model?.attach(slider) }
        return view
    }

    func updateUIView(_ view: PlayerVolumeDriverView, context: Context) {}
}

/// MPVolumeView builds its own slider, and builds it again on a route change, so every layout
/// reports the slider it holds now.
final class PlayerVolumeDriverView: MPVolumeView {
    var onSliderChange: @MainActor (UISlider?) -> Void = { _ in }
    private weak var reported: UISlider?

    override func layoutSubviews() {
        super.layoutSubviews()
        let slider = subviews.compactMap { $0 as? UISlider }.first
        guard slider !== reported else { return }
        reported = slider
        onSliderChange(slider)
    }
}

// MARK: - Row

/// The system volume between its two speaker glyphs. The glyphs follow the level the way Apple
/// Music's do — muted at zero, filling its waves as the volume rises — and brighten while the bar
/// is held.
struct PlayerVolumeRow: View {
    var onDraggingChange: (Bool) -> Void = { _ in }

    @State private var model = PlayerVolumeModel()
    @Environment(\.prefersReducedMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let level = model.level
        let resting = AppTheme.foregroundOpacity(0.5, contrast: colorSchemeContrast)
        HStack(spacing: 10) {
            Image(systemName: level <= 0.001 ? "speaker.slash.fill" : "speaker.fill")
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .frame(width: 20)
            PlayerVolumeSlider(model: model, idleHeight: 6, onDraggingChange: onDraggingChange)
                .frame(height: 32)
                .accessibilityIdentifier("nowPlaying.volume")
            Image(systemName: "speaker.wave.3.fill", variableValue: level)
                .symbolEffect(.bounce, value: level >= 1)
                .frame(width: 24)
        }
        .symbolEffectsRemoved(reduceMotion)
        .font(.footnote)
        .foregroundStyle(.white.opacity(model.dragging ? 0.9 : resting))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.dragging)
        .accessibilityElement(children: .contain)
    }
}
