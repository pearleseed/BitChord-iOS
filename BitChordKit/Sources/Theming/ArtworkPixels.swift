import Accelerate
import BitChordCore
import CoreGraphics
import Foundation
import ImageIO

/// A decoded image as the Android colour code reads one: `width × height`
/// packed `0xAARRGGBB` values, sRGB, straight alpha, rows top to bottom —
/// exactly what `Bitmap.getPixels` hands back.
///
/// Everything in this module that looks at artwork (the swatch quantiser, the
/// page tint's edge and top-band reads, the mesh backdrop, the full-cover blur)
/// works off one of these, so the platform image types stay at the edge:
/// ``init(image:fittingLongestSide:)`` for a `CGImage` (a canvas frame, an
/// embedded cover), ``init(imageData:fittingLongestSide:)`` for bytes off the
/// network or disk.
public struct ArtworkPixels: Hashable, Sendable {
    public let width: Int
    public let height: Int
    /// Row-major, `width * height` entries.
    public let argb: [UInt32]

    public init(width: Int, height: Int, argb: [UInt32]) {
        precondition(width >= 0 && height >= 0, "negative size")
        precondition(argb.count == width * height, "pixel count \(argb.count) != \(width)x\(height)")
        self.width = width
        self.height = height
        self.argb = argb
    }

    /// Reads `image` into sRGB, colour-matching whatever space it was encoded in
    /// (a Display P3 cover comes out as the sRGB values Android's decoder would
    /// have produced).
    ///
    /// - Parameter side: When set, the image is scaled — up or down — so its
    ///   longer side is exactly `side` pixels, keeping the aspect ratio. That is
    ///   what Coil's `ImageRequest.size(side)` does with its default exact
    ///   precision, and the Android code relies on the result's size: the mesh
    ///   backdrop decodes at 120 so every one of its 6×6 cells is the same whole
    ///   number of source pixels. Nil reads the image at its own size.
    public init?(image: CGImage, fittingLongestSide side: Int? = nil) {
        var width = image.width
        var height = image.height
        guard width > 0, height > 0 else { return nil }
        if let side, side > 0 {
            let scale = Double(side) / Double(max(width, height))
            width = max(1, Int((Double(width) * scale).rounded()))
            height = max(1, Int((Double(height) * scale).rounded()))
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        // Premultiplied BGRA in memory, which on a little-endian machine reads
        // back as `0xAARRGGBB` words — Core Graphics can't draw into straight
        // alpha, so it is undone below.
        var buffer = [UInt32](repeating: 0, count: width * height)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard
                let context = CGContext(
                    data: raw.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                )
            else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }

        var unpremultiplied = [UInt32](repeating: 0, count: buffer.count)
        let conversionError: vImage_Error = buffer.withUnsafeMutableBytes { srcRaw in
            unpremultiplied.withUnsafeMutableBytes { dstRaw in
                var src = vImage_Buffer(
                    data: srcRaw.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: width * 4
                )
                var dst = vImage_Buffer(
                    data: dstRaw.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: width * 4
                )
                return vImageUnpremultiplyData_RGBA8888(&src, &dst, vImage_Flags(kvImageNoFlags))
            }
        }
        guard conversionError == kvImageNoError else { return nil }
        self.init(width: width, height: height, argb: unpremultiplied)
    }

