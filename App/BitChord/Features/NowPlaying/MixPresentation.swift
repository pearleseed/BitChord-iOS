import Automix
import BitChordCore
import Foundation
import Playback
import SwiftUI

/// Pure presentation rules for Automix transitions: bounded progress, deck invalidation on skips,
/// Reduce Motion / Low Power degradation, and compact preview waveform rendering.
enum MixPresentation {
    /// Returns bounded handoff progress in `0.0...1.0`, snapping immediately to `0.0` when the
    /// transition was cancelled or has a non-positive length.
    static func progress(elapsedMs: Int, lengthMs: Int, cancelled: Bool) -> Double {
        guard !cancelled, lengthMs > 0, elapsedMs > 0 else { return 0.0 }
        return min(max(Double(elapsedMs) / Double(lengthMs), 0.0), 1.0)
    }

    static func isLowPowerModeEnabled() -> Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}

/// Per-surface policy governing whether Automix cover blending and motion are allowed.
struct MixPresentationPolicy: Equatable, Sendable {
    var automixEnabled: Bool
    var artworkTransitionEnabled: Bool
    var prefersReducedMotion: Bool
    var isLowPowerModeEnabled: Bool

    /// Cover art crossfading requires Automix, the surface's own artwork toggle, and neither
    /// Reduce Motion nor Low Power Mode.
    var allowsCoverBlend: Bool {
        automixEnabled && artworkTransitionEnabled && !prefersReducedMotion && !isLowPowerModeEnabled
    }

    /// Preview waveforms stay readable under Reduce Motion and Low Power Mode, but animate only
    /// when motion and power budgets allow it.
    var animatesPreview: Bool {
        automixEnabled && !prefersReducedMotion && !isLowPowerModeEnabled
    }

    static func resolve(
        automixEnabled: Bool,
        artworkTransitionEnabled: Bool,
        prefersReducedMotion: Bool,
        isLowPowerMode: () -> Bool = MixPresentation.isLowPowerModeEnabled
    ) -> MixPresentationPolicy {
        MixPresentationPolicy(
            automixEnabled: automixEnabled,
            artworkTransitionEnabled: artworkTransitionEnabled,
            prefersReducedMotion: prefersReducedMotion,
            isLowPowerModeEnabled: isLowPowerMode()
        )
    }
}

/// Independent cover-blend state for one UI surface (Now Playing or the mini player).
///
/// Mirrors Android `AutoMixCoverTest.kt` semantics:
/// - Each surface tracks its own `skipThroughID` cutoff so turning off one surface mid-blend
///   settles only that surface without cancelling the other, and re-enabling it during the same
///   transition generation waits for the next transition (`id + 1`).
/// - Skips, seeks, bails, track mismatches, and stale/cancelled frames clear both decks' artwork
///   immediately so obsolete artwork never lingers.
struct MixCoverState: Equatable, Sendable {
    private(set) var activeTransitionID: UInt64?
    private(set) var outgoingTrackID: String?
    private(set) var incomingTrackID: String?
    private(set) var outgoingArtworkURL: String?
    private(set) var incomingArtworkURL: String?
    private(set) var progress: Double = 0.0
    private(set) var lastObservedID: UInt64 = 0
    private(set) var skipThroughID: UInt64 = 0

    var isBlending: Bool {
        activeTransitionID != nil && outgoingArtworkURL != nil && progress < 1.0
    }

    var outgoingOpacity: Double {
        isBlending ? max(0.0, 1.0 - progress) : 0.0
    }

    var incomingOpacity: Double {
        isBlending ? min(max(progress, 0.0), 1.0) : 1.0
    }

