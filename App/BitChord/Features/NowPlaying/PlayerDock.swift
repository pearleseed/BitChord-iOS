import BitChordCore
import SwiftUI
import UIKit

/// The mini player's cover as one tab's bar last placed it, in window points.
struct MiniArt: Equatable {
    var rect: CGRect
    var corner: CGFloat
}

/// One frame of the player between the mini player and fully open: everything a view needs, as a
/// value. Built by ``PlayerDock/frame(miniOn:)``; pure from here down.
struct DockFrame: Equatable {
    /// 1 fully open, 0 down on the mini player. The real position: the player is offset by it.
    var fraction: CGFloat
    /// Window height, the whole of the player's travel.
    var travel: CGFloat
    /// Where the artwork docks this frame. Nil: nothing to dock into.
    var mini: MiniArt?
    /// A player is up, there is a cover to dock into, and Reduce animation is off.
    var docks: Bool
    /// How strong the top edge's dissolve is this frame, 0 to 1. Built by the dock; see
    /// ``PlayerDock/edgeShare``.
    var edgeShare: CGFloat = 0

    /// What the artwork and the fade read: held at 1 while not docking (Android's `dockT`).
    var artworkProgress: CGFloat { docks ? fraction : 1 }
    /// How far below fully open the player is drawn (Android's `position()`). Docked on the mini
    /// player the player is invisible (fade 0), so it stays laid out on screen instead: a view
    /// parked below the window gets no geometry updates, and its first layout was the one the
    /// whole flight landed on (verify 53 and 57).
    var stageOffset: CGFloat { docks && fraction == 0 ? 0 : (1 - fraction) * travel }
    /// Never quite 0: a view at opacity 0 is dropped from the render tree and stops reporting its
    /// geometry, so a player docked on the mini player would keep its first layout (Android's 1/255).
    var fade: Double { max(Double(PlayerDockMotion.fade(artworkProgress)), 1.0 / 255) }
    var scrim: Double { PlayerDockMotion.scrimAlpha * Double(fraction) }
    /// How deep the sheet's top edge has dissolved this frame, in points: up as soon as it moves,
    /// clear as it lands. 0 when not docking (Reduce animation, nothing to dock into).
    var edge: CGFloat { docks ? edgeShare * PlayerDockMotion.edgeBand(travel: travel) : 0 }
    /// `edge` as a share of the band at full strength: 0 to 1.
    var edgeStrength: CGFloat { docks ? edgeShare : 0 }
    /// The nerd stats are drawn at the artwork's open place, not flown with it, so while the
    /// artwork is in flight to the mini cover they hang in the air: shown only at rest. Not
    /// docking, the stats ride the stage with the artwork.
    var showsStats: Bool { !docks || fraction == 1 }

    /// Where and how the artwork is drawn this frame, in window points. At t = 1 it is `open`
    /// with the rest shape and pose. Not docking, it rides the stage: `open` pushed down by the
    /// player's own offset, with nothing blended.
    func artwork(open: CGRect, shape: ArtworkShape, pose: ArtworkPose) -> ArtworkPlacement {
        guard docks, let mini else {
            return ArtworkPlacement(
                rect: open.offsetBy(dx: 0, dy: stageOffset),
                corner: shape.dissolves ? 0 : shape.corner,
                shadow: shape.castsShadow && !shape.dissolves ? 1 : 0,
                dissolve: shape.dissolves ? 1 : 0,
                scale: pose.scale, offset: pose.offset
            )
        }
        let shown = shape.dissolves ? artworkProgress : 0
        func lerp(_ startValue: CGFloat, _ endValue: CGFloat) -> CGFloat {
            startValue * (1 - artworkProgress) + endValue * artworkProgress
        }
        return ArtworkPlacement(
            rect: PlayerDockMotion.rect(open: open, mini: mini.rect, t: artworkProgress, travel: travel),
            corner: lerp(mini.corner, shape.dissolves ? PlayerDockMotion.cardCorner * (1 - shown) : shape.corner),
            shadow: shape.castsShadow ? max(1 - 2 * shown, 0) * artworkProgress : 0,
            dissolve: shown,
            scale: 1 - artworkProgress + pose.scale * artworkProgress,
            offset: CGSize(width: pose.offset.width * artworkProgress, height: pose.offset.height * artworkProgress)
        )
    }
}

/// The artwork's resting look on one surface.
struct ArtworkShape: Equatable {
    /// 8 on the card, 6 on the collapsed thumb, 10 in landscape. The banner computes its own.
    var corner: CGFloat
    /// A picture is showing: the placeholder tile casts no shadow.
    var castsShadow: Bool
    /// The full-bleed banner: its gradient foot and its square corners belong to rest.
    var dissolves = false

