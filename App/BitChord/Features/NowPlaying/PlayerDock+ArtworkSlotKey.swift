import BitChordCore
import SwiftUI
import UIKit

struct ArtworkSlotKey: PreferenceKey {
    static let defaultValue: [ArtworkSlot] = []
    static func reduce(value: inout [ArtworkSlot], nextValue: () -> [ArtworkSlot]) { value += nextValue() }
}

struct DockFade: ViewModifier {
    let cutsEdge: Bool
    @Environment(AppRouter.self) private var router

    @ViewBuilder
    func body(content: Content) -> some View {
        let frame = router.dockFrame
        // Always masked when cutsEdge is true, so the content keeps its identity as the sheet starts and stops moving.
        if cutsEdge {
            content
                .opacity(frame.fade)
                .mask { EdgeMask(edge: frame.edge, sheetTop: frame.stageOffset) }
        } else {
            content.opacity(frame.fade)
        }
    }
}

struct DockClipFade: ViewModifier {
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        content.opacity(max(Double(PlayerDockMotion.clipFade(router.dockFrame.artworkProgress)), 1.0 / 255))
    }
}

struct DockStats: ViewModifier {
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        let shown = router.dockFrame.showsStats
        content
            .dockFade(cutsEdge: false)
            .opacity(shown ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: shown)
    }
}

struct Docked: ViewModifier {
    let open: CGRect
    let shape: ArtworkShape
    let pose: ArtworkPose
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        let dock = router.nowPlaying
        let frame = router.dockFrame
        // Placed against where this space really is in the window, read in the same pass as the
        // stage's offset: the space's origin moves with the stage, so no anchor measured once
        // would hold.
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            let window = open.offsetBy(dx: origin.x, dy: origin.y - frame.stageOffset)
            let placed = frame.artwork(open: window, shape: shape, pose: pose)
            let rect = placed.rect
            content
                .frame(width: rect.width, height: rect.height)
                #if DEBUG
                    .onGeometryChange(
                        for: PlayerDock.ArtworkSample.self,
                        of: { geometry in
                            PlayerDock.ArtworkSample(
                                progress: frame.artworkProgress, mini: frame.mini?.rect, open: window,
                                placed: rect, shown: geometry.frame(in: .global))
                        },
                        action: { dock.recordArtwork($0, for: shape.role) }
                    )
                #endif
                .modifier(BannerDissolve(share: shape.dissolves ? placed.dissolve : nil))
                .clipShape(RoundedRectangle(cornerRadius: placed.corner, style: .continuous))
                .shadow(color: .black.opacity(0.35 * placed.shadow), radius: 14 * placed.shadow, y: 8 * placed.shadow)
                .animation(.easeOut(duration: 0.25), value: shape.castsShadow)
                .scaleEffect(placed.scale)
                .offset(placed.offset)
                .position(x: rect.midX - origin.x, y: rect.midY - origin.y)
                #if DEBUG
                    .onDisappear { dock.recordArtwork(nil, for: shape.role) }
                #endif
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: open, initial: true) { dock.layoutDidChange() }
    }
}

/// The banner's gradient foot: black down to the dissolve's start, then to `1 − share` at the bottom.
/// A sleeve passes nil and is not masked, so it is not drawn into a buffer of its own.
private struct BannerDissolve: ViewModifier {
    let share: CGFloat?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let share {
            content.mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 1 - NowPlayingLayout.heroFadeFraction),
                        .init(color: .black.opacity(1 - share), location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            )
        } else {
            content
        }
    }
}

struct DockStage: ViewModifier {
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        let frame = router.dockFrame
        content
            .offset(y: frame.stageOffset)
            .background { Color.black.opacity(frame.scrim).ignoresSafeArea() }
    }
}

#if DEBUG
    extension View {
        /// An invisible element a verify drive reads: `t=0.430 fraction=0.430 mini=x,y,w,h art=x,y,w,h covered=1
        /// presented=1 holds=n low=a high=b`.
        func dockProbe() -> some View { overlay(alignment: .topLeading) { DockProbe() } }
    }

    private struct DockProbe: View {
        @Environment(AppRouter.self) private var router

        private static func text(_ rect: CGRect?) -> String {
            rect.map {
                [$0.minX, $0.minY, $0.width, $0.height].map { String(Int($0.rounded())) }.joined(separator: ",")
            } ?? "none"
        }

        private func value(for dock: PlayerDock, frame: DockFrame) -> String {
            let holds = dock.holds
            let sample = dock.artworkSample(at: frame.artworkProgress)
            let live = String(
                format:
                    "t=%.3f fraction=%.3f mini=%@ art=%@ shown=%@ open=%@ covered=%d"
                    + " presented=%d holds=%d low=%.3f high=%.3f",
                Double(sample?.progress ?? frame.artworkProgress), Double(frame.fraction),
                Self.text(sample?.mini ?? frame.mini?.rect), Self.text(sample?.placed),
                Self.text(sample?.shown), Self.text(sample?.open),
                dock.coversMiniArt ? 1 : 0, dock.isPresented ? 1 : 0, holds.count, Double(holds.low), Double(holds.high)
            )
            guard let flight = dock.flightSample else { return live }
            let art = flight.artwork
            return live
                + String(
                    format: " | t=%.3f fraction=%.3f mini=%@ art=%@ shown=%@ open=%@ covered=%d",
                    Double(art.progress), Double(flight.fraction), Self.text(art.mini), Self.text(art.placed),
                    Self.text(art.shown), Self.text(art.open), flight.covered ? 1 : 0
                )
        }

        var body: some View {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel("dock")
                .accessibilityIdentifier("dock.probe")
                .accessibilityValue(value(for: router.nowPlaying, frame: router.dockFrame))
                .allowsHitTesting(false)
        }
    }
#endif
