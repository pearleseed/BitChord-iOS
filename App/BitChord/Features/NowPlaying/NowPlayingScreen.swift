import BitChordCore
import Canvas
import ListenTogether
import Lyrics
import Playback
import PlaybackPolicy
import PlaybackQueue
import SwiftUI
import Theming
import os

/// The full player (ports ui/player/NowPlayingScreen.kt, PlayerControls.kt, PlayerDrawer.kt and
/// LandscapePlayer.kt).
///
/// Apple Music's Now Playing, closely: artwork that shrinks back while paused (or, with full-bleed
/// artwork on, the cover edge to edge dissolving into the backdrop), a hairline scrubber with the
/// quality badge between elapsed and remaining, oversized transport glyphs, the volume, and
/// lyrics / output / queue along the bottom. Lyrics and the queue open in place: the sleeve
/// collapses into a header and the panel takes its room. The backdrop is the artwork's own colours
/// as a mesh, crossfading on every track. A landscape window splits into two columns.
///
/// Swipe the artwork sideways to skip, down to close, up to open the queue.
struct NowPlayingScreen: View {
    private static let lyricsSignposter = OSSignposter(subsystem: "com.music.bitchord", category: "Lyrics")

    @Environment(PlayerController.self) var player
    @Environment(AppRouter.self) var router
    @Environment(AppModel.self) var app
    @Environment(AppSettings.self) var settings
    @Environment(\.prefersReducedMotion) private var prefersReducedMotion

    /// Handed the app's lyrics up front, so the first frame already shows what is loaded rather
    /// than a stand-in's loading state.
    @State var model: NowPlayingModel
    /// The pick mode and the card it makes. Shared with the lyrics panel through the environment so
    /// the rows, the bar under them and the deck that stands down all read one state.
    @State var lyricsShare = LyricsShareController()
    @State private var isLowPowerMode = MixPresentation.isLowPowerModeEnabled()
    @State private var didRestoreInitialPane = false
    @AccessibilityFocusState private var playerAccessibilityFocused: Bool
    private let explicitlyRestoredPane: Bool

    init(
        restoring: LastPlayerScreen? = nil,
        lyrics: CurrentTrackLyrics? = nil,
        initialArtworkURL: URL? = nil
    ) {
        _model = State(
            initialValue: NowPlayingModel(
                restoring: restoring ?? .main,
                lyrics: lyrics,
                initialArtworkURL: initialArtworkURL))
        explicitlyRestoredPane = restoring != nil
    }

    private var playerMixPolicy: MixPresentationPolicy {
        MixPresentationPolicy(
            automixEnabled: settings.smartFadeEnabled,
            artworkTransitionEnabled: settings.automixArtTransition,
            prefersReducedMotion: prefersReducedMotion,
            isLowPowerModeEnabled: isLowPowerMode
        )
    }

