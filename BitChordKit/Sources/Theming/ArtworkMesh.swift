import CoreGraphics
import Foundation
import SwiftUI

/// The artwork's own colours, upside down and reduced to a mesh, for the player
/// to stand on (`ArtworkMesh` / `ArtworkMeshBackdrop` on Android — the default
/// player backdrop).
///
/// The blob mesh (``MeshPalette``) answers a different question: it asks the
/// quantiser what colours a sleeve is *about* and paints four blobs of them.
/// That is why a cover that is nine-tenths black with a red stripe came out as a
/// red screen — the quantiser reports red because red is the interesting answer,
/// and nothing downstream knows how little of the picture it was. It also has no
/// idea *where* in the frame that red was.
///
/// This is the other approach: no quantiser at all. The sleeve is averaged into a
/// ``gridSize``-square grid of means; the row against the seam is kept in place,
/// and everything below it is flipped and then rotated sideways (see
/// `rotatedBelowSeam`). What the backdrop holds is the cover's own colours,
/// roughly in the cover's own proportions (nine-tenths black stays nine-tenths
/// black) and with each cell's neighbours exactly what they were in the source,
/// but not lined up in the cover's own *position*: a flip on its own reads as a
/// reflection on any cover with real structure to it — a face, a horizon, a
/// logo — because the layout still lines up column for column with what's on
/// screen above it. The rotation is what breaks that; the coarseness keeps any
/// one cell from being recognisable on its own.
///
/// Two outputs, for the two ways the view can draw it:
/// - ``texture``: the grid smoothly resampled to ``textureSize``², exactly the
///   texture Android uploads. Draw it stretched with linear filtering
///   (``textureImage()``), iOS 17 and up.
/// - ``gridLayout(seamFraction:)``: the control points laid out for SwiftUI's
///   `MeshGradient` (iOS 18).
public struct ArtworkMesh: Hashable, Sendable {
    /// How many cells across the mesh is. Coarse deliberately: enough that a
    /// cover's layout survives (where the bright part was, how much of the frame
    /// it took), few enough that nothing recognisable does.
    public static let gridSize = 6
    /// How far the grid is interpolated on the CPU before the GPU stretches it.
    ///
    /// Bilinear filtering straight off a 6×6 texture is smooth but not *soft*: it
    /// is piecewise-linear, and the eye finds the crease at every cell boundary
    /// when they are a hundred and eighty pixels apart. Resampling to this first,
    /// with a curve that flattens at each control point, leaves creases too small
    /// to see before they are magnified — which is what lets the blur on top be
    /// narrow, and what makes following a playing clip affordable.
    public static let textureSize = 32
    /// What a still sleeve is decoded at before it is averaged down. A whole
    /// multiple of ``gridSize``, so every cell is an equal number of source pixels.
    public static let decodePixels = 120
    /// The most rows and columns of a source that are actually looked at. A clip
    /// frame is whatever size it was grabbed at; sampling on a stride bounds the
    /// work at a fixed cost per frame, which is what makes it safe several times
    /// a second.
    static let sampleLimit = 128
    static let vibrance: Float = 1.12
    static let lightnessFloor: Float = 0.045

    public let columns: Int
    public let rows: Int
    /// `rows × columns` means, row-major. Row 0 is the sleeve's own bottom edge
    /// — the row that sits against the seam — and later rows run back up into
    /// the cover, which is the order the backdrop draws them down the screen.
    public let controlPoints: [UInt32]
    /// ``textureSize``² texels, the smoothly resampled grid.
    public let texture: ArtworkPixels

    /// Averages `pixels` into a mesh (`meshOf`). Nil only for an empty image.
    ///
    /// - Parameter seed: decides the sideways rotation. The same artwork must
    ///   land in the same arrangement each time it is read, or a playing clip
    ///   re-read every few seconds would show its layout visibly turning under its
    ///   own colours. Use ``seed(forArtworkURL:)``.
    public init?(pixels: ArtworkPixels, seed: Int32) {
        let width = pixels.width
        let height = pixels.height
        guard width >= 1, height >= 1 else { return nil }

        // A cell nothing lands in would come out black, so the grid never asks
        // for more cells than the artwork has pixels.
        let cols = min(Self.gridSize, width)
        let rows = min(Self.gridSize, height)
        let rowStep = max(height / Self.sampleLimit, 1)
        let colStep = max(width / Self.sampleLimit, 1)

        let cells = rows * cols
        var red = [Int](repeating: 0, count: cells)
        var green = [Int](repeating: 0, count: cells)
        var blue = [Int](repeating: 0, count: cells)
        var count = [Int](repeating: 0, count: cells)

        var rowIndex = 0
        while rowIndex < height {
            // Flipped as it is read: the bottom of the sleeve becomes row 0.
            let rowBase = ((height - 1 - rowIndex) * rows / height) * cols
            var column = 0
            while column < width {
                let cell = rowBase + column * cols / width
                let pixel = pixels.pixel(x: column, y: rowIndex)
                red[cell] += redOf(pixel)
                green[cell] += greenOf(pixel)
                blue[cell] += blueOf(pixel)
                count[cell] += 1
                column += colStep
            }
            rowIndex += rowStep
        }

        let grid = (0..<cells).map { cell -> UInt32 in
            let itemCount = max(count[cell], 1)
            return Self.lifted(
                opaqueARGB(red: red[cell] / itemCount, green: green[cell] / itemCount, blue: blue[cell] / itemCount))
        }
        let arranged = Self.rotatedBelowSeam(grid, cols: cols, rows: rows, seed: seed)
        self.columns = cols
        self.rows = rows
        self.controlPoints = arranged
        self.texture = ArtworkPixels(
            width: Self.textureSize,
            height: Self.textureSize,
            argb: Self.resampled(arranged, cols: cols, rows: rows, size: Self.textureSize)
        )
    }

