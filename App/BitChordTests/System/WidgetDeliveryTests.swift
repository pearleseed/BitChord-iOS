import BitChordCore
import SwiftUI
import UIKit
import XCTest

@testable import BitChord

@MainActor
private final class FakeWidgetArtworkLoader {
    enum Step {
        case immediate(UIImage?)
        case delayed
    }

    private var plans: [String: [Step]] = [:]
    private var requests: [String: Int] = [:]
    private var continuations: [String: [CheckedContinuation<UIImage?, Never>]] = [:]
    private(set) var cancelledURLs: [String] = []

    func enqueue(_ urlString: String, step: Step) {
        plans[urlString, default: []].append(step)
    }

    func requestCount(for urlString: String) -> Int {
        requests[urlString, default: 0]
    }

    func cancelledCount(for urlString: String) -> Int {
        cancelledURLs.count { $0 == urlString }
    }

    func load(_ url: URL) async -> UIImage? {
        let key = url.absoluteString
        requests[key, default: 0] += 1
        let step: Step
        if var list = plans[key], !list.isEmpty {
            step = list.removeFirst()
            plans[key] = list
        } else {
            step = .immediate(nil)
        }
        switch step {
        case .immediate(let image):
            return image
        case .delayed:
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    continuations[key, default: []].append(continuation)
                }
            } onCancel: {
                Task { @MainActor in self.cancelledURLs.append(key) }
            }
        }
    }

    func hasPendingContinuation(for urlString: String) -> Bool {
        !(continuations[urlString]?.isEmpty ?? true)
    }

    func resumeNext(for urlString: String, with image: UIImage?) {
        guard var list = continuations[urlString], !list.isEmpty else { return }
        let next = list.removeFirst()
        continuations[urlString] = list
        next.resume(returning: image)
    }
}

