import BitChordCore
import Downloads
import NetworkLibrary
import SwiftUI

// MARK: - Artists

/// A round avatar with the person glyph behind whatever cover the artist's first track has.
private struct ArtistAvatar: View {
    let song: Song?
    var glyphSize: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Color.accentColor.opacity(0.18))
            Image(systemName: "person.fill")
                .font(.system(size: glyphSize))
                .foregroundStyle(Color.accentColor)
            if song?.thumbnailUrl != nil {
                LocalArtwork(song: song, pixels: ArtworkSize.card, cornerRadius: 0)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            }
        }
        .accessibilityHidden(true)
    }
}

struct LocalArtistRow: View {
    let artist: LocalArtistGroup
    let onTap: () -> Void
    let onHold: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ArtistAvatar(song: artist.songs.first { $0.thumbnailUrl != nil }, glyphSize: 22)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(artist.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(L10n.songCountPlural(artist.songs.count))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "play.fill")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, AppTheme.gutter)
        .padding(.vertical, 10)
        .modifier(TapAndHold(onTap: onTap, onHold: onHold))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("artistRow")
    }
}

struct LocalArtistCard: View {
    let artist: LocalArtistGroup
    let onTap: () -> Void
    let onHold: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ArtistAvatar(song: artist.songs.first { $0.thumbnailUrl != nil }, glyphSize: 40)
                .aspectRatio(1, contentMode: .fit)
                .padding(.horizontal, 8)
            Text(artist.name)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .padding(.top, 8)
            Text(L10n.songCountPlural(artist.songs.count))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .multilineTextAlignment(.center)
        .padding(4)
        .modifier(TapAndHold(onTap: onTap, onHold: onHold))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("artistCard")
    }
}

// MARK: - Albums

/// "Playlist · 12 songs", "Artist · 12 songs" or just "12 songs" (AlbumRow's credit line). A
/// playlist's tracks are off forty different releases, so the first one's artist is not a credit
/// for it — the kind of thing it is says more, and is true.
func albumCredit(_ album: LocalAlbumGroup) -> String {
    let count = L10n.songCountPlural(album.songs.count)
    if album.playlist { return L10n.playlist + " · " + count }
    if !album.artist.isEmpty, album.artist != album.title { return album.artist + " · " + count }
    return count
}

/// A release's cover, with a glyph standing in when there isn't one (CollectionArtwork). Drawn
/// behind the image, so a cover that loads late replaces the glyph without the row changing size.
struct CollectionArtwork: View {
    let album: LocalAlbumGroup
    var cornerRadius: CGFloat = 8
    var glyphSize: CGFloat = 26
    var pixels = ArtworkSize.row

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.secondary.opacity(0.18))
            Image(systemName: album.playlist ? "music.note.list" : "square.stack.fill")
                .font(.system(size: glyphSize))
                .foregroundStyle(.secondary)
            if let cover = album.thumbnailUrl {
                ArtworkImage(cover, pixels: pixels, cornerRadius: cornerRadius)
            } else if let first = album.songs.first, first.thumbnailUrl != nil || isRemote(first) {
                // Albums grouped off tags have no cover of their own; the first track's picture
                // stands in until the real one exists.
                LocalArtwork(song: first, pixels: pixels, cornerRadius: cornerRadius)
            }
        }
        .accessibilityHidden(true)
    }

    private func isRemote(_ song: Song) -> Bool {
        SmbConfig.isSmbId(song.videoId) || WebDavConfig.isWebDavId(song.videoId)
    }
}

struct LocalAlbumRow: View {
    let album: LocalAlbumGroup
    var selected = false
    let onTap: () -> Void
    let onHold: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            CollectionArtwork(album: album)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text(albumCredit(album))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: selected ? "checkmark.circle.fill" : "play.fill")
                .font(.system(size: selected ? 18 : 14))
                .foregroundStyle(selected ? Color.accentColor : .secondary)
                .accessibilityLabel(selected ? L10n.selected : "")
                .accessibilityHidden(!selected)
        }
        .padding(.horizontal, AppTheme.gutter)
        .padding(.vertical, 10)
        .background(
            selected ? Color.accentColor.opacity(0.14) : .clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .modifier(TapAndHold(onTap: onTap, onHold: onHold))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("albumRow")
    }
}

struct LocalAlbumCard: View {
    let album: LocalAlbumGroup
    var selected = false
    let onTap: () -> Void
    let onHold: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CollectionArtwork(album: album, cornerRadius: 12, glyphSize: 36, pixels: ArtworkSize.card)
                .aspectRatio(1, contentMode: .fit)
            Text(album.title)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .padding(.top, 8)
            Text(albumCredit(album))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(4)
        .background(
            selected ? Color.accentColor.opacity(0.14) : .clear,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .modifier(TapAndHold(onTap: onTap, onHold: onHold))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("albumCard")
    }
}
