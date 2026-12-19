import BitChordCore
import SwiftUI

// Ports ui/components/MiniPlayer.kt: the frosted bar above the tab bar. Play/pause, next, a
// horizontal swipe to change track, and a tap that opens Now Playing.

/// What a horizontal drag on the mini player does when it ends (Android's `miniPlayerTrackSwipe`):
/// left past the threshold is next, right is previous. Deciding on release means one long drag
/// never skips more than one track.
enum MiniPlayerSwipe: Hashable {
    case next
    case previous
    /// Past the threshold while a party host holds the controls: say so rather than skip.
    case blocked
    case none

    /// Android's `TRACK_SWIPE_THRESHOLD`.
    static let threshold: CGFloat = 72

    static func action(
        forTranslation deltaX: CGFloat, verticalTranslation deltaY: CGFloat = 0, locked: Bool,
        threshold: CGFloat = threshold
    ) -> MiniPlayerSwipe {
        // A mostly vertical drag is someone scrolling the page behind the bar.
        guard abs(deltaX) > abs(deltaY) else { return .none }
        let crossed = deltaX <= -threshold || deltaX >= threshold
        if locked { return crossed ? .blocked : .none }
        if deltaX <= -threshold { return .next }
        if deltaX >= threshold { return .previous }
        return .none
    }
}

/// How `MiniPlayer` presents itself: either embedded inside iOS 26+ `TabView.tabViewBottomAccessory`
/// or as a standalone floating capsule above the tab bar.
enum MiniPlayerStyle: Hashable {
    case floating
    case tabBarAccessory
}

/// The mini player. Shown by the tab shell only while something is loaded.
struct MiniPlayer: View {
    @Environment(\.prefersReducedMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    let tab: AppTab
    var style: MiniPlayerStyle = .floating

    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings

    @State private var dragOffset: CGFloat = 0
    /// How far a pull has raised the bar (a rubber band on the finger's travel).
    @State private var lift: CGFloat = 0
    @State private var axis: PlayerDockMotion.MiniAxis?
    @State private var slop: (y: CGFloat, began: Date)?
    @State private var lastArtRect: CGRect = .zero
    /// Bumped on horizontal swipe skips so ``MiniPlayerArtwork`` drops any blend immediately.
    @State private var skipGeneration = 0
    /// True while the drag is alive. SwiftUI resets it even when the system cancels the drag and
    /// `onEnded` never runs.
    @GestureState private var dragging = false

    var body: some View {
        if let song = player.currentSong {
            if style == .tabBarAccessory {
                if #available(iOS 26.0, *) {
                    MiniPlayerAccessoryHost { isInline in
                        content(song, isInline: isInline)
                    }
                } else {
                    content(song, isInline: false)
                }
            } else {
                content(song, isInline: false)
            }
        }
    }

