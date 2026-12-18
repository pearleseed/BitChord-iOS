import AppIntents
import SwiftUI
import WidgetKit

struct WidgetArtworkThumbnail: View {
    var art: WidgetArt?
    var size: CGFloat
    var cornerRadius: CGFloat

    var body: some View {
        Group {
            if let art {
                Image(uiImage: art.cover)
                    .resizable()
                    .widgetDesaturatedArtwork()
                    .scaledToFill()
            } else {
                WidgetPlaceholderArt()
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}

extension View {
    @ViewBuilder
    fileprivate func widgetAccessoryContainerBackground(_ canvas: WidgetCanvas) -> some View {
        if canvas == .widgetKit {
            containerBackground(.clear, for: .widget)
        } else {
            self
        }
    }
}

/// The 4×4 (`systemLarge`) widget: expanded art with track metadata and full playback controls.
struct LargeWidgetView: View {
    var snapshot: NowPlayingSnapshot?
    var art: WidgetArt?
    var canvas: WidgetCanvas = .widgetKit

    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground

    static let band: CGFloat = 148

    var body: some View {
        let face = WidgetFace(snapshot)
        let usesFullBleedArt = renderingMode == .fullColor && showsBackground
        let textColor: Color = usesFullBleedArt ? .white : .primary
        let album = snapshot?.albumName?.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            if !usesFullBleedArt {
                HStack {
                    Spacer(minLength: 0)
                    WidgetArtworkThumbnail(art: art, size: 144, cornerRadius: 22)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
            }
            metadataAndControls(face: face, album: album, textColor: textColor)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .widgetBackground(canvas) {
            if usesFullBleedArt {
                WidgetCoverBackdrop(art: art, band: Self.band)
            } else {
                Color.clear
            }
        }
        .widgetURL(SharedConstants.openPlayerURL)
    }

    private func metadataAndControls(face: WidgetFace, album: String?, textColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(face.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(textColor)
                    .lineLimit(2)
                if face.hasTrack, let artist = face.artist {
                    Text(artist)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(textColor.opacity(0.8))
                        .lineLimit(1)
                }
                if face.hasTrack, let album, !album.isEmpty {
                    Text(album)
                        .font(.caption)
                        .foregroundStyle(textColor.opacity(0.68))
                        .lineLimit(1)
                }
            }
            HStack(spacing: 0) {
                WidgetControl(
                    intent: ToggleLikeIntent(), symbol: face.likeSymbol, label: face.likeLabel,
                    opacity: face.opacity(.like), isLive: face.hasTrack, font: .body.weight(.semibold),
                    height: 44, fillsWidth: false, accented: true)
                Spacer(minLength: 0)
                WidgetControl(
                    intent: PreviousTrackIntent(), symbol: "backward.fill", label: SharedStrings.widgetPrevious,
                    opacity: face.opacity(.previous), isLive: face.hasTrack,
                    font: .title3.weight(.semibold), height: 44, fillsWidth: false)
                Spacer(minLength: 0)
                WidgetControl(
                    intent: TogglePlaybackIntent(), symbol: face.toggleSymbol, label: face.toggleLabel,
                    opacity: face.opacity(.togglePlayPause), isLive: face.hasTrack,
                    font: .title2.weight(.semibold), height: 44, fillsWidth: false, accented: true)
                Spacer(minLength: 0)
                WidgetControl(
                    intent: NextTrackIntent(), symbol: "forward.fill", label: SharedStrings.widgetNext,
                    opacity: face.opacity(.next), isLive: face.hasTrack,
                    font: .title3.weight(.semibold), height: 44, fillsWidth: false)
                Spacer(minLength: 0)
                WidgetControl(
                    intent: ToggleShuffleIntent(), symbol: "shuffle", label: face.shuffleLabel,
                    opacity: face.opacity(.shuffle), isLive: face.hasTrack, font: .body.weight(.semibold),
                    height: 44, fillsWidth: false,
                    isOn: face.hasTrack && face.shuffleEnabled,
                    accented: face.hasTrack && face.shuffleEnabled)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
    }
}

/// Lock Screen accessory widget covering circular, rectangular, and inline families.
struct NowPlayingAccessoryView: View {
    var snapshot: NowPlayingSnapshot?
    var canvas: WidgetCanvas = .widgetKit
    var familyOverride: WidgetFamily?

    @Environment(\.widgetFamily) private var environmentFamily

    var body: some View {
        let face = WidgetFace(snapshot)
        let family = familyOverride ?? environmentFamily
        let symbol = face.hasTrack ? (face.isPlaying ? "waveform" : "play.fill") : "music.note"

        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: symbol)
                        .font(.title3.weight(.semibold))
                        .widgetAccentable()
                }
                .accessibilityLabel(face.title)
            case .accessoryInline:
                Label(face.pillTitle, systemImage: face.hasTrack && face.isPlaying ? "waveform" : "music.note")
            default:
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: face.hasTrack && face.isPlaying ? "waveform" : "music.note")
                            .font(.caption.weight(.semibold))
                            .widgetAccentable()
                        Text(face.title)
                            .font(.headline)
                            .lineLimit(1)
                    }
                    if face.hasTrack, let artist = face.artist {
                        Text(artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(SharedStrings.appName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .widgetAccessoryContainerBackground(canvas)
        .widgetURL(SharedConstants.openPlayerURL)
    }
}
