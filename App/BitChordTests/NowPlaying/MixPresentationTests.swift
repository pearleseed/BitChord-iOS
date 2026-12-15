import Automix
import BitChordCore
import Playback
import SwiftUI
import UIKit
import XCTest

@testable import BitChord

@MainActor
final class MixPresentationTests: XCTestCase {
    private func makeHandoff(
        id: UInt64 = 1,
        outgoingTrackID: String = "track-a",
        incomingTrackID: String = "track-b",
        outgoingArtworkURL: String? = "https://example.com/a.jpg",
        incomingArtworkURL: String? = "https://example.com/b.jpg",
        isSmartMix: Bool = true,
        phase: TransitionHandoffPhase = .fading,
        elapsedMs: Int = 500,
        lengthMs: Int = 1_000
    ) -> TransitionHandoff {
        TransitionHandoff(
            id: id,
            outgoingItemID: "item-\(outgoingTrackID)",
            incomingItemID: "item-\(incomingTrackID)",
            outgoingTrackID: outgoingTrackID,
            incomingTrackID: incomingTrackID,
            outgoingArtworkURL: outgoingArtworkURL,
            incomingArtworkURL: incomingArtworkURL,
            isSmartMix: isSmartMix,
            phase: phase,
            elapsedMs: elapsedMs,
            lengthMs: lengthMs
        )
    }

