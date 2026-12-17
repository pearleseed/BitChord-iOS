import BitChordCore
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

@Observable
@MainActor
private final class RouteSheetPresentationModel {
    var isPresented = true
}

private struct RouteSheetHostView: View {
    @Bindable var model: RouteSheetPresentationModel
    let player: PlayerController
    let settings: AppSettings

    var body: some View {
        Color.black
            .sheet(isPresented: $model.isPresented) {
                AudioOutputSheet(
                    accountName: nil,
                    makePipeline: { AudioPipelineSheet.build(player: player, settings: settings) },
                    isPlaying: player.isPlaying
                )
                .environment(settings)
            }
    }
}

/// T02: audio output route continuity across pause/disconnect and live route updates in
/// `AudioOutputSheet`.
@MainActor
final class RouteContinuityTests: XCTestCase {
    func testRouteLossWhilePaused() async throws {
        addTeardownBlock { @MainActor in
            AudioOutputStatus.shared.reset()
        }

        let harness = PlayerHarness(test: self)
        let trackA = try harness.song("routeLossA", seconds: 6)
        let trackB = try harness.song("routeLossB", seconds: 6)

        AudioOutputStatus.shared.publishRoute(
            ports: [AudioRouting.Port(type: .bluetoothA2DP, name: "AirPods Pro", uid: "airpods-pro")],
            hardwareSampleRateHz: 48_000,
            outputChannels: 2
        )

        harness.player.play([trackA, trackB], startAt: 0)
        await waitUntil("track A is playing") {
            harness.player.isPlaying && harness.player.currentSong?.videoId == trackA.videoId
        }

        harness.player.seek(to: 2)
        await waitUntil("playhead reaches mid-track") { abs(harness.player.position - 2) < 0.6 }

        harness.player.pause()
        await waitUntil("paused before route loss") { !harness.player.isPlaying }
        XCTAssertFalse(harness.player.playWhenReady)
        let pausedPosition = harness.player.position
        XCTAssertEqual(pausedPosition, 2, accuracy: 0.7)

        harness.engine.handleAudioSessionEvent(.outputDeviceUnavailable)
        AudioOutputStatus.shared.publishRoute(
            ports: [AudioRouting.Port(type: .builtInSpeaker, name: "Speaker", uid: "built-in-speaker")],
            hardwareSampleRateHz: 48_000,
            outputChannels: 2
        )

        XCTAssertFalse(harness.player.playWhenReady)
        XCTAssertFalse(harness.player.isPlaying)
        XCTAssertEqual(harness.player.songs.map(\.videoId), [trackA.videoId, trackB.videoId])
        XCTAssertEqual(harness.player.currentIndex, 0)
        XCTAssertEqual(harness.player.currentSong?.videoId, trackA.videoId)
        XCTAssertEqual(harness.player.position, pausedPosition, accuracy: 0.2)
        XCTAssertEqual(AudioOutputStatus.shared.current.routeKind, .phone)
        XCTAssertEqual(AudioOutputStatus.shared.current.activeDeviceId, "built-in-speaker")
        XCTAssertEqual(AudioOutputStatus.shared.current.outputs.map(\.portType), [.builtInSpeaker])
        XCTAssertEqual(
            PlayerOutputLabel.activeName(of: AudioOutputStatus.shared.current.outputs, accountName: nil),
            L10n.thisPhone
        )

        harness.engine.handleAudioSessionEvent(.interruptionEnded(shouldResume: true))
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(harness.player.playWhenReady)
        XCTAssertFalse(harness.player.isPlaying)
        XCTAssertEqual(harness.player.position, pausedPosition, accuracy: 0.2)
    }

