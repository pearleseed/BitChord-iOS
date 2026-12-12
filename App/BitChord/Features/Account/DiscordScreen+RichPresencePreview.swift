import BitChordCore
import Integrations
import SwiftUI

/// The card as Discord will draw it: heading, sleeve, title and artist (whichever leads is bold),
/// an optional quality line, the countdown, and up to two buttons. Deliberately not built from the
/// app's own row pieces — it is a picture of another app's UI. The buttons work, so it doubles as a
/// way to check the links land.
struct RichPresencePreview: View {
    @Environment(AppSettings.self) var settings
    @Environment(PlayerController.self) var player
    @Environment(\.openURL) private var openURL

    var body: some View {
        let song = player.currentSong
        let useDetails = settings.discordUseDetails
        let quality = DiscordCard.audioQualityLine(player.stats, enabled: settings.discordShowAudioQuality)
        VStack(alignment: .leading, spacing: 0) {
            Text(DiscordCard.heading(settings))
                .font(.caption2.weight(.bold))
                .foregroundStyle(.primary)
            HStack(alignment: .top, spacing: 12) {
                ArtworkImage(song: song, pixels: ArtworkSize.card, cornerRadius: 6)
                    .frame(width: 84, height: 84)
                VStack(alignment: .leading, spacing: 0) {
                    // Discord bolds whichever line `status_display_type` names — the one it also
                    // repeats next to the name in a member list — which is the whole point of
                    // "Lead with the song".
                    Text(song?.title ?? L10n.widgetPreviewTitle)
                        .font(.system(size: 15, weight: useDetails ? .bold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(song?.artist ?? L10n.widgetPreviewArtist)
                        .font(.system(size: 14, weight: useDetails ? .regular : .bold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let quality {
                        Text(quality)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    DiscordProgressLine()
                        .padding(.top, 8)
                }
            }
            .padding(.top, 12)
            if settings.discordButton1Visible {
                PresenceButton(
                    label: DiscordCard.buttonLabel(
                        settings.discordButton1Text,
                        fallback: DiscordPresenceClient.defaultButton1, song: song),
                    enabled: song != nil
                ) {
                    if let song, let url = URL(string: DiscordPresenceClient.watchURL(for: song)) { openURL(url) }
                }
                .padding(.top, 12)
            }
            if settings.discordButton2Visible {
                PresenceButton(
                    label: DiscordCard.buttonLabel(
                        settings.discordButton2Text,
                        fallback: DiscordPresenceClient.defaultButton2, song: song),
                    enabled: true
                ) {
                    if let url = URL(string: DiscordPresenceClient.projectURL) { openURL(url) }
                }
                .padding(.top, 8)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Elapsed and total either side of a plain 4 pt track, like Discord's own bar. Its own view so
/// the position's four-a-second ticks redraw only this.
private struct DiscordProgressLine: View {
    @Environment(PlayerController.self) var player

    var body: some View {
        let positionMs = Int64(player.position * 1000)
        let durationMs = Int64(player.duration * 1000)
        VStack(spacing: 4) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.systemGray4))
                    Capsule().fill(Color.accentColor)
                        .frame(
                            width: proxy.size.width
                                * DiscordCard.progress(positionMs: positionMs, durationMs: durationMs))
                }
            }
            .frame(height: 4)
            HStack {
                Text(DiscordCard.clock(positionMs))
                Spacer()
                Text(DiscordCard.clock(durationMs))
            }
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(DiscordCard.clock(positionMs)) / \(DiscordCard.clock(durationMs))")
    }
}

/// Discord's flat, full-width secondary button.
private struct PresenceButton: View {
    let label: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(Color.primary.opacity(enabled ? 1 : 0.5))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(
                    Color(.systemGray4).opacity(enabled ? 0.9 : 0.4),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
