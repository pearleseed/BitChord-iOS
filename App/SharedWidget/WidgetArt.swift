import Accelerate
import UIKit

/// The pictures a widget draws, pre-rendered by the host app (or loaded directly by WidgetKit
/// with zero Core Image graph overhead).
struct WidgetArt: Sendable {
    /// The cover, downscaled to what a widget can show.
    var cover: UIImage
    /// The cover blurred for the band at the foot of the 2×2 / 4×2.
    var softened: UIImage
    /// The cover blurred to colour and darkened: the 4×1's body.
    var body: UIImage

    /// Longest side kept. The widget archive holds these images for as long as it is on screen, and
    /// a medium widget is at most ~364 pt wide at 3×.
    static let maxPixels: CGFloat = 720

    /// Loads the pre-rendered artwork files written by the host app (`WidgetSnapshotObserver`);
    /// nil without a saved cover.
    static func load(for snapshot: NowPlayingSnapshot?) -> WidgetArt? {
        load(for: snapshot, in: NowPlayingSnapshot.containerURL)
    }

    /// Loads the art for a snapshot from `container` with zero CoreImage allocations inside the widget
    /// extension. Falls back to downscaled `cover` if an older container lacks pre-blurred JPEGs.
    static func load(for snapshot: NowPlayingSnapshot?, in container: URL?) -> WidgetArt? {
        guard let url = snapshot?.artworkFileURL(in: container),
            let data = try? Data(contentsOf: url),
            let rawCover = UIImage(data: data),
            let cover = downscaled(rawCover) ?? rawCover as UIImage?
        else {
            return nil
        }
        let softened = snapshot?.softenedArtworkFileURL(in: container)
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap(UIImage.init(data:))
        let body = snapshot?.bodyArtworkFileURL(in: container)
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap(UIImage.init(data:))
        if let softened, let body {
            return WidgetArt(cover: cover, softened: softened, body: body)
        }
        return WidgetArt(
            cover: cover,
            softened: softened ?? cover,
            body: body ?? cover
        )
    }

    static func make(from image: UIImage) -> WidgetArt? {
        guard let cover = downscaled(image) else { return nil }
        let smallSoft = blurredCover(cover, maxSide: 160, radiusRatio: 0.035, brightness: 1.0) ?? cover
        let smallBody = blurredCover(cover, maxSide: 120, radiusRatio: 0.12, brightness: 0.68) ?? cover
        return WidgetArt(cover: cover, softened: smallSoft, body: smallBody)
    }

    /// Generates encoded JPEG representations off `@MainActor` using hardware-accelerated `vImage`
    /// box blur so `WidgetKit` never allocates a `CIContext`.
    static func makeEncoded(from image: UIImage) -> (cover: Data, softened: Data, body: Data)? {
        guard let art = make(from: image),
            let coverData = art.cover.jpegData(compressionQuality: 0.85),
            let softData = art.softened.jpegData(compressionQuality: 0.80),
            let bodyData = art.body.jpegData(compressionQuality: 0.78)
        else {
            return nil
        }
        return (coverData, softData, bodyData)
    }

    private static func downscaled(_ image: UIImage, limit: CGFloat = maxPixels) -> UIImage? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, limit / max(size.width * image.scale, size.height * image.scale))
        let target = CGSize(
            width: max(1, (size.width * image.scale * scale).rounded()),
            height: max(1, (size.height * image.scale * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private static func blurredCover(
        _ cover: UIImage,
        maxSide: CGFloat,
        radiusRatio: CGFloat,
        brightness: CGFloat
    ) -> UIImage? {
        guard let small = downscaled(cover, limit: maxSide), let cgImage = small.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width >= 2, height >= 2 else { return small }
        let rowBytes = width * 4
        var buffer = [UInt8](repeating: 0, count: height * rowBytes)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: &buffer,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: rowBytes,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )
        else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let radius = max(1, Int((CGFloat(max(width, height)) * radiusRatio).rounded()))
        let kernel = UInt32(radius * 2 + 1)
        var target = [UInt8](repeating: 0, count: buffer.count)

        for _ in 0..<2 {
            buffer.withUnsafeMutableBytes { srcRaw in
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
                    _ = vImageBoxConvolve_ARGB8888(
                        &src, &dst, nil, 0, 0, kernel, kernel, nil, vImage_Flags(kvImageEdgeExtend))
                }
            }
            swap(&buffer, &target)
        }

        if brightness < 0.999 {
            let factor = Float(brightness)
            for idx in stride(from: 0, to: buffer.count, by: 4) {
                buffer[idx] = UInt8((Float(buffer[idx]) * factor).rounded())
                buffer[idx + 1] = UInt8((Float(buffer[idx + 1]) * factor).rounded())
                buffer[idx + 2] = UInt8((Float(buffer[idx + 2]) * factor).rounded())
                buffer[idx + 3] = 255
            }
        }

        guard
            let outContext = CGContext(
                data: &buffer,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: rowBytes,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ), let resultCG = outContext.makeImage()
        else { return nil }
        return UIImage(cgImage: resultCG)
    }
}