    /// Decodes `image` at ``decodePixels`` (a still sleeve) and meshes it.
    public init?(image: CGImage, seed: Int32) {
        guard let pixels = ArtworkPixels(image: image, fittingLongestSide: Self.decodePixels) else { return nil }
        self.init(pixels: pixels, seed: seed)
    }

    /// The arrangement seed for an artwork: Java's `String.hashCode()` of its
    /// URL, as Android seeds it, so a cover lands in the same arrangement on
    /// both platforms. Zero when there is no URL (a clip with no still sleeve).
    public static func seed(forArtworkURL url: String?) -> Int32 {
        guard let url else { return 0 }
        return javaStringHashCode(url)
    }

    public var controlColors: [ThemeColor] { controlPoints.map(ThemeColor.init(argb:)) }

    /// The texture as a `CGImage` — draw it stretched over the surface below the
    /// seam, with linear (`.low`/`.medium`) interpolation.
    public func textureImage() -> CGImage? { texture.makeCGImage() }

    /// The texture's first row as a 32×1 image — draw it stretched over the
    /// band *above* the seam (behind the artwork), so the backdrop is continuous
    /// everywhere rather than only below the sleeve.
    public func seamRowImage() -> CGImage? {
        ArtworkPixels(width: Self.textureSize, height: 1, argb: Array(texture.argb[0..<Self.textureSize])).makeCGImage()
    }

    /// The one liberty taken with the artwork's colours.
    ///
    /// Saturation is nudged because averaging a block of pixels greys it — the
    /// mean of a red stripe and the black around it is a dull maroon, and this
    /// puts back roughly what the averaging took, not more. Lightness is only
    /// floored, off pure black, which is not so much a colour choice as somewhere
    /// for the blur to find an edge. Neither touches the *proportions*: a sleeve
    /// that is mostly black stays mostly black.
    static func lifted(_ argb: UInt32) -> UInt32 {
        var hsl = ColorUtilsPort.rgbToHSL(argb: argb)
        hsl.saturation = min(hsl.saturation * vibrance, 1)
        hsl.lightness = max(hsl.lightness, lightnessFloor)
        return ColorUtilsPort.hslToARGB(hsl)
    }

    /// Every row but row 0 — the seam row, kept literal so there is no visible
    /// join under the artwork — rotated sideways by the same random amount, and
    /// mirrored left-to-right half the time.
    ///
    /// An earlier version shuffled every cell below the seam independently, which
    /// broke the *mesh*: a photo's neighbouring regions are usually close in
    /// colour, and a random per-cell permutation puts wildly different cells next
    /// to each other far more often than the photo ever did, so the smooth blend
    /// between them read as a mosaic rather than the two or three broad blobs a
    /// real mesh gradient has. A cyclic shift keeps every cell's neighbours, just
    /// carried around the row, so whatever gradient existed between them survives.
    static func rotatedBelowSeam(_ grid: [UInt32], cols: Int, rows: Int, seed: Int32) -> [UInt32] {
        if rows <= 1 { return grid }
        var random = KotlinXorWowRandom(seed: seed)
        let mirror = random.nextBoolean()
        let shift = Int(random.nextInt(until: Int32(cols)))
        var out = grid
        for row in 1..<rows {
            let base = row * cols
            for column in 0..<cols {
                let src = mirror ? cols - 1 - column : column
                out[base + column] = grid[base + (src + shift) % cols]
            }
        }
        return out
    }

