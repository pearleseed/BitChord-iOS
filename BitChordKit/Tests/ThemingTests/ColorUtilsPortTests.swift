import Foundation
import Testing

@testable import Theming

/// `ColorUtils` and `ThemeColor` behave like the Android originals.
@Suite("ColorUtils Port")
struct ColorUtilsPortTests {
    private static func argb(_ red: Int, _ green: Int, _ blue: Int, alpha: Int = 255) -> UInt32 {
        (UInt32(alpha) << 24) | (UInt32(red) << 16) | (UInt32(green) << 8) | UInt32(blue)
    }

    private static func expectColor(_ color: ThemeColor, _ expected: UInt32, tolerance: Int = 0) {
        let actual = color.argb
        let channels: [(Int, Int)] = [
            (Int(actual >> 24), Int(expected >> 24)),
            (Int((actual >> 16) & 0xFF), Int((expected >> 16) & 0xFF)),
            (Int((actual >> 8) & 0xFF), Int((expected >> 8) & 0xFF)),
            (Int(actual & 0xFF), Int(expected & 0xFF))
        ]
        #expect(channels.allSatisfy { abs($0.0 - $0.1) <= tolerance })
    }

    @Test
    func rgbToHSLMatchesTheFormula() {
        // #3A1C71, the first stock mesh colour: blue is the max channel.
        let hsl = ColorUtilsPort.rgbToHSL(red: 58, green: 28, blue: 113)
        #expect(abs(hsl.hue - 261.18) < 0.01)
        #expect(abs(hsl.saturation - 0.6028) < 0.0005)
        #expect(abs(hsl.lightness - 0.2765) < 0.0005)

        // Red max with green < blue: the `% 6` goes negative and wraps to 345°.
        #expect(abs(ColorUtilsPort.rgbToHSL(red: 240, green: 200, blue: 210).hue - 345) < 0.01)

        // Greys are hue 0, saturation 0.
        let grey = ColorUtilsPort.rgbToHSL(red: 128, green: 128, blue: 128)
        #expect(grey.hue == 0)
        #expect(grey.saturation == 0)
        #expect(abs(grey.lightness - (128.0 / 255.0)) < 1e-6)
    }

    @Test(arguments: [
        (Float(0), Float(1), Float(0.5), UInt32(0xFFFF_0000)),
        (Float(60), Float(1), Float(0.5), UInt32(0xFFFF_FF00)),
        (Float(120), Float(1), Float(0.5), UInt32(0xFF00_FF00)),
        (Float(180), Float(1), Float(0.5), UInt32(0xFF00_FFFF)),
        (Float(240), Float(1), Float(0.5), UInt32(0xFF00_00FF)),
        (Float(300), Float(1), Float(0.5), UInt32(0xFFFF_00FF)),
        (Float(360), Float(1), Float(0.5), UInt32(0xFFFF_0000)),
        // Lightness alone, rounded half up: 0.045 * 255 = 11.475 -> 11; 0.5 * 255 = 127.5 -> 128.
        (Float(0), Float(0), Float(0.045), UInt32(0xFF0B_0B0B)),
        (Float(0), Float(0), Float(0.5), UInt32(0xFF80_8080)),
        // A hue whose segment is past 6 falls through the Java switch: black.
        (Float(450), Float(1), Float(0.5), UInt32(0xFF00_0000)),
        // NaN hue: segment 0, and Java rounds the NaN channel to 0 rather than trapping.
        (Float.nan, Float(0), Float(0.5), UInt32(0xFF80_0080))
    ])
    func hslToColorCoversEverySegment(hue: Float, saturation: Float, lightness: Float, expected: UInt32) {
        let actual = ColorUtilsPort.hslToARGB(ThemeHSL(hue: hue, saturation: saturation, lightness: lightness))
        #expect(actual == expected)
    }

    @Test
    func hslRoundTripsQuantisedColours() {
        // Palette swatches are always multiples of 8; they survive a round trip.
        for red in stride(from: 0, through: 248, by: 24) {
            for gain in stride(from: 0, through: 248, by: 40) {
                for second in stride(from: 0, through: 248, by: 56) {
                    let color = Self.argb(red, gain, second)
                    let back = ColorUtilsPort.hslToARGB(ColorUtilsPort.rgbToHSL(argb: color))
                    Self.expectColor(ThemeColor(argb: back), color, tolerance: 1)
                }
            }
        }
    }

