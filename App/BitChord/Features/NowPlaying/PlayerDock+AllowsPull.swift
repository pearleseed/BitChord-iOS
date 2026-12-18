import BitChordCore
import SwiftUI
import UIKit

extension PlayerDock {
    /// Pulls from the mini player are on (off under Reduce animation, or before a window is measured).
    var allowsPull: Bool { travel > 0 && !reduced() }

    struct Slide {
        var from: CGFloat, destination: CGFloat, velocity: CGFloat // fraction units, fraction/s
        var start: CFTimeInterval?
        var then: (@MainActor () -> Void)?
    }

    /// Reduce animation, the app's switch or the system's.
    static func systemReduced() -> Bool {
        #if DEBUG
            // A drive can't flip either switch from a launch argument: `-dockReduce YES`.
            if UserDefaults.standard.bool(forKey: "dockReduce") { return true }
        #endif
        return AppSettings.shared.reduceAnimation || UIAccessibility.isReduceMotionEnabled
    }

    func frame(miniOn tab: AppTab) -> DockFrame {
        let mini = miniArt[tab]
        return DockFrame(
            fraction: fraction, travel: travel, mini: mini,
            docks: isPresented && mini != nil && !reduced(), edgeShare: edgeShare)
    }

    /// How far along the whole trip the player is, by the way it is heading: the fraction going
    /// up, 1 − fraction going down. The whole trip, not the current slide: a finger let go near
    /// the top hands over to a short slide, and measured from the slide's own start the band
    /// would flash full again over its last few points. At rest the player is where it was
    /// heading, 1.
    var moved: CGFloat { min(max(headingUp ? fraction : 1 - fraction, 0), 1) }

    /// The dissolve's strength: the curve along the trip, except on a slide that turned back from
    /// the way the player was heading (a pull let go short, a drag flicked back open). Its trip
    /// starts over from the far end, where the curve reads differently, so such a slide carries
    /// the strength it started with and lets it go as it lands.
    var edgeShare: CGFloat {
        if let carry, carry.to != carry.from {
            return carry.share * (1 - min(max((fraction - carry.from) / (carry.to - carry.from), 0), 1))
        }
        return PlayerDockMotion.edgeShare(moved)
    }

    var presentation: Binding<Bool> {
        Binding(
            get: { self.isPresented },
            set: { enabled in
                if !enabled, self.isPresented { self.reset() }
            })
    }

    /// Slides the player fully open from wherever it is, carrying `velocity` (pt/s, + = down).
    /// Not presented: raises the cover at fraction 0 with no UIKit slide, and starts once the
    /// player has appeared (≤ 300 ms). Idempotent while already opening or open.
    func open(velocity: CGFloat = 0) {
        held = false
        if isPresented {
            if pendingOpenVelocity != nil { return }
            if !closing, slide == nil, fraction == 1 { return }
            if !closing, slide?.destination == 1, velocity == 0 { return }
        }
        #if DEBUG
            flightSample = nil
        #endif
        closing = false
        guard !isPresented else {
            start(to: 1, velocity: velocity)
            return
        }
        setFraction(0)
        pendingOpenVelocity = velocity
        setPresented(true)
        layoutWait = Task { [weak self] in
            try? await Task.sleep(for: PlayerDockMotion.layoutWait)
            guard !Task.isCancelled else { return }
            self?.startPendingOpen()
        }
    }

    /// Docks the player into the mini player from wherever it is, then drops the cover with no
    /// slide of its own. A second call while closing does nothing (Android's `closing` guard).
    func close(velocity: CGFloat = 0) {
        held = false
        guard isPresented, !closing else { return }
        closing = true
        #if DEBUG
            flightSample = nil
        #endif
        cancelPendingOpen()
        if fraction == 0 || travel <= 0 { return finishClose() }
        start(to: 0, velocity: max(velocity, 0)) { [self] in finishClose() }
    }

    /// A finger holds the player `offset` points below fully open. Cancels any slide. From a
    /// closed player (the mini player's pull) it raises the cover first, if pulls are allowed.
    func hold(offset: CGFloat) {
        guard travel > 0 else { return }
        // A finger caught at rest heads away from the end it is at; one caught mid-slide keeps the
        // slide's heading (set when it started), so the band doesn't jump at the catch.
        if !self.held, slide == nil {
            headingUp = !isPresented || fraction < 0.5
            carry = nil
        }
        let held = min(max(1 - offset / travel, 0), 1)
        if !isPresented {
            guard allowsPull else { return }
            setFraction(held)
            setPresented(true)
        } else {
            #if DEBUG
                holds.record(held)
            #endif
        }
        slide = nil
        stopLink()
        closing = false
        self.held = true
        cancelPendingOpen()
        setFraction(held)
        refreshFlags()
    }

