import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Crossfade

/// One layer of the mesh backdrop: a mesh at an opacity.
public struct ArtworkMeshLayer: Hashable, Sendable {
    public let mesh: ArtworkMesh
    public let opacity: Double
}

/// The mesh backdrop's crossfade between two covers — the state machine behind
/// `ArtworkMeshBackdrop`'s `LaunchedEffect(mesh)`.
///
/// What crossfades is a pair of *layers*, not a pair of colours: the outgoing
/// mesh stays drawn at full opacity until the incoming one, drawn over it, has
/// faded all the way in. (Drawing two opaque layers is equivalent to one mesh
/// whose colours are ``ThemeColor/mixed(with:fraction:)`` — straight sRGB —
/// which is what a view that merges them into one `MeshGradient` should use.)
///
/// - The first mesh has nothing to fade *from*: it's shown at once.
/// - "Reduce animation": every change is a cut.
/// - A change arriving mid-fade: whatever was fading in has been on screen for a
///   while and is what the new one fades *from* — it is promoted to ``shown``
///   first. Leaving it would restart the fade from the mesh before it, and a clip
///   sending frames faster than the fade runs would never settle at all.
/// - Nil (a track whose cover hasn't been read) changes nothing: the last mesh
///   stays on screen rather than blanking. On Android a nil mid-fade also freezes
///   the fade part-way (the coroutine is cancelled); here the fade just finishes.
public struct ArtworkMeshCrossfade: Hashable, Sendable {
    /// Long enough to read as the screen changing colour rather than cutting, and
    /// comfortably inside the interval a clip's frames arrive on
    /// (``ArtworkMeshBackdropStyle/canvasRefreshInterval``). It has to finish
    /// before the next one lands, or the backdrop never settles where a frame
    /// actually put it.
    public static let fadeDuration: TimeInterval = 0.9

    public private(set) var shown: ArtworkMesh?
    public private(set) var incoming: ArtworkMesh?
    public private(set) var fadeStart: TimeInterval = 0
    private var lastReceived: ArtworkMesh?

    public init(mesh: ArtworkMesh? = nil) {
        shown = mesh
        lastReceived = mesh
    }

    /// Feeds the backdrop the mesh that should now be on screen.
    public mutating func receive(_ mesh: ArtworkMesh?, at time: TimeInterval, reduceAnimation: Bool) {
        guard let next = mesh else {
            lastReceived = nil
            return
        }
        if next == lastReceived { return }
        lastReceived = next

        if let fadingIn = incoming {
            shown = fadingIn
        }
        incoming = nil
        if next == shown { return }
        if shown == nil || reduceAnimation {
            shown = next
            return
        }
        incoming = next
        fadeStart = time
    }

    /// The incoming mesh's opacity, eased.
    public func incomingOpacity(at time: TimeInterval) -> Double {
        guard incoming != nil else { return 0 }
        let linear = constrain((time - fadeStart) / Self.fadeDuration, 0, 1)
        return ThemingMotion.fastOutSlowIn(linear)
    }

    /// Whether nothing is fading — the view can stop redrawing every frame.
    public func isSettled(at time: TimeInterval) -> Bool {
        incoming == nil || time - fadeStart >= Self.fadeDuration
    }

    /// Completes a finished fade: the incoming mesh becomes the shown one.
    public mutating func settle(at time: TimeInterval) {
        if let fadingIn = incoming, time - fadeStart >= Self.fadeDuration {
            shown = fadingIn
            incoming = nil
        }
    }

    /// What to draw, bottom to top.
    public func layers(at time: TimeInterval) -> [ArtworkMeshLayer] {
        var layers = [ArtworkMeshLayer]()
        if let shown {
            layers.append(ArtworkMeshLayer(mesh: shown, opacity: 1))
        }
        if let incoming {
            let opacity = incomingOpacity(at: time)
            if opacity > 0.001 {
                layers.append(ArtworkMeshLayer(mesh: incoming, opacity: opacity))
            }
        }
        return layers
    }
}

