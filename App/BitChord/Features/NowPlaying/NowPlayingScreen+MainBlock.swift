import BitChordCore
import Canvas
import ListenTogether
import Lyrics
import PlaybackPolicy
import PlaybackQueue
import SwiftUI
import Theming
import os

extension PortraitPlayer {

    // MARK: Main block

    func mainBlock() -> some View {
        GeometryReader { geo in
            let sleeveSize = PlayerPreferences.sleeveSize(
                availableWidth: geo.size.width,
                availableHeight: geo.size.height,
                isVideo: song.isVideo,
                squareVideoThumbnails: settings.squareVideoThumbnails
            )
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                sleeve(size: sleeveSize)
                Spacer().frame(height: NowPlayingLayout.artTitleGap)
                PlayerCredits(song: song, model: model)
                    .matchedGeometryEffect(id: "credits", in: namespace)
                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .contentShape(Rectangle())
        .gesture(artworkDrag)
        .transition(.opacity)
    }

    /// The card's place in the layout. The artwork itself is drawn by ``artworkOverlay``.
    func sleeve(size: CGSize) -> some View {
        Color.clear
            .frame(width: size.width, height: size.height)
            .artworkSlot(.card)
            .onGeometryChange(
                for: CGRect.self, of: { $0.frame(in: .named(Self.space)) },
                action: { frame in
                    if frame != sleeveFrame { sleeveFrame = frame }
                }
            )
            .overlay(alignment: .bottom) { skipHint(side: size.width) }
    }

    /// The cover as the player shows it: its own, or the mini player's until that is in memory.
    var artworkImage: UIImage? {
        model.artwork.image ?? PlayerArtworkLoader.standIn(for: song)
    }

    /// The sleeve (the card, or the thumb over a panel), once, above the player and outside its
    /// fade, and the stats on its foot. The banner is the sleeve's stand-in on the main pane.
    func artworkOverlay(_ slots: [ArtworkSlot], main: Bool, hero: Bool, cover: UIImage?) -> some View {
        let surface: ArtworkSurface = main ? .card : .thumb
        return GeometryReader { proxy in
            if let slot = slots.last(where: { $0.surface == surface }) {
                let rect = proxy[slot.bounds]
                let image = cover
                let pose =
                    main && !hero
                    ? ArtworkPose(
                        scale: PlayerArtworkPose.portraitScale(isPlaying: player.playWhenReady),
                        offset: CGSize(
                            width: PlayerSkipSwipe.artworkOffset(translation: model.swipeTranslation),
                            height: -model.queuePull * 36)
                    ) : .rest
                ZStack {
                    if !(main && hero) {
                        PlayerSleeve(
                            image: image,
                            mixOutgoingImage: main ? model.activeMixOutgoingImage : nil,
                            mixProgress: main ? model.activeMixProgress : 0,
                            canvas: main ? model.canvas.canvas : nil,
                            isPlaying: player.isPlaying,
                            pausedForTransition: router.nowPlaying.isMoving,
                            onCanvasRendered: { model.canvas.rendered = $0 },
                            onCanvasFrame: canvasFrameHandler(main: true)
                        )
                        .docked(
                            open: rect, shape: ArtworkShape(corner: main ? 8 : 6, castsShadow: image != nil), pose: pose
                        )
                        .animation(
                            reduceAnimation ? nil : .spring(response: 0.55, dampingFraction: 0.62),
                            value: player.playWhenReady
                        )
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    }
                    if main, settings.showNerdStats, !settings.simplePlayerLayout {
                        PlayerNerdStatsOverlay(
                            statsLine: PlayerNerdStatsText.line(PlayerQuality.snapshot(player: player)),
                            automixLine: PlayerNerdStatsText.automixLine(
                                smartFadeEnabled: settings.smartFadeEnabled, inParty: model.party.inParty, song: song)
                        )
                        .frame(width: rect.width, height: rect.height, alignment: .bottom)
                        .scaleEffect(pose.scale)
                        .offset(pose.offset)
                        .position(x: rect.midX, y: rect.midY)
                        .dockStats()
                        .transition(.opacity)
                    }
                    if main, !settings.simplePlayerLayout,
                        model.highlightStartMs(for: song.videoId, showBestPart: settings.showBestPart) != nil
                    {
                        Color.clear
                            .allowsHitTesting(false)
                            .overlay(alignment: .bottomTrailing) {
                                PlayerHighlightButton {
                                    jumpToHighlight()
                                }
                                .padding(.trailing, 10)
                                .padding(.bottom, settings.showNerdStats ? 32 : 10)
                            }
                            .frame(width: rect.width, height: rect.height)
                            .scaleEffect(pose.scale)
                            .offset(pose.offset)
                            .position(x: rect.midX, y: rect.midY)
                            .dockStats()
                            .transition(.opacity)
                    }
                }
            }
        }
    }

    /// A glyph under the sleeve that fades in with the drag to say which way a release would skip.
    @ViewBuilder
    private func skipHint(side: CGFloat) -> some View {
        let travel = abs(model.swipeTranslation)
        if travel > 1 {
            let towardsNext =
                PlayerSkipSwipe.outcome(
                    translation: model.swipeTranslation > 0 ? PlayerSkipSwipe.threshold : -PlayerSkipSwipe.threshold,
                    controlsLocked: false, rightToLeft: layoutDirection == .rightToLeft) == .next
            let enabled = towardsNext ? player.hasNext : player.hasPrevious
            Image(systemName: towardsNext ? "forward.fill" : "backward.fill")
                .font(.footnote)
                .foregroundStyle(.white)
                .opacity(min(travel / PlayerSkipSwipe.threshold, 1) * (enabled ? 0.85 : 0.3))
                .offset(y: NowPlayingLayout.artTitleGap / 2 + 8)
                .accessibilityHidden(true)
        }
    }

    // MARK: Panel block

    var panelBlock: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Color.clear
                    .frame(width: NowPlayingLayout.thumbSize, height: NowPlayingLayout.thumbSize)
                    .artworkSlot(.thumb)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(NowPlayingMotion.collapse) { model.panes.showMain() } }
                    .accessibilityElement()
                    .accessibilityLabel(L10n.nowPlaying)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { withAnimation(NowPlayingMotion.collapse) { model.panes.showMain() } }
                    .accessibilityIdentifier("nowPlaying.thumbnail")
                PlayerCredits(song: song, model: model, compact: true)
                    .matchedGeometryEffect(id: "credits", in: namespace)
            }
            .frame(height: NowPlayingLayout.headerHeight)
            .padding(.top, 8)
            .contentShape(Rectangle())
            .gesture(dismissDrag)
            Group {
                if model.panes.lyricsOpen {
                    // Only the portrait player puts its deck away; the landscape one leaves the
                    // panel the defaults, controls always up, as Android's side panel does.
                    LyricsPanel()
                        .environment(\.lyricsPanelChrome, model.lyricsPanelChrome)
                } else {
                    QueuePanel()
                        .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The panel ends where the deck starts: the lyrics' loading skeleton (and a long list)
            // otherwise draws on over the scrubber and the transport. Top and bottom only: the
            // lyrics bleed sideways into the gutter (the bloom's room, Android's
            // bleedHorizontally), and a clip at the column cut the lit line's glow — and any
            // letter reaching past the edge — off on the left.
            .mask { Rectangle().padding(.horizontal, -NowPlayingLayout.gutter) }
            .transition(.opacity.animation(.easeOut(duration: 0.2).delay(0.25)))
        }
    }
}

