import AVFoundation
import BitChordCore
import Canvas
import Playback
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class CanvasMixTests: XCTestCase {
    private struct Lookup: PlayerCanvasLookup {
        let result: CanvasArtwork
        func cachedCanvas(for song: Song, spotifyFirst: Bool) async -> CanvasArtwork? { result }
        func lookUpCanvas(for song: Song, spotifyFirst: Bool) async -> CanvasArtwork? { result }
    }

    private let a = CanvasArtwork(url: "https://clips.test/a.mp4", tallUrl: "https://clips.test/a-tall.mp4")
    private let b = CanvasArtwork(url: "https://clips.test/b.mp4")
    private let song = Song(videoId: "b", title: "Track", artist: "Credit")

    private func handoff(_ phase: TransitionHandoffPhase, id: UInt64 = 1) -> TransitionHandoff {
        TransitionHandoff(
            id: id, outgoingItemID: "a", incomingItemID: "b", outgoingTrackID: "a", incomingTrackID: "b",
            outgoingArtworkURL: "https://art.test/a", incomingArtworkURL: "https://art.test/b",
            isSmartMix: true, phase: phase, elapsedMs: 0, lengthMs: 800)
    }

    private func prepare(_ mix: CanvasMix, incoming: CanvasArtwork) async throws {
        mix.arm(handoff(.armed), song: song, current: a, spotifyFirst: false, spotifyDisabled: false)
        let request = try XCTUnwrap(mix.request)
        await mix.prepare(request, lookup: Lookup(result: incoming))
    }

    func testRevealIsBoundedByTheAudioWindowAndShortMixesKeepTheirTime() {
        let prepared = CanvasMix.Window(lengthMs: 8000, preparedMs: 3000)
        XCTAssertEqual(prepared.startMs, 600)
        XCTAssertEqual(prepared.durationMs, 2600)
        XCTAssertEqual(prepared.reveal(0.05), 0)
        XCTAssertEqual(prepared.reveal(0.4), 1)
        let late = CanvasMix.Window(lengthMs: 1000, preparedMs: 0)
        XCTAssertEqual(late.startMs, 200)
        XCTAssertEqual(late.durationMs, 800)
        XCTAssertEqual(late.reveal(0.6), 0.5, accuracy: 0.001)
    }

    func testTallBannerHasSquareFallbackAndSleeveKeepsSquare() {
        XCTAssertEqual(a.rendition(portrait: false), a)
        XCTAssertEqual(a.rendition(portrait: true).url, a.tallUrl)
        XCTAssertEqual(a.rendition(portrait: true).fallbackUrl, a.url)
    }

    func testPreparedVideoFollowsAudioAndSurvivesPromotion() async throws {
        let mix = CanvasMix()
        try await prepare(mix, incoming: b)
        let standby = mix.layers(current: a, portrait: false, progress: 0)
        XCTAssertEqual(standby.map(\.opacity), [1, 0])
        XCTAssertTrue(standby.last?.paused == true)
        let now = ContinuousClock.now
        mix.display(a.url, ready: true, at: now)
        mix.display(b.url, ready: true, at: now)
        mix.advance(handoff(.fading), at: now + .milliseconds(50))
        let layers = mix.layers(current: b, portrait: false, progress: 0.42)
        XCTAssertEqual(layers.map(\.id), [a.url, b.url])
        XCTAssertEqual(layers.map(\.opacity), [1, try XCTUnwrap(mix.window).reveal(0.42)])
        XCTAssertEqual(layers.map(\.paused), [true, false])
        mix.reset()
        XCTAssertEqual(mix.layers(current: b, portrait: false, progress: 1).map(\.id), [b.url])
        XCTAssertTrue(mix.isDisplayed(b))
    }

    func testLateOrLostFrameCannotJoinMidFade() async throws {
        for milliseconds in [49, 51] {
            let mix = CanvasMix()
            try await prepare(mix, incoming: b)
            let now = ContinuousClock.now
            mix.display(b.url, ready: true, at: now)
            mix.advance(handoff(.fading), at: now + .milliseconds(milliseconds))
            if milliseconds == 51 { mix.display(b.url, ready: false) }
            mix.display(b.url, ready: true)
            mix.advance(handoff(.fading), at: now + .seconds(1))
            XCTAssertTrue(mix.layers(current: b, portrait: false, progress: 0.8).isEmpty)
        }
    }

    func testSharedURLNeedsOneRunningDecoder() async throws {
        let mix = CanvasMix()
        try await prepare(mix, incoming: a)
        let now = ContinuousClock.now
        mix.display(a.url, ready: true, at: now)
        mix.advance(handoff(.fading), at: now + .seconds(1))
        let layers = mix.layers(current: a, portrait: false, progress: 0.5)
        XCTAssertEqual(layers.map(\.opacity), [1])
        XCTAssertEqual(layers.map(\.paused), [false])
    }

    func testCancelledGenerationRejectsOldPreparation() async throws {
        let mix = CanvasMix()
        mix.arm(handoff(.armed), song: song, current: a, spotifyFirst: false, spotifyDisabled: false)
        let old = try XCTUnwrap(mix.request)
        mix.reset()
        mix.arm(handoff(.armed, id: 2), song: song, current: a, spotifyFirst: false, spotifyDisabled: false)
        await mix.prepare(old, lookup: Lookup(result: b))
        XCTAssertEqual(mix.layers(current: a, portrait: false, progress: 0).map(\.id), [a.url])
    }

    private var fixture: URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "BitChordKit/Tests/PlaybackTests/Fixtures/tall-first-frame-red.mp4")
    }

    func testMountedStandbyBecomesCurrentWithoutRecreatingTheDecoder() async throws {
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        let model = PlayerCanvasModel(albumSettle: 0)
        let bytes = try Data(contentsOf: fixture)
        for clip in [a, b] {
            let url = try XCTUnwrap(URL(string: clip.url))
            XCTAssertNotNil(PlayerCanvasClips.cache.store(bytes, for: url))
        }
        let first = Song(videoId: "a", title: "First", artist: "Credit")
        await model.load(for: first, allowed: true, spotifyFirst: false, lookup: Lookup(result: a))
        try await prepare(model.mix, incoming: b)
        let host = hostInScene(
            PlayerArtworkSurface(style: .sleeve, image: nil, canvas: model, isPlaying: true)
                .nowPlayingEnvironment(app: app, harness: harness), test: self)
        let deadline = ContinuousClock.now + .seconds(6)
        while !model.mix.isDisplayed(b), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(model.mix.isDisplayed(b))
        let views = host.view.allSubviews.compactMap { $0 as? PlayerCanvasUIView }
        XCTAssertEqual(views.count, 2)
        let standby = try XCTUnwrap(views.first { $0.player?.rate == 0 && $0.displayed })
        let decoder = try XCTUnwrap(standby.player)
        try await Task.sleep(for: .milliseconds(100))
        model.mix.advance(handoff(.fading))
        await model.load(for: song, allowed: true, spotifyFirst: false, lookup: Lookup(result: b))
        try await Task.sleep(for: .milliseconds(120))
        model.mix.reset()
        try await Task.sleep(for: .milliseconds(200))
        let promoted = host.view.allSubviews.compactMap { $0 as? PlayerCanvasUIView }
        XCTAssertEqual(promoted.count, 1)
        XCTAssertTrue(promoted.first?.player === decoder)
    }

    func testDecoderLimitAndPausedFirstFrameOnSimulator() async throws {
        let pool = CanvasDecoderPool()
        let views = (0..<3).map { _ in PlayerCanvasUIView(frame: CGRect(x: 0, y: 0, width: 150, height: 150)) }
        defer { for view in views { view.tearDown() } }
        for view in views {
            view.decoders = pool
            view.mount(fixture, fallback: nil)
        }
        XCTAssertNil(views[0].player)
        XCTAssertEqual(views.compactMap(\.player).count, 2)
        let deadline = ContinuousClock.now + .seconds(6)
        while views[2].displayed == false && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertTrue(views[2].displayed)
        XCTAssertEqual(views[2].player?.rate, 0)
        XCTAssertTrue(views[2].player?.isMuted == true)
    }
}