    /// A gesture the system cancelled never released its hold: settle the player rather than leave
    /// it part-way. The mini player's pull docks; the open player's own drags settle open. A no-op
    /// once `open` or `close` has decided.
    func abandonHold(settlingOpen: Bool = false) {
        guard held else { return }
        if settlingOpen { open() } else { close() }
    }

    func reportBanner(_ isBanner: Bool) {
        guard acceptsReports || landingIsBanner == nil else { return }
        landingIsBanner = isBanner
    }

    func isBanner(live: Bool) -> Bool {
        isMoving ? landingIsBanner ?? live : live
    }

    private var acceptsReports: Bool { fraction == 0 || fraction == 1 }

    /// A tab's cover is kept once placed, through the tab going off screen: a hidden tab's bar
    /// gets `onDisappear` while another tab is up, and coming back relays it out only if its place
    /// moved, so a rect dropped there was never reported again and the cover slid instead of
    /// flying. A bar that is rebuilt reports its place again on its first layout.
    func reportMiniArt(_ art: MiniArt, on tab: AppTab) {
        if miniArt[tab] != art { miniArt[tab] = art }
    }

    func playerDidAppear() {
        attached = true
        if drivesFrames { startOnceLayoutSettles() } else { startPendingOpen() }
        refreshFlags()
    }

    /// The artwork's landing moved (called by `.docked`). The player has been laid out in
    /// stages, so a flight that starts on the first pass heads for a place that is gone by the
    /// time it arrives.
    func layoutDidChange() {
        lastLayoutChange = ContinuousClock.now
    }

    func playerDidDisappear() {
        attached = false
        refreshFlags()
    }

    /// Advances the slide to `now` (display link; tests call it directly with `drivesFrames: false`).
    func step(to now: CFTimeInterval) {
        guard var current = slide else { return }
        let start = current.start ?? now
        if current.start == nil {
            current.start = now
            slide = current
        }
        let result = PlayerDockMotion.spring(
            from: current.from, to: current.destination, velocity: current.velocity,
            elapsed: (now - start) * (reduced() ? PlayerDockMotion.reducedPace : 1) / Self.timeScale,
            threshold: PlayerDockMotion.settledPoints / max(travel, 1)
        )
        setFraction(result.settled ? current.destination : result.value)
        refreshFlags()
        guard result.settled else { return }
        slide = nil
        stopLink()
        current.then?()
    }

    // MARK: Private

    func start(to target: CGFloat, velocity: CGFloat, then: (@MainActor () -> Void)? = nil) {
        let upward = target >= fraction
        let midTrip = fraction > 0 && fraction < 1
        // Turned back mid-trip: carry the strength from here. Carrying on the same way mid-trip
        // keeps any carry already running; from either end a new trip starts.
        if !midTrip {
            carry = nil
        } else if upward != headingUp {
            carry = (edgeShare, fraction, target)
        }
        headingUp = upward
        // A finger let go near the end hands over its speed at lift-off, which spikes; uncapped it
        // crossed the last 15-20 pt in one frame, overshot and was stopped at the end: the player
        // jumped to the top (measured from a screen recording). Capped by the distance left, a flick from midway
        // keeps its speed and a release near the end settles over a few frames.
        let cap = abs(target - fraction) / PlayerDockMotion.leastSettle
        let speed = min(max(-velocity / max(travel, 1), -cap), cap)
        slide = Slide(from: fraction, destination: target, velocity: speed, start: nil, then: then)
        if drivesFrames { startLink() }
    }

    /// Starts a waiting open once the layout has been quiet for `layoutQuiet`; `layoutWait` still
    /// starts it at the latest.
    private func startOnceLayoutSettles() {
        layoutSettleTask?.cancel()
        layoutSettleTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.pendingOpenVelocity != nil,
                ContinuousClock.now - self.lastLayoutChange < PlayerDockMotion.layoutQuiet
            {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard !Task.isCancelled else { return }
            self?.startPendingOpen()
        }
    }

    private func startPendingOpen() {
        guard let velocity = pendingOpenVelocity, isPresented else { return }
        cancelPendingOpen()
        start(to: 1, velocity: velocity)
    }

    private func cancelPendingOpen() {
        pendingOpenVelocity = nil
        layoutWait?.cancel()
        layoutWait = nil
        layoutSettleTask?.cancel()
        layoutSettleTask = nil
    }