    private func content(_ song: Song, isInline: Bool) -> some View {
        let artSize: CGFloat = style == .tabBarAccessory ? (isInline ? 28 : 34) : 40
        let artCorner: CGFloat = style == .tabBarAccessory ? 6 : AppTheme.artCorner

        let row = HStack(spacing: style == .tabBarAccessory ? 8 : 10) {
            MiniPlayerArtwork(
                song: song,
                artSize: artSize,
                artCorner: artCorner,
                skipGeneration: skipGeneration
            )
            .modifier(MiniArtCoverVisibility())
            .onGeometryChange(
                for: CGRect.self, of: { $0.frame(in: .global) },
                action: { rect in
                    // Ignore pull-up lift rubber-banding so the dock landing rect doesn't jitter at 120 Hz.
                    guard lift == 0 else { return }
                    lastArtRect = rect
                    router.nowPlaying.reportMiniArt(MiniArt(rect: rect, corner: artCorner), on: tab)
                }
            )
            .onChange(of: tab) { _, newTab in
                guard !lastArtRect.isEmpty else { return }
                router.nowPlaying.reportMiniArt(MiniArt(rect: lastArtRect, corner: artCorner), on: newTab)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(song.title)
                        .font(AppTheme.Typeface.title)
                        .lineLimit(1)
                        .accessibilityIdentifier("miniPlayer.title")
                    if song.isExplicit == true {
                        Image(systemName: AppSymbol.explicit).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if !isInline {
                    Text(song.artist)
                        .font(AppTheme.Typeface.bodySmall)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("miniPlayer.artist")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(x: reduceMotion ? 0 : dragOffset * 0.35)

            MiniPlayerTransport(style: style, isInline: isInline)
        }

        return styledBar(row, isInline: isInline)
            .onTapGesture {
                // Deliberately silent (Android): the sheet rising is its own confirmation.
                router.nowPlaying.open()
            }
            .gesture(drag)
            .onChange(of: dragging) { _, now in
                guard !now, let cancelled = axis else { return }
                cancelDrag(cancelled)
            }
            .offset(y: (reduceMotion || style == .tabBarAccessory) ? 0 : -lift)
            .modifier(FloatingOuterLayout(enabled: style == .floating))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("miniPlayer")
            .accessibilityAction(named: Text(tr(.nowPlaying))) { router.nowPlaying.open() }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    @ViewBuilder
    private func styledBar<BarContent: View>(_ row: BarContent, isInline: Bool) -> some View {
        if style == .tabBarAccessory {
            row
                .padding(.leading, isInline ? 10 : 12)
                .padding(.trailing, isInline ? 6 : 8)
                .padding(.vertical, 4)
                .overlay(alignment: .bottom) {
                    if !isInline {
                        MiniPlayerProgress()
                            .padding(.horizontal, 18)
                            .padding(.bottom, 1)
                    }
                }
                .contentShape(Rectangle())
        } else {
            let shape = Capsule(style: .continuous)
            let padded =
                row
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .overlay(alignment: .bottom) {
                    MiniPlayerProgress()
                        .padding(.horizontal, 22)
                        .padding(.bottom, 1)
                }
            let opaqueSurface = settings.reduceDynamicBlur || reduceTransparency
            let stroke = AppTheme.borderStroke(Color.primary.opacity(0.08), contrast: colorSchemeContrast)
            if #available(iOS 26.0, *), !opaqueSurface {
                padded
                    .glassEffect(.regular.interactive(), in: shape)
                    .overlay {
                        if colorSchemeContrast == .increased {
                            shape.strokeBorder(stroke.color, lineWidth: stroke.width)
                        }
                    }
                    .contentShape(shape)
            } else {
                padded
                    .background {
                        if opaqueSurface {
                            shape.fill(Color(.secondarySystemBackground))
                        } else {
                            shape.fill(.regularMaterial)
                        }
                    }
                    .overlay(shape.strokeBorder(stroke.color, lineWidth: stroke.width))
                    .clipShape(shape)
                    .contentShape(shape)
            }
        }
    }

    /// The finger is read in the window's space because the bar itself moves under it.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { value in
                let dock = router.nowPlaying
                if axis == nil {
                    axis = PlayerDockMotion.miniAxis(value.translation, pullAllowed: dock.allowsPull)
                    slop = (value.translation.height, value.time)
                }
                switch axis {
                case .swipe:
                    if !reduceMotion { dragOffset = value.translation.width }
                case .pull:
                    dock.hold(
                        offset: PlayerDockMotion.pullOffset(
                            value.translation.height, from: value.startLocation.y, travel: dock.travel))
                    lift = PlayerDockMotion.pullLift((slop?.y ?? 0) - value.translation.height)
                case .scroll, nil:
                    break
                }
            }
            .onEnded { value in
                defer {
                    axis = nil
                    slop = nil
                }
                switch axis {
                case .swipe:
                    withAnimation(reduceMotion ? nil : .spring(duration: 0.25)) { dragOffset = 0 }
                    perform(
                        MiniPlayerSwipe.action(
                            forTranslation: value.translation.width,
                            verticalTranslation: value.translation.height,
                            locked: player.controlsLocked
                        ))
                case .pull:
                    endPull(value)
                case .scroll, nil:
                    break
                }
            }
    }

    /// The drag died without `onEnded`. A pull raised the cover and nobody released it.
    private func cancelDrag(_ cancelled: PlayerDockMotion.MiniAxis) {
        axis = nil
        slop = nil
        switch cancelled {
        case .pull:
            withAnimation(reduceMotion ? nil : PlayerDockMotion.liftSpringBack) { lift = 0 }
            router.nowPlaying.abandonHold()
        case .swipe:
            withAnimation(reduceMotion ? nil : .spring(duration: 0.25)) { dragOffset = 0 }
        case .scroll:
            break
        }
    }

    private func endPull(_ value: DragGesture.Value) {
        let dock = router.nowPlaying
        withAnimation(reduceMotion ? nil : PlayerDockMotion.liftSpringBack) { lift = 0 }
        guard dock.isPresented else { return }
        let seconds = max(value.time.timeIntervalSince(slop?.began ?? value.time), 0.05)
        let release = PlayerDockMotion.pullRelease(
            offset: dock.travel * (1 - dock.fraction),
            travel: dock.travel,
            releaseVelocity: value.velocity.height,
            averageVelocity: (value.translation.height - (slop?.y ?? 0)) / seconds
        )
        if release.opens {
            dock.open(velocity: release.velocity)
        } else {
            dock.close(velocity: release.velocity)
        }
    }

    private func perform(_ action: MiniPlayerSwipe) {
        if action == .next || action == .previous {
            skipGeneration += 1
        }
        Self.perform(action, on: player)
    }

    /// Applies a swipe's outcome to the player (separate so tests can drive it).
    @MainActor
    static func perform(_ action: MiniPlayerSwipe, on player: PlayerController, haptics: Haptics? = nil) {
        let haptics = haptics ?? .shared
        switch action {
        case .next:
            haptics.play(.skipNext)
            player.next()
        case .previous:
            haptics.play(.skipPrevious)
            player.previous()
        case .blocked:
            player.notice = QueueNotice(message: tr(.listenTogetherHostOnlyNotice), symbol: nil)
        case .none:
            break
        }
    }
}

/// The thin progress line along the bottom of the mini player. Its own view so the four-times-a-
/// second position only redraws this, not the bar (PlayerConnection.kt's `PlaybackPosition`).
private struct MiniPlayerProgress: View {
    @Environment(PlayerController.self) private var player
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let duration = player.duration
        let position = player.position
        let fraction = duration > 0 ? min(max(position / duration, 0), 1) : 0
        let barOpacity = AppTheme.foregroundOpacity(0.55, contrast: colorSchemeContrast)
        GeometryReader { proxy in
            Capsule()
                .fill(Color.primary.opacity(barOpacity))
                .frame(width: proxy.size.width * fraction, height: 2)
        }
        .frame(height: 2)
        .accessibilityElement()
        .accessibilityIdentifier("miniPlayer.progress")
        .accessibilityLabel(tr(.nowPlaying))
        .accessibilityValue(String(format: "%.1f", position))
    }
}

