import BitChordCore
import Canvas
import ListenTogether
import Lyrics
import PlaybackPolicy
import PlaybackQueue
import SwiftUI
import Theming
import os

// MARK: - Portrait

/// One tall column that is the player, the lyrics and the queue in turn.
struct PortraitPlayer: View {
    let song: Song
    let model: NowPlayingModel
    let size: CGSize
    let insets: EdgeInsets

    @Environment(PlayerController.self) var player
    @Environment(AppRouter.self) var router
    @Environment(AppModel.self) var app
    @Environment(AppSettings.self) var settings
    @Environment(LyricsShareController.self) var lyricsShare: LyricsShareController?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) var layoutDirection
    @Namespace var namespace

    @State var sleeveFrame: CGRect = .zero
    @State private var deckBase: CGFloat = 300
    /// The deck is still sliding away: Android's `mounted` in `SlidingPlayerDeck`.
    @State private var deckMounted = false
    @State var dragAxis: Axis?
    /// True while each drag is alive. SwiftUI resets it even when the system cancels the drag and
    /// `onEnded` never runs.
    @GestureState var artworkDragging = false
    @GestureState var dismissDragging = false

    nonisolated static let space = "nowPlaying.portrait"
    private static let topStrip: CGFloat = 34

}

extension PortraitPlayer {