    mutating func apply(
        handoff: TransitionHandoff?,
        currentTrackID: String?,
        policy: MixPresentationPolicy
    ) {
        guard let handoff else {
            clearDecks()
            return
        }

        // Drop stale/out-of-order frames from an earlier transition generation.
        if handoff.id < lastObservedID {
            if activeTransitionID == nil { clearDecks() }
            return
        }
        lastObservedID = handoff.id

        // Cancelled or completed transitions settle immediately and cannot be revived.
        if handoff.phase == .cancelled || handoff.phase == .completed {
            skipThroughID = max(skipThroughID, handoff.id)
            clearDecks()
            return
        }

        // Only Automix transitions blend artwork.
        guard handoff.isSmartMix else {
            clearDecks()
            return
        }

        // Disabling this surface (or entering Reduce Motion / Low Power Mode) mid-blend cuts off
        // this generation so toggling back on does not replay the same blend.
        guard policy.allowsCoverBlend else {
            if handoff.phase == .fading || activeTransitionID == handoff.id {
                skipThroughID = max(skipThroughID, handoff.id)
            }
            clearDecks()
            return
        }

        guard handoff.id > skipThroughID else {
            clearDecks()
            return
        }

        // Verify the playing track still belongs to one of this handoff's decks.
        if let currentTrackID,
            !currentTrackID.isEmpty,
            currentTrackID != handoff.outgoingTrackID,
            currentTrackID != handoff.incomingTrackID
        {
            skipThroughID = max(skipThroughID, handoff.id)
            clearDecks()
            return
        }

        guard handoff.phase == .fading,
            handoff.lengthMs > 0,
            let outgoingURL = handoff.outgoingArtworkURL,
            !outgoingURL.isEmpty
        else {
            clearDecks()
            return
        }

        let bounded = MixPresentation.progress(
            elapsedMs: handoff.elapsedMs,
            lengthMs: handoff.lengthMs,
            cancelled: false
        )
        guard bounded < 1.0 else {
            skipThroughID = max(skipThroughID, handoff.id)
            clearDecks()
            return
        }

        activeTransitionID = handoff.id
        outgoingTrackID = handoff.outgoingTrackID
        incomingTrackID = handoff.incomingTrackID
        outgoingArtworkURL = outgoingURL
        incomingArtworkURL = handoff.incomingArtworkURL
        progress = bounded
    }

    /// Suppresses the current transition generation without needing a new handoff frame (used
    /// when a surface toggle is turned off, or Reduce Motion / Low Power Mode activates mid-blend).
    mutating func suppressCurrentGeneration() {
        skipThroughID = max(skipThroughID, lastObservedID)
        clearDecks()
    }

    /// Drops any active or pending blend immediately when the user skips, clearing both decks and
    /// blocking late frames from the skipped generation.
    mutating func invalidateForSkip() {
        skipThroughID = max(skipThroughID, lastObservedID)
        clearDecks()
    }

    /// Clears both outgoing and incoming deck artwork/track metadata immediately.
    mutating func clearDecks() {
        activeTransitionID = nil
        outgoingTrackID = nil
        incomingTrackID = nil
        outgoingArtworkURL = nil
        incomingArtworkURL = nil
        progress = 0.0
    }
}

/// Resolved Automix preview state for the Now Playing waveform strip.
struct MixPreviewPresentation: Equatable, Sendable {
    var outgoingBars: [Float]
    var incomingBars: [Float]
    var progress: Double
    var isFading: Bool
    var isAnimated: Bool

    static func resolve(
        preview: AutomixMixPreview?,
        handoff: TransitionHandoff?,
        currentTrackID: String?,
        policy: MixPresentationPolicy
    ) -> MixPreviewPresentation? {
        guard policy.automixEnabled, let preview else { return nil }
        guard !preview.outgoingBars.isEmpty || !preview.incomingBars.isEmpty else { return nil }

        let matchesTrack =
            currentTrackID == nil
            || currentTrackID == preview.outgoingTrackID
            || currentTrackID == preview.incomingTrackID
        guard matchesTrack else { return nil }

        if let handoff,
            handoff.isSmartMix,
            handoff.outgoingTrackID == preview.outgoingTrackID,
            handoff.incomingTrackID == preview.incomingTrackID
        {
            if handoff.phase == .cancelled || handoff.phase == .completed {
                return nil
            }
            let progress = MixPresentation.progress(
                elapsedMs: handoff.elapsedMs,
                lengthMs: handoff.lengthMs,
                cancelled: false
            )
            return MixPreviewPresentation(
                outgoingBars: preview.outgoingBars,
                incomingBars: preview.incomingBars,
                progress: handoff.phase == .fading ? progress : 0.0,
                isFading: handoff.phase == .fading,
                isAnimated: policy.animatesPreview
            )
        }

        // Before the handoff begins, only show the preview for the outgoing track.
        guard currentTrackID == nil || currentTrackID == preview.outgoingTrackID else { return nil }
        return MixPreviewPresentation(
            outgoingBars: preview.outgoingBars,
            incomingBars: preview.incomingBars,
            progress: 0.0,
            isFading: false,
            isAnimated: policy.animatesPreview
        )
    }

