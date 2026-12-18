import AudioDSP
import BitChordCore
import SwiftUI

// Ports ui/screens/EqualizerScreen.kt.
//
// **Dynamic** is a tone pad: one puck over a dot grid, tilting the spectrum left to right and
// shaping its middle bottom to top, with Broad and Focused choosing how wide each move is.
// **Manual** is the seven-band graphic equaliser with a preset list over it. Both drive the same
// filters (AudioDSP's `EqualizerCurve`), with the automatic preamp taking back any boost.
//
// Left out: Android's "System equalizer" row, which hands the audio session to the device's own
// effect panel. iOS has no such panel for an app to open.

/// The app's own equaliser (`AppRoute.equalizer`, from Settings › Playback › Equalizer).
struct EqualizerScreen: View {
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerController.self) private var player
    @State private var pickingPreset = false

    var body: some View {
        @Bindable var settings = settings
        let enabled = settings.equalizerEnabled
        List {
            SettingsGroup(footer: tr(.equalizerFooter), topSpacing: 8) {
                SettingsToggleRow(
                    symbol: "slider.horizontal.3", title: tr(.equalizer),
                    isOn: Binding(
                        get: { settings.equalizerEnabled },
                        set: { enabled in
                            Haptics.shared.play(enabled ? .toggleOn : .toggleOff)
                            settings.equalizerEnabled = enabled
                        }
                    )
                )
                .accessibilityIdentifier("equalizer.enabled")
            }

            // Off, the whole apparatus below reads as unavailable rather than merely idle: each
            // control is disabled itself, and the block is dimmed.
            Group {
                SettingsGroup(topSpacing: 18) {
                    Picker(tr(.equalizer), selection: $settings.equalizerMode) {
                        ForEach(EqualizerMode.allCases, id: \.self) { mode in
                            Text(mode.settingsLabel).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .sensoryFeedback(.selection, trigger: settings.equalizerMode)
                }

                switch settings.equalizerMode {
                case .dynamic: dynamicSections
                case .manual: manualSections
                }

                SettingsGroup(header: tr(.equalizerBalance), footer: tr(.equalizerBalanceFooter)) {
                    BalanceControl(balance: $settings.equalizerBalance)
                }

                // A stream that never reaches the app's tap (Dolby Atmos passthrough, or a tap the
                // system refused) has no samples for a filter to touch. Said plainly rather than
                // left as a control that answers every touch and changes no sound.
                if player.signalPath == .spatialPassthrough || player.signalPath == .unprocessed {
                    SettingsGroup(footer: tr(.equalizerBitstreamFooter)) {
                        SettingsRow(
                            symbol: "exclamationmark.triangle", title: tr(.equalizerBitstreamTitle),
                            subtitle: tr(.equalizerBitstreamSubtitle))
                    }
                }
            }
            .disabled(!enabled)
            // `.disabled` stops the built-in controls, not the pad's, faders' and balance's own drag gestures.
            .allowsHitTesting(enabled)
            .opacity(enabled ? 1 : 0.38)
            .animation(.easeInOut(duration: 0.22), value: enabled)
        }
        .settingsGroupList()
        .navigationTitle(tr(.equalizer))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $pickingPreset) { presetSheet }
    }

    // MARK: Dynamic

    @ViewBuilder
    private var dynamicSections: some View {
        @Bindable var settings = settings
        SettingsGroup(
            header: tr(.equalizerTone),
            footer: settings.equalizerFocused ? tr(.equalizerFocusedFooter) : tr(.equalizerBroadFooter)
        ) {
            TonePad(tilt: settings.equalizerToneX, contour: settings.equalizerToneY) { horizontal, vertical in
                settings.equalizerToneX = horizontal
                settings.equalizerToneY = vertical
            }
            .listRowSeparator(.hidden)
            ToneReadout(tilt: settings.equalizerToneX, contour: settings.equalizerToneY)
                .alignmentGuide(.listRowSeparatorLeading) { _ in SettingsMetrics.textInset }
            EqualizerChoiceRow(label: tr(.equalizerBroad), selected: !settings.equalizerFocused) {
                settings.equalizerFocused = false
            }
            EqualizerChoiceRow(label: tr(.equalizerFocused), selected: settings.equalizerFocused) {
                settings.equalizerFocused = true
            }
        }
    }

    // MARK: Manual

    @ViewBuilder
    private var manualSections: some View {
        @Bindable var settings = settings
        SettingsGroup {
            SettingsRow(
                symbol: "waveform", title: tr(.equalizerPreset),
                value: EqualizerMath.preset(of: settings.equalizerBands).settingsLabel
            ) {
                pickingPreset = true
            }
        }
        SettingsGroup(header: tr(.equalizerBands), footer: tr(.equalizerBandsFooter)) {
            BandSliders(bands: $settings.equalizerBands)
            SettingsCenteredActionRow(label: tr(.equalizerReset)) {
                Haptics.shared.play(.select)
                settings.equalizerBands = EqualizerPreset.flat.bandsDb
            }
        }
    }

    private var presetSheet: some View {
        let current = EqualizerMath.preset(of: settings.equalizerBands)
        // Custom is a state the bands can be in, not a curve anyone can choose, so it is only
        // listed while it is the one in force.
        let presets = EqualizerPreset.allCases.filter { $0 != .custom || current == .custom }
        return SettingsChoiceSheet(
            title: tr(.equalizerPreset),
            options: presets.map { SettingsChoice(value: $0, label: $0.settingsLabel, selectable: $0 != .custom) },
            selected: current
        ) { preset in
            settings.equalizerBands = preset.bandsDb
        }
    }
}

