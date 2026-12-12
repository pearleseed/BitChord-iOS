import AVFoundation
import BitChordTestSupport
import ImageIO
import MediaPlayer
import UniformTypeIdentifiers
import XCTest

@testable import Playback

/// Lock-screen controls: remote commands reach the delegate (or the engine's defaults).
@MainActor
final class RemoteCommandTests: EngineTestCase {
    func testTheEngineRegistersAndReleasesItsHandler() {
        let testHarness = harness()
        XCTAssertTrue(testHarness.remote.isActive)
        testHarness.engine.shutdown()
        XCTAssertFalse(testHarness.remote.isActive)
    }

    func testCommandsAreForwardedToTheDelegate() async throws {
        let item = try tone(6, name: "remote-forward")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }

        testHarness.delegate.commandResult = .success
        for command: RemoteCommand in [
            .pause, .play, .togglePlayPause, .nextTrack, .previousTrack,
            .changePlaybackPosition(3), .like(wasActive: false), .dislike(wasActive: true)
        ] {
            XCTAssertEqual(testHarness.remote.send(command), .success)
        }
        XCTAssertEqual(
            testHarness.delegate.commands,
            [
                .pause, .play, .togglePlayPause, .nextTrack, .previousTrack,
                .changePlaybackPosition(3), .like(wasActive: false), .dislike(wasActive: true)
            ])
        // The delegate took them all over, so the engine did nothing on its own.
        XCTAssertTrue(testHarness.engine.playWhenReady)
        XCTAssertLessThan(testHarness.engine.position, 2.5)
    }

    func testTheDefaultActionsDriveTheEngine() async throws {
        let first = try tone(6, name: "remote-default-1")
        let second = try tone(3, frequency: 550, name: "remote-default-2")
        let testHarness = harness(queue: [first, second])
        testHarness.engine.load(first, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }

        XCTAssertEqual(testHarness.remote.send(.pause), .success)
        XCTAssertFalse(testHarness.engine.playWhenReady)
        XCTAssertEqual(testHarness.remote.send(.togglePlayPause), .success)
        XCTAssertTrue(testHarness.engine.playWhenReady)
        XCTAssertEqual(testHarness.remote.send(.changePlaybackPosition(4)), .success)
        XCTAssertEqual(testHarness.engine.position, 4, accuracy: 0.01)
        XCTAssertEqual(testHarness.remote.send(.skipBackward(15)), .success)
        XCTAssertEqual(testHarness.engine.position, 0, accuracy: 0.01)
        XCTAssertEqual(testHarness.remote.send(.changePlaybackRate(1.25)), .success)
        XCTAssertEqual(testHarness.engine.rate, 1.25)
        XCTAssertEqual(testHarness.remote.send(.like(wasActive: false)), .commandFailed, "rating needs the app")
        XCTAssertEqual(testHarness.remote.send(.nextTrack), .success)
        XCTAssertEqual(testHarness.engine.currentItem?.id, second.id)
        XCTAssertEqual(testHarness.remote.send(.nextTrack), .noSuchContent, "nothing after the last track")
        XCTAssertEqual(
            testHarness.delegate.commands.count, 8, "the recording delegate saw each one and fell back to the default")
    }

    func testWithoutADelegateTheEngineHandlesCommandsItself() async throws {
        let item = try tone(4, name: "remote-nodelegate")
        let testHarness = harness(queue: [item])
        testHarness.engine.delegate = nil
        XCTAssertEqual(testHarness.remote.send(.play), .noActionableNowPlayingItem, "nothing loaded")
        testHarness.engine.load(item, playWhenReady: true)
        XCTAssertEqual(testHarness.remote.send(.pause), .success)
        XCTAssertFalse(testHarness.engine.playWhenReady)
        XCTAssertEqual(testHarness.remote.send(.play), .success)
        XCTAssertTrue(testHarness.engine.playWhenReady)
    }

    func testFeedbackLightsTheLikeButtons() {
        let testHarness = harness()
        testHarness.engine.setFeedback(.like)
        XCTAssertEqual(testHarness.remote.feedback.liked, true)
        XCTAssertEqual(testHarness.remote.feedback.disliked, false)
        testHarness.engine.setFeedback(.dislike)
        XCTAssertEqual(testHarness.remote.feedback.liked, false)
        XCTAssertEqual(testHarness.remote.feedback.disliked, true)
        testHarness.engine.setFeedback(.indifferent)
        XCTAssertEqual(testHarness.remote.feedback.liked, false)
        XCTAssertEqual(testHarness.remote.feedback.disliked, false)
    }

    func testTheSystemCommandCenterMapsResults() {
        XCTAssertEqual(RemoteCommandResult.success.status, .success)
        XCTAssertEqual(RemoteCommandResult.noSuchContent.status, .noSuchContent)
        XCTAssertEqual(RemoteCommandResult.noActionableNowPlayingItem.status, .noActionableNowPlayingItem)
        XCTAssertEqual(RemoteCommandResult.commandFailed.status, .commandFailed)
        // Registering against the real center enables the commands and leaves skip-interval
        // buttons off (on iOS they would replace next/previous).
        let center = SystemRemoteCommandCenter()
        center.activate { _ in .success }
        let shared = MPRemoteCommandCenter.shared()
        XCTAssertTrue(shared.playCommand.isEnabled)
        XCTAssertTrue(shared.nextTrackCommand.isEnabled)
        XCTAssertTrue(shared.changePlaybackPositionCommand.isEnabled)
        XCTAssertTrue(shared.likeCommand.isEnabled)
        XCTAssertFalse(shared.skipForwardCommand.isEnabled)
        center.updateFeedback(isLiked: true, isDisliked: false)
        XCTAssertTrue(shared.likeCommand.isActive)
        center.deactivate()
        XCTAssertFalse(shared.playCommand.isEnabled)

        // Feedback commands can be left off to keep previous-track on the iPhone lock screen.
        let plain = SystemRemoteCommandCenter(showsFeedbackCommands: false)
        plain.activate { _ in .success }
        XCTAssertTrue(shared.previousTrackCommand.isEnabled)
        XCTAssertFalse(shared.likeCommand.isEnabled)
        XCTAssertFalse(shared.dislikeCommand.isEnabled)
        plain.deactivate()
    }
}