    @Test(arguments: [
        (Float(0.5), 1),
        (Float(1.5), 2),
        (Float(2.4999), 2),
        (Float(-0.5), 0),
        (Float(-1.5), -1),
        (Float(23.5), 24)
    ])
    func javaRoundIsHalfUp(input: Float, expected: Int) {
        #expect(javaRound(input) == expected)
    }

    @Test
    func luminanceAndContrast() {
        #expect(abs(ThemeColor.white.luminance - 1) < 1e-9)
        #expect(abs(ThemeColor.black.luminance) < 1e-9)
        #expect(abs(ThemeColor.white.contrastRatio(over: .black) - 21) < 1e-9)
        #expect(abs(ThemeColor.black.contrastRatio(over: .white) - 21) < 1e-9)

        // A translucent foreground is composited first: 50% white on black is ~#808080.
        let half = ThemeColor.white.withAlpha(0.5)
        let composited = ColorUtilsPort.compositeColors(foreground: half.argb, background: 0xFF00_0000)
        #expect(composited == 0xFF80_8080)
    }

    @Test
    func minimumAlphaIsTheLowestPassingValue() throws {
        for background in [Self.argb(20, 20, 20), Self.argb(60, 90, 160), Self.argb(100, 100, 100)] {
            let alpha = try #require(
                ColorUtilsPort.calculateMinimumAlpha(
                    foreground: 0xFFFF_FFFF, background: background, minContrastRatio: 4.5
                )
            )
            let passing = ColorUtilsPort.calculateContrast(
                foreground: ColorUtilsPort.setAlpha(0xFFFF_FFFF, alpha), background: background
            )
            #expect(passing >= 4.5)
            let below = ColorUtilsPort.calculateContrast(
                foreground: ColorUtilsPort.setAlpha(0xFFFF_FFFF, alpha - 1), background: background
            )
            #expect(below < 4.5)
        }

        // White can't reach 4.5:1 on mid grey, or on white, at all.
        #expect(
            ColorUtilsPort.calculateMinimumAlpha(
                foreground: 0xFFFF_FFFF, background: Self.argb(128, 128, 128), minContrastRatio: 4.5
            ) == nil
        )
        #expect(
            ColorUtilsPort.calculateMinimumAlpha(
                foreground: 0xFFFF_FFFF, background: 0xFFFF_FFFF, minContrastRatio: 4.5
            ) == nil
        )
    }

    @Test
    func themeColorArgbBridge() {
        let color = ThemeColor(argb: 0x80FA_2D48)
        #expect(abs(color.red - (250.0 / 255.0)) < 1e-12)
        #expect(abs(color.alpha - (128.0 / 255.0)) < 1e-12)
        #expect(color.argb == 0x80FA_2D48)

        // Compose's rounding: 0.7 * 255 + 0.5 = 179.0 -> 179; 0.12 -> 31.
        #expect(ThemeColor.black.withAlpha(0.70).argb >> 24 == 179)
        #expect(ThemeColor.white.withAlpha(0.12).argb >> 24 == 31)

        // Out-of-range components clamp.
        #expect(ThemeColor(red: 2, green: -1, blue: 0.5).argb == 0xFFFF_0080)
        #expect(ThemeColor(red8: 1, green8: 2, blue8: 3).argb == 0xFF01_0203)
        #expect(String(describing: ThemeColor(argb: 0xFF12_1212)) == "#FF121212")
    }

    @Test
    func withHSLAdjustsThroughColorUtils() {
        let color = ThemeColor(argb: 0xFFE0_4020)
        let deep = color.withHSL(lightness: { _ in 0.13 })
        #expect(abs(deep.hsl.lightness - 0.13) < 0.003)
        #expect(abs(deep.hsl.hue - color.hsl.hue) < 2)
        let greyed = color.withHSL(saturation: { _ in 0 })
        let value = greyed.argb
        let red = (value >> 16) & 0xFF
        let green = (value >> 8) & 0xFF
        let blue = value & 0xFF
        #expect(red == green && green == blue)
    }
}