    /// Smoothly resamples a `cols × rows` grid of control points up to a
    /// `size × size` texture (smoothstep between cell centres, held flat past
    /// the outermost ones).
    static func resampled(_ grid: [UInt32], cols: Int, rows: Int, size: Int) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: size * size)
        for sampleY in 0..<size {
            let fractionY = (Float(sampleY) + 0.5) / Float(size) * Float(rows) - 0.5
            let topIndex = constrain(Int(fractionY.rounded(.down)), 0, rows - 1)
            let bottomIndex = min(topIndex + 1, rows - 1)
            let weightY = smoothstep(fractionY - Float(topIndex))
            for sampleX in 0..<size {
                let fractionX = (Float(sampleX) + 0.5) / Float(size) * Float(cols) - 0.5
                let leftIndex = constrain(Int(fractionX.rounded(.down)), 0, cols - 1)
                let rightIndex = min(leftIndex + 1, cols - 1)
                let weightX = smoothstep(fractionX - Float(leftIndex))
                let top = lerpARGB(grid[topIndex * cols + leftIndex], grid[topIndex * cols + rightIndex], weightX)
                let bottom = lerpARGB(
                    grid[bottomIndex * cols + leftIndex], grid[bottomIndex * cols + rightIndex], weightX)
                out[sampleY * size + sampleX] = lerpARGB(top, bottom, weightY)
            }
        }
        return out
    }

    /// Flat at both ends, so no cell boundary shows up as a crease once magnified.
    static func smoothstep(_ progress: Float) -> Float {
        let column = constrain(progress, 0, 1)
        return column * column * (3 - 2 * column)
    }

    static func lerpARGB(_ from: UInt32, _ destination: UInt32, _ progress: Float) -> UInt32 {
        if progress <= 0 { return from }
        if progress >= 1 { return destination }
        func channel(_ first: Int, _ second: Int) -> Int {
            constrain(javaRound(Float(first) + Float(second - first) * progress), 0, 255)
        }
        return opaqueARGB(
            red: channel(redOf(from), redOf(destination)),
            green: channel(greenOf(from), greenOf(destination)),
            blue: channel(blueOf(from), blueOf(destination))
        )
    }
}

// MARK: - MeshGradient layout

/// A mesh's control points laid out over the whole backdrop, for SwiftUI's
/// `MeshGradient` (iOS 18): `width × height` points, row-major, in unit
/// coordinates with y pointing down.
///
/// It reproduces how Android lays the texture out:
/// - above the seam, the seam row is held flat (the band behind the artwork);
/// - below it, each control point sits at its cell's centre across the rest of
///   the surface, with the outermost values held flat out to the edges — which
///   is where the texture's clamped resample puts them.
///
/// `MeshGradient` blends the patches with smooth Bézier interpolation rather
/// than the texture's smoothstep-then-bilinear; with the blur on top the two are
/// indistinguishable, but they are not bit-identical.
public struct ArtworkMeshGrid: Hashable, Sendable {
    public let width: Int
    public let height: Int
    public let points: [SIMD2<Float>]
    public let colors: [ThemeColor]

    @available(iOS 18.0, macOS 15.0, *)
    public func meshGradient(smoothsColors: Bool = true) -> MeshGradient {
        MeshGradient(
            width: width,
            height: height,
            points: points,
            colors: colors.map(\.color),
            smoothsColors: smoothsColors
        )
    }
}

extension ArtworkMesh {
    /// - Parameter seamFraction: where the artwork's bottom edge sits, as a
    ///   fraction of the surface's height. Zero for a surface with no artwork over
    ///   it, which puts the whole mesh on screen.
    public func gridLayout(seamFraction: Double) -> ArtworkMeshGrid {
        let seam = Float(constrain(seamFraction.isFinite ? seamFraction : 0, 0, 1))

        var localColumns: [Float] = [0]
        var columnSources: [Int] = [0]
        for component in 0..<columns {
            localColumns.append((Float(component) + 0.5) / Float(columns))
            columnSources.append(component)
        }
        localColumns.append(1)
        columnSources.append(columns - 1)

        var localRows: [Float] = [0]
        var rowSources: [Int] = [0]
        if seam >= 1 {
            localRows.append(1)
            rowSources.append(0)
        } else {
            if seam > 0 {
                localRows.append(seam)
                rowSources.append(0)
            }
            for red in 0..<rows {
                localRows.append(seam + (Float(red) + 0.5) / Float(rows) * (1 - seam))
                rowSources.append(red)
            }
            localRows.append(1)
            rowSources.append(rows - 1)
        }

        var points = [SIMD2<Float>]()
        var colors = [ThemeColor]()
        points.reserveCapacity(localColumns.count * localRows.count)
        colors.reserveCapacity(localColumns.count * localRows.count)
        for (row, sourceRow) in zip(localRows, rowSources) {
            for (column, sourceColumn) in zip(localColumns, columnSources) {
                points.append(SIMD2(column, row))
                colors.append(ThemeColor(argb: controlPoints[sourceRow * columns + sourceColumn]))
            }
        }
        return ArtworkMeshGrid(width: localColumns.count, height: localRows.count, points: points, colors: colors)
    }

    /// Where the two texture draws go on a surface of `size` with the seam at
    /// `seam` points down: the seam row stretched over `held` (empty when the
    /// seam is at the very top), the whole texture stretched over `body`.
    public static func textureRegions(in size: CGSize, seam: CGFloat) -> (held: CGRect, body: CGRect) {
        let seamY = constrain(seam, 0, size.height)
        let held = seamY > 0.5 ? CGRect(x: 0, y: 0, width: size.width, height: seamY.rounded()) : .zero
        let body = CGRect(x: 0, y: seamY.rounded(), width: size.width, height: (size.height - seamY).rounded())
        return (held, body)
    }
}