// MARK: - Tone pad

/// The dot grid and its puck. The puck snaps to whole steps as the finger moves, with a tick at
/// each, and springs between them rather than teleporting. Takes the touch on the way down, so a
/// vertical drag on the pad moves the puck rather than scrolling the page.
private struct TonePad: View {
    let tilt: Int
    let contour: Int
    let onChange: (Int, Int) -> Void

    @Environment(\.prefersReducedMotion) private var reduceMotion
    private let steps = EqualizerMath.toneSteps
    private let puckRadius: CGFloat = 19
    private let dotRadius: CGFloat = 2.5

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    let usableWidth = size.width - puckRadius * 2
                    let usableHeight = size.height - puckRadius * 2
                    let columns = steps * 2
                    for column in 0...columns {
                        for row in 0...columns {
                            // The row and column through dead centre are drawn up, so the origin
                            // is findable without a reading.
                            let onAxis = column == steps || row == steps
                            let center = CGPoint(
                                x: puckRadius + usableWidth * CGFloat(column) / CGFloat(columns),
                                y: puckRadius + usableHeight * CGFloat(row) / CGFloat(columns))
                            let dot = CGRect(
                                x: center.x - dotRadius, y: center.y - dotRadius, width: dotRadius * 2,
                                height: dotRadius * 2)
                            context.fill(Path(ellipseIn: dot), with: .color(.secondary.opacity(onAxis ? 0.55 : 0.3)))
                        }
                    }
                }
                puck
                    .position(puckCenter(in: size))
                    .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.75), value: tilt)
                    .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.75), value: contour)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let step = EqualizerMath.toneStep(at: value.location, in: size, inset: puckRadius)
                        guard step.x != tilt || step.y != contour else { return }
                        Haptics.shared.play(.tick)
                        onChange(step.x, step.y)
                    }
            )
        }
        .frame(height: 230)
        .padding(.vertical, 12)
        // A graph, not text: the tilt axis runs low to high left to right in every language.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel(tr(.equalizerTone))
        .accessibilityValue(
            """
            \(tr(.equalizerTilt)) \(EqualizerMath.signed(tilt)), \(tr(.equalizerContour))\
             \(EqualizerMath.signed(contour))
            """
        )
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onChange(min(tilt + 1, steps), contour)
            case .decrement: onChange(max(tilt - 1, -steps), contour)
            @unknown default: break
            }
        }
        .accessibilityAction(named: Text(verbatim: "\(tr(.equalizerContour)) +")) {
            onChange(tilt, min(contour + 1, steps))
        }
        .accessibilityAction(named: Text(verbatim: "\(tr(.equalizerContour)) −")) {
            onChange(tilt, max(contour - 1, -steps))
        }
    }

    @ViewBuilder
    private var puck: some View {
        if #available(iOS 26.0, *) {
            Circle()
                .fill(Color(uiColor: .systemBackground).opacity(0.28))
                .frame(width: puckRadius * 2, height: puckRadius * 2)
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
                .frame(width: puckRadius * 2, height: puckRadius * 2)
                // A hairline so the puck reads on a dark card, where its shadow can't.
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1.5)
        }
    }

    private func puckCenter(in size: CGSize) -> CGPoint {
        let usableWidth = size.width - puckRadius * 2
        let usableHeight = size.height - puckRadius * 2
        let columns = CGFloat(steps * 2)
        return CGPoint(
            x: puckRadius + usableWidth * CGFloat(tilt + steps) / columns,
            y: puckRadius + usableHeight * CGFloat(steps - contour) / columns)
    }
}

/// The two numbers under the pad: how far it is tilted, and how far contoured.
private struct ToneReadout: View {
    let tilt: Int
    let contour: Int

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "water.waves")
                .accessibilityLabel(tr(.equalizerTilt))
            Text(EqualizerMath.signed(tilt)).monospacedDigit()
            // With the stack's 8 either side, 22 between the pairs (Android ToneReadout).
            Spacer().frame(width: 6)
            Image(systemName: "chart.xyaxis.line")
                .accessibilityLabel(tr(.equalizerContour))
            Text(EqualizerMath.signed(contour)).monospacedDigit()
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A row that is one of a set, ticked when it is the one in force.
private struct EqualizerChoiceRow: View {
    let label: String
    let selected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button {
            guard !selected else { return }
            Haptics.shared.play(.select)
            onSelect()
        } label: {
            HStack {
                Text(label).foregroundStyle(.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsRowButtonStyle())
        // Android's RowDivider starts at the text inset even under these glyph-less rows.
        .alignmentGuide(.listRowSeparatorLeading) { _ in SettingsMetrics.textInset }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
