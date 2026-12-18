import AudioDSP
import BitChordCore
import SwiftUI

// MARK: - Manual bands

/// Seven vertical faders, drawn: a track, a fill from the centre (the value is signed, so +6 and
/// −6 are equal and opposite) and a knob, each taking the touch on the way down.
struct BandSliders: View {
    @Binding var bands: [Float]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(EqualizerMath.bandsHz.enumerated()), id: \.offset) { index, frequencyHz in
                let value = index < bands.count ? bands[index] : 0
                VStack(spacing: 8) {
                    Text(EqualizerMath.formatGain(value))
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(abs(value) < 0.05 ? Color.secondary : Color.accentColor)
                        .lineLimit(1)
                    BandFader(value: value, frequency: EqualizerMath.formatFrequency(frequencyHz)) { updated in
                        var next = bands
                        while next.count <= index { next.append(0) }
                        next[index] = updated
                        bands = next
                    }
                    Text(EqualizerMath.formatFrequency(frequencyHz))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 10)
        // Low to high, left to right, whatever the reading direction.
        .environment(\.layoutDirection, .leftToRight)
    }
}

private struct BandFader: View {
    let value: Float
    let frequency: String
    let onChange: (Float) -> Void

    let height: CGFloat = 150
    private let trackWidth: CGFloat = 5
    private let knobRadius: CGFloat = 10
    private let range = EqualizerMath.rangeDb

    var body: some View {
        GeometryReader { proxy in
            let usable = proxy.size.height - knobRadius * 2
            let centerY = knobRadius + usable / 2
            let knobY = knobRadius + usable * CGFloat(1 - (value / range + 1) / 2)
            let centerX = proxy.size.width / 2
            ZStack {
                Capsule()
                    .fill(Color(uiColor: .tertiarySystemFill))
                    .frame(width: trackWidth, height: usable)
                    .position(x: centerX, y: centerY)
                if abs(value) > 0.05 {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: trackWidth, height: abs(centerY - knobY))
                        .position(x: centerX, y: (centerY + knobY) / 2)
                }
                // The zero line, over the track so it survives a full-scale fill.
                Rectangle()
                    .fill(Color.secondary.opacity(0.6))
                    .frame(width: trackWidth * 2, height: 1)
                    .position(x: centerX, y: centerY)
                EqualizerKnob(radius: knobRadius)
                    .position(x: centerX, y: knobY)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let fraction = (drag.location.y - knobRadius) / max(usable, 1)
                        let snapped = EqualizerMath.gain(atFraction: fraction)
                        guard abs(snapped - value) > 0.001 else { return }
                        // A tick per step; the step at zero is the one people aim for.
                        Haptics.shared.play(.tick)
                        onChange(snapped)
                    }
            )
        }
        .frame(width: 34, height: height)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: "\(frequency) Hz"))
        .accessibilityValue(tr(.loudnessGainDb(EqualizerMath.formatGain(value))))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(EqualizerMath.snapGain(value + 0.5))
            case .decrement: onChange(EqualizerMath.snapGain(value - 0.5))
            @unknown default: break
            }
        }
    }
}

// MARK: - Balance

/// L and R with the trim between them, and a detent at centre: dead centre is where this spends
/// its life, and the one position a drag can't land on by aim alone. Left is left in every
/// language — it is the left speaker.
struct BalanceControl: View {
    @Binding var balance: Float

    private let knobRadius: CGFloat = 10
    private let trackHeight: CGFloat = 5

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(tr(.equalizerBalanceLeft))
                Spacer()
                Text(EqualizerMath.formatBalance(balance))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Text(tr(.equalizerBalanceRight))
            }
            GeometryReader { proxy in
                let usable = proxy.size.width - knobRadius * 2
                let centerY = proxy.size.height / 2
                let centerX = knobRadius + usable / 2
                let knobX = knobRadius + usable * CGFloat(balance + 1) / 2
                ZStack {
                    Capsule()
                        .fill(Color(uiColor: .tertiarySystemFill))
                        .frame(width: usable, height: trackHeight)
                        .position(x: centerX, y: centerY)
                    if abs(balance) > 0.004 {
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: abs(centerX - knobX), height: trackHeight)
                            .position(x: (centerX + knobX) / 2, y: centerY)
                    }
                    EqualizerKnob(radius: knobRadius)
                        .position(x: knobX, y: centerY)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let snapped = EqualizerMath.balance(
                                atFraction: (drag.location.x - knobRadius) / max(usable, 1))
                            guard abs(snapped - balance) > 0.004 else { return }
                            if snapped == 0 && balance != 0 { Haptics.shared.play(.tick) }
                            balance = snapped
                        }
                )
            }
            .frame(height: knobRadius * 2 + 8)
            .accessibilityElement()
            .accessibilityLabel(tr(.equalizerBalance))
            .accessibilityValue(EqualizerMath.formatBalance(balance))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: balance = EqualizerMath.balance(atFraction: CGFloat(balance + 1) / 2 + 0.05)
                case .decrement: balance = EqualizerMath.balance(atFraction: CGFloat(balance + 1) / 2 - 0.05)
                @unknown default: break
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .padding(.vertical, 6)
    }
}

private struct EqualizerKnob: View {
    let radius: CGFloat

    var body: some View {
        if #available(iOS 26.0, *) {
            Circle()
                .fill(Color(uiColor: .systemBackground).opacity(0.32))
                .frame(width: radius * 2, height: radius * 2)
                .modifier(
                    ControlSurface(
                        shape: Circle(),
                        legacy: .ultraThinMaterial,
                        interactive: true,
                        border: Color.primary.opacity(0.18)
                    )
                )
        } else {
            Circle()
                .fill(Color(uiColor: .systemBackground))
                .frame(width: radius * 2, height: radius * 2)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1.5)
        }
    }
}