@available(iOS 26.0, *)
private struct MiniPlayerAccessoryHost<Content: View>: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let content: (Bool) -> Content

    var body: some View {
        content(placement == .inline)
    }
}

private struct MiniArtCoverVisibility: ViewModifier {
    @Environment(AppRouter.self) private var router

    func body(content: Content) -> some View {
        content.opacity(router.nowPlaying.coversMiniArt ? 0 : 1)
    }
}

private struct MiniPlayerTransport: View {
    let style: MiniPlayerStyle
    let isInline: Bool
    @Environment(PlayerController.self) private var player

    var body: some View {
        HStack(spacing: style == .tabBarAccessory ? 8 : 10) {
            playPauseButton
            if !isInline {
                nextButton
            }
        }
    }

    @ViewBuilder
    private var playPauseButton: some View {
        let buttonWidth: CGFloat = 44
        let iconFont: Font = style == .tabBarAccessory ? .title3.weight(.semibold) : .title2.weight(.semibold)
        if player.isBuffering && player.playWhenReady {
            ProgressView()
                .frame(width: buttonWidth, height: 44)
                .accessibilityIdentifier("miniPlayer.loading")
        } else {
            Button {
                Haptics.shared.play(player.playWhenReady ? .pause : .resume)
                player.togglePlayPause()
            } label: {
                Image(systemName: player.playWhenReady ? AppSymbol.pause : AppSymbol.play)
                    .font(iconFont)
                    .frame(width: buttonWidth, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.playWhenReady ? tr(.pause) : tr(.play))
            .accessibilityIdentifier("miniPlayer.playPause")
        }
    }

    private var nextButton: some View {
        let buttonWidth: CGFloat = 44
        let iconFont: Font = style == .tabBarAccessory ? .headline.weight(.semibold) : .title3.weight(.semibold)
        return Button {
            Haptics.shared.play(.skipNext)
            player.next()
        } label: {
            Image(systemName: AppSymbol.next)
                .font(iconFont)
                .frame(width: buttonWidth, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(player.controlsLocked)
        .opacity(player.controlsLocked ? 0.3 : 1)
        .accessibilityLabel(tr(.widgetNext))
        .accessibilityIdentifier("miniPlayer.next")
    }
}

private struct FloatingOuterLayout: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .padding(.horizontal, AppTheme.gutter)
                .frame(maxWidth: AppTheme.floatingBarMaxWidth)
        } else {
            content
        }
    }
}