    var body: some View {
        @Bindable var model = model
        let stage = GeometryReader { proxy in
            ZStack {
                if let song = player.currentSong {
                    if NowPlayingLayout.isLandscape(proxy.size) {
                        LandscapePlayer(song: song, model: model, size: proxy.size)
                            .safeAreaPadding(proxy.safeAreaInsets)
                    } else {
                        PortraitPlayer(song: song, model: model, size: proxy.size, insets: proxy.safeAreaInsets)
                    }
                }
            }
            // The window is claimed above the stage's offset, because SwiftUI resolves a safe area
            // against where a view is drawn. The portrait player takes the insets as values and has
            // no safe area below this line: ignoring one from inside the offset re-laid the player
            // out as its sheet crossed the top inset, a one-frame jump of up to 27 pt in the artwork
            // and 9 pt in the title, wherever the finger was (measured from a screen recording). The landscape
            // player still reads them as padding, for now.
            .dockStage()
            .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(settings.hidePlayerStatusBar)
        .fontDesign(settings.appFont.fontDesign)
        // Capped where the fixed-height strips (caption, lyric line, credits) still hold their text;
        // the sheets presented from here are outside the cap and scale fully.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        // A container: without this the screen identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityFocused($playerAccessibilityFocused)
        .accessibilityIdentifier("screen.nowPlaying")
        .accessibilityAction(.escape) { router.nowPlaying.close() }
        .sheet(item: $model.sheet) { sheet in
            sheetContent(sheet)
                .fontDesign(settings.appFont.fontDesign)
        }
        .environment(model.lyrics)
        .environment(lyricsShare)
        .onChange(of: router.sheet) { _, sheet in
            // A sheet the app asks for while the player is up (the song menu's "Add to playlist",
            // "Lyrics offset") would be presented under the player and never seen: it replaces the
            // player's own sheet instead, as it replaces the song menu everywhere else.
            guard let sheet else { return }
            router.sheet = nil
            model.sheet = .app(sheet)
        }
        .onChange(of: lyricsShare.request?.id) {
            // Share hands the passage over the moment it is confirmed: the sheet is drawn over the
            // panel, so backing out of it leaves the lyrics underneath exactly where they were.
            if lyricsShare.request != nil {
                model.sheet = .lyricsShare
            } else if model.sheet == .lyricsShare {
                model.sheet = nil
            }
        }
        .onAppear {
            if !explicitlyRestoredPane, !didRestoreInitialPane {
                didRestoreInitialPane = true
                model.panes = PlayerPaneState(restoring: settings.lastPlayerScreen)
            }
            model.persistPane = { [settings] screen in settings.lastPlayerScreen = screen }
            router.nowPlaying.playerDidAppear()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                playerAccessibilityFocused = true
            }
        }
        // The lyrics were looked up when the track started (``CurrentTrackLyrics``, the app's);
        // the player only reads them, so reopening it finds them loaded.
        .onChange(of: ObjectIdentifier(app.currentLyrics), initial: true) {
            model.attachLyrics(app.currentLyrics)
        }
        .task(id: artworkKey) {
            let targetURL = PlayerArtworkLoader.url(for: player.currentSong)
            let targetTrackID = player.currentSong?.videoId
            await model.artwork.load(targetURL)
            guard !Task.isCancelled,
                model.artwork.url == targetURL,
                player.currentSong?.videoId == targetTrackID
            else { return }
            model.rememberRenderedArtwork(model.artwork.image, for: targetTrackID)
        }
        .task(id: model.canvas.mix.request) {
            guard let request = model.canvas.mix.request, canvasMixAllowed else { return }
            async let still: Void = warmIncomingCover(request.song)
            await model.canvas.mix.prepare(request, lookup: app.canvas)
            if !Task.isCancelled, model.canvas.mix.request == request, let clip = model.canvas.mix.incoming {
                await app.currentCanvas.preload(clip)
            }
            await still
        }
        .onChange(of: settings.disableSpotifyCanvas) { _, disabled in
            if disabled { model.canvas.mix.reset() }
        }
        .onChange(of: canvasMixAllowed) { _, allowed in
            if !allowed { model.canvas.mix.reset() }
        }
        .task(id: model.mixTransitionID) {
            await model.loadMixOutgoingArtworkIfNeeded()
        }
        .background {
            if playerMixPolicy.allowsCoverBlend {
                MixHandoffObserver(onUpdate: syncArtworkHandoff)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            isLowPowerMode = MixPresentation.isLowPowerModeEnabled()
        }
        .onChange(of: playerMixPolicy) { _, policy in
            if !policy.allowsCoverBlend {
                model.suppressMixForPolicyChange()
            }
        }
        return
            stage
            .task(id: meshKey) {
                let url = PlayerArtworkLoader.url(for: player.currentSong)
                if settings.legacyMeshGradient {
                    await model.legacyPalette.load(url)
                } else {
                    await model.mesh.load(url, trackID: player.currentSong?.videoId, artPixels: ArtworkSize.player)
                }
                await model.tint.load(url, artPixels: ArtworkSize.player)
            }
            .task(id: canvasKey) {
                await model.canvas.load(
                    for: player.currentSong,
                    allowed: canvasAllowed,
                    spotifyFirst: settings.prioritizeSpotifyCanvas,
                    spotifyDisabled: settings.disableSpotifyCanvas, lookup: app.canvas
                )
            }
            .modifier(
                HighlightTaskModifier(
                    key: highlightKey, showBestPart: settings.showBestPart, load: loadHighlight,
                    clear: { model.clearHighlight() })
            )
            .task {
                // The route half of the pipeline, for the output caption and sheet, while the player
                // is up; and the party's badge, updated reactively from the client's state stream.
                let follow = AudioOutputStatus.shared.followAudioSession()
                defer { follow.cancel() }
                for await state in await app.party.stateStream() {
                    if Task.isCancelled { break }
                    let badge = PlayerPartyBadge(
                        inParty: state.inParty,
                        members: state.members.count,
                        hostFirstName: PlayerPartyBadge.firstName(of: state.members.first(where: \.isHost)?.displayName)
                    )
                    if badge != model.party { model.party = badge }
                }
            }
            .onChange(of: player.currentSong?.id) {
                let handoff = playerMixPolicy.allowsCoverBlend ? player.transitionHandoff : nil
                model.trackDidChange(
                    to: player.currentSong?.videoId, entryID: player.currentSong?.id, handoff: handoff)
                if playerMixPolicy.allowsCoverBlend {
                    syncArtworkHandoff(handoff)
                }
            }
            // Initial too: opened mid-track, the stream already playing is what an upgrade is judged
            // against.
            .onChange(of: player.currentStream, initial: true) { _, stream in
                model.streamDidChange(stream, entry: player.currentSong?.queueEntryId)
            }
            .onChange(of: model.panes.lyricsOpen, initial: true) { wasOpen, open in
                if open != wasOpen {
                    Self.lyricsSignposter.emitEvent(open ? "Lyrics opened" : "Lyrics closed")
                }
                // Lyrics are read continuously: hold off the screen timeout while they're up.
                UIApplication.shared.isIdleTimerDisabled = open
                // A pick belongs to the panel and its bar: leaving the lyrics takes both away, and the
                // deck that stands down while picking comes back with the pane. Android gets the same
                // from its back handler, which is what a closed pane is here.
                if !open { lyricsShare.cancel() }
            }
            .onDisappear {
                UIApplication.shared.isIdleTimerDisabled = false
                playerAccessibilityFocused = false
                model.canvas.mix.reset()
                router.nowPlaying.playerDidDisappear()
                AccessibilityNotification.ScreenChanged(nil).post()
            }
            #if DEBUG
                .dockProbe()
                .task {
                    // Screenshots and manual checks: `-nowPlayingOrientation landscape` turns the window
                    // on its side (the simulator can't be rotated from the command line), and
                    // `-nowPlayingNerdStats YES` / `-nowPlayingFullBleed NO` set those two switches.
                    let arguments = UserDefaults.standard
                    if arguments.object(forKey: "nowPlayingNerdStats") != nil {
                        settings.showNerdStats = arguments.bool(forKey: "nowPlayingNerdStats")
                    }
                    if arguments.object(forKey: "nowPlayingFullBleed") != nil {
                        settings.fullBleedArtwork = arguments.bool(forKey: "nowPlayingFullBleed")
                    }
                    guard arguments.string(forKey: "nowPlayingOrientation") == "landscape" else { return }
                    try? await Task.sleep(for: .seconds(1))
                    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
                    else { return }
                    for window in scene.windows {
                        var controller = window.rootViewController
                        while let next = controller {
                            next.setNeedsUpdateOfSupportedInterfaceOrientations()
                            controller = next.presentedViewController
                        }
                    }
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
                }
            #endif
    }
}

extension NowPlayingScreen {
    @ViewBuilder
    fileprivate func sheetContent(_ sheet: NowPlayingSheet) -> some View {
        switch sheet {
        case .output:
            AudioOutputSheet(
                accountName: app.accounts.activeProfile?.name,
                makePipeline: { AudioPipelineSheet.build(player: player, settings: settings) },
                isPlaying: player.isPlaying
            )
        case .pipeline:
            AudioPipelineSheet(
                pipeline: AudioPipelineSheet.build(player: player, settings: settings), isPlaying: player.isPlaying
            )
        case .songActions:
            if let song = player.currentSong {
                // The song menu knows it was opened from the player (the player is up and this is
                // its track) and adds the player's rows: versions, Best Part, sleep timer, lyrics
                // offset, log.
                SongActionsSheet(song: song, nowPlaying: model)
                    .presentationDetents([.medium, .large])
            }
        case .lyricsProvider:
            LyricsProviderSheet()
                .environment(model.lyrics)
                .presentationDetents([.medium, .large])
        case .lyricsShare:
            if let request = lyricsShare.request {
                // Keyed to the passage: a second share is a new card, and the sheet's own state —
                // the picture, whether it is saved, whether it is a story — belongs to this one
                // (Android's `remember(request)`).
                LyricsShareSheet(request: request)
                    .id(request.id)
            }
        case .app(let sheet):
            SheetDestination(sheet: sheet)
        }
    }