    private func solidImage(_ color: UIColor) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
        return renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
    }

    func testSkipDuringBlend() {
        XCTAssertEqual(MixPresentation.progress(elapsedMs: 500, lengthMs: 1000, cancelled: true), 0.0)
    }

    func testSkipInvalidatesObsoleteArtwork() {
        var cover = MixCoverState()
        let policy = MixPresentationPolicy(
            automixEnabled: true,
            artworkTransitionEnabled: true,
            prefersReducedMotion: false,
            isLowPowerModeEnabled: false
        )
        let active = makeHandoff(id: 1, elapsedMs: 500, lengthMs: 1_000)

        cover.apply(handoff: active, currentTrackID: "track-a", policy: policy)
        XCTAssertTrue(cover.isBlending)
        XCTAssertEqual(cover.outgoingArtworkURL, "https://example.com/a.jpg")
        XCTAssertEqual(cover.incomingArtworkURL, "https://example.com/b.jpg")

        cover.invalidateForSkip()
        XCTAssertFalse(cover.isBlending)
        XCTAssertEqual(cover.progress, 0.0)
        XCTAssertNil(cover.outgoingArtworkURL)
        XCTAssertNil(cover.incomingArtworkURL)
        XCTAssertNil(cover.outgoingTrackID)
        XCTAssertNil(cover.incomingTrackID)

        // Obsolete frame from the skipped transition ID must not revive old artwork.
        cover.apply(handoff: active, currentTrackID: "track-a", policy: policy)
        XCTAssertFalse(cover.isBlending)
        XCTAssertNil(cover.outgoingArtworkURL)
        XCTAssertNil(cover.incomingArtworkURL)
    }

    func testProgressBoundsAndEdgeCases() {
        XCTAssertEqual(
            MixPresentation.progress(elapsedMs: 250, lengthMs: 1_000, cancelled: false), 0.25, accuracy: 0.0001)
        XCTAssertEqual(MixPresentation.progress(elapsedMs: -50, lengthMs: 1_000, cancelled: false), 0.0)
        XCTAssertEqual(MixPresentation.progress(elapsedMs: 1_500, lengthMs: 1_000, cancelled: false), 1.0)
        XCTAssertEqual(MixPresentation.progress(elapsedMs: 500, lengthMs: 0, cancelled: false), 0.0)
        XCTAssertEqual(MixPresentation.progress(elapsedMs: 500, lengthMs: -200, cancelled: false), 0.0)
        XCTAssertEqual(MixPresentation.progress(elapsedMs: 999, lengthMs: 1_000, cancelled: true), 0.0)
    }

    func testCancelledTrackJumpStaleIDAndPlainCrossfadeClearBothDecks() {
        let policy = MixPresentationPolicy(
            automixEnabled: true,
            artworkTransitionEnabled: true,
            prefersReducedMotion: false,
            isLowPowerModeEnabled: false
        )

        // Cancelled frame clears both decks and blocks late frames of the same ID.
        var cancelledCover = MixCoverState()
        let active = makeHandoff(id: 3, elapsedMs: 400, lengthMs: 1_000)
        cancelledCover.apply(handoff: active, currentTrackID: "track-b", policy: policy)
        XCTAssertTrue(cancelledCover.isBlending)

        cancelledCover.apply(
            handoff: makeHandoff(id: 3, phase: .cancelled, elapsedMs: 0, lengthMs: 1_000),
            currentTrackID: "track-b",
            policy: policy
        )
        XCTAssertFalse(cancelledCover.isBlending)
        XCTAssertNil(cancelledCover.outgoingArtworkURL)
        XCTAssertNil(cancelledCover.incomingArtworkURL)

        // Stale frame (id 2 < lastObservedID 3) is ignored.
        cancelledCover.apply(
            handoff: makeHandoff(id: 2, elapsedMs: 500, lengthMs: 1_000), currentTrackID: "track-b", policy: policy)
        XCTAssertFalse(cancelledCover.isBlending)
        XCTAssertNil(cancelledCover.outgoingArtworkURL)
        XCTAssertNil(cancelledCover.incomingArtworkURL)

        // Track jump to an unrelated track clears both decks immediately.
        var jumpedCover = MixCoverState()
        jumpedCover.apply(
            handoff: makeHandoff(id: 4, elapsedMs: 300, lengthMs: 1_000), currentTrackID: "track-b", policy: policy)
        XCTAssertTrue(jumpedCover.isBlending)
        jumpedCover.apply(
            handoff: makeHandoff(id: 4, elapsedMs: 450, lengthMs: 1_000), currentTrackID: "track-c", policy: policy)
        XCTAssertFalse(jumpedCover.isBlending)
        XCTAssertNil(jumpedCover.outgoingArtworkURL)
        XCTAssertNil(jumpedCover.incomingArtworkURL)

        // Plain crossfades (non-smart) never blend artwork.
        var plainCover = MixCoverState()
        plainCover.apply(
            handoff: makeHandoff(id: 5, isSmartMix: false, elapsedMs: 500, lengthMs: 1_000),
            currentTrackID: "track-b",
            policy: policy
        )
        XCTAssertFalse(plainCover.isBlending)
        XCTAssertNil(plainCover.outgoingArtworkURL)
        XCTAssertNil(plainCover.incomingArtworkURL)
    }

    func testIndependentPlayerAndMiniArtworkPreferences() {
        var playerCover = MixCoverState()
        var miniCover = MixCoverState()

        let enabled = MixPresentationPolicy(
            automixEnabled: true,
            artworkTransitionEnabled: true,
            prefersReducedMotion: false,
            isLowPowerModeEnabled: false
        )
        let disabled = MixPresentationPolicy(
            automixEnabled: true,
            artworkTransitionEnabled: false,
            prefersReducedMotion: false,
            isLowPowerModeEnabled: false
        )

        let gen1Start = makeHandoff(id: 1, elapsedMs: 300, lengthMs: 1_000)
        playerCover.apply(handoff: gen1Start, currentTrackID: "track-b", policy: enabled)
        miniCover.apply(handoff: gen1Start, currentTrackID: "track-b", policy: enabled)
        XCTAssertTrue(playerCover.isBlending)
        XCTAssertTrue(miniCover.isBlending)

        // Disabling full-player art transition mid-blend settles only the player, not the mini player.
        let gen1Mid = makeHandoff(id: 1, elapsedMs: 550, lengthMs: 1_000)
        playerCover.apply(handoff: gen1Mid, currentTrackID: "track-b", policy: disabled)
        miniCover.apply(handoff: gen1Mid, currentTrackID: "track-b", policy: enabled)
        XCTAssertFalse(playerCover.isBlending)
        XCTAssertNil(playerCover.outgoingArtworkURL)
        XCTAssertNil(playerCover.incomingArtworkURL)
        XCTAssertTrue(miniCover.isBlending)
        XCTAssertEqual(miniCover.progress, 0.55, accuracy: 0.001)

        // Re-enabling full-player art transition during generation 1 must NOT replay generation 1.
        let gen1Late = makeHandoff(id: 1, elapsedMs: 750, lengthMs: 1_000)
        playerCover.apply(handoff: gen1Late, currentTrackID: "track-b", policy: enabled)
        XCTAssertFalse(playerCover.isBlending)

        // Generation 2 resumes blending on the full player.
        let gen2 = makeHandoff(
            id: 2,
            outgoingTrackID: "track-b",
            incomingTrackID: "track-c",
            outgoingArtworkURL: "https://example.com/b.jpg",
            incomingArtworkURL: "https://example.com/c.jpg",
            elapsedMs: 400,
            lengthMs: 1_000
        )
        playerCover.apply(handoff: gen2, currentTrackID: "track-c", policy: enabled)
        XCTAssertTrue(playerCover.isBlending)
        XCTAssertEqual(playerCover.outgoingArtworkURL, "https://example.com/b.jpg")
        XCTAssertEqual(playerCover.incomingArtworkURL, "https://example.com/c.jpg")
    }

    func testReduceMotionAndLowPowerModeSuppressCoverBlendAndPreviewMotion() {
        let reducedMotion = MixPresentationPolicy.resolve(
            automixEnabled: true,
            artworkTransitionEnabled: true,
            prefersReducedMotion: true,
            isLowPowerMode: { false }
        )
        XCTAssertFalse(reducedMotion.allowsCoverBlend)
        XCTAssertFalse(reducedMotion.animatesPreview)

        let lowPower = MixPresentationPolicy.resolve(
            automixEnabled: true,
            artworkTransitionEnabled: true,
            prefersReducedMotion: false,
            isLowPowerMode: { true }
        )
        XCTAssertFalse(lowPower.allowsCoverBlend)
        XCTAssertFalse(lowPower.animatesPreview)

        var cover = MixCoverState()
        let active = makeHandoff(id: 10, elapsedMs: 500, lengthMs: 1_000)
        cover.apply(
            handoff: active,
            currentTrackID: "track-b",
            policy: MixPresentationPolicy.resolve(
                automixEnabled: true,
                artworkTransitionEnabled: true,
                prefersReducedMotion: false,
                isLowPowerMode: { false }
            )
        )
        XCTAssertTrue(cover.isBlending)

        // Entering Low Power Mode mid-blend immediately settles both decks.
        cover.apply(handoff: active, currentTrackID: "track-b", policy: lowPower)
        XCTAssertFalse(cover.isBlending)
        XCTAssertNil(cover.outgoingArtworkURL)
        XCTAssertNil(cover.incomingArtworkURL)
    }

    func testNowPlayingModelInvalidatesOutgoingImageOnSkip() {
        let model = NowPlayingModel()
        let outgoingImage = solidImage(.systemPink)
        let incomingImage = solidImage(.systemBlue)
        let policy = MixPresentationPolicy(
            automixEnabled: true,
            artworkTransitionEnabled: true,
            prefersReducedMotion: false,
            isLowPowerModeEnabled: false
        )

        model.rememberRenderedArtwork(outgoingImage, for: "track-a")
        let handoff = makeHandoff(id: 7, elapsedMs: 400, lengthMs: 1_000)
        model.syncMix(handoff: handoff, currentTrackID: "track-b", policy: policy)

        XCTAssertTrue(model.mixCover.isBlending)
        XCTAssertNotNil(model.activeMixOutgoingImage)
        XCTAssertEqual(model.activeMixProgress, 0.4, accuracy: 0.001)

        // Track change matching the active handoff keeps the blend intact.
        model.trackDidChange(to: "track-b", handoff: handoff)
        XCTAssertTrue(model.mixCover.isBlending)
        XCTAssertNotNil(model.activeMixOutgoingImage)

        // Initial handoff frame (elapsedMs == 0) holds outgoing at full opacity to avoid flashing Track B.
        var frameZeroCover = MixCoverState()
        frameZeroCover.apply(
            handoff: makeHandoff(id: 8, elapsedMs: 0, lengthMs: 1_000), currentTrackID: "track-b", policy: policy)
        XCTAssertTrue(frameZeroCover.isBlending)
        XCTAssertEqual(frameZeroCover.outgoingOpacity, 1.0)
        XCTAssertEqual(frameZeroCover.incomingOpacity, 0.0)

        // Host artwork views smoke check while blending.
        let sleeve = PlayerSleeve(
            image: incomingImage, mixOutgoingImage: model.activeMixOutgoingImage, mixProgress: model.activeMixProgress)
        let banner = PlayerHeroBanner(
            image: incomingImage, mixOutgoingImage: model.activeMixOutgoingImage, mixProgress: model.activeMixProgress)
        _ = UIHostingController(rootView: sleeve.frame(width: 120, height: 120)).view
        _ = UIHostingController(rootView: banner.frame(width: 120, height: 120)).view

        // Skipping to another track immediately clears outgoing & incoming blend state.
        model.trackDidChange(to: "track-c", handoff: handoff)
        XCTAssertFalse(model.mixCover.isBlending)
        XCTAssertNil(model.activeMixOutgoingImage)
        XCTAssertEqual(model.activeMixProgress, 0.0)
        XCTAssertNil(model.mixCover.outgoingArtworkURL)
        XCTAssertNil(model.mixCover.incomingArtworkURL)
    }

    func testPreviewWaveformPresentationAndHosting() {
        let preview = AutomixMixPreview(
            outgoingTrackID: "track-a",
            incomingTrackID: "track-b",
            outgoingBars: [0.3, 0.6, 0.9, 0.5],
            incomingBars: [0.2, 0.4, 0.8, 1.0],
            overlapSeconds: 8,
            style: .djBlend,
            isRealMix: true
        )
        let normalPolicy = MixPresentationPolicy.resolve(
            automixEnabled: true,
            artworkTransitionEnabled: false,
            prefersReducedMotion: false,
            isLowPowerMode: { false }
        )

        let fading = MixPreviewPresentation.resolve(
            preview: preview,
            handoff: makeHandoff(id: 9, elapsedMs: 600, lengthMs: 1_000),
            currentTrackID: "track-b",
            policy: normalPolicy
        )
        XCTAssertEqual(fading?.isFading, true)
        XCTAssertEqual(fading?.isAnimated, true)
        XCTAssertEqual(fading?.progress ?? -1, 0.6, accuracy: 0.001)

        // Cancelled handoff drops the preview immediately.
        let cancelled = MixPreviewPresentation.resolve(
            preview: preview,
            handoff: makeHandoff(id: 9, phase: .cancelled, elapsedMs: 0, lengthMs: 1_000),
            currentTrackID: "track-b",
            policy: normalPolicy
        )
        XCTAssertNil(cancelled)

        // Low Power Mode keeps waveform readable without motion.
        let lowPower = MixPreviewPresentation.resolve(
            preview: preview,
            handoff: makeHandoff(id: 9, elapsedMs: 600, lengthMs: 1_000),
            currentTrackID: "track-b",
            policy: MixPresentationPolicy.resolve(
                automixEnabled: true,
                artworkTransitionEnabled: false,
                prefersReducedMotion: false,
                isLowPowerMode: { true }
            )
        )
        XCTAssertEqual(lowPower?.isFading, true)
        XCTAssertEqual(lowPower?.isAnimated, false)

        if let presentation = fading {
            let host = UIHostingController(
                rootView: MixPreviewWaveformStrip(presentation: presentation).frame(width: 240, height: 24))
            host.view.layoutIfNeeded()
        }
    }

    func testMissingOutgoingArtworkNeverHidesIncomingCover() {
        let policy = MixPresentationPolicy(
            automixEnabled: true,
            artworkTransitionEnabled: true,
            prefersReducedMotion: false,
            isLowPowerModeEnabled: false
        )

        var nilOutgoing = MixCoverState()
        nilOutgoing.apply(
            handoff: makeHandoff(id: 11, outgoingArtworkURL: nil, elapsedMs: 0, lengthMs: 1_000),
            currentTrackID: "track-b",
            policy: policy
        )
        XCTAssertFalse(nilOutgoing.isBlending)
        XCTAssertEqual(nilOutgoing.incomingOpacity, 1.0)
        XCTAssertEqual(nilOutgoing.outgoingOpacity, 0.0)
        XCTAssertNil(nilOutgoing.outgoingArtworkURL)

        nilOutgoing.apply(
            handoff: makeHandoff(id: 11, outgoingArtworkURL: nil, elapsedMs: 500, lengthMs: 1_000),
            currentTrackID: "track-b",
            policy: policy
        )
        XCTAssertFalse(nilOutgoing.isBlending)
        XCTAssertEqual(nilOutgoing.incomingOpacity, 1.0)

        var emptyOutgoing = MixCoverState()
        emptyOutgoing.apply(
            handoff: makeHandoff(id: 12, outgoingArtworkURL: "", elapsedMs: 300, lengthMs: 1_000),
            currentTrackID: "track-b",
            policy: policy
        )
        XCTAssertFalse(emptyOutgoing.isBlending)
        XCTAssertEqual(emptyOutgoing.incomingOpacity, 1.0)
        XCTAssertEqual(emptyOutgoing.outgoingOpacity, 0.0)
    }

    func testPolicySuppressionCutsOffGenerationWithoutHandoffRead() {
        let model = NowPlayingModel()
        let policy = MixPresentationPolicy(
            automixEnabled: true,
            artworkTransitionEnabled: true,
            prefersReducedMotion: false,
            isLowPowerModeEnabled: false
        )
        model.rememberRenderedArtwork(solidImage(.systemGreen), for: "track-a")

        let gen1 = makeHandoff(id: 20, elapsedMs: 400, lengthMs: 1_000)
        model.syncMix(handoff: gen1, currentTrackID: "track-b", policy: policy)
        XCTAssertEqual(model.mixTransitionID, 20)
        XCTAssertTrue(model.mixCover.isBlending)
        XCTAssertNotNil(model.activeMixOutgoingImage)

        // Turning off cover blend (or entering Low Power / Reduce Motion) clears without a handoff read.
        model.suppressMixForPolicyChange()
        XCTAssertNil(model.mixTransitionID)
        XCTAssertFalse(model.mixCover.isBlending)
        XCTAssertNil(model.activeMixOutgoingImage)
        XCTAssertNil(model.mixCover.outgoingArtworkURL)
        XCTAssertNil(model.mixCover.incomingArtworkURL)

        // Re-enabling during the same generation does not replay gen 20.
        model.syncMix(
            handoff: makeHandoff(id: 20, elapsedMs: 700, lengthMs: 1_000), currentTrackID: "track-b", policy: policy)
        XCTAssertFalse(model.mixCover.isBlending)
        XCTAssertNil(model.mixTransitionID)

        // Next generation resumes blending.
        model.syncMix(
            handoff: makeHandoff(id: 21, elapsedMs: 250, lengthMs: 1_000), currentTrackID: "track-b", policy: policy)
        XCTAssertTrue(model.mixCover.isBlending)
        XCTAssertEqual(model.mixTransitionID, 21)
    }

    func testStaticPreviewResolvesWithoutHandoffProgressForLowPowerAndReduceMotion() {
        let preview = AutomixMixPreview(
            outgoingTrackID: "track-a",
            incomingTrackID: "track-b",
            outgoingBars: [0.2, 0.8, 0.5],
            incomingBars: [0.4, 0.6, 0.9],
            overlapSeconds: 8,
            style: .djBlend,
            isRealMix: true
        )

        let outgoingStatic = MixPreviewPresentation.resolveStatic(
            preview: preview,
            isTransitioning: false,
            currentTrackID: "track-a",
            automixEnabled: true
        )
        XCTAssertEqual(outgoingStatic?.isAnimated, false)
        XCTAssertEqual(outgoingStatic?.isFading, false)
        XCTAssertEqual(outgoingStatic?.progress, 0.0)

        let incomingStatic = MixPreviewPresentation.resolveStatic(
            preview: preview,
            isTransitioning: true,
            currentTrackID: "track-b",
            automixEnabled: true
        )
        XCTAssertEqual(incomingStatic?.isAnimated, false)
        XCTAssertEqual(incomingStatic?.isFading, true)
        XCTAssertEqual(incomingStatic?.progress, 0.0)

        XCTAssertNil(
            MixPreviewPresentation.resolveStatic(
                preview: preview,
                isTransitioning: false,
                currentTrackID: "track-b",
                automixEnabled: true
            ))
        XCTAssertNil(
            MixPreviewPresentation.resolveStatic(
                preview: preview,
                isTransitioning: true,
                currentTrackID: "track-c",
                automixEnabled: true
            ))
        XCTAssertNil(
            MixPreviewPresentation.resolveStatic(
                preview: preview,
                isTransitioning: true,
                currentTrackID: "track-a",
                automixEnabled: false
            ))
    }
}