/// Scoped leaf artwork for the mini player: observes 33 Hz `player.transitionHandoff` updates only
/// while `miniMixPolicy.allowsCoverBlend` is true, and keeps the incoming cover opaque whenever
/// there is no outgoing artwork URL to blend from.
private struct MiniPlayerArtwork: View {
    let song: Song
    let artSize: CGFloat
    let artCorner: CGFloat
    let skipGeneration: Int

    @Environment(PlayerController.self) private var player
    @Environment(AppSettings.self) private var settings
    @Environment(\.prefersReducedMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var miniMix = MixCoverState()
    @State private var isLowPowerMode = MixPresentation.isLowPowerModeEnabled()

    private var policy: MixPresentationPolicy {
        MixPresentationPolicy(
            automixEnabled: settings.smartFadeEnabled,
            artworkTransitionEnabled: settings.automixMiniArtTransition,
            prefersReducedMotion: reduceMotion,
            isLowPowerModeEnabled: isLowPowerMode
        )
    }

    var body: some View {
        let blendActive = miniMix.isBlending && miniMix.outgoingArtworkURL != nil
        ZStack {
            if blendActive, let outgoingURL = miniMix.outgoingArtworkURL {
                ArtworkImage(outgoingURL, pixels: ArtworkSize.row, cornerRadius: artCorner)
                    .opacity(miniMix.outgoingOpacity)
            }
            ArtworkImage(song: song, pixels: ArtworkSize.row, cornerRadius: artCorner) { url, image in
                guard player.currentSong?.videoId == song.videoId else { return }
                PlayerArtworkLoader.retainStandIn(image, for: song, url: url)
            }
            .opacity(blendActive ? miniMix.incomingOpacity : 1)
        }
        .frame(width: artSize, height: artSize)
        .background {
            if policy.allowsCoverBlend {
                MixHandoffObserver { handoff in
                    miniMix.apply(handoff: handoff, currentTrackID: song.videoId, policy: policy)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            isLowPowerMode = MixPresentation.isLowPowerModeEnabled()
        }
        .onChange(of: policy) { _, current in
            if !current.allowsCoverBlend {
                miniMix.suppressCurrentGeneration()
            }
        }
        .onChange(of: skipGeneration) {
            miniMix.invalidateForSkip()
        }
        .onChange(of: song.id) {
            guard policy.allowsCoverBlend else {
                miniMix.invalidateForSkip()
                return
            }
            let handoff = player.transitionHandoff
            let isMatchingHandoff =
                handoff?.isSmartMix == true
                && handoff?.phase == .fading
                && handoff?.incomingTrackID == song.videoId
            if !isMatchingHandoff { miniMix.invalidateForSkip() }
            miniMix.apply(handoff: handoff, currentTrackID: song.videoId, policy: policy)
        }
    }
}
