import BitChordCore
import PlaybackPolicy
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class SheetPresentationTests: XCTestCase {
    func testProfileSwitcherPresentation() async throws {
        let app = makeAccountTestApp()
        try await checkSheet(
            SheetDestination(sheet: .profileSwitcher)
                .environment(app)
                .environment(app.router)
                .environment(app.settings)
        )
    }

    func testAudioOutputPresentation() async throws {
        try await checkSheet(
            AudioOutputSheet(accountName: nil) {
                AudioPipeline.build(stats: nil, output: AudioOutputStatus.Snapshot(), dsp: .init())
            }
            .environment(makeAccountTestSettings())
        )
    }

    func testAudioPipelineOpensAtFullHeight() async throws {
        let pipeline = AudioPipeline.build(stats: nil, output: AudioOutputStatus.Snapshot(), dsp: .init())
        try await checkSheet(
            AudioPipelineSheet(pipeline: pipeline, isPlaying: false)
                .environment(makeAccountTestSettings()),
            detents: [.large]
        )
    }

    private func checkSheet<Sheet: View>(
        _ sheet: Sheet, detents: Set<UISheetPresentationController.Detent.Identifier> = [.medium, .large]
    ) async throws {
        let host = hostInScene(
            LinearGradient(colors: [.blue, .purple, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
                .sheet(isPresented: .constant(true)) { sheet },
            test: self
        )
        await waitUntil("sheet presentation") {
            guard let presented = host.presentedViewController else { return false }
            return !presented.isBeingPresented && presented.view.window != nil
        }
        let controller = try XCTUnwrap(host.presentedViewController?.sheetPresentationController)
        XCTAssertEqual(Set(controller.detents.map(\.identifier)), detents)
        XCTAssertNil(controller.preferredCornerRadius)
        let window = try XCTUnwrap(host.view.window)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