/// What the lock screen, Control Center and CarPlay show.
@MainActor
final class NowPlayingInfoTests: EngineTestCase {
    func testTheInfoDescribesTheItemAndItsProgress() async throws {
        let url = try ToneFile.tone(4, in: directory, name: "np-info")
        let item = PlayableItem(
            id: "np-1", title: "Song Title", artist: "The Artist", album: "The Album", source: .file(url))
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        await waitUntil("playing") { testHarness.engine.isPlaying }
        await waitUntil("duration published") {
            testHarness.nowPlaying.info?[MPMediaItemPropertyPlaybackDuration] != nil
        }

        let info = try XCTUnwrap(testHarness.nowPlaying.info)
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Song Title")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "The Artist")
        XCTAssertEqual(info[MPMediaItemPropertyAlbumTitle] as? String, "The Album")
        XCTAssertEqual(info[MPMediaItemPropertyPlaybackDuration] as? Double ?? 0, 4, accuracy: 0.05)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String, "np-1")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyMediaType] as? UInt, MPNowPlayingInfoMediaType.audio.rawValue)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyAssetURL] as? URL, url)
        XCTAssertEqual(testHarness.nowPlaying.lastState?.isPlaying, true)
        XCTAssertEqual(testHarness.nowPlaying.lastState?.hasItem, true)

        // Paused: rate 0 so the lock screen clock stops, and the elapsed time is where it stopped.
        testHarness.engine.pause()
        await waitUntil("paused") { !testHarness.engine.isPlaying }
        let paused = try XCTUnwrap(testHarness.nowPlaying.info)
        XCTAssertEqual(paused[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
        XCTAssertEqual(
            paused[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? -1, testHarness.engine.position,
            accuracy: 0.15)
        XCTAssertEqual(testHarness.nowPlaying.lastState?.isPlaying, false)

        // A seek is published at once.
        testHarness.engine.seek(to: 2.5)
        XCTAssertEqual(
            testHarness.nowPlaying.info?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? -1, 2.5,
            accuracy: 0.01)
    }

    func testALyricLineCanStandInForTheArtist() async throws {
        let item = try tone(3, name: "np-lyric")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: false)
        testHarness.engine.nowPlayingSubtitle = "♪ la la la"
        XCTAssertEqual(testHarness.nowPlaying.info?[MPMediaItemPropertyArtist] as? String, "♪ la la la")
        testHarness.engine.nowPlayingSubtitle = nil
        XCTAssertEqual(testHarness.nowPlaying.info?[MPMediaItemPropertyArtist] as? String, "Test Artist")
    }

    func testArtworkIsFetchedAndAttached() async throws {
        let stub = URLProtocolStub()
        stub.register(host: "art.example", path: "/cover.png", response: .data(try Self.png(width: 8, height: 6)))
        let url = try ToneFile.tone(3, in: directory, name: "np-art")
        let item = PlayableItem(
            id: "np-art", title: "T", artist: "A", artworkURL: URL(string: "https://art.example/cover.png"),
            source: .file(url))
        let testHarness = harness(queue: [item], artworkSession: stub.makeSession())
        testHarness.engine.load(item, playWhenReady: false)
        await waitUntil("artwork published") { testHarness.nowPlaying.info?[MPMediaItemPropertyArtwork] != nil }
        let artwork = try XCTUnwrap(testHarness.nowPlaying.info?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        XCTAssertEqual(artwork.bounds.size, CGSize(width: 8, height: 6))
    }

    func testStoppingClearsTheLockScreen() async throws {
        let item = try tone(3, name: "np-stop")
        let testHarness = harness(queue: [item])
        testHarness.engine.load(item, playWhenReady: true)
        XCTAssertNotNil(testHarness.nowPlaying.info)
        testHarness.engine.stop()
        XCTAssertNil(testHarness.nowPlaying.info)
        XCTAssertEqual(testHarness.nowPlaying.lastState?.hasItem, false)
    }

    func testTheBuilderOmitsWhatIsUnknown() {
        let item = PlayableItem(id: "x", title: "T", artist: "A", source: .asset { throw CancellationError() })
        let info = NowPlayingInfoBuilder.info(
            .init(item: item, position: -1, duration: 0, isPlaying: true, rate: 2, subtitleOverride: "", artwork: nil))
        XCTAssertNil(info[MPMediaItemPropertyAlbumTitle])
        XCTAssertNil(info[MPMediaItemPropertyPlaybackDuration], "no duration until one is known")
        XCTAssertNil(info[MPNowPlayingInfoPropertyAssetURL])
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "A", "an empty override shows the artist")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 0)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 2)
    }

    /// System Now Playing surfaces must never receive a web URL or a server name. WebDAV, SMB and
    /// Files ids embed one (`webdav:https://…`, `smb:host/share/…`, `file://…`), and `AssetURL` is
    /// only ever a local file; a stream URL published there would be the other leak. Every
    /// non-YouTube id is published as a short stable hash, YouTube ids as they are.
    func testTheBuilderNeverPublishesAWebURL() {
        let fileURL = URL(fileURLWithPath: "/tmp/np-web-safe.mp3")
        let youtubeID = "abcdef12345|dQw4w9WgXcQ"
        let cases: [(id: String, hashed: Bool)] = [
            (youtubeID, false),
            ("dQw4w9WgXcQ", false),
            ("5d2f9c3e-8a41-4b6e-9f10-3c7a1e2b4d5f|dQw4w9WgXcQ#hifi-2", false),
            ("5d2f9c3e-8a41-4b6e-9f10-3c7a1e2b4d5f", false),
            ("file:///tmp/np-web-safe.mp3", true),
            ("webdav:https://host/a.mp3|webdav:https://host/a.mp3", true),
            ("smb:nas.local/Music/Artist/song.flac", true),
            ("content://media/external/audio/media/42", true),
            ("ipod-library://item/item.mp3?id=1", true)
        ]
        for (id, hashed) in cases {
            let source: PlayableItem.Source =
                id.hasPrefix("file:") ? .file(fileURL) : .asset { throw CancellationError() }
            let item = PlayableItem(id: id, title: "T", artist: "A", source: source)
            let info = NowPlayingInfoBuilder.info(
                .init(
                    item: item, position: 0, duration: 0, isPlaying: true, rate: 1, subtitleOverride: nil, artwork: nil
                ))
            let published = info[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String
            if hashed {
                let digits = published?.dropFirst(2) ?? ""
                XCTAssertTrue(
                    published?.hasPrefix("h-") == true && digits.count == 16
                        && digits.allSatisfy(\.isHexDigit), "\(id) is published hashed, got \(published ?? "nil")")
                // A literal, so a change to the hash (it would orphan every id the system holds) fails.
                if id == "smb:nas.local/Music/Artist/song.flac" {
                    XCTAssertEqual(published, "h-a2206b6ea1b5f879", "the hash is stable")
                }
            } else {
                XCTAssertEqual(published, id, "a YouTube id is published unchanged")
            }
            for value in info.values {
                let text = (value as? String) ?? (value as? URL)?.absoluteString
                if let text {
                    XCTAssertFalse(text.contains("http://"), "web URL leaked into the info dictionary: \(text)")
                    XCTAssertFalse(text.contains("https://"), "web URL leaked into the info dictionary: \(text)")
                    XCTAssertFalse(text.contains("nas.local"), "server name leaked into the info dictionary: \(text)")
                }
            }
            if let asset = info[MPNowPlayingInfoPropertyAssetURL] {
                XCTAssertEqual((asset as? URL)?.isFileURL, true, "AssetURL must be a local file URL")
            }
        }
    }

    static func png(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
