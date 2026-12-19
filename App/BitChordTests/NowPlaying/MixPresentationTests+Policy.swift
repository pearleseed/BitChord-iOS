import Automix
import BitChordCore
import Playback
import XCTest

@testable import BitChord

extension MixPresentationTests {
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
