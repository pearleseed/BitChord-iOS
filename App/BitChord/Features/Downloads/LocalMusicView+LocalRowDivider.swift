import BitChordCore
import Downloads
import PlaybackQueue
import SwiftUI

/// The hairline between rows, inset to the text (ROW_DIVIDER_INSET).
struct LocalRowDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color(.separator).opacity(0.5))
            .frame(height: 0.5)
            .padding(.leading, AppTheme.gutter + 52 + 14)
            .accessibilityHidden(true)
    }
}

/// DrillDownHeader: back, the release's ⋯, a large cover (or the person glyph for an artist), the
/// name and the track count.
struct DrillDownHeader: View {
    let drill: LocalMusicState.DrillDown
    let onBack: () -> Void
    let onMore: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: onBack) {
                    Image(systemName: "arrow.backward")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.back)
                .accessibilityIdentifier("downloads.drillDown.back")
                Spacer()
                Button(action: onMore) {
                    Image(systemName: AppSymbol.more)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.more)
                .accessibilityIdentifier("downloads.drillDown.more")
            }
            .padding(.leading, 6)
            .padding(.trailing, AppTheme.gutter)
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.secondary.opacity(0.18))
                Image(systemName: drill.artworkUrl == nil ? "person.fill" : "square.stack.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.secondary)
                if let artwork = drill.artworkUrl {
                    ArtworkImage(artwork, pixels: ArtworkSize.card, cornerRadius: 16)
                }
            }
            .frame(width: 188, height: 188)
            .padding(.top, 4)
            .accessibilityHidden(true)
            Text(drill.label)
                .font(.title.bold())
                .lineLimit(1)
                .multilineTextAlignment(.center)
                .padding(.horizontal, AppTheme.gutter)
                .padding(.top, 14)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("downloads.drillDown.title")
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    /// "Artist · 12 tracks" for an artist (no cover), "12 tracks" for a release.
    var subtitle: String {
        let count = L10n.trackCountPlural(drill.songs.count)
        return drill.artworkUrl == nil ? L10n.artist + " · " + count : count
    }
}

/// DrillDownActionRow: the round Shuffle button and the Play pill, on frosted glass.
struct DrillDownActions: View {
    let onShuffle: () -> Void
    let onPlay: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onShuffle) {
                Image(systemName: AppSymbol.shuffle)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 50, height: 50)
                    .background(.regularMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.shuffle)
            .accessibilityIdentifier("downloads.drillDown.shuffle")
            Button(action: onPlay) {
                Label(L10n.play, systemImage: AppSymbol.play)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 32)
                    .frame(minHeight: 50)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("downloads.drillDown.play")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, AppTheme.gutter)
        .padding(.vertical, 10)
        .padding(.bottom, 4)
    }
}