/// T05: widget delivery, stale-artwork race guard, App Intent actions, queue boundaries and
/// unreadable App Group / re-signed fallback behavior.
@MainActor
final class WidgetDeliveryTests: XCTestCase {
    private func solidImage(_ color: UIColor, side: CGFloat = 64) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    private func centerRGB(of image: UIImage) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        let offset = ((height / 2) * width + (width / 2)) * 4
        return (pixels[offset], pixels[offset + 1], pixels[offset + 2])
    }

    private func makeLocalSong(
        _ id: String,
        title: String? = nil,
        artist: String = "Artist",
        thumbnailUrl: String? = nil,
        in directory: URL
    ) throws -> Song {
        let url = try TestAudio.tone(seconds: 6, format: .m4a, in: directory, name: id)
        return Song(
            videoId: id,
            title: title ?? "Title \(id)",
            artist: artist,
            thumbnailUrl: thumbnailUrl,
            durationText: DurationText.format(seconds: 6),
            localUri: url.absoluteString
        )
    }

    func testStaleArtworkDoesNotWin() async throws {
        let suite = "bitchord.system.widget.delivery.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let container = makeTemporaryDirectory(self)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }

        let red = solidImage(.red)
        let blue = solidImage(.blue)
        let urlA = "https://example.com/cover-a.jpg"
        let urlB = "https://example.com/cover-b.jpg"

        let loader = FakeWidgetArtworkLoader()
        loader.enqueue(urlA, step: .delayed)
        loader.enqueue(urlB, step: .immediate(blue))

        let harness = PlayerHarness(test: self)
        let observer = WidgetSnapshotObserver(
            player: harness.player,
            defaults: defaults,
            reloadsWidgets: false,
            containerURL: container,
            loadImage: { url in await loader.load(url) }
        )
        harness.player.addObserver(observer)

        let songA = try makeLocalSong("staleTrackA", title: "Track A", thumbnailUrl: urlA, in: harness.directory)
        let songB = try makeLocalSong("staleTrackB", title: "Track B", thumbnailUrl: urlB, in: harness.directory)

        harness.player.play([songA, songB], startAt: 0)
        await waitUntil("track A artwork fetch is in flight") {
            loader.hasPendingContinuation(for: urlA)
        }

        // Repeated write() calls while A is still loading must not fire duplicate fetches.
        observer.write()
        observer.write()
        let fetchesForA = loader.requestCount(for: urlA)
        XCTAssertEqual(fetchesForA, 1, "repeated write() while artwork is in flight must not duplicate fetches")

        // Switch to track B and let B's blue cover finish.
        _ = harness.player.next()
        await waitUntil("track B snapshot with artwork is saved") {
            let snap = NowPlayingSnapshot.load(from: defaults)
            return snap?.videoId == songB.videoId && snap?.artworkFileName == NowPlayingSnapshot.artworkFileName
        }

        // Now resume A's delayed red cover; it must not replace B's blue cover or snapshot.
        loader.resumeNext(for: urlA, with: red)
        try? await Task.sleep(for: .milliseconds(80))

        let savedB = try XCTUnwrap(NowPlayingSnapshot.load(from: defaults))
        XCTAssertEqual(savedB.videoId, songB.videoId)
        XCTAssertEqual(savedB.title, "Track B")
        let artB = try XCTUnwrap(WidgetArt.load(for: savedB, in: container))
        let rgbB = try centerRGB(of: artB.cover)
        XCTAssertGreaterThan(rgbB.b, 200, "expected B's blue cover on disk, got \(rgbB)")
        XCTAssertLessThan(rgbB.r, 50, "stale red cover A must not overwrite B's cover, got \(rgbB)")

        // Same-URL across tracks (e.g. album art reuse): delayed A must not overwrite B even when URLs match.
        let sharedURL = "https://example.com/shared-album.jpg"
        loader.enqueue(sharedURL, step: .delayed)
        loader.enqueue(sharedURL, step: .immediate(blue))
        let sharedA = try makeLocalSong(
            "sameUrlTrackA", title: "Shared A", thumbnailUrl: sharedURL, in: harness.directory)
        let sharedB = try makeLocalSong(
            "sameUrlTrackB", title: "Shared B", thumbnailUrl: sharedURL, in: harness.directory)

        harness.player.play([sharedA, sharedB], startAt: 0)
        await waitUntil("sharedA artwork fetch is in flight") {
            loader.hasPendingContinuation(for: sharedURL)
        }
        _ = harness.player.next()
        await waitUntil("sharedB snapshot with artwork is saved") {
            let snap = NowPlayingSnapshot.load(from: defaults)
            return snap?.videoId == sharedB.videoId && snap?.artworkFileName == NowPlayingSnapshot.artworkFileName
        }
        loader.resumeNext(for: sharedURL, with: red)
        try? await Task.sleep(for: .milliseconds(80))

        let savedSharedB = try XCTUnwrap(NowPlayingSnapshot.load(from: defaults))
        XCTAssertEqual(savedSharedB.videoId, sharedB.videoId)
        let sharedArt = try XCTUnwrap(WidgetArt.load(for: savedSharedB, in: container))
        let sharedRGB = try centerRGB(of: sharedArt.cover)
        XCTAssertGreaterThan(sharedRGB.b, 200, "expected B's blue cover when URLs match, got \(sharedRGB)")
        XCTAssertLessThan(sharedRGB.r, 50, "stale red cover A must not overwrite same-URL B cover, got \(sharedRGB)")

        // Delayed A -> B with no artwork URL: resuming A must leave B with artworkFileName == nil.
        let suite2 = "bitchord.system.widget.delivery.nil.\(UUID().uuidString)"
        let defaults2 = try XCTUnwrap(UserDefaults(suiteName: suite2))
        let container2 = makeTemporaryDirectory(self)
        addTeardownBlock { defaults2.removePersistentDomain(forName: suite2) }

        let urlNilA = "https://example.com/nil-next-a.jpg"
        loader.enqueue(urlNilA, step: .delayed)

        let harness2 = PlayerHarness(test: self)
        let observer2 = WidgetSnapshotObserver(
            player: harness2.player,
            defaults: defaults2,
            reloadsWidgets: false,
            containerURL: container2,
            loadImage: { url in await loader.load(url) }
        )
        harness2.player.addObserver(observer2)

        let nilA = try makeLocalSong("nilNextA", title: "Has Cover", thumbnailUrl: urlNilA, in: harness2.directory)
        let nilB = try makeLocalSong("nilNextB", title: "No Cover", thumbnailUrl: nil, in: harness2.directory)

        harness2.player.play([nilA, nilB], startAt: 0)
        await waitUntil("nilA artwork fetch is in flight") {
            loader.hasPendingContinuation(for: urlNilA)
        }
        _ = harness2.player.next()
        await waitUntil("nilB snapshot is saved") {
            NowPlayingSnapshot.load(from: defaults2)?.videoId == nilB.videoId
        }

        loader.resumeNext(for: urlNilA, with: red)
        try? await Task.sleep(for: .milliseconds(80))

        let savedNilB = try XCTUnwrap(NowPlayingSnapshot.load(from: defaults2))
        XCTAssertEqual(savedNilB.videoId, nilB.videoId)
        XCTAssertEqual(savedNilB.title, "No Cover")
        XCTAssertNil(savedNilB.artworkFileName)
        XCTAssertNil(WidgetArt.load(for: savedNilB, in: container2))
        let coverPath = container2.appending(path: NowPlayingSnapshot.artworkFileName).path
        XCTAssertFalse(FileManager.default.fileExists(atPath: coverPath))
    }

    func testWidgetIntentActionsAndQueueBoundaries() async throws {
        // 1. Cold wake path through SystemIntentHandler.perform via SystemAppAccess.override without AppModel.current.
        let app = makeAppModel(self)
        SystemAppAccess.override = app
        addTeardownBlock { @MainActor in SystemAppAccess.override = nil }
        XCTAssertNil(AppModel.current, "cold wake starts without an open window or AppModel.current")

        let coldDir = makeTemporaryDirectory(self)
        let c0 = try makeLocalSong("coldTrack0", title: "Cold 0", in: coldDir)
        let c1 = try makeLocalSong("coldTrack1", title: "Cold 1", in: coldDir)
        let c2 = try makeLocalSong("coldTrack2", title: "Cold 2", in: coldDir)

        app.player.play([c0, c1, c2], startAt: 0)
        await waitUntil("cold app player is playing track 0") {
            app.engine.isPlaying && app.player.currentSong?.videoId == c0.videoId
        }

        await SystemIntentHandler.perform(.togglePlayPause)
        XCTAssertFalse(app.player.playWhenReady)
        await SystemIntentHandler.perform(.togglePlayPause)
        XCTAssertTrue(app.player.playWhenReady)

        await SystemIntentHandler.perform(.next)
        await waitUntil("single advance from track 0 to track 1") {
            app.player.currentSong?.videoId == c1.videoId
        }
        XCTAssertEqual(app.player.currentSong?.videoId, c1.videoId)

        await SystemIntentHandler.perform(.like)
        XCTAssertEqual(app.player.likeStatus(of: c1), .like)

        await SystemIntentHandler.perform(.shuffle)
        XCTAssertTrue(app.player.shuffleEnabled)
        await SystemIntentHandler.perform(.shuffle)
        XCTAssertFalse(app.player.shuffleEnabled)

        await SystemIntentHandler.perform(.previous)
        await waitUntil("previous returns to track 0") {
            app.player.currentSong?.videoId == c0.videoId
        }

        // 2. WidgetTransport.perform + WidgetSnapshotObserver + WidgetFace queue boundary dimming & safe no-ops.
        let suite = "bitchord.system.widget.boundaries.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let container = makeTemporaryDirectory(self)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }

        let harness = PlayerHarness(test: self)
        let observer = WidgetSnapshotObserver(
            player: harness.player,
            defaults: defaults,
            reloadsWidgets: false,
            containerURL: container,
            loadImage: { _ in nil }
        )
        harness.player.addObserver(observer)

        let q0 = try makeLocalSong("queueTrack0", title: "Queue 0", in: harness.directory)
        let q1 = try makeLocalSong("queueTrack1", title: "Queue 1", in: harness.directory)
        let q2 = try makeLocalSong("queueTrack2", title: "Queue 2", in: harness.directory)

        harness.player.play([q0, q1, q2], startAt: 0)
        await waitUntil("first row snapshot published") {
            NowPlayingSnapshot.load(from: defaults)?.videoId == q0.videoId
        }

        let snap0 = try XCTUnwrap(NowPlayingSnapshot.load(from: defaults))
        let face0 = WidgetFace(snap0)
        XCTAssertFalse(snap0.hasPrevious)
        XCTAssertTrue(snap0.hasNext)
        XCTAssertFalse(face0.previousEnabled)
        XCTAssertTrue(face0.nextEnabled)
        XCTAssertEqual(face0.opacity(.previous), WidgetFace.disabledOpacity, accuracy: 0.001)
        XCTAssertEqual(face0.opacity(.next), WidgetFace.enabledOpacity, accuracy: 0.001)

        // Safe no-op on first-row .previous
        WidgetTransport.perform(.previous, player: harness.player, defaults: defaults, reloadWidgets: false)
        XCTAssertEqual(harness.player.currentSong?.videoId, q0.videoId)

        // Single advance to q1
        WidgetTransport.perform(.next, player: harness.player, defaults: defaults, reloadWidgets: false)
        await waitUntil("middle row snapshot published") {
            NowPlayingSnapshot.load(from: defaults)?.videoId == q1.videoId
        }
        let face1 = WidgetFace(try XCTUnwrap(NowPlayingSnapshot.load(from: defaults)))
        XCTAssertTrue(face1.previousEnabled)
        XCTAssertTrue(face1.nextEnabled)
        XCTAssertEqual(face1.opacity(.previous), WidgetFace.enabledOpacity, accuracy: 0.001)
        XCTAssertEqual(face1.opacity(.next), WidgetFace.enabledOpacity, accuracy: 0.001)

        // Single advance to last row q2
        WidgetTransport.perform(.next, player: harness.player, defaults: defaults, reloadWidgets: false)
        await waitUntil("last row snapshot published") {
            NowPlayingSnapshot.load(from: defaults)?.videoId == q2.videoId
        }
        let snap2 = try XCTUnwrap(NowPlayingSnapshot.load(from: defaults))
        let face2 = WidgetFace(snap2)
        XCTAssertTrue(snap2.hasPrevious)
        XCTAssertFalse(snap2.hasNext)
        XCTAssertTrue(face2.previousEnabled)
        XCTAssertFalse(face2.nextEnabled)
        XCTAssertEqual(face2.opacity(.previous), WidgetFace.enabledOpacity, accuracy: 0.001)
        XCTAssertEqual(face2.opacity(.next), WidgetFace.disabledOpacity, accuracy: 0.001)

        // Safe no-op on last-row .next
        WidgetTransport.perform(.next, player: harness.player, defaults: defaults, reloadWidgets: false)
        XCTAssertEqual(harness.player.currentSong?.videoId, q2.videoId)
        XCTAssertEqual(NowPlayingSnapshot.load(from: defaults)?.videoId, q2.videoId)
        XCTAssertEqual(NowPlayingSnapshot.load(from: defaults)?.hasNext, false)

        // Play/pause, like, shuffle via WidgetTransport.perform
        WidgetTransport.perform(.togglePlayPause, player: harness.player, defaults: defaults, reloadWidgets: false)
        await waitUntil("paused snapshot published") {
            NowPlayingSnapshot.load(from: defaults)?.isPlaying == false
        }
        WidgetTransport.perform(.like, player: harness.player, defaults: defaults, reloadWidgets: false)
        XCTAssertEqual(NowPlayingSnapshot.load(from: defaults)?.isLiked, true)
        WidgetTransport.perform(.shuffle, player: harness.player, defaults: defaults, reloadWidgets: false)
        XCTAssertEqual(NowPlayingSnapshot.load(from: defaults)?.shuffleEnabled, true)
    }

    func testUnreadableAppGroupAndResignedGroupsFallbackSafely() {
        XCTAssertNil(NowPlayingSnapshot.load(from: nil))
        XCTAssertNil(WidgetArt.load(for: nil, in: nil))

        let snapshotWithArt = NowPlayingSnapshot(
            videoId: "v1",
            title: "Song",
            artist: "Artist",
            artworkFileName: NowPlayingSnapshot.artworkFileName,
            isPlaying: false,
            isLiked: false,
            shuffleEnabled: false,
            repeatMode: "OFF",
            hasNext: false,
            hasPrevious: false,
            positionMs: 0,
            durationMs: 1_000,
            updatedAt: Date()
        )
        XCTAssertNil(snapshotWithArt.artworkFileURL(in: nil))
        XCTAssertNil(WidgetArt.load(for: snapshotWithArt, in: nil))

        let face = WidgetFace(nil)
        XCTAssertFalse(face.hasTrack)
        XCTAssertEqual(face.title, L10n.widgetNothingPlayed)
        XCTAssertEqual(face.pillTitle, L10n.widgetNothingPlayed)
        for action in WidgetTransportAction.allCases {
            XCTAssertEqual(face.opacity(action), WidgetFace.disabledOpacity, accuracy: 0.001, "\(action)")
        }

        XCTAssertEqual(SharedConstants.openPlayerURL.absoluteString, "bitchord://player")

        assertRendered(
            hostAndLayOut(CompactWidgetView(snapshot: nil, art: nil, canvas: .inline).frame(width: 158, height: 158)),
            "CompactWidgetView nil fallback"
        )
        assertRendered(
            hostAndLayOut(WideWidgetView(snapshot: nil, art: nil, canvas: .inline).frame(width: 338, height: 158)),
            "WideWidgetView nil fallback"
        )
        assertRendered(
            hostAndLayOut(PillWidgetView(snapshot: nil, art: nil, canvas: .inline).frame(width: 338, height: 158)),
            "PillWidgetView nil fallback"
        )

        let native = SharedConstants.nativeAppGroup
        let remapped = "\(native).TEAMID123"
        let unrelated = "group.com.example.unrelated"
        XCTAssertEqual(native, "group.com.music.bitchord")
        XCTAssertEqual(
            SharedConstants.selectAppGroup(native: native, advertised: []) { $0 == native },
            native
        )
        XCTAssertEqual(
            SharedConstants.selectAppGroup(native: native, advertised: [unrelated, remapped]) {
                [native, unrelated, remapped].contains($0)
            },
            remapped
        )
        XCTAssertEqual(
            SharedConstants.selectAppGroup(native: native, advertised: [unrelated, remapped]) {
                [native, unrelated].contains($0)
            },
            native
        )
    }
}