    var role: ArtworkRole { dissolves ? .banner : .sleeve }
}

/// Which drawn artwork this is: the sleeve and the banner are told apart in the probe.
enum ArtworkRole: Hashable { case sleeve, banner }

/// The artwork's own moves at rest (paused shrink, skip nudge, queue-pull lift), blended out by t.
struct ArtworkPose: Equatable {
    var scale: CGFloat = 1
    var offset: CGSize = .zero
    static let rest = ArtworkPose()
}

struct ArtworkPlacement: Equatable {
    /// Window points.
    var rect: CGRect
    var corner: CGFloat
    /// Share of the rest shadow (0.35 / r14 / y8).
    var shadow: CGFloat
    /// Share of the banner's gradient foot; 0 is a hard edge.
    var dissolve: CGFloat
    var scale: CGFloat
    var offset: CGSize
}

/// Android 1.8's numbers and the decisions built on them. No views, no state.
enum PlayerDockMotion {
    static let stiffness: Double = 195
    static let settledPoints: CGFloat = 0.5
    /// The least time a slide takes over what is left of its way: a release can't hand over more
    /// speed than covers the remaining distance in this long.
    static let leastSettle: CGFloat = 0.15
    static let fadeLead: CGFloat = 0.15
    static let scrimAlpha: Double = 0.32
    static let flickSpeed: CGFloat = 400
    static let pullBias: CGFloat = 1.5
    static let liftRate: CGFloat = 0.5
    static let liftEase: CGFloat = 72
    static let pullTopMargin: CGFloat = 100
    /// Under Reduce animation the same spring runs this much faster, landing near the old 0.2 s ease.
    static let reducedPace: Double = 3.5
    static let cardCorner: CGFloat = 8
    /// The dissolving band along the moving sheet's top edge at full strength: a fifth of the
    /// window's height (180 pt on a 6.1" phone, 250 on a 12.9" iPad), kept between a landscape
    /// phone's 96 and 260 so a short window still shows the content under the band.
    static func edgeBand(travel: CGFloat) -> CGFloat { clamp(travel * 0.21, 96, 260) }
    /// How much of the system's dark blur the band reaches at its edge.
    static let edgeBlur: CGFloat = 0.45
    static let layoutWait: Duration = .milliseconds(300)
    static let layoutQuiet: Duration = .milliseconds(80)
    static let liftSpringBack = Animation.interpolatingSpring(mass: 1, stiffness: 400, damping: 26)

    static func rect(open: CGRect, mini: CGRect, t progress: CGFloat, travel: CGFloat) -> CGRect {
        let ride = travel > 0 ? clamp((mini.minY - open.minY) / travel, 0, 1) : 0
        let from = open.offsetBy(dx: 0, dy: (1 - progress) * travel * ride)
        func lerp(_ startValue: CGFloat, _ endValue: CGFloat, by share: CGFloat) -> CGFloat {
            startValue * (1 - share) + endValue * share
        }
        // The size leaves its rest with no speed: taken straight from t, a banner dropped into an
        // inset card with its edges showing the moment the sheet moved.
        let grown = 1 - (1 - progress) * (1 - progress)
        return CGRect(
            x: lerp(mini.minX, from.minX, by: grown),
            y: flightY(open: open, mini: mini, t: progress, travel: travel) ?? lerp(mini.minY, from.minY, by: progress),
            width: lerp(mini.width, from.width, by: grown), height: lerp(mini.height, from.height, by: grown)
        )
    }

    /// The artwork's height on a trip: it leaves its place at the sheet's own speed and lands on
    /// the mini cover at no speed. Eased toward its place alone, it trailed the header by about 50 pt
    /// halfway up and caught up in the spring's last stretch: the cover snapped into its slot on
    /// arrival. Nil when the cover is too near the top for this curve to stay above it.
    private static func flightY(open: CGRect, mini: CGRect, t progress: CGFloat, travel: CGFloat) -> CGFloat? {
        // On the mini player it is exactly the cover, which this sum misses by a rounding error.
        guard travel > 0, progress > 0 else { return nil }
        let ride = (mini.minY - open.minY) / travel
        guard ride >= 1.0 / 3 else { return nil }
        let left = 1 - progress
        return open.minY + travel * (left + (3 * ride - 2) * left * left + (1 - 2 * ride) * left * left * left)
    }

    static func fade(_ progress: CGFloat) -> CGFloat { clamp((progress - fadeLead) / (1 - fadeLead), 0, 1) }

    /// The banner's clip over its still cover. They are framed differently, so blended across the
    /// trip they read as a double exposure: the clip goes only near the mini cover, where the
    /// artwork is small.
    static func clipFade(_ progress: CGFloat) -> CGFloat { clamp((progress - 0.05) / 0.15, 0, 1) }

