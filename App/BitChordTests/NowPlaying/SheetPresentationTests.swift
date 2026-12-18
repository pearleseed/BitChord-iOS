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

    func testHomeVisibilityPresentation() async throws {
        try await checkSheet(
            HomeVisibilitySheet()
                .environment(makeAccountTestSettings())
        )
    }

    func testLyricsProviderPresentation() async throws {
        let app = makeAccountTestApp()
        try await checkSheet(
            LyricsProviderSheet()
                .environment(app.settings)
        )
    }

    func testLyricsSourcesPresentation() async throws {
        let app = makeAccountTestApp()
        try await checkSheet(
            LyricsSourcesSheet()
                .environment(app.settings)
                .environment(app)
        )
    }

    func testTranslationLanguagePresentation() async throws {
        let app = makeAccountTestApp()
        try await checkSheet(
            TranslationLanguageSheet()
                .environment(app.settings),
            detents: [.large]
        )
    }

    func testLyricsOffsetPresentation() async throws {
        let app = makeAccountTestApp()
        try await checkSheet(
            SheetDestination(sheet: .lyricsOffset)
                .environment(app)
                .environment(app.router)
                .environment(app.settings)
        )
    }

    func testDownloadManagerPresentation() async throws {
        let app = makeAccountTestApp()
        try await checkSheet(
            SheetDestination(sheet: .downloadManager)
                .environment(app)
                .environment(app.router)
                .environment(app.settings)
        )
    }

    func testSettingsChoicePresentation() async throws {
        let app = makeAccountTestApp()
        try await checkSheet(
            SettingsChoiceSheet(
                symbol: "wifi",
                title: tr(.audioQuality),
                subtitle: tr(.audioQualityConnection(tr(.wifi))),
                options: AudioQuality.allCases.map {
                    SettingsChoice(value: $0, label: $0.settingsLabel, detail: $0.detail)
                },
                selected: .high,
                onSelect: { _ in }
            )
            .environment(app.settings)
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