    /// Static preview for Reduce Motion / Low Power Mode: reads no 33 Hz handoff progress ticks.
    static func resolveStatic(
        preview: AutomixMixPreview?,
        isTransitioning: Bool,
        currentTrackID: String?,
        automixEnabled: Bool
    ) -> MixPreviewPresentation? {
        guard automixEnabled, let preview else { return nil }
        guard !preview.outgoingBars.isEmpty || !preview.incomingBars.isEmpty else { return nil }
        let matchesOutgoing = currentTrackID == nil || currentTrackID == preview.outgoingTrackID
        let matchesIncoming = isTransitioning && currentTrackID == preview.incomingTrackID
        guard matchesOutgoing || matchesIncoming else { return nil }
        return MixPreviewPresentation(
            outgoingBars: preview.outgoingBars,
            incomingBars: preview.incomingBars,
            progress: 0.0,
            isFading: isTransitioning && matchesIncoming,
            isAnimated: false
        )
    }
}

/// Zero-size leaf observer that subscribes to 33 Hz `player.transitionHandoff` updates ONLY while
/// mounted (i.e., when a surface's cover-blend policy actually allows blending).
struct MixHandoffObserver: View {
    @Environment(PlayerController.self) private var player
    let onUpdate: (TransitionHandoff?) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: player.transitionHandoff, initial: true) { _, handoff in
                onUpdate(handoff)
            }
    }
}

/// Scoped leaf host for the Now Playing Automix waveform preview. Isolates `transitionHandoff`
/// observation away from `PlayerDeck.body` and avoids 33 Hz redraws under Reduce Motion / Low Power.
struct PlayerMixPreviewSlot: View {
    let preview: AutomixMixPreview
    let currentTrackID: String
    let reduceMotion: Bool

    @State private var isLowPowerMode = MixPresentation.isLowPowerModeEnabled()

    var body: some View {
        Group {
            if reduceMotion || isLowPowerMode {
                StaticMixPreviewStrip(preview: preview, currentTrackID: currentTrackID)
            } else {
                LiveMixPreviewStrip(preview: preview, currentTrackID: currentTrackID)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            isLowPowerMode = MixPresentation.isLowPowerModeEnabled()
        }
    }
}

private struct LiveMixPreviewStrip: View {
    @Environment(PlayerController.self) private var player
    let preview: AutomixMixPreview
    let currentTrackID: String

    var body: some View {
        let policy = MixPresentationPolicy(
            automixEnabled: true,
            artworkTransitionEnabled: false,
            prefersReducedMotion: false,
            isLowPowerModeEnabled: false
        )
        if let presentation = MixPreviewPresentation.resolve(
            preview: preview,
            handoff: player.transitionHandoff,
            currentTrackID: currentTrackID,
            policy: policy
        ), presentation.isFading || player.transitionWindow != nil {
            MixPreviewWaveformStrip(presentation: presentation)
                .padding(.bottom, 4)
        }
    }
}

private struct StaticMixPreviewStrip: View {
    @Environment(PlayerController.self) private var player
    let preview: AutomixMixPreview
    let currentTrackID: String

    var body: some View {
        if let presentation = MixPreviewPresentation.resolveStatic(
            preview: preview,
            isTransitioning: player.isTransitioning,
            currentTrackID: currentTrackID,
            automixEnabled: true
        ), presentation.isFading || player.transitionWindow != nil {
            MixPreviewWaveformStrip(presentation: presentation)
                .padding(.bottom, 4)
        }
    }
}

/// Compact dual-deck Automix waveform strip showing the transition pair and live handoff progress.
struct MixPreviewWaveformStrip: View {
    let presentation: MixPreviewPresentation

    var body: some View {
        let count = max(presentation.outgoingBars.count, presentation.incomingBars.count)
        let clampedProgress = min(max(presentation.progress, 0.0), 1.0)
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                let fraction = count > 1 ? Double(index) / Double(count - 1) : 0.0
                let outBar = index < presentation.outgoingBars.count ? CGFloat(presentation.outgoingBars[index]) : 0
                let inBar = index < presentation.incomingBars.count ? CGFloat(presentation.incomingBars[index]) : 0
                let height = max(3, max(outBar, inBar) * 18)
                let played = presentation.isFading && fraction <= clampedProgress
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(played ? 0.92 : (presentation.isFading ? 0.34 : 0.24)))
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
            }
        }
        .frame(height: 20)
        .animation(presentation.isAnimated ? .linear(duration: 0.08) : nil, value: clampedProgress)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr(.automix))
        .accessibilityValue(presentation.isFading ? LanguageBundle.percent(Int((clampedProgress * 100).rounded())) : "")
        .accessibilityIdentifier("nowPlaying.mixWaveform")
    }
}
