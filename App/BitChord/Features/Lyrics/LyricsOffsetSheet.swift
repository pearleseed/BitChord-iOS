import BitChordCore
import Lyrics
import SwiftUI

/// Positive offsets delay the highlighted lyric relative to playback.
@MainActor
struct LyricsOffsetControl {
    let settings: AppSettings

    var offsetMs: Int { settings.lyricsOffsetMs }
    var readout: String { LyricsOffset.formatted(offsetMs, locale: LanguageBundle.locale) }
    var canDecrease: Bool { LyricsOffset.canDecrease(offsetMs) }
    var canIncrease: Bool { LyricsOffset.canIncrease(offsetMs) }
    var canReset: Bool { offsetMs != 0 }
    var fraction: Double { Double(LyricsOffset.fraction(forOffset: offsetMs)) }

    func decrease() { settings.lyricsOffsetMs = LyricsOffset.decreased(offsetMs) }
    func increase() { settings.lyricsOffsetMs = LyricsOffset.increased(offsetMs) }
    func reset() { settings.lyricsOffsetMs = 0 }
    /// The slider snaps to the buttons' 100 ms step.
    func setFraction(_ fraction: Double) {
        let snapped = LyricsOffset.offset(forFraction: Float(fraction))
        if snapped != offsetMs { settings.lyricsOffsetMs = snapped }
    }
}

/// Adjusts the timing of all synced lyrics.
struct LyricsOffsetSheet: View {
    @Environment(AppSettings.self) private var settings

    @ScaledMetric(relativeTo: .title3) private var titleSize: CGFloat = 19

    var body: some View {
        let control = LyricsOffsetControl(settings: settings)
        VStack(spacing: 0) {
            Text(tr(.lyricsOffset))
                .font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            Text(tr(.lyricsOffsetDescription))
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
                .padding(.top, 3)
                .padding(.bottom, 14)

            VStack(spacing: 8) {
                Text(control.readout)
                    .font(.system(.title, design: .default, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText(value: Double(control.offsetMs)))
                    .animation(.snappy, value: control.offsetMs)
                    .accessibilityIdentifier("lyricsOffset.readout")
                HStack(spacing: 8) {
                    OffsetStepButton(label: "−", accessibility: tr(.decreaseLyricsOffset), enabled: control.canDecrease)
                    {
                        Haptics.shared.play(.select)
                        control.decrease()
                    }
                    .accessibilityIdentifier("lyricsOffset.decrease")
                    Slider(value: Binding(get: { control.fraction }, set: { control.setFraction($0) }), in: 0...1)
                        .tint(.white)
                        .accessibilityLabel(tr(.lyricsOffset))
                        .accessibilityValue(control.readout)
                    OffsetStepButton(label: "+", accessibility: tr(.increaseLyricsOffset), enabled: control.canIncrease)
                    {
                        Haptics.shared.play(.select)
                        control.increase()
                    }
                    .accessibilityIdentifier("lyricsOffset.increase")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .modifier(OffsetSliderCardModifier())

            Button {
                Haptics.shared.play(.tap)
                control.reset()
            } label: {
                Text(tr(.lyricsOffsetReset))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(control.canReset ? 0.9 : 0.35))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .contentShape(Capsule())
            }
            .adaptiveGlassButton(clear: true)
            .disabled(!control.canReset)
            .padding(.top, 12)
            .accessibilityIdentifier("lyricsOffset.reset")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .padding(.bottom, 20)
        .frame(maxWidth: 640)
        .presentationDragIndicator(.visible)
        .lyricsSheetStyle()
        // A container: without this the identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.offsetSheet")
    }
}

private struct OffsetSliderCardModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        if #available(iOS 26.0, *) {
            content.modifier(
                ControlSurface(
                    shape: shape, legacy: .ultraThinMaterial, interactive: false, glassStyle: .clear,
                    clearBackdropOpacity: 0.14))
        } else {
            content.background(.white.opacity(0.05), in: shape)
        }
    }
}

private struct OffsetStepButton: View {
    let label: String
    let accessibility: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            let glyph = Text(label)
                .font(.title2.weight(.regular))
                .foregroundStyle(.white.opacity(enabled ? 0.9 : 0.28))
                .frame(width: 34, height: 34)
            Group {
                if #available(iOS 26.0, *) {
                    glyph.modifier(
                        ControlSurface(
                            shape: Circle(),
                            legacy: .ultraThinMaterial,
                            interactive: enabled,
                            glassStyle: .clear,
                            clearBackdropOpacity: enabled ? 0.16 : 0.06
                        )
                    )
                } else {
                    glyph
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(accessibility)
    }
}
