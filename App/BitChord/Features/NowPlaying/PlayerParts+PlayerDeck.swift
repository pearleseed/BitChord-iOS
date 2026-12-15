import BitChordCore
import Playback
import PlaybackPolicy
import PlaybackQueue
import SwiftUI

// MARK: - Deck

/// The controls pinned to the foot of the player: the scrubber, the transport, the volume, and the
/// lyrics / output / queue row with the output name under it. Measured at its natural height, so
/// the controls sit in the same place on every screen and the artwork gets what's left.
struct PlayerDeck: View {
    @Environment(\.prefersReducedMotion) var reduceMotion
    let song: Song
    let model: NowPlayingModel
    /// Spare height a tall screen spends around the transport rather than as a hole.
    var spread: CGFloat = 0
    var showsActions = true
    var compact = false

    @Environment(PlayerController.self) var player
    @Environment(AppModel.self) var app
    @Environment(AppSettings.self) var settings
    @Environment(AppRouter.self) var router
    @State private var isLowPowerMode = MixPresentation.isLowPowerModeEnabled()

    var body: some View {
        let simple = settings.simplePlayerLayout
        let mixPreview =
            simple || model.panes.lyricsOpen
            ? nil
            : MixPreviewPresentation.resolve(
                preview: player.automixPreview,
                handoff: player.transitionHandoff,
                currentTrackID: song.videoId,
                policy: MixPresentationPolicy(
                    automixEnabled: settings.smartFadeEnabled,
                    artworkTransitionEnabled: settings.automixArtTransition,
                    prefersReducedMotion: reduceMotion,
                    isLowPowerModeEnabled: isLowPowerMode
                )
            )
        VStack(spacing: 0) {
            if model.panes.lyricsOpen {
                PlayerLyricsStatus(session: model.lyrics) { model.sheet = .lyricsProvider }
            } else if !simple {
                PlayerLyricStrip(session: model.lyrics) {
                    withAnimation(reduceMotion ? nil : NowPlayingMotion.collapse) { model.panes.openLyrics() }
                }
            }
            if let mixPreview, mixPreview.isFading || player.transitionWindow != nil {
                MixPreviewWaveformStrip(presentation: mixPreview)
                    .padding(.bottom, 4)
            }
            PlayerScrubberView(
                scrub: model.scrub, loading: player.isSwappingVersion,
                badge: simple ? nil : PlayerQuality.badge(player: player, app: app),
                showTotalTime: settings.showTotalTime)
            Spacer().frame(height: (compact ? 0 : 8) + spread / 2)
            PlayerTransport(compact: compact)
            Spacer().frame(height: (compact ? 0 : 12) + spread / 2)
            if simple {
                EmptyView()
            } else if settings.hideVolumeBar {
                // The slot keeps its footprint: a display preference shouldn't move the controls.
                Color.clear.frame(height: 32)
            } else {
                PlayerVolumeRow { model.volumeDragging = $0 }
            }
            if showsActions {
                Spacer().frame(height: 6)
                PlayerActions(song: song, model: model, simpleLayout: simple)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            isLowPowerMode = MixPresentation.isLowPowerModeEnabled()
        }
    }
}

/// The transport, reading the playhead in a scope of its own: back is lit once the track is far
/// enough in to restart, and that check ticks with the position.
struct PlayerTransport: View {
    var compact = false

    @Environment(PlayerController.self) var player

    var body: some View {
        let locked = player.controlsLocked
        PlayerTransportRow(
            isPlaying: player.playWhenReady,
            isLoading: player.pipelineStatus == .resolving || player.isSwappingVersion,
            previousEnabled: PlayerTransportState.previousEnabled(
                controlsLocked: locked, hasPrevious: player.hasPrevious, position: player.position),
            nextEnabled: PlayerTransportState.nextEnabled(controlsLocked: locked, hasNext: player.hasNext),
            compact: compact,
            onPrevious: { player.previous() },
            onPlayPause: { player.togglePlayPause() },
            onNext: { player.next() }
        )
    }
}

/// The lyrics / output / queue row and the output name under it.
struct PlayerActions: View {
    @Environment(\.prefersReducedMotion) var reduceMotion
    let song: Song
    let model: NowPlayingModel
    var simpleLayout = false

