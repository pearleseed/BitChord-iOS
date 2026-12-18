import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// Lock Screen banner and Dynamic Island Live Activity for an active Listen Together party.
struct PartyLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PartyLiveActivityAttributes.self) { context in
            PartyLockScreenLiveActivityView(context: context)
                .widgetURL(SharedConstants.openListenTogetherURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.attributes.roomCode, systemImage: "person.2.wave.2.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Label("\(context.state.memberCount)", systemImage: "person.2.fill")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(displayTrackTitle(for: context))
                            .font(.headline)
                            .lineLimit(1)
                        if !context.state.artistName.isEmpty {
                            Text(context.state.artistName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 20) {
                        Button(intent: TogglePlaybackIntent()) {
                            Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title3.weight(.semibold))
                                .frame(width: 44, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            context.state.isPlaying ? SharedStrings.widgetPause : SharedStrings.widgetPlay
                        )

                        Button(intent: NextTrackIntent()) {
                            Image(systemName: "forward.fill")
                                .font(.body.weight(.semibold))
                                .frame(width: 44, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(SharedStrings.widgetNext)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isPlaying ? "waveform" : "person.2.wave.2.fill")
                    .foregroundStyle(Color.accentColor)
            } compactTrailing: {
                Text("\(context.state.memberCount)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            } minimal: {
                Image(systemName: "person.2.wave.2.fill")
                    .foregroundStyle(Color.accentColor)
            }
            .widgetURL(SharedConstants.openListenTogetherURL)
        }
    }

    private func displayTrackTitle(for context: ActivityViewContext<PartyLiveActivityAttributes>) -> String {
        let trimmed = context.state.trackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? SharedStrings.widgetNothingPlayed : trimmed
    }
}

private struct PartyLockScreenLiveActivityView: View {
    let context: ActivityViewContext<PartyLiveActivityAttributes>

    var body: some View {
        let trackTitle = context.state.trackTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trackTitle.isEmpty ? SharedStrings.widgetNothingPlayed : trackTitle
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "person.2.wave.2.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(SharedStrings.listenTogether)
                    .font(.subheadline.weight(.semibold))
                Text(context.attributes.roomCode)
                    .font(.caption.weight(.bold).monospaced())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.10), in: Capsule())
                Spacer(minLength: 8)
                Label("\(context.state.memberCount)", systemImage: "person.2.fill")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                    if context.isStale {
                        Label("Syncing…", systemImage: "arrow.trianglehead.2.clockwise")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !context.state.artistName.isEmpty {
                        Text(context.state.artistName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    Button(intent: TogglePlaybackIntent()) {
                        Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.body.weight(.semibold))
                            .frame(width: 38, height: 38)
                            .background(Color.primary.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        context.state.isPlaying ? SharedStrings.widgetPause : SharedStrings.widgetPlay
                    )

                    Button(intent: NextTrackIntent()) {
                        Image(systemName: "forward.fill")
                            .font(.callout.weight(.semibold))
                            .frame(width: 38, height: 38)
                            .background(Color.primary.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(SharedStrings.widgetNext)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .activitySystemActionForegroundColor(.primary)
    }
}
