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

/// DrillDownHeader: back, the release's ⋯ (or offline playlist menu), a large cover (or glyph),
/// the name and the track count.
struct DrillDownHeader: View {
    struct PlaylistActions {
        let canEdit: Bool
        let hasSongs: Bool
        let onPlayNext: () -> Void
        let onAddToQueue: () -> Void
        let onRename: () -> Void
        let onDelete: () -> Void
    }

    let drill: LocalMusicState.DrillDown
    let onBack: () -> Void
    let onMore: () -> Void
    var playlistActions: PlaylistActions?

    private var placeholderSymbol: String {
        switch drill.kind {
        case .artist: return "person.fill"
        case .album: return "square.stack.fill"
        case .playlist: return "music.note.list"
        case .favorites: return "heart.fill"
        }
    }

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
                if let playlistActions {
                    if playlistActions.hasSongs || playlistActions.canEdit {
                        Menu {
                            if playlistActions.hasSongs {
                                Button(
                                    L10n.playNext, systemImage: AppSymbol.playNext, action: playlistActions.onPlayNext
                                )
                                Button(
                                    L10n.addToQueue, systemImage: AppSymbol.addToQueue,
                                    action: playlistActions.onAddToQueue
                                )
                            }
                            if playlistActions.canEdit {
                                if playlistActions.hasSongs { Divider() }
                                Button(L10n.rename, systemImage: "pencil", action: playlistActions.onRename)
                                Button(
                                    L10n.deletePlaylist, systemImage: "trash", role: .destructive,
                                    action: playlistActions.onDelete
                                )
                            }
                        } label: {
                            Image(systemName: AppSymbol.more)
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .accessibilityLabel(L10n.more)
                        .accessibilityIdentifier("downloads.drillDown.more")
                    }
                } else {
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
            }
            .padding(.leading, 6)
            .padding(.trailing, AppTheme.gutter)
            ZStack {
                if drill.kind == .favorites {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.pink.opacity(0.85), Color.red.opacity(0.75)],
                                startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                    Image(systemName: "heart.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.white)
                } else {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.secondary.opacity(0.18))
                    Image(systemName: placeholderSymbol)
                        .font(.system(size: 56))
                        .foregroundStyle(.secondary)
                    if let artwork = drill.artworkUrl {
                        ArtworkImage(artwork, pixels: ArtworkSize.card, cornerRadius: 16)
                    }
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

    /// "Artist · 12 tracks" for an artist, "12 tracks" for an album or playlist.
    var subtitle: String {
        let count = L10n.trackCountPlural(drill.songs.count)
        return drill.kind == .artist ? L10n.artist + " · " + count : count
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
                    .modifier(
                        ControlSurface(shape: Circle(), legacy: .regularMaterial, border: Color.primary.opacity(0.1))
                    )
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
                    .modifier(
                        ControlSurface(shape: Capsule(), legacy: .regularMaterial, border: Color.primary.opacity(0.1))
                    )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("downloads.drillDown.play")
        }
        .modifier(GlassControlGroup())
        .frame(maxWidth: .infinity)
        .padding(.horizontal, AppTheme.gutter)
        .padding(.vertical, 10)
        .padding(.bottom, 4)
    }
}