    private func warmIncomingCover(_ song: Song) async {
        guard let url = PlayerArtworkLoader.url(for: song), !Task.isCancelled else { return }
        _ = await ArtworkImageCache.shared.image(for: url)
    }

    private var canvasMixAllowed: Bool {
        canvasAllowed && app.isInForeground && playerMixPolicy.allowsCoverBlend
    }

    private func syncArtworkHandoff(_ handoff: TransitionHandoff?) {
        model.syncMix(handoff: handoff, currentTrackID: player.currentSong?.videoId, policy: playerMixPolicy)
        guard let handoff, handoff.phase == .armed, canvasMixAllowed,
            handoff.id == model.mixCover.lastObservedID, handoff.id > model.mixCover.skipThroughID,
            handoff.outgoingTrackID == player.currentSong?.videoId,
            let item = player.engine.upcomingItem, item.id == handoff.incomingItemID, let song = item.song
        else { return }
        model.canvas.mix.arm(
            handoff, song: song, current: model.canvas.canvas,
            spotifyFirst: settings.prioritizeSpotifyCanvas, spotifyDisabled: settings.disableSpotifyCanvas)
    }

    private var artworkKey: String {
        "\(player.currentSong?.videoId ?? "")|\(player.currentSong?.thumbnailUrl ?? "")"
    }

