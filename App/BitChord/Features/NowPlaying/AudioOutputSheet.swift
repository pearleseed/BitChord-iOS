import AVKit
import PlaybackPolicy
import SwiftUI

/// Shows the active audio route, system volume and a link to the audio pipeline.
struct AudioOutputSheet: View {
    let accountName: String?
    /// The pipeline as it stands, built when the row is tapped.
    let makePipeline: () -> AudioPipeline
    var isPlaying = false

    @Environment(\.dismiss) private var dismiss
    @State private var pipeline: PlayerPipelineSnapshot?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(shownOutputs) { device in
                        OutputRow(device: device, label: PlayerOutputLabel.label(for: device, accountName: accountName))
                    }
                    Spacer().frame(height: 2)
                    SystemVolumeRow()
                    PipelineRow(summary: AudioOutputStatus.shared.current.summary) {
                        pipeline = PlayerPipelineSnapshot(pipeline: makePipeline())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 20)
            }
            .adaptiveScrollEdgeEffect(.top)
            .navigationTitle(tr(.audioOutput))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    closeButton
                }
            }
            .navigationDestination(item: $pipeline) { snapshot in
                AudioPipelineSheet(pipeline: snapshot.pipeline, isPlaying: isPlaying, isPushed: true)
            }
        }
        .presentationDetents([.medium, .large])
        .playerSheetStyle()
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("nowPlaying.outputSheet")
    }

    @ViewBuilder
    private var closeButton: some View {
        if #available(iOS 26.0, *) {
            Button(role: .close) { dismiss() }
                .accessibilityIdentifier("output.close")
        } else {
            Button {
                dismiss()
            } label: {
                Image(systemName: AppSymbol.close)
                    .font(.subheadline.weight(.semibold))
            }
            .accessibilityLabel(tr(.close))
            .accessibilityIdentifier("output.close")
        }
    }

    /// The route's outputs, read live so a route change while the sheet is up shows in its rows
    /// (the player that presents it follows the audio session), or the phone itself before the
    /// session has reported one.
    private var shownOutputs: [AudioRouting.Device] {
        let outputs = AudioOutputStatus.shared.current.outputs
        if !outputs.isEmpty { return outputs }
        return [AudioRouting.Device(id: "phone", portType: .builtInSpeaker, name: "", kind: .phone, isActive: true)]
    }
}

/// The system route picker handles taps across the entire row.
private struct OutputRow: View {
    let device: AudioRouting.Device
    let label: String

    var body: some View {
        HStack(spacing: 13) {
            Image(systemName: PlayerOutputLabel.symbol(for: device.kind))
                .font(.headline.weight(.medium))
                .foregroundStyle(.white.opacity(device.isActive ? 1 : 0.7))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white.opacity(device.isActive ? 0.16 : 0.08)))
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.body.weight(device.isActive ? .semibold : .regular))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if device.isActive {
                    Text(tr(.audioOutputPlaying))
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            Spacer(minLength: 0)
            if device.isActive {
                Image(systemName: AppSymbol.check)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(
                Color.white.opacity(device.isActive ? 0.1 : 0.05))
        )
        // Nearly transparent rather than hidden: a hidden view takes no touches.
        .overlay { PlayerRoutePicker(invisible: true) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("output.route")
    }
}

/// The system's route picker, stretched over whatever it sits on so the whole row is the button.
struct PlayerRoutePicker: UIViewRepresentable {
    /// Draws no glyph of its own, for covering a row that already says what it is.
    var invisible = false

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = invisible ? .clear : .white
        picker.activeTintColor = invisible ? .clear : .white
        return picker
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

/// Drills into the audio pipeline. Its subtitle is what's actually leaving the phone, read live,
/// so the row says it before anyone taps in for the rest of the chain.
private struct PipelineRow: View {
    let summary: String
    let action: () -> Void

    var body: some View {
        Button(
            action: {
                Haptics.shared.play(.select)
                action()
            },
            label: {
                HStack(spacing: 13) {
                    Image(systemName: "waveform")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(tr(.audioPipeline))
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.85))
                        Text(summary)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: AppSymbol.chevronRight)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.35))
                        .flipsForRightToLeftLayoutDirection(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.05)))
                .contentShape(Rectangle())
            }
        )
        .buttonStyle(.plain)
        .accessibilityIdentifier("output.pipeline")
    }
}

/// The phone's media volume in the sheet: one speaker glyph and the system's slider, in a card
/// like the rows above it.
private struct SystemVolumeRow: View {
    @State private var volume = PlayerVolumeModel()
    @Environment(\.prefersReducedMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            Image(
                systemName: volume.level <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                variableValue: volume.level
            )
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .symbolEffectsRemoved(reduceMotion)
            .font(.body)
            .foregroundStyle(.white.opacity(volume.dragging ? 0.9 : 0.6))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: volume.dragging)
            .frame(width: 24)
            .accessibilityHidden(true)
            PlayerVolumeSlider(model: volume)
                .frame(height: 32)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.05)))
    }
}