    /// Decodes encoded image bytes (JPEG, PNG, WebP, HEIC — whatever ImageIO
    /// reads) straight to a thumbnail whose longer side is `side`, without ever
    /// holding the full-size bitmap. EXIF orientation is applied.
    public init?(imageData: Data, fittingLongestSide side: Int) {
        guard side > 0,
            let source = CGImageSourceCreateWithData(
                imageData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        self.init(image: image, fittingLongestSide: side)
    }

    /// The pixels as an sRGB `CGImage` (straight alpha), for drawing a mesh
    /// texture or the pre-blurred backdrop.
    public func makeCGImage() -> CGImage? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let data = argb.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.first.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    @inline(__always)
    func pixel(x horizontal: Int, y vertical: Int) -> UInt32 {
        argb[vertical * width + horizontal]
    }

    /// `Bitmap.createScaledBitmap(bitmap, width, height, filter = false)`:
    /// nearest-neighbour, each target pixel taking the source pixel under its centre.
    func scaledNearestNeighbor(width newWidth: Int, height newHeight: Int) -> ArtworkPixels {
        if newWidth == width && newHeight == height { return self }
        var out = [UInt32](repeating: 0, count: newWidth * newHeight)
        for vertical in 0..<newHeight {
            let sourceY = min(height - 1, Int((Double(vertical) + 0.5) * Double(height) / Double(newHeight)))
            for horizontal in 0..<newWidth {
                let sourceX = min(width - 1, Int((Double(horizontal) + 0.5) * Double(width) / Double(newWidth)))
                out[vertical * newWidth + horizontal] = argb[sourceY * width + sourceX]
            }
        }
        return ArtworkPixels(width: newWidth, height: newHeight, argb: out)
    }

    // MARK: - Frame heuristics (FrameHeuristics.kt)

    /// Whether this is almost certainly the first read after the video surface
    /// was recreated — the player hasn't decoded real content yet, so the buffer
    /// is black or near-black.
    ///
    /// Mean luma below 12 on a 0–255 scale (about 4.7%) is the threshold: a
    /// genuinely dark cover frame almost always clears it, because even black
    /// sleeves carry noise and compression artefacts that lift the average.
    /// Sampled on a sparse grid, since it runs every few seconds while a clip plays.
    public var isLikelyBlackFrame: Bool {
        guard width > 0, height > 0 else { return true }
        let stride = max(1, min(width, height) / 32)
        var sumLuma = 0
        var count = 0
        var vertical = 0
        while vertical < height {
            var horizontal = 0
            while horizontal < width {
                let point = pixel(x: horizontal, y: vertical)
                // ITU-R BT.601 luma weights
                sumLuma += (redOf(point) * 30 + greenOf(point) * 59 + blueOf(point) * 11) / 100
                count += 1
                horizontal += stride
            }
            vertical += stride
        }
        return sumLuma / count < 12
    }

    // MARK: - Full-cover blur (ArtworkMeshBackdrop.kt)

    /// Three small box passes approximate a broad Gaussian at thumbnail scale.
    ///
    /// The full-cover backdrop (lyrics, queue, tablet player) is this, computed
    /// once per cover off the main thread and then only ever drawn — a live
    /// screen-sized blur would be paid for on the very frame the player is
    /// animating in. The result is opaque; alpha is dropped as Android's is.
    public func boxBlurred(passes: Int = ArtworkBlur.passes) -> ArtworkPixels {
        if width < 2 || height < 2 || passes <= 0 { return self }
        var source = argb
        var target = [UInt32](repeating: 0, count: argb.count)
        let radius = max(min(width, height) / 12, 2)
        let kernelSize = UInt32(radius * 2 + 1)
        let rowBytes = width * 4

        let tempBytes = source.withUnsafeMutableBytes { srcRaw in
            target.withUnsafeMutableBytes { dstRaw in
                var src = vImage_Buffer(
                    data: srcRaw.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: rowBytes
                )
                var dst = vImage_Buffer(
                    data: dstRaw.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: rowBytes
                )
                return vImageBoxConvolve_ARGB8888(
                    &src, &dst, nil, 0, 0, kernelSize, kernelSize, nil,
                    vImage_Flags(kvImageEdgeExtend | kvImageGetTempBufferSize))
            }
        }
        var temp = [UInt8](repeating: 0, count: max(0, tempBytes))

        for _ in 0..<passes {
            source.withUnsafeMutableBytes { srcRaw in
                target.withUnsafeMutableBytes { dstRaw in
                    temp.withUnsafeMutableBytes { tmpRaw in
                        var src = vImage_Buffer(
                            data: srcRaw.baseAddress,
                            height: vImagePixelCount(height),
                            width: vImagePixelCount(width),
                            rowBytes: rowBytes
                        )
                        var dst = vImage_Buffer(
                            data: dstRaw.baseAddress,
                            height: vImagePixelCount(height),
                            width: vImagePixelCount(width),
                            rowBytes: rowBytes
                        )
                        _ = vImageBoxConvolve_ARGB8888(
                            &src, &dst, tmpRaw.baseAddress, 0, 0, kernelSize, kernelSize, nil,
                            vImage_Flags(kvImageEdgeExtend))
                    }
                }
            }
            swap(&source, &target)
        }
        for index in source.indices {
            source[index] |= 0xFF00_0000
        }
        return ArtworkPixels(width: width, height: height, argb: source)
    }
}

/// The full-cover blurred backdrop's constants (`FullArtworkBlurBackdrop`).
public enum ArtworkBlur {
    /// A screen cannot recover detail discarded here; small is the performance feature.
    public static let sourcePixels = 128
    public static let passes = 3
    /// A handful of recent covers; each entry is only 64 KiB at 128×128.
    static let cacheEntries = 8
    /// How long the prepared image takes to fade in over the fallback surface.
    public static let imageFadeDuration: TimeInterval = 0.32
    /// Lyrics and queue are dense white foregrounds: the cover's colour and
    /// layout are kept, but a bright sleeve mustn't lower their contrast.
    /// Black at these opacities, top to bottom.
    public static let scrimStops: [ThemeGradientStop] = [
        ThemeGradientStop(location: 0, color: ThemeColor.black.withAlpha(0.34)),
        ThemeGradientStop(location: 0.55, color: ThemeColor.black.withAlpha(0.48)),
        ThemeGradientStop(location: 1, color: ThemeColor.black.withAlpha(0.64))
    ]
}