    private var meshKey: String {
        "\(artworkKey)|\(settings.legacyMeshGradient)"
    }

    private var canvasAllowed: Bool {
        CanvasPolicy.isAllowed(
            animatedCanvas: settings.animatedCanvas, canvasOverCellular: settings.canvasOverCellular,
            network: app.network.status)
    }

    private var canvasKey: CurrentTrackCanvas.Key {
        CurrentTrackCanvas.key(
            song: player.currentSong, allowed: canvasAllowed,
            spotifyFirst: settings.prioritizeSpotifyCanvas, spotifyDisabled: settings.disableSpotifyCanvas,
            online: app.network.status.isOnline)
    }

    private var highlightKey: String {
        "\(player.currentSong?.id ?? "")|\(settings.showBestPart)|\(settings.syncedLyrics)"
    }

    private func loadHighlight() async {
        let song = player.currentSong
        let songDurationMs = song.map { Int64($0.durationMillis) } ?? 0
        let durationMs =
            songDurationMs > 0
            ? songDurationMs
            : (player.duration > 0 ? Int64((player.duration * 1_000).rounded()) : 0)
        await model.loadHighlight(
            for: song,
            showBestPart: settings.showBestPart,
            currentTrackID: { player.currentSong?.videoId },
            lookup: { target in
                await app.replayHighlights.reliableStartMs(
                    for: target, durationMs: durationMs > 0 ? durationMs : nil)
            }
        )
    }
}

private struct HighlightTaskModifier: ViewModifier {
    let key: String
    let showBestPart: Bool
    let load: @MainActor () async -> Void
    let clear: @MainActor () -> Void

    func body(content: Content) -> some View {
        content
            .task(id: key) { await load() }
            .onChange(of: showBestPart) { _, enabled in
                if !enabled { clear() }
            }
    }
}