    /// The band's depth by how far through the move the player is: up to full over the first 30% of
    /// the way, then clearing at one steady rate until it lands. Held to 68% and cleared on a curve,
    /// the sheet's visible edge suddenly ran about 40% faster near the top; up in 7%, a small drag
    /// took the handle and caption away at once.
    static func edge(_ moved: CGFloat, travel: CGFloat) -> CGFloat {
        edgeBand(travel: travel) * edgeShare(moved)
    }

    /// ``edge(_:travel:)`` as a share of the band, 0 to 1.
    static func edgeShare(_ moved: CGFloat) -> CGFloat {
        guard moved > 0, moved < 1 else { return 0 }
        return min(moved / 0.3, (1 - moved) / 0.7)
    }

    /// A finger's travel scaled so that reaching the window's far edge is the whole way. A pull
    /// up starts on the mini player, above the window's bottom, and a drag down starts below its
    /// top: followed 1:1 the finger ran out with the player still short of the end, and the
    /// release covered the rest in a frame or two, a jump (55 pt in a windowed iPad app).
    /// `start` and `edge` are window points; at most twice the finger's travel.
    static func reach(_ translation: CGFloat, from start: CGFloat, toward edge: CGFloat, travel: CGFloat) -> CGFloat {
        let room = abs(edge - start)
        guard room > 1, travel > 0 else { return translation }
        return translation * clamp(travel / room, 1, 2)
    }

    /// How far below fully open a pull from the mini player holds the player. Fully open comes
    /// ``pullTopMargin`` short of the window's top, where a finger stops: reaching only for the edge
    /// itself, the player stopped about 65 pt short under the finger and the release jumped the rest.
    static func pullOffset(_ translation: CGFloat, from start: CGFloat, travel: CGFloat) -> CGFloat {
        travel + reach(translation, from: start, toward: pullTopMargin, travel: travel)
    }

    static func pullLift(_ pulled: CGFloat) -> CGFloat {
        liftRate * 2 * liftEase * ((1 + max(pulled, 0) / liftEase).squareRoot() - 1)
    }

    enum MiniAxis: Equatable { case pull, swipe, scroll }
    /// Decided once, at the slop: up and within 1.5× sideways is a pull; mostly sideways is a skip
    /// swipe; anything else belongs to the page behind. `pullAllowed` false turns pulls into scrolls.
    static func miniAxis(_ translation: CGSize, pullAllowed: Bool) -> MiniAxis {
        let deltaX = abs(translation.width)
        let deltaY = translation.height
        if deltaY < 0, deltaX < -deltaY * pullBias { return pullAllowed ? .pull : .scroll }
        return deltaX > abs(deltaY) ? .swipe : .scroll
    }

    /// A released pull: the faster of the lift-off and whole-pull speeds; a flick (≥ 400 pt/s)
    /// decides by direction, otherwise above half way opens. `offset` is how far below fully open
    /// the player was let go; velocities in pt/s, + = downward.
    static func pullRelease(
        offset: CGFloat, travel: CGFloat,
        releaseVelocity: CGFloat, averageVelocity: CGFloat
    ) -> (opens: Bool, velocity: CGFloat) {
        let speed = abs(releaseVelocity) >= abs(averageVelocity) ? releaseVelocity : averageVelocity
        let opens = abs(speed) >= flickSpeed ? speed < 0 : offset < travel / 2
        return (opens, speed)
    }

    /// Critically damped spring, closed form. Settled once within
    /// `threshold` of the target; the value is clamped to [0, 1].
    static func spring(
        from: CGFloat, to destination: CGFloat, velocity: CGFloat,
        elapsed: TimeInterval, threshold: CGFloat
    ) -> (value: CGFloat, velocity: CGFloat, settled: Bool) {
        let omega = stiffness.squareRoot()
        let tau = max(elapsed, 0)
        let decimal = Double(from - destination)
        let parsedValue = Double(velocity)
        let decay = exp(-omega * tau)
        let horizontal = Double(destination) + (decimal + (parsedValue + omega * decimal) * tau) * decay
        let speed = (parsedValue - omega * (parsedValue + omega * decimal) * tau) * decay
        let value = clamp(CGFloat(horizontal), 0, 1)
        return (value, CGFloat(speed), abs(CGFloat(horizontal) - destination) <= threshold)
    }

    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        min(max(value, low), high)
    }
}

