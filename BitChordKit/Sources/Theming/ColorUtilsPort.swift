import Foundation

/// The parts of `androidx.core.graphics.ColorUtils` the Android colour code leans
/// on, ported line for line.
///
/// Kept bit-faithful rather than "equivalent": HSL is computed in single
/// precision from 8-bit channels and rounded back with Java's `Math.round`, so a
/// swatch that lands on a given integer colour on Android lands on the same one
/// here. The palette maths downstream (saturation floors, lightness bands, the
/// quantiser's filters) all sits on these values.
enum ColorUtilsPort {
    // MARK: HSL

    /// `ColorUtils.RGBToHSL`.
    static func rgbToHSL(red localRed: Int, green localGreen: Int, blue localBlue: Int) -> ThemeHSL {
        let redFraction = Float(localRed) / 255
        let greenFraction = Float(localGreen) / 255
        let blueFraction = Float(localBlue) / 255

        let maxC = max(redFraction, max(greenFraction, blueFraction))
        let minC = min(redFraction, min(greenFraction, blueFraction))
        let deltaMaxMin = maxC - minC

        var hueDegrees: Float
        let localSaturation: Float
        let localLightness = (maxC + minC) / 2

        if maxC == minC {
            // Monochromatic
            hueDegrees = 0
            localSaturation = 0
        } else {
            if maxC == redFraction {
                hueDegrees = ((greenFraction - blueFraction) / deltaMaxMin).truncatingRemainder(dividingBy: 6)
            } else if maxC == greenFraction {
                hueDegrees = ((blueFraction - redFraction) / deltaMaxMin) + 2
            } else {
                hueDegrees = ((redFraction - greenFraction) / deltaMaxMin) + 4
            }
            localSaturation = deltaMaxMin / (1 - abs(2 * localLightness - 1))
        }

        hueDegrees = (hueDegrees * 60).truncatingRemainder(dividingBy: 360)
        if hueDegrees < 0 {
            hueDegrees += 360
        }
        return ThemeHSL(
            hue: constrain(hueDegrees, 0, 360),
            saturation: constrain(localSaturation, 0, 1),
            lightness: constrain(localLightness, 0, 1)
        )
    }

    /// `ColorUtils.colorToHSL` (alpha ignored).
    static func rgbToHSL(argb: UInt32) -> ThemeHSL {
        rgbToHSL(red: redOf(argb), green: greenOf(argb), blue: blueOf(argb))
    }

    /// `ColorUtils.HSLToColor` — always opaque. A hue whose segment isn't 0…6
    /// falls through every case of the Java switch and comes out black, as it
    /// does there.
    static func hslToARGB(_ hsl: ThemeHSL) -> UInt32 {
        let hueDegrees = hsl.hue
        let localSaturation = hsl.saturation
        let localLightness = hsl.lightness

        let chroma = (1 - abs(2 * localLightness - 1)) * localSaturation
        let adjustment = localLightness - 0.5 * chroma
        let component = chroma * (1 - abs((hueDegrees / 60).truncatingRemainder(dividingBy: 2) - 1))

        // Java: `(int) h / 60` — the cast binds first, then integer division.
        // Java's float-to-int cast saturates and maps NaN to 0; Swift's traps.
        let hueSegment = hueDegrees.isNaN ? 0 : Int(constrain(hueDegrees, -1e9, 1e9)) / 60

        var localRed = 0
        var localGreen = 0
        var localBlue = 0
        switch hueSegment {
        case 0:
            localRed = javaRound(255 * (chroma + adjustment))
            localGreen = javaRound(255 * (component + adjustment))
            localBlue = javaRound(255 * adjustment)
        case 1:
            localRed = javaRound(255 * (component + adjustment))
            localGreen = javaRound(255 * (chroma + adjustment))
            localBlue = javaRound(255 * adjustment)
        case 2:
            localRed = javaRound(255 * adjustment)
            localGreen = javaRound(255 * (chroma + adjustment))
            localBlue = javaRound(255 * (component + adjustment))
        case 3:
            localRed = javaRound(255 * adjustment)
            localGreen = javaRound(255 * (component + adjustment))
            localBlue = javaRound(255 * (chroma + adjustment))
        case 4:
            localRed = javaRound(255 * (component + adjustment))
            localGreen = javaRound(255 * adjustment)
            localBlue = javaRound(255 * (chroma + adjustment))
        case 5, 6:
            localRed = javaRound(255 * (chroma + adjustment))
            localGreen = javaRound(255 * adjustment)
            localBlue = javaRound(255 * (component + adjustment))
        default:
            break
        }
        return opaqueARGB(
            red: constrain(localRed, 0, 255), green: constrain(localGreen, 0, 255), blue: constrain(localBlue, 0, 255))
    }

