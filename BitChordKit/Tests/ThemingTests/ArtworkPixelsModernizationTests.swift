import BitChordTestSupport
import CoreGraphics
import Foundation
import Testing

@testable import Theming

@Suite("ArtworkPixels & Cache Modernization")
struct ArtworkPixelsModernizationTests {
    private static func makeSRGBContext(width: Int, height: Int) throws -> CGContext {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
    }

    @Test
    func vImageUnpremultiplyDecodesOpaqueAndTranslucentPixels() throws {
        let context = try Self.makeSRGBContext(width: 24, height: 12)
        context.setFillColor(red: 1.0, green: 0.2, blue: 0.4, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 12, height: 12))
        context.setFillColor(red: 0.0, green: 0.8, blue: 0.2, alpha: 1.0)
        context.fill(CGRect(x: 12, y: 0, width: 12, height: 12))

        let cgImage = try #require(context.makeImage())
        let pixels = try #require(ArtworkPixels(image: cgImage, fittingLongestSide: 12))
        #expect(pixels.width == 12)
        #expect(pixels.height == 6)
        #expect(pixels.argb.count == 72)

        // Left half should have straight alpha (~128) and high red channel after vImage unpremultiply.
        let left = pixels.argb[3 * pixels.width + 2]
        let leftAlpha = Int((left >> 24) & 0xFF)
        let leftRed = Int((left >> 16) & 0xFF)
        #expect(abs(leftAlpha - 128) <= 3)
        #expect(leftRed >= 245)

        // Right half should be opaque green-dominant.
        let right = pixels.argb[3 * pixels.width + 9]
        #expect((right >> 24) & 0xFF == 255)
        #expect((right >> 8) & 0xFF >= 200)
    }

    @Test
    func boxBlurredProducesOpaquePixelsAndHandlesEdgeSizes() {
        let tiny = ArtworkPixels(width: 1, height: 1, argb: [0x8010_2030])
        #expect(tiny.boxBlurred(passes: 3) == tiny)

        let checkerboard = makePixels(width: 128, height: 128) { xCoord, _ in
            xCoord < 64 ? 0x80FF_0000 : 0x4000_00FF
        }
        let blurred = checkerboard.boxBlurred(passes: 3)
        #expect(blurred.width == 128)
        #expect(blurred.height == 128)
        #expect(blurred.argb.allSatisfy { ($0 & 0xFF00_0000) == 0xFF00_0000 })

        // Center boundary should blend red and blue channels rather than staying pure.
        let centerPixel = blurred.argb[64 * 128 + 64]
        let centerRed = Int((centerPixel >> 16) & 0xFF)
        let centerBlue = Int(centerPixel & 0xFF)
        #expect(centerRed > 20 && centerBlue > 20)
    }

    @Test
    func paletteCacheRemoveAllClearsCachedSeeds() async throws {
        let loader = StubArtworkLoader()
        let pixels = solidPixels(width: 64, height: 64, 0xFFE6_3946)
        let baseURL = try #require(URL(string: "https://example.com/art/w100-h100.jpg"))
        let sizedURL = ArtworkSizing.youTubeMusic(baseURL, ArtworkPaletteCache.defaultArtPixels)
        loader.serve(pixels, at: sizedURL)

        let cache = ArtworkPaletteCache(loader: loader)
        let seed = await cache.seed(for: baseURL)
        #expect(seed != nil)
        #expect(cache.cachedSeed(for: baseURL) != nil)

        cache.removeAll()
        #expect(cache.cachedSeed(for: baseURL) == nil)
    }
}