    @ViewBuilder
    var body: some View {
        let main = model.panes.pane == .main
        let moving = router.nowPlaying.isMoving
        let cover = artworkImage
        let heroLive = isHeroMode(artworkImage: cover)
        let hero = router.nowPlaying.isBanner(live: heroLive)
        let bannerHeight = sleeveFrame == .zero ? 0 : sleeveFrame.maxY + NowPlayingLayout.artTitleGap / 2
        let spread = self.spread
        let deckShown = model.panes.deckShown(picking: lyricsShare?.picking ?? false)
        ZStack(alignment: .top) {
            backdrop(main: main, seam: hero ? bannerHeight : 0)
                .dockFade()
            if hero, bannerHeight > 0 {
                PlayerHeroBanner(
                    image: cover,
                    mixOutgoingImage: model.activeMixOutgoingImage,
                    mixProgress: model.activeMixProgress,
                    canvas: main ? model.canvas.canvas : nil,
                    isPlaying: player.isPlaying,
                    pausedForTransition: moving,
                    onCanvasRendered: { model.canvas.rendered = $0 },
                    onCanvasFrame: canvasFrameHandler(main: main)
                )
                .docked(
                    open: CGRect(x: 0, y: 0, width: size.width, height: bannerHeight),
                    shape: ArtworkShape(corner: 0, castsShadow: false, dissolves: true)
                )
                .opacity(main ? 1 : 0)
                .animation(NowPlayingMotion.collapse, value: main)
                // Under the handle and the scrim until the player has faded out, then over it: raised
                // as soon as the sheet moved, the handle, the caption and the scrim vanished at once
                // and came back on landing. A zIndex change keeps the view, so the clip's player
                // layer survives the flip.
                .zIndex(router.nowPlaying.bannerOverPlayer ? 3 : 1)
            }
            ZStack(alignment: .top) {
                topScrim(main: main)
                VStack(spacing: 0) {
                    PlayerTopStrip(
                        caption: (settings.hideSongStatus || settings.simplePlayerLayout)
                            ? nil : player.playingFrom?.caption,
                        captionVisible: main,
                        onCaption: openPlaybackOrigin,
                        onClose: { router.nowPlaying.close() }
                    )
                    .gesture(dismissDrag)
                    Group {
                        if main {
                            mainBlock()
                        } else {
                            panelBlock
                        }
                    }
                    .frame(maxWidth: NowPlayingLayout.maxWidth)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, NowPlayingLayout.gutter)
                    // Away while the lyrics are being read (``PlayerPaneState/deckShown(picking:)``).
                    // A pick owns the screen: the transport is hidden for as long as it is on, and a
                    // scroll that would reveal it is refused (see the panel's lower-half tap), so
                    // nothing brings the player back under somebody choosing lines.
                    if deckShown || deckMounted {
                        PlayerDeck(song: song, model: model, spread: spread)
                            .frame(maxWidth: NowPlayingLayout.maxWidth)
                            .padding(.horizontal, NowPlayingLayout.gutter)
                            .padding(.top, 8)
                            .onGeometryChange(
                                for: CGFloat.self, of: { $0.size.height },
                                action: { height in
                                    let base = (height - spread).rounded()
                                    if abs(base - deckBase) > 0.5 { deckBase = base }
                                }
                            )
                            // Back on the artwork with the deck away, it arrives at its full height and
                            // fades up instead: the sleeve sizes itself against the deck's room, and
                            // sliding the deck up under it squeezed the artwork over the whole trip.
                            // Slower than the slide, and linear: eased, it was nearly up within a few
                            // frames and read as simply being there (Android's PLAYER_DECK_FADE_IN_MS).
                            // Leaving, it stays in the layout until it has no height left, as Android's
                            // does. Removed at the start, it stopped taking room at once: the lyrics
                            // grew down under a deck still on screen.
                            .modifier(PlayerDeckReveal(reveal: deckShown ? 1 : 0))
                            .animation(NowPlayingMotion.collapse, value: deckShown)
                            .transition(
                                .asymmetric(
                                    insertion: main
                                        ? AnyTransition.opacity.animation(.linear(duration: 0.7)) : .playerDeckSlide,
                                    removal: .identity
                                ))
                    }
                }
                .padding(.top, insets.top)
                .padding(.bottom, max(insets.bottom, 12) + 4)
            }
            .dockFade()
            .zIndex(2)
            // On the backdrop, under the banner and the artwork overlay: the artwork stays sharp, and
            // the handle and caption above it are cut by the same edge instead of being shaded.
            DockEdgeShade()
                .zIndex(0.5)
        }
        .coordinateSpace(.named(Self.space))
        // The one real artwork, drawn over the faded player and placed by the dock.
        .overlayPreferenceValue(ArtworkSlotKey.self) { slots in
            artworkOverlay(slots, main: main, hero: hero, cover: cover)
        }
        .onChange(of: heroLive, initial: true) { _, now in
            router.nowPlaying.reportBanner(now)
        }
        // A trip starting locks in the layout on screen at that moment.
        .onChange(of: router.nowPlaying.isMoving) { _, moving in
            if moving { router.nowPlaying.reportBanner(heroMode) }
        }
        .task(id: deckShown) {
            if deckShown {
                deckMounted = true
                return
            }
            try? await Task.sleep(for: .seconds(NowPlayingMotion.collapseDuration))
            if !Task.isCancelled { deckMounted = false }
        }
        .task(id: model.lyricsControlsIdleKey) {
            await model.hideLyricsControlsWhenIdle()
        }
        // Turned on with the deck away, VoiceOver would find no transport and no way to it.
        .onReceive(
            NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)
        ) { _ in
            if UIAccessibility.isVoiceOverRunning { model.setLyricsControls(open: true) }
        }
        .onChange(of: artworkDragging) { _, now in
            if !now { cancelArtworkDrag() }
        }
        .onChange(of: dismissDragging) { _, now in
            if !now { router.nowPlaying.abandonHold(settlingOpen: true) }
        }
        // The banner settles — and stays settled — once the cover has loaded or the clip has
        // painted a frame (NowPlayingScreen.kt's `LaunchedEffect(art.loaded, canvasRendered)`).
        // Fed from both so a clip that drops out does not fold the banner back into the sleeve.
        .onChange(of: model.artwork.loaded, initial: true) { _, loaded in
            model.hero.settle(artworkLoaded: loaded, canvasRendered: model.canvas.rendered)
        }
        .onChange(of: model.canvas.rendered, initial: true) { _, rendered in
            model.hero.settle(artworkLoaded: model.artwork.loaded, canvasRendered: rendered)
        }
    }

    // MARK: Geometry

    /// Full-bleed is a phone idiom: on by setting, and only while the player fills its window.
    /// The banner also stays once it has settled for this track, so a clip dropping out does not
    /// flip the screen between the banner and the sleeve (NowPlayingScreen.kt's `heroT`).
    private var heroMode: Bool {
        isHeroMode(artworkImage: artworkImage)
    }

    private func isHeroMode(artworkImage: UIImage?) -> Bool {
        let widescreenVideo = PlayerPreferences.usesWidescreenThumbnail(
            isVideo: song.isVideo, squareVideoThumbnails: settings.squareVideoThumbnails)
        return model.hero.isHero(
            fullBleedArtwork: settings.fullBleedArtwork && !settings.simplePlayerLayout && !widescreenVideo,
            fillsWindow: NowPlayingLayout.fillsWindow(width: size.width),
            // The mini player's cover counts: the banner draws it until the player's own arrives.
            // A fresh player waiting on its own took a pull's first frame for a sleeve, flew the
            // square and swapped to the banner on landing.
            artworkLoaded: model.artwork.loaded || artworkImage != nil,
            canvasRendered: model.canvas.rendered
        )
    }

    /// Height the artwork block doesn't need, handed to the two gaps around the transport, where a
    /// tall screen should do its breathing — at most 48 pt, the rest back to the artwork.
    private var spread: CGFloat {
        let width = min(size.width - NowPlayingLayout.gutter * 2, NowPlayingLayout.maxWidth)
        let middle = size.height - Self.topStrip - deckBase - 8 - max(insets.bottom, 12) - 4 + insets.bottom
        let block = NowPlayingLayout.artTitleGap + NowPlayingLayout.headerHeight
        let wantArt = min(width, middle - block)
        let slack = max(middle - wantArt - block, 0)
        return (min(slack, 48) / 2).rounded(.down) * 2
    }

    // MARK: Backdrop

    @ViewBuilder
    func backdrop(main: Bool, seam: CGFloat) -> some View {
        let url = PlayerArtworkLoader.url(for: song)
        ZStack {
            ArtworkMeshBackdropStyle.fallback.color
            if settings.legacyMeshGradient {
                PlayerLegacyMeshBackdrop(
                    palette: model.legacyPalette.palette, trackKey: song.videoId, reduceMotion: reduceAnimation)
            } else {
                PlayerMeshBackdrop(
                    mesh: model.mesh.currentMesh(for: url),
                    seam: seam,
                    reduceBlur: settings.reduceDynamicBlur,
                    reduceMotion: reduceAnimation
                )
            }
            // The lyrics and the queue have no artwork edge to continue from, so they stand on
            // one blurred copy of the cover instead. Kept mounted; only its opacity changes.
            PlayerArtworkBlurBackdrop(url: url, palettes: app.palettes)
                .opacity(main ? 0 : 1)
                .animation(.easeInOut(duration: 0.36), value: main)
        }
    }

    /// The status bar always sits on light glyphs; this gradient gives them their contrast,
    /// following the cover's top band rather than flipping the glyphs per cover. A panel gets a
    /// modest floor.
    private func topScrim(main: Bool) -> some View {
        let luminance = model.tint.topBandLuminance(for: PlayerArtworkLoader.url(for: song))
        let base = StatusBarContrast.topBandScrimAlpha(artworkLuminance: luminance)
        let alpha = main ? base : max(base, 0.4)
        let stops = (0..<8).map { index -> Gradient.Stop in
            let progress = Double(index) / 7
            return Gradient.Stop(color: .black.opacity(alpha * pow(1 - progress, 1.5)), location: progress)
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            .frame(height: insets.top + Self.topStrip)
            .allowsHitTesting(false)
            .animation(.easeInOut(duration: 0.3), value: alpha)
    }

    var reduceAnimation: Bool { reduceMotion || settings.reduceAnimation }
}
