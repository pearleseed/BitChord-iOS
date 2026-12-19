import BitChordCore
import CryptoKit
import ImageIO
import SwiftUI
import Theming
import UIKit
import os

/// A remote cover, sized for where it is drawn (Core's ``Artwork/resized(_:to:)``), with a
/// placeholder while it loads and when there is none.
///
/// The view is exactly the box its caller gives it, whatever the image's shape: the backing plate
/// takes the proposed size and the picture is laid over it, so a 16:9 video thumbnail can never
/// widen the layout. (Drawn as the ZStack's own child, a `scaledToFill` image reported its filled
/// width as the stack's, and the stack — clip and all — grew past the caller's frame.)
///
/// `contentMode` is Compose's `contentScale` on the matching AsyncImage: `.fill` for Crop, which
/// is Coil's own default and what every Android surface uses — page headers, shelf cards, back
/// drops, the list rows and the mini player, where a widescreen video thumbnail is centre-cropped
/// into its fixed square box.
struct ArtworkImage: View {
    let url: URL?
    /// The box's long edge in pixels, which the cover is decoded to; nil decodes it whole.
    var pixels: Int?
    var cornerRadius: CGFloat = AppTheme.artCorner
    var placeholderSymbol: String = AppSymbol.musicNote
    var contentMode: ContentMode = .fill
    var onImage: ((URL, UIImage) -> Void)?

    @State var image: UIImage?
    @State private var loadedURL: URL?

    /// A raw artwork string, resized to `pixels` on its long edge.
    init(
        _ raw: String?, pixels: Int, cornerRadius: CGFloat = AppTheme.artCorner,
        placeholderSymbol: String = AppSymbol.musicNote,
        contentMode: ContentMode = .fill
    ) {
        self.url = Artwork.resized(raw, to: pixels).flatMap(URL.init(string:))
        self.pixels = pixels
        self.cornerRadius = cornerRadius
        self.placeholderSymbol = placeholderSymbol
        self.contentMode = contentMode
    }

    /// A song's cover, resized to `pixels`.
    init(
        song: Song?, pixels: Int, cornerRadius: CGFloat = AppTheme.artCorner, contentMode: ContentMode = .fill,
        onImage: ((URL, UIImage) -> Void)? = nil
    ) {
        self.init(song?.thumbnailUrl, pixels: pixels, cornerRadius: cornerRadius, contentMode: contentMode)
        self.onImage = onImage
    }

    init(
        url: URL?, pixels: Int? = nil, cornerRadius: CGFloat = AppTheme.artCorner,
        placeholderSymbol: String = AppSymbol.musicNote,
        contentMode: ContentMode = .fill
    ) {
        self.url = url
        self.pixels = pixels
        self.cornerRadius = cornerRadius
        self.placeholderSymbol = placeholderSymbol
        self.contentMode = contentMode
    }

    /// An already-decoded cover: tests (and previews) draw it without the async loader, so a
    /// render can be inspected synchronously.
    init(image: UIImage, cornerRadius: CGFloat = AppTheme.artCorner, contentMode: ContentMode = .fill) {
        self.url = nil
        self.cornerRadius = cornerRadius
        self.placeholderSymbol = AppSymbol.musicNote
        self.contentMode = contentMode
        _image = State(initialValue: image)
        _loadedURL = State(initialValue: nil)
        _keepsImage = State(initialValue: true)
    }

    @State private var keepsImage = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // The plate sets the size; everything else is an overlay proposed that same size.
        Rectangle()
            .fill(Color(.secondarySystemFill))
            .overlay {
                if let shown = currentImage {
                    Image(uiImage: shown)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .transition(.opacity)
                } else {
                    Image(systemName: placeholderSymbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .task(id: url) {
                guard let url else {
                    if !keepsImage { image = nil }
                    return
                }
                if loadedURL == url, let image {
                    onImage?(url, image)
                    return
                }
                let fetched = await ArtworkImageCache.shared.image(for: url, pixels: pixels)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    image = fetched
                    loadedURL = url
                }
                if let fetched { onImage?(url, fetched) }
            }
    }

    /// The loaded image, or one already in memory so a reused row never flashes its placeholder.
    private var currentImage: UIImage? {
        if let image, loadedURL == url { return image }
        return url.flatMap { ArtworkImageCache.shared.memoryImage(for: $0, pixels: pixels) }
    }
}