    // MARK: Luminance and contrast

    /// `ColorUtils.calculateLuminance`: the Y of `RGBToXYZ`, over 100.
    static func calculateLuminance(argb: UInt32) -> Double {
        func linear(_ channel: Int) -> Double {
            let saturation = Double(channel) / 255.0
            return saturation < 0.040_45 ? saturation / 12.92 : pow((saturation + 0.055) / 1.055, 2.4)
        }
        let vertical =
            100 * (linear(redOf(argb)) * 0.2126 + linear(greenOf(argb)) * 0.7152 + linear(blueOf(argb)) * 0.0722)
        return vertical / 100
    }

    /// `ColorUtils.compositeColors`.
    static func compositeColors(foreground: UInt32, background: UInt32) -> UInt32 {
        let bgAlpha = alphaOf(background)
        let fgAlpha = alphaOf(foreground)
        let localAlpha = 0xFF - (((0xFF - bgAlpha) * (0xFF - fgAlpha)) / 0xFF)
        func component(_ fgC: Int, _ bgC: Int) -> Int {
            if localAlpha == 0 { return 0 }
            return ((0xFF * fgC * fgAlpha) + (bgC * bgAlpha * (0xFF - fgAlpha))) / (localAlpha * 0xFF)
        }
        return packARGB(
            alpha: localAlpha,
            red: component(redOf(foreground), redOf(background)),
            green: component(greenOf(foreground), greenOf(background)),
            blue: component(blueOf(foreground), blueOf(background))
        )
    }

    /// `ColorUtils.calculateContrast`. The background must be opaque (Android throws otherwise).
    static func calculateContrast(foreground: UInt32, background: UInt32) -> Double {
        precondition(alphaOf(background) == 255, "background can not be translucent")
        var localForeground = foreground
        if alphaOf(localForeground) < 255 {
            localForeground = compositeColors(foreground: localForeground, background: background)
        }
        let luminance1 = calculateLuminance(argb: localForeground) + 0.05
        let luminance2 = calculateLuminance(argb: background) + 0.05
        return max(luminance1, luminance2) / min(luminance1, luminance2)
    }

    /// `ColorUtils.calculateMinimumAlpha`: the lowest alpha at which `foreground`
    /// over `background` reaches `minContrastRatio`, or nil (Android's -1) when
    /// even an opaque foreground doesn't.
    static func calculateMinimumAlpha(foreground: UInt32, background: UInt32, minContrastRatio: Float) -> Int? {
        precondition(alphaOf(background) == 255, "background can not be translucent")
        let minRatio = Double(minContrastRatio)
        if calculateContrast(foreground: setAlpha(foreground, 255), background: background) < minRatio {
            return nil
        }
        var numIterations = 0
        var minAlpha = 0
        var maxAlpha = 255
        while numIterations <= 10 && (maxAlpha - minAlpha) > 1 {
            let testAlpha = (minAlpha + maxAlpha) / 2
            if calculateContrast(foreground: setAlpha(foreground, testAlpha), background: background) < minRatio {
                minAlpha = testAlpha
            } else {
                maxAlpha = testAlpha
            }
            numIterations += 1
        }
        // Conservatively the top of the range, which is known to pass.
        return maxAlpha
    }

    /// `ColorUtils.setAlphaComponent`.
    static func setAlpha(_ argb: UInt32, _ alpha: Int) -> UInt32 {
        (argb & 0x00FF_FFFF) | (UInt32(alpha & 0xFF) << 24)
    }
}

// MARK: - Java arithmetic

/// Java's `Math.round(float)`: round half up (towards positive infinity),
/// exactly; NaN is 0 and out-of-range values saturate, where Swift would trap.
@inline(__always)
func javaRound(_ value: Float) -> Int {
    if value.isNaN { return 0 }
    let floorValue = value.rounded(.down)
    let rounded = value - floorValue >= 0.5 ? floorValue + 1 : floorValue
    return Int(constrain(rounded, Float(Int32.min), Float(Int32.max)))
}

@inline(__always)
func constrain<T: Comparable>(_ value: T, _ low: T, _ high: T) -> T {
    value < low ? low : (value > high ? high : value)
}

extension ThemeColor {
    /// The Kotlin `Color.withHsl` helper the artwork palette and mesh share:
    /// read HSL off the 8-bit colour, adjust, rebuild through `HSLToColor`.
    func withHSL(
        saturation: (Float) -> Float = { $0 },
        lightness: (Float) -> Float = { $0 }
    ) -> ThemeColor {
        var hsl = self.hsl
        hsl.saturation = constrain(saturation(hsl.saturation), 0, 1)
        hsl.lightness = constrain(lightness(hsl.lightness), 0, 1)
        return ThemeColor(hsl: hsl)
    }
}