    private func finishClose() {
        landingIsBanner = nil
        slide = nil
        stopLink()
        setFraction(0)
        setPresented(false)
        closing = false
        refreshFlags()
    }

    private func reset() {
        landingIsBanner = nil
        slide = nil
        stopLink()
        cancelPendingOpen()
        closing = false
        held = false
        setFraction(0)
        isPresented = false
        refreshFlags()
    }

    private func setPresented(_ presented: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { isPresented = presented }
    }

    private func setFraction(_ value: CGFloat) {
        if fraction != value { fraction = value }
    }

    /// Writes `isMoving` / `coversMiniArt` only when they change (@Observable doesn't dedupe).
    private func refreshFlags() {
        let calm = reduced()
        let moving = isPresented && fraction < 1 && !calm && !miniArt.isEmpty
        let covers = isPresented && attached && !calm && fraction > 0
        if moving != isMoving { isMoving = moving }
        let over = moving && fraction <= PlayerDockMotion.fadeLead
        if over != bannerOverPlayer { bannerOverPlayer = over }
        // Not moving, nothing is latched: the next trip locks in what the player shows when it
        // starts (see ``reportBanner(_:)``). Kept, a banner that settled mid-open was still latched
        // as the sleeve, and the close began by snapping the whole layout to it. Cleared on every
        // pass at rest, not only as the flag flips, which a trip with no mini cover never does.
        if !moving { landingIsBanner = nil }
        if covers != coversMiniArt { coversMiniArt = covers }
    }
}

extension PlayerDock {

    private func startLink() {
        guard link == nil else { return }
        let clock = FrameClock { [weak self] timestamp in self?.step(to: timestamp) }
        let link = CADisplayLink(target: clock, selector: #selector(FrameClock.fire(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 80)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }
}

/// The display link's target: a plain NSObject, since a `CADisplayLink` wants a selector.
@MainActor
private final class FrameClock: NSObject {
    private let tick: @MainActor (CFTimeInterval) -> Void
    init(tick: @escaping @MainActor (CFTimeInterval) -> Void) { self.tick = tick }
    @objc func fire(_ link: CADisplayLink) { tick(link.timestamp) }
}

extension AppRouter {
    var dockFrame: DockFrame { nowPlaying.frame(miniOn: selectedTab) }
}

extension View {
    /// The whole player: offset by the real position, with the 0.32·fraction scrim behind it from
    /// the window's top. Applied once, in NowPlayingScreen. The only per-frame reader, so a frame
    /// invalidates this body and not the player's.
    func dockStage() -> some View { modifier(DockStage()) }
    /// The rest of the player: opacity `fade(t)`, gone with 15% of the way still to go, and cut
    /// clear along the moving sheet's top edge. Backdrop, foreground, landscape content and the
    /// banner's clip. What rides the flying artwork (its canvas, the nerd stats) passes
    /// `cutsEdge: false`: the edge is the sheet's, and the artwork flies out past it.
    func dockFade(cutsEdge: Bool = true) -> some View { modifier(DockFade(cutsEdge: cutsEdge)) }
    /// The banner's clip: opacity ``PlayerDockMotion/clipFade(_:)``, never quite 0, for the reason
    /// ``DockFrame/fade`` gives.
    func dockClipFade() -> some View { modifier(DockClipFade()) }
    /// The nerd stats on the artwork's foot: faded like the rest of the player, and not drawn
    /// while the artwork is flying, since they don't fly with it.
    func dockStats() -> some View { modifier(DockStats()) }
    /// The artwork at `open` (in this view's space), flown to the mini cover by t: frame, position,
    /// corner clip, shadow, banner dissolve and pose. At t = 1 it is the artwork's rest look.
    /// Rides inside the stage, so its place is the window place less the stage's offset.
    func docked(open: CGRect, shape: ArtworkShape, pose: ArtworkPose = .rest) -> some View {
        modifier(Docked(open: open, shape: shape, pose: pose))
    }
    /// A place in the layout the artwork is drawn into. Gestures and accessibility stay on it.
    func artworkSlot(_ surface: ArtworkSurface) -> some View {
        anchorPreference(key: ArtworkSlotKey.self, value: .bounds) { [ArtworkSlot(bounds: $0, surface: surface)] }
    }
}

/// A slot's surface. The card and the collapsed thumb are both alive for the length of the
/// collapse, so the overlay picks the one the pane wants.
enum ArtworkSurface: Equatable { case card, thumb, landscape }

struct ArtworkSlot {
    var bounds: Anchor<CGRect>
    var surface: ArtworkSurface
}