    func testRouteSwitchesRefreshDisplayedOutputWithoutReplacingQueue() async throws {
        addTeardownBlock { @MainActor in
            AudioOutputStatus.shared.reset()
        }

        await enableAccessibilityTree()

        let harness = PlayerHarness(test: self)
        let trackA = try harness.song("routeSwitchA", seconds: 16)
        let trackB = try harness.song("routeSwitchB", seconds: 16)

        AudioOutputStatus.shared.publishRoute(
            ports: [AudioRouting.Port(type: .builtInSpeaker, name: "Speaker", uid: "speaker-1")],
            hardwareSampleRateHz: 48_000,
            outputChannels: 2
        )

        harness.player.play([trackA, trackB], startAt: 0)
        await waitUntil("track A is playing") {
            harness.player.isPlaying && harness.player.currentSong?.videoId == trackA.videoId
        }
        harness.player.seek(to: 1.5)
        await waitUntil("playhead advances past 1.2s") {
            harness.player.isPlaying && harness.player.position >= 1.2
        }

        let sheetModel = RouteSheetPresentationModel()
        let host = hostInScene(
            RouteSheetHostView(model: sheetModel, player: harness.player, settings: harness.settings),
            test: self
        )

        await waitUntil("output sheet presented") {
            guard let presented = host.presentedViewController else { return false }
            return !presented.isBeingPresented && presented.view.window != nil
        }

        try await assertPresentedSheetShows(
            host: host,
            expectedDeviceName: L10n.thisPhone,
            expectedSummary: AudioOutputStatus.shared.current.summary,
            description: "initial speaker route"
        )
        XCTAssertEqual(AudioOutputStatus.shared.current.summary, "44.1 kHz · 2 ch")

        AudioOutputStatus.shared.publishRoute(
            ports: [AudioRouting.Port(type: .bluetoothA2DP, name: "Alex's AirPods Pro", uid: "airpods-bt")],
            hardwareSampleRateHz: 44_100,
            outputChannels: 2
        )
        XCTAssertEqual(
            PlayerOutputLabel.activeName(of: AudioOutputStatus.shared.current.outputs, accountName: nil),
            "Alex's AirPods Pro"
        )
        try await assertPresentedSheetShows(
            host: host,
            expectedDeviceName: "Alex's AirPods Pro",
            expectedSummary: "44.1 kHz · 2 ch",
            unexpectedDeviceName: L10n.thisPhone,
            description: "live switch to AirPods"
        )

        AudioOutputStatus.shared.publishRoute(
            ports: [AudioRouting.Port(type: .airPlay, name: "Living Room HomePod", uid: "airplay-1")],
            hardwareSampleRateHz: 44_100,
            outputChannels: 6
        )
        XCTAssertEqual(
            PlayerOutputLabel.activeName(of: AudioOutputStatus.shared.current.outputs, accountName: nil),
            "Living Room HomePod"
        )
        try await assertPresentedSheetShows(
            host: host,
            expectedDeviceName: "Living Room HomePod",
            expectedSummary: "44.1 kHz · 6 ch",
            unexpectedDeviceName: "Alex's AirPods Pro",
            description: "live switch to AirPlay"
        )

        let positionBeforeFirstDismiss = harness.player.position
        sheetModel.isPresented = false
        await waitUntil("output sheet dismissed") { host.presentedViewController == nil }

        XCTAssertEqual(harness.player.songs.map(\.videoId), [trackA.videoId, trackB.videoId])
        XCTAssertEqual(harness.player.currentIndex, 0)
        XCTAssertEqual(harness.player.currentSong?.videoId, trackA.videoId)
        XCTAssertTrue(harness.player.playWhenReady)
        XCTAssertGreaterThanOrEqual(harness.player.position, positionBeforeFirstDismiss - 0.1)

        AudioOutputStatus.shared.publishRoute(
            ports: [AudioRouting.Port(type: .builtInSpeaker, name: "Speaker", uid: "speaker-2")],
            hardwareSampleRateHz: 48_000,
            outputChannels: 2
        )
        XCTAssertEqual(
            PlayerOutputLabel.activeName(of: AudioOutputStatus.shared.current.outputs, accountName: nil),
            L10n.thisPhone
        )

        sheetModel.isPresented = true
        await waitUntil("output sheet reopened") {
            guard let presented = host.presentedViewController else { return false }
            return !presented.isBeingPresented && presented.view.window != nil
        }

        try await assertPresentedSheetShows(
            host: host,
            expectedDeviceName: L10n.thisPhone,
            expectedSummary: "44.1 kHz · 2 ch",
            unexpectedDeviceName: "Living Room HomePod",
            description: "reopened sheet after switching back to speaker"
        )

        let positionBeforeSecondDismiss = harness.player.position
        sheetModel.isPresented = false
        await waitUntil("reopened output sheet dismissed") { host.presentedViewController == nil }

        XCTAssertEqual(harness.player.songs.map(\.videoId), [trackA.videoId, trackB.videoId])
        XCTAssertEqual(harness.player.currentIndex, 0)
        XCTAssertEqual(harness.player.currentSong?.videoId, trackA.videoId)
        XCTAssertTrue(harness.player.playWhenReady)
        XCTAssertGreaterThanOrEqual(harness.player.position, positionBeforeSecondDismiss - 0.1)
    }

    private func assertPresentedSheetShows(
        host: UIViewController,
        expectedDeviceName: String,
        expectedSummary: String,
        unexpectedDeviceName: String? = nil,
        description: String
    ) async throws {
        await waitUntil("output sheet shows \(description)") {
            guard let view = host.presentedViewController?.view else { return false }
            let labels = view.renderedLabels
            let hasDevice = labels.contains { $0.contains(expectedDeviceName) }
            let hasSummary = labels.contains { $0.contains(expectedSummary) }
            let lacksOld = unexpectedDeviceName.map { old in !labels.contains { $0.contains(old) } } ?? true
            return hasDevice && hasSummary && lacksOld
        }
        let presented = try XCTUnwrap(host.presentedViewController)
        let labels = presented.view.renderedLabels
        XCTAssertEqual(AudioOutputStatus.shared.current.summary, expectedSummary)
        XCTAssertTrue(labels.contains { $0.contains(expectedDeviceName) }, "\(description): \(labels)")
        XCTAssertTrue(labels.contains { $0.contains(expectedSummary) }, "\(description): \(labels)")
        if let unexpectedDeviceName {
            XCTAssertFalse(labels.contains { $0.contains(unexpectedDeviceName) }, "\(description): \(labels)")
        }
    }
}