extension PortraitPlayer {

    // MARK: Gestures

    /// Sideways skips (the sleeve follows, damped); down closes the player; up pulls the queue in.
    private var artworkDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($artworkDragging) { _, state, _ in state = true }
            .onChanged { value in
                if dragAxis == nil {
                    dragAxis = abs(value.translation.width) > abs(value.translation.height) ? .horizontal : .vertical
                }
                switch dragAxis {
                case .horizontal:
                    model.swipeTranslation = value.translation.width
                case .vertical:
                    if value.translation.height > 0 {
                        router.nowPlaying.hold(offset: reach(value))
                        model.queuePull = 0
                    } else {
                        router.nowPlaying.hold(offset: 0)
                        model.queuePull = min(-value.translation.height / queueTravel, 1)
                    }
                case nil:
                    break
                }
            }
            .onEnded { value in
                defer { dragAxis = nil }
                switch dragAxis {
                case .horizontal:
                    endSwipe(value.translation.width)
                case .vertical:
                    endVertical(value)
                case nil:
                    break
                }
            }
    }

    /// The handle strip and the collapsed header: down closes the player; nothing else.
    var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($dismissDragging) { _, state, _ in state = true }
            .onChanged { value in
                router.nowPlaying.hold(offset: max(reach(value), 0))
            }
            .onEnded { value in
                if PlayerVerticalDrag.outcome(
                    translation: value.translation.height, predictedEnd: value.predictedEndTranslation.height,
                    queueTravel: 0) == .dismiss
                {
                    router.nowPlaying.close(velocity: value.velocity.height)
                } else {
                    router.nowPlaying.open(velocity: value.velocity.height)
                }
            }
    }

    /// A drag down's travel, scaled so the finger at the window's bottom is the player closed.
    private func reach(_ value: DragGesture.Value) -> CGFloat {
        let dock = router.nowPlaying
        return PlayerDockMotion.reach(
            value.translation.height, from: value.startLocation.y, toward: dock.travel, travel: dock.travel)
    }

    /// The artwork drag died without `onEnded`: the player was held part-way and the card was
    /// mid-swipe. Settle both back to rest.
    func cancelArtworkDrag() {
        guard dragAxis != nil else { return }
        dragAxis = nil
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
            model.swipeTranslation = 0
            model.queuePull = 0
        }
        router.nowPlaying.abandonHold(settlingOpen: true)
    }

    private var queueTravel: CGFloat {
        max(sleeveFrame.height - NowPlayingLayout.thumbSize, 1)
    }

    private func endSwipe(_ translation: CGFloat) {
        switch PlayerSkipSwipe.outcome(
            translation: translation, controlsLocked: player.controlsLocked,
            rightToLeft: layoutDirection == .rightToLeft)
        {
        case .next:
            model.invalidateMixForSkip()
            Haptics.shared.play(.skipNext)
            player.next()
        case .previous:
            model.invalidateMixForSkip()
            Haptics.shared.play(.skipPrevious)
            player.previous()
        case .blocked:
            player.notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
        case .none:
            break
        }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.swipeTranslation = 0 }
    }

    private func endVertical(_ value: DragGesture.Value) {
        switch PlayerVerticalDrag.outcome(
            translation: value.translation.height, predictedEnd: value.predictedEndTranslation.height,
            queueTravel: queueTravel)
        {
        case .dismiss:
            router.nowPlaying.close(velocity: value.velocity.height)
        case .openQueue:
            Haptics.shared.play(.expand)
            withAnimation(NowPlayingMotion.collapse) {
                model.queuePull = 0
                model.panes.openQueue()
            }
        case .none:
            router.nowPlaying.open(velocity: value.velocity.height)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.queuePull = 0 }
        }
    }

    // MARK: Actions

    func openPlaybackOrigin() {
        PlayerPlaybackOrigin.open(song: song, player: player, router: router, model: model)
    }

    func jumpToHighlight() {
        let effectiveDuration = player.duration > 0 ? player.duration : Double(song.durationMillis) / 1_000.0
        if model.jumpToHighlight(
            for: song, duration: effectiveDuration, showBestPart: settings.showBestPart,
            seek: { player.seek(to: $0) }
        ) != nil {
            Haptics.shared.play(.select)
        }
    }

    /// Frames off a playing clip re-tint the mesh, while the mesh is what's on screen.
    func canvasFrameHandler(main: Bool) -> ((ArtworkPixels) -> Void)? {
        guard main, !settings.legacyMeshGradient else { return nil }
        let mesh = model.mesh
        return { frame in Task { await mesh.receiveCanvasFrame(frame) } }
    }
}

// MARK: - Deck motion

extension AnyTransition {
    /// The deck going and coming under the lyrics (Android's `SlidingPlayerDeck`).
    static var playerDeckSlide: AnyTransition {
        .modifier(active: PlayerDeckReveal(reveal: 0), identity: PlayerDeckReveal(reveal: 1))
    }
}

/// One value owns both the deck's pixels and the room it takes: the deck reports that share of its
/// natural height and is drawn from its top, so its top slides down off the foot of the screen
/// while the panel above takes the freed height in step. A slide alone kept the full height until
/// the last frame; a slide and a resize as two motions drifted apart.
struct PlayerDeckReveal: ViewModifier, Animatable {
    var reveal: CGFloat

    var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }

    func body(content: Content) -> some View {
        let layout = PlayerDeckRevealLayout(reveal: reveal)
        return layout { content }
    }
}

private struct PlayerDeckRevealLayout: Layout {
    var reveal: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let deck = subviews.first else { return .zero }
        let size = deck.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: (size.height * min(max(reveal, 0), 1)).rounded())
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let deck = subviews.first else { return }
        let size = deck.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        // No translation of its own: the shrinking frame moves the deck's top.
        deck.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size))
    }
}