/// Where Now Playing is between the mini player and fully open, and the only thing that moves it.
/// Opened with `open`, closed with `close`, held under a finger with `hold`, whoever asks.
@MainActor
@Observable
final class PlayerDock {
    var isPresented = false
    /// 0 on the mini player, 1 open. Read per frame, only through ``DockFrame``.
    var fraction: CGFloat = 0
    /// The mini cover stands aside (Android `coversMiniArt`). Flips twice a trip.
    var coversMiniArt = false
    /// A trip is under way: canvas clips pause. Flips twice a trip.
    var isMoving = false
    /// The banner is drawn over the rest of the player. Only once that has faded out, so the change
    /// of order can't be seen. Flips twice a trip.
    var bannerOverPlayer = false
    /// Window height, written by RootTabView only.
    var travel: CGFloat = 0

    var miniArt: [AppTab: MiniArt] = [:]
    var attached = false
    @ObservationIgnored var lastLayoutChange = ContinuousClock.now
    /// Whether the full-bleed banner stands in for the sleeve. Latched for a trip: a report is taken
    /// only at rest, before the slide has moved, or when none is held yet, so a banner that settles
    /// mid-open swaps in at t = 1. The landing rect itself stays live: the layout is still settling
    /// in the first frames of an open, and a rect latched then flew to the wrong place (verify 47).
    @ObservationIgnored var landingIsBanner: Bool?
    @ObservationIgnored var closing = false
    @ObservationIgnored var held = false
    /// The way the player is heading: set as a finger takes hold and as a slide starts.
    @ObservationIgnored var headingUp = true
    /// A slide that turned back mid-trip: the edge's strength as it turned, let go over the
    /// slide's span. Outlives the slide when a finger catches it; a new trip clears it.
    @ObservationIgnored var carry: (share: CGFloat, from: CGFloat, to: CGFloat)?
    @ObservationIgnored var slide: Slide?
    @ObservationIgnored var pendingOpenVelocity: CGFloat?
    @ObservationIgnored var layoutWait: Task<Void, Never>?
    @ObservationIgnored var layoutSettleTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) var link: CADisplayLink?
    @ObservationIgnored let reduced: @MainActor () -> Bool
    @ObservationIgnored let drivesFrames: Bool

    init(reduced: @escaping @MainActor () -> Bool = PlayerDock.systemReduced, drivesFrames: Bool = true) {
        self.reduced = reduced
        self.drivesFrames = drivesFrames
    }

    deinit {
        link?.invalidate()
        layoutWait?.cancel()
        layoutSettleTask?.cancel()
    }

    #if DEBUG
        /// `-dockTimeScale N` runs the clock N times slower, so a drive can screenshot any frame of
        /// a tap-open or a close without a finger holding it.
        static let timeScale: Double = max(UserDefaults.standard.double(forKey: "dockTimeScale"), 1)

        /// Publish the rendered and expected rectangles together. Separate callbacks
        /// exposed the previous frame's rendered rect next to a new placement.
        struct ArtworkSample: Equatable {
            let progress: CGFloat
            let mini: CGRect?
            let open: CGRect
            let placed: CGRect
            let shown: CGRect
        }

        private var artworkSamples: [ArtworkRole: ArtworkSample] = [:]

        /// XCTest can wait for the entire spring before returning from a tap. Retain
        /// one measured frame from each trip so the drive can still check its actual geometry.
        struct FlightSample {
            let artwork: ArtworkSample
            let fraction: CGFloat
            let covered: Bool
        }

        @ObservationIgnored var flightSample: FlightSample?

        func recordArtwork(_ sample: ArtworkSample?, for role: ArtworkRole) {
            artworkSamples[role] = sample
            guard slide != nil, flightSample == nil, (0.4...0.6).contains(fraction), let sample else { return }
            flightSample = FlightSample(artwork: sample, fraction: fraction, covered: coversMiniArt)
        }

        /// On rotation SwiftUI can keep the outgoing portrait thumbnail mounted at its initial
        /// position. Read whichever surface is following this frame, preferring the active sleeve
        /// over the banner behind it when both are moving together.
        func artworkSample(at progress: CGFloat) -> ArtworkSample? {
            guard let sleeve = artworkSamples[.sleeve] else { return artworkSamples[.banner] }
            guard let banner = artworkSamples[.banner] else { return sleeve }
            return abs(sleeve.progress - progress) <= abs(banner.progress - progress) ? sleeve : banner
        }

        /// What `hold` saw after the cover was already up.
        @ObservationIgnored var holds = HoldTrace()
        struct HoldTrace {
            var count = 0
            var low: CGFloat = 1
            var high: CGFloat = 0
            mutating func record(_ fraction: CGFloat) {
                count += 1
                low = min(low, fraction)
                high = max(high, fraction)
            }
        }
    #else
        static let timeScale: Double = 1
    #endif
}