    @Environment(PlayerController.self) var player
    @Environment(AppModel.self) var app
    @Environment(AppRouter.self) var router
    @Environment(AppSettings.self) var settings

    var body: some View {
        let output = AudioOutputStatus.shared.current
        let accountName = app.accounts.activeProfile?.name
        VStack(spacing: 12) {
            PlayerActionRow(
                panes: model.panes,
                shuffleEnabled: player.shuffleEnabled,
                repeatMode: player.repeatMode,
                autoplayEnabled: player.isAutoplayEnabled,
                party: model.party,
                showPartyShortcut: settings.showPartyShortcut,
                onToggleLyrics: {
                    withAnimation(reduceMotion ? nil : NowPlayingMotion.collapse) { model.panes.toggleLyrics() }
                },
                onToggleQueue: {
                    withAnimation(reduceMotion ? nil : NowPlayingMotion.collapse) { model.panes.toggleQueue() }
                },
                onToggleShuffle: { player.toggleShuffle() },
                onCycleRepeat: { player.cycleRepeatMode() },
                onToggleAutoplay: { player.toggleAutoplay() },
                onOpenOutput: { model.sheet = .output },
                onParty: openListenTogether
            )
            if !simpleLayout {
                PlayerOutputCaption(
                    outputName: PlayerOutputLabel.activeName(of: output.outputs, accountName: accountName),
                    party: model.party,
                    shines: PlaybackQualityBadge.outputCaptionShines(
                        stats: PlayerQuality.snapshot(player: player),
                        output: output,
                        inParty: model.party.inParty
                    ),
                    action: { if model.party.inParty { openListenTogether() } else { model.sheet = .output } }
                )
            }
        }
    }

    private func openListenTogether() {
        router.nowPlaying.close()
        router.open(.listenTogether)
    }
}

// MARK: - Quality

@MainActor
enum PlayerQuality {
    static func snapshot(player: PlayerController) -> NerdStats.Snapshot? {
        PlayerNerdStatsText.snapshot(
            stats: player.stats,
            stream: player.currentStream,
            itemID: playingItemID(player),
            sourceOnDisk: player.sourceOnDisk
        )
    }

    /// The id the engine plays the current row under, rendition tag included: a quality upgrade
    /// reopens the row as `<id>#<tag>`, and the stats measured on that copy are the ones to show.
    static func playingItemID(_ player: PlayerController) -> String? {
        player.currentSong.map(player.sources.engineItemID(for:))
    }

    /// The badge between the timestamps, decided by PlaybackPolicy on measured figures.
    static func badge(player: PlayerController, app: AppModel) -> PlaybackQualityBadge? {
        // A copy opening off the disk isn't waiting on a better one: before it is measured, its
        // load read as "Upgrading quality" over an Atmos copy already kept whole.
        let onDisk = player.currentSong.map { player.sources.playingFromCache(for: $0.videoId) } ?? false
        let ceiling = app.qualityCeiling.effectiveQuality
        // Observing the registry keeps the badge in sync after a source is removed.
        let hasUpgradeSource =
            player.currentSong?.isVideo == false
            && app.sourceRegistry.configs.contains { $0.kind != .youtube && $0.enabled }
            && app.sourceResolver.hasUpgradeSource(
                app.qualityCeiling.currentRequest, excluding: player.currentStream?.sourceConfigId)
        return PlaybackQualityBadge.resolve(
            isLoading: player.isBuffering && !onDisk && player.qualityUpgrade?.phase != .unavailable,
            stillRacing: NerdStats.shared.isRacing(player.currentSong?.videoId),
            effectiveQuality: ceiling,
            stats: snapshot(player: player),
            hasUpgradeSource: hasUpgradeSource
        )
    }
}

enum NowPlayingMotion {
    /// The sleeve collapsing into the header and back: one 420 ms curve for both panels.
    static let collapseDuration = 0.42
    static let collapse = Animation.timingCurve(0.4, 0, 0.2, 1, duration: collapseDuration)
}
