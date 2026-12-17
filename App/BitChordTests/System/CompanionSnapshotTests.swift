import BitChordCore
import UIKit
import XCTest

@testable import BitChord

@MainActor
final class CompanionSnapshotTests: XCTestCase {
    private func solidImage(_ color: UIColor, side: CGFloat = 64) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    private func highDetailGradientImage(side: CGFloat = 1_200) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { ctx in
            let cgContext = ctx.cgContext
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let colors = [
                UIColor(red: 0.92, green: 0.24, blue: 0.36, alpha: 1).cgColor,
                UIColor(red: 0.18, green: 0.65, blue: 0.88, alpha: 1).cgColor,
                UIColor(red: 0.98, green: 0.78, blue: 0.22, alpha: 1).cgColor,
                UIColor(red: 0.15, green: 0.16, blue: 0.42, alpha: 1).cgColor
            ]
            if let gradient = CGGradient(
                colorsSpace: colorSpace, colors: colors as CFArray, locations: [0, 0.35, 0.7, 1])
            {
                cgContext.drawLinearGradient(
                    gradient,
                    start: .zero,
                    end: CGPoint(x: side, y: side),
                    options: []
                )
            }
            // Add fine diagonal bars and concentric strokes so JPEG size reflects textured cover art.
            cgContext.setLineWidth(3)
            for step in stride(from: 0, to: Int(side), by: 16) {
                let f = CGFloat(step)
                let hue = f / side
                UIColor(hue: hue, saturation: 0.85, brightness: 0.9, alpha: 0.45).setStroke()
                cgContext.move(to: CGPoint(x: f, y: 0))
                cgContext.addLine(to: CGPoint(x: 0, y: f))
                cgContext.strokePath()
            }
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

    private func makeTrack(
        _ id: String,
        title: String,
        albumName: String,
        thumbnailUrl: String,
        in directory: URL
    ) throws -> Song {
        let url = try TestAudio.tone(seconds: 6, format: .m4a, in: directory, name: id)
        return Song(
            videoId: id,
            title: title,
            artist: "Artist \(id)",
            thumbnailUrl: thumbnailUrl,
            durationText: DurationText.format(seconds: 6),
            albumName: albumName,
            localUri: url.absoluteString
        )
    }

    func testStaleReconnect() {
        XCTAssertEqual(CompanionSnapshot.accept(sequence: 9, lastApplied: 10), false)
        XCTAssertEqual(CompanionSnapshot.accept(sequence: 10, lastApplied: 10), false)
        XCTAssertEqual(CompanionSnapshot.accept(sequence: 11, lastApplied: 10), true)
    }

    func testLateArtworkCannotReplaceNewerArtworkAndMeetsBudget() throws {
        let harness = PlayerHarness(test: self)
        let songA = try makeTrack(
            "compTrackA1",
            title: "Track A",
            albumName: "Album A",
            thumbnailUrl: "https://example.com/cover-a.jpg?token=secret",
            in: harness.directory
        )
        let songB = try makeTrack(
            "compTrackB2",
            title: "Track B",
            albumName: "Album B",
            thumbnailUrl: "https://example.com/cover-b.jpg?token=secret",
            in: harness.directory
        )

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        harness.player.play([songA, songB], startAt: 0)
        let widgetA = try XCTUnwrap(WidgetSnapshotObserver.snapshot(of: harness.player, now: now))
        XCTAssertEqual(widgetA.videoId, songA.videoId)
        XCTAssertEqual(widgetA.artworkURL, "https://example.com/cover-a.jpg?token=secret")

        XCTAssertTrue(harness.player.next())
        let widgetB = try XCTUnwrap(WidgetSnapshotObserver.snapshot(of: harness.player, now: now))
        XCTAssertEqual(widgetB.videoId, songB.videoId)
        XCTAssertEqual(widgetB.artworkURL, "https://example.com/cover-b.jpg?token=secret")

        let snapshotA = CompanionSnapshot.from(widgetA, sequence: 1)
        let snapshotB = CompanionSnapshot.from(widgetB, sequence: 2)

        for snapshot in [snapshotA, snapshotB] {
            let encoded = try JSONEncoder().encode(snapshot)
            let json = String(decoding: encoded, as: UTF8.self)
            for forbidden in [
                "file://", "http://", "https://", "localUri", "artworkURL", "artworkFileName",
                "token", "cookie", "password", "credential", "authorization"
            ] {
                XCTAssertFalse(json.contains(forbidden), "unexpected field/URL \(forbidden) in \(json)")
            }
            let decoded = try JSONDecoder().decode(CompanionSnapshot.self, from: encoded)
            XCTAssertEqual(decoded, snapshot)
        }

        let redData = try XCTUnwrap(CompanionSnapshot.encodeArtwork(solidImage(.red, side: 320)))
        let blueData = try XCTUnwrap(CompanionSnapshot.encodeArtwork(solidImage(.blue, side: 320)))

        let watch = CompanionWatchState()
        XCTAssertFalse(
            watch.applyArtwork(CompanionArtworkPacket(sequence: 1, videoId: songA.videoId, jpegData: redData)),
            "artwork before any snapshot must be rejected"
        )

        XCTAssertTrue(watch.apply(snapshotA))
        XCTAssertEqual(watch.lastAppliedSequence, 1)
        XCTAssertTrue(
            watch.applyArtwork(CompanionArtworkPacket(sequence: 1, videoId: songA.videoId, jpegData: redData)))
        XCTAssertEqual(watch.artworkSequence, 1)

        XCTAssertTrue(watch.apply(snapshotB))
        XCTAssertEqual(watch.lastAppliedSequence, 2)
        XCTAssertNil(watch.artworkData, "switching tracks must clear the previous track's artwork")
        XCTAssertEqual(watch.artworkSequence, 0)

        XCTAssertTrue(
            watch.applyArtwork(CompanionArtworkPacket(sequence: 2, videoId: songB.videoId, jpegData: blueData)))
        XCTAssertEqual(watch.artworkData, blueData)
        XCTAssertEqual(watch.artworkSequence, 2)

        // Late Track A red artwork and older/duplicate sequence artwork for Track B must all be rejected.
        XCTAssertFalse(
            watch.applyArtwork(CompanionArtworkPacket(sequence: 1, videoId: songA.videoId, jpegData: redData)))
        XCTAssertFalse(
            watch.applyArtwork(CompanionArtworkPacket(sequence: 1, videoId: songB.videoId, jpegData: redData)))
        XCTAssertFalse(
            watch.applyArtwork(CompanionArtworkPacket(sequence: 2, videoId: songB.videoId, jpegData: redData)))
        XCTAssertFalse(
            watch.applyArtwork(CompanionArtworkPacket(sequence: 3, videoId: songB.videoId, jpegData: Data())))
        let oversized = Data(repeating: 0xAA, count: CompanionSnapshot.maxArtworkBytes + 1)
        XCTAssertFalse(
            watch.applyArtwork(CompanionArtworkPacket(sequence: 3, videoId: songB.videoId, jpegData: oversized)))

        XCTAssertEqual(watch.artworkData, blueData)
        XCTAssertEqual(watch.artworkSequence, 2)
        let retainedImage = try XCTUnwrap(watch.artworkData.flatMap(UIImage.init(data:)))
        let retainedRGB = try centerRGB(of: retainedImage)
        XCTAssertGreaterThan(retainedRGB.b, 200)
        XCTAssertLessThan(retainedRGB.r, 50)

        let gradient = highDetailGradientImage(side: 1_200)
        let encodedGradient = try XCTUnwrap(CompanionSnapshot.encodeArtwork(gradient))
        print("MEASURED_WATCH_ARTWORK_JPEG_BYTES=\(encodedGradient.count)")
        XCTAssertGreaterThan(encodedGradient.count, 0)
        XCTAssertLessThanOrEqual(encodedGradient.count, CompanionSnapshot.maxArtworkBytes)
        XCTAssertEqual(encodedGradient.prefix(2), Data([0xFF, 0xD8]), "encoded payload must be valid JPEG")
        let decodedGradient = try XCTUnwrap(UIImage(data: encodedGradient))
        XCTAssertLessThanOrEqual(
            max(
                decodedGradient.size.width * decodedGradient.scale, decodedGradient.size.height * decodedGradient.scale),
            CompanionSnapshot.maxArtworkPixels
        )
        XCTAssertNil(CompanionSnapshot.encodeArtwork(gradient, maxBytes: 32))
        XCTAssertNil(CompanionSnapshot.encodeArtwork(UIImage()))
    }

    func testDuplicateSkipCommandAdvancesQueueOnce() async throws {
        let harness = PlayerHarness(test: self)
        let songs = try (1...3).map { try harness.song("companionsk\($0)") }
        harness.player.play(songs, startAt: 0)
        await waitUntil("playing initial song") { harness.engine.isPlaying }

        let bridge = SimulatedCompanionBridge(player: harness.player)
        let initial = try XCTUnwrap(bridge.publishCurrentSnapshot())
        XCTAssertEqual(initial.sequence, 1)
        XCTAssertEqual(harness.player.currentIndex, 0)

        let skip1 = CompanionCommand(commandId: "skip-1", action: .next)
        XCTAssertTrue(bridge.receive(skip1))
        XCTAssertFalse(bridge.receive(skip1), "duplicate skip-1 must not advance queue twice")
        XCTAssertEqual(harness.player.currentIndex, 1)
        XCTAssertEqual(harness.player.currentSong?.videoId, songs[1].videoId)
        XCTAssertEqual(bridge.watchState.snapshot?.videoId, songs[1].videoId)

        let skip2 = CompanionCommand(commandId: "skip-2", action: .next)
        XCTAssertTrue(bridge.receive(skip2))
        XCTAssertEqual(harness.player.currentIndex, 2)
        XCTAssertEqual(harness.player.currentSong?.videoId, songs[2].videoId)
        XCTAssertEqual(bridge.watchState.snapshot?.videoId, songs[2].videoId)

        let toggle = CompanionCommand(commandId: "toggle-1", action: .togglePlayPause)
        XCTAssertTrue(harness.player.playWhenReady)
        XCTAssertTrue(bridge.receive(toggle))
        XCTAssertFalse(bridge.receive(toggle))
        XCTAssertFalse(harness.player.playWhenReady)
        XCTAssertEqual(bridge.watchState.snapshot?.isPlaying, false)

        let like = CompanionCommand(commandId: "like-1", action: .like)
        XCTAssertEqual(harness.player.likeStatus(), .indifferent)
        XCTAssertTrue(bridge.receive(like))
        XCTAssertFalse(bridge.receive(like))
        XCTAssertEqual(harness.player.likeStatus(), .like)
        XCTAssertEqual(bridge.watchState.snapshot?.isLiked, true)

        let shuffle = CompanionCommand(commandId: "shuffle-1", action: .shuffle)
        XCTAssertFalse(harness.player.shuffleEnabled)
        XCTAssertTrue(bridge.receive(shuffle))
        XCTAssertFalse(bridge.receive(shuffle))
        XCTAssertTrue(harness.player.shuffleEnabled)
        XCTAssertEqual(bridge.watchState.snapshot?.shuffleEnabled, true)

        let encodedCommand = try JSONEncoder().encode(skip1)
        let decodedCommand = try JSONDecoder().decode(CompanionCommand.self, from: encodedCommand)
        XCTAssertEqual(decodedCommand, skip1)

        var dedup = CompanionCommandDeduplicator(capacity: 2)
        XCTAssertFalse(dedup.accept(""))
        XCTAssertFalse(dedup.accept("   \n  "))
        XCTAssertTrue(dedup.accept("cmd-a"))
        XCTAssertTrue(dedup.accept("cmd-b"))
        XCTAssertFalse(dedup.accept("cmd-a"))
        XCTAssertTrue(dedup.accept("cmd-c"))
        XCTAssertFalse(dedup.accept("cmd-b"))
        XCTAssertTrue(dedup.accept("cmd-a"), "oldest ID beyond capacity should be evicted")
    }

    func testStaleReconnectAndPhoneOnlyPlaybackIndependence() async throws {
        let harness = PlayerHarness(test: self)
        let songs = try (1...3).map { try harness.song("companionrc\($0)") }
        harness.player.play(songs, startAt: 0)
        await waitUntil("playing initial song") { harness.engine.isPlaying }

        let bridge = SimulatedCompanionBridge(player: harness.player)
        let seq1 = try XCTUnwrap(bridge.publishCurrentSnapshot())
        XCTAssertEqual(seq1.sequence, 1)
        XCTAssertEqual(bridge.watchState.lastAppliedSequence, 1)
        XCTAssertEqual(bridge.watchState.snapshot?.videoId, songs[0].videoId)

        // Disconnect watch peer and operate phone playback independently.
        bridge.isConnected = false

        XCTAssertTrue(harness.player.next())
        XCTAssertEqual(harness.player.currentIndex, 1)
        let seq2 = try XCTUnwrap(bridge.publishCurrentSnapshot())
        XCTAssertEqual(seq2.sequence, 2)

        harness.player.pause()
        XCTAssertFalse(harness.player.playWhenReady)
        let seq3 = try XCTUnwrap(bridge.publishCurrentSnapshot())
        XCTAssertEqual(seq3.sequence, 3)
        XCTAssertFalse(seq3.isPlaying)

        XCTAssertTrue(harness.player.next())
        XCTAssertEqual(harness.player.currentIndex, 2)
        let seq4 = try XCTUnwrap(bridge.publishCurrentSnapshot())
        XCTAssertEqual(seq4.sequence, 4)

        harness.player.play()
        XCTAssertTrue(harness.player.playWhenReady)
        let seq5 = try XCTUnwrap(bridge.publishCurrentSnapshot())
        XCTAssertEqual(seq5.sequence, 5)
        XCTAssertTrue(seq5.isPlaying)
        XCTAssertEqual(seq5.videoId, songs[2].videoId)

        // Watch remained unaffected while disconnected.
        XCTAssertEqual(bridge.watchState.lastAppliedSequence, 1)
        XCTAssertEqual(bridge.watchState.snapshot?.videoId, songs[0].videoId)

        // Reconnect delivers only the latest buffered snapshot (seq 5).
        XCTAssertTrue(bridge.reconnect())
        XCTAssertTrue(bridge.isConnected)
        XCTAssertEqual(bridge.watchState.lastAppliedSequence, 5)
        XCTAssertEqual(bridge.watchState.snapshot, seq5)
        XCTAssertEqual(bridge.watchState.snapshot?.videoId, songs[2].videoId)
        XCTAssertEqual(bridge.watchState.snapshot?.isPlaying, true)

        // Replaying stale seq 3 or duplicate seq 5 cannot overwrite seq 5.
        XCTAssertFalse(bridge.watchState.apply(seq3))
        XCTAssertFalse(bridge.watchState.apply(seq5))
        XCTAssertEqual(bridge.watchState.lastAppliedSequence, 5)
        XCTAssertEqual(bridge.watchState.snapshot, seq5)
    }

    func testBridgeWithPrePopulatedWatchStateStartsSequenceMonotonically() async throws {
        let harness = PlayerHarness(test: self)
        let songs = try (1...2).map { try harness.song("companioninit\($0)") }
        harness.player.play(songs, startAt: 0)
        await waitUntil("playing initial song") { harness.engine.isPlaying }

        let widgetSnapshot = try XCTUnwrap(WidgetSnapshotObserver.snapshot(of: harness.player))
        let existing = CompanionSnapshot.from(widgetSnapshot, sequence: 5)
        let watch = CompanionWatchState()
        XCTAssertTrue(watch.apply(existing))
        XCTAssertEqual(watch.lastAppliedSequence, 5)

        let bridge = SimulatedCompanionBridge(player: harness.player, watchState: watch)
        let emitted = try XCTUnwrap(bridge.publishCurrentSnapshot())
        XCTAssertEqual(emitted.sequence, 6)
        XCTAssertEqual(watch.lastAppliedSequence, 6)
        XCTAssertEqual(watch.snapshot, emitted)

        XCTAssertTrue(bridge.receive(CompanionCommand(commandId: "prepop-next", action: .next)))
        XCTAssertEqual(watch.lastAppliedSequence, 7)
        XCTAssertEqual(watch.snapshot?.videoId, songs[1].videoId)
    }

    func testSameTrackInitialArtworkAppliesAfterStateUpdateUntilNextTrackStarts() throws {
        let harness = PlayerHarness(test: self)
        let songA = try makeTrack(
            "compTrackArtA",
            title: "Track A",
            albumName: "Album A",
            thumbnailUrl: "https://example.com/a.jpg",
            in: harness.directory
        )
        let songB = try makeTrack(
            "compTrackArtB",
            title: "Track B",
            albumName: "Album B",
            thumbnailUrl: "https://example.com/b.jpg",
            in: harness.directory
        )
        harness.player.play([songA, songB], startAt: 0)
        let widgetA1 = try XCTUnwrap(WidgetSnapshotObserver.snapshot(of: harness.player))
        harness.player.pause()
        let widgetA2 = try XCTUnwrap(WidgetSnapshotObserver.snapshot(of: harness.player))
        XCTAssertTrue(harness.player.next())
        let widgetB3 = try XCTUnwrap(WidgetSnapshotObserver.snapshot(of: harness.player))

        let snapA1 = CompanionSnapshot.from(widgetA1, sequence: 1)
        let snapA2 = CompanionSnapshot.from(widgetA2, sequence: 2)
        let snapB3 = CompanionSnapshot.from(widgetB3, sequence: 3)

        let redData = try XCTUnwrap(CompanionSnapshot.encodeArtwork(solidImage(.red, side: 120)))
        let watch = CompanionWatchState()
        XCTAssertTrue(watch.apply(snapA1))
        XCTAssertTrue(watch.apply(snapA2))
        XCTAssertEqual(watch.lastAppliedSequence, 2)

        // Track A initial artwork (seq = 1) still applies after Track A's state update (seq = 2).
        XCTAssertTrue(
            watch.applyArtwork(CompanionArtworkPacket(sequence: 1, videoId: songA.videoId, jpegData: redData)))
        XCTAssertEqual(watch.artworkData, redData)
        XCTAssertEqual(watch.artworkSequence, 1)

        // Once Track B starts at seq = 3, Track A seq = 1 artwork is cleared and rejected.
        XCTAssertTrue(watch.apply(snapB3))
        XCTAssertNil(watch.artworkData)
        XCTAssertEqual(watch.artworkSequence, 0)
        XCTAssertFalse(
            watch.applyArtwork(CompanionArtworkPacket(sequence: 1, videoId: songA.videoId, jpegData: redData)))
        XCTAssertNil(watch.artworkData)
    }
}