/// The mesh backdrop's surface constants (`ArtworkMeshBackdrop`).
public enum ArtworkMeshBackdropStyle {
    /// Drawn only until an artwork has been read — never a colour anyone chose.
    /// Also the opaque floor under the mesh: the player is a sheet over the app's
    /// own pages and every pixel of it has to be opaque.
    public static let fallback = ThemeColor(argb: 0xFF12_1212)
    /// Narrow on purpose, and not what makes the backdrop smooth — the texture is
    /// already resampled. It takes the last of the edge off. Skipped when the
    /// user reduces blur.
    public static let blurRadius: CGFloat = 32
    /// Enough of a scrim to keep white text off a bright sleeve, and no more:
    /// these are the sleeve's own colours, and a sleeve that ends dark should
    /// leave a dark screen.
    public static let scrimStops: [ThemeGradientStop] = [
        ThemeGradientStop(location: 0, color: ThemeColor.black.withAlpha(0.06)),
        ThemeGradientStop(location: 1, color: ThemeColor.black.withAlpha(0.30))
    ]
    /// How often the player re-reads a playing Canvas clip's colours. The read is
    /// the expensive half (a frame grab); the fade is over well inside the gap.
    public static let canvasRefreshInterval: TimeInterval = 3
    /// How many goes a cover's read gets, and the wait between them — matched to
    /// the cover image's own retry so the two never disagree about whether a
    /// track has a picture.
    public static let loadAttempts = 4
    public static let retryDelay: TimeInterval = 1.5
    /// A session's worth of covers, at four kilobytes of texture each.
    static let cacheEntries = 64

    public static func blurRadius(reduceDynamicBlur: Bool) -> CGFloat {
        reduceDynamicBlur ? 0 : blurRadius
    }
}

// MARK: - Kotlin / Java determinism

/// Java's `String.hashCode()`: `s[0]·31^(n-1) + … + s[n-1]` over UTF-16 code
/// units, wrapping at 32 bits.
func javaStringHashCode(_ string: String) -> Int32 {
    var hash: Int32 = 0
    for unit in string.utf16 {
        hash = hash &* 31 &+ Int32(unit)
    }
    return hash
}

/// `kotlin.random.Random(seed: Int)` — Marsaglia's xorwow as the Kotlin
/// standard library implements it (`XorWowRandom`), so a seed produces the same
/// sequence here as on Android.
struct KotlinXorWowRandom {
    private var stateX: Int32
    private var stateY: Int32
    private var stateZ: Int32
    private var stateW: Int32
    private var stateV: Int32
    private var addend: Int32

    init(seed: Int32) {
        self.init(seed1: seed, seed2: seed >> 31)
    }

    init(seed1: Int32, seed2: Int32) {
        stateX = seed1
        stateY = seed2
        stateZ = 0
        stateW = 0
        stateV = ~seed1
        addend = (seed1 << 10) ^ Int32(bitPattern: UInt32(bitPattern: seed2) >> 4)
        precondition(
            (stateX | stateY | stateZ | stateW | stateV) != 0, "Initial state must have at least one non-zero element.")
        // Some trivial seeds produce several values with zeroes in the upper bits, so the first 64 are discarded.
        for _ in 0..<64 {
            _ = nextInt()
        }
    }

    mutating func nextInt() -> Int32 {
        var progress = stateX
        progress = progress ^ Int32(bitPattern: UInt32(bitPattern: progress) >> 2)
        stateX = stateY
        stateY = stateZ
        stateZ = stateW
        let initialValue = stateV
        stateW = initialValue
        progress = (progress ^ (progress << 1)) ^ initialValue ^ (initialValue << 4)
        stateV = progress
        addend = addend &+ 362_437
        return progress &+ addend
    }

    mutating func nextBits(_ bitCount: Int) -> Int32 {
        Self.takeUpperBits(nextInt(), bitCount)
    }

    /// `Int.takeUpperBits`: `ushr(32 - bitCount) and (-bitCount).shr(31)`, with
    /// the JVM's five-bit shift-count masking.
    static func takeUpperBits(_ value: Int32, _ bitCount: Int) -> Int32 {
        let shifted = Int32(bitPattern: UInt32(bitPattern: value) >> UInt32((32 - bitCount) & 31))
        return shifted & (Int32(truncatingIfNeeded: -bitCount) >> 31)
    }

    mutating func nextBoolean() -> Bool {
        nextBits(1) != 0
    }

    /// `nextInt(until)` for a positive bound.
    mutating func nextInt(until count: Int32) -> Int32 {
        precondition(count > 0, "bound must be positive")
        if count & (0 &- count) == count {
            return nextBits(31 - count.leadingZeroBitCount)
        }
        var bits: Int32
        var value: Int32
        repeat {
            bits = Int32(bitPattern: UInt32(bitPattern: nextInt()) >> 1)
            value = bits % count
        } while bits &- value &+ (count - 1) < 0
        return value
    }
}
