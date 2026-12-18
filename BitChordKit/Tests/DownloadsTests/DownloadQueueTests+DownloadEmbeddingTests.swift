import BitChordCore
import BitChordTestSupport
import Foundation
import Observation
import XCTest

@testable import Downloads

/// What goes into the file besides the audio.
@MainActor
final class DownloadEmbeddingTests: XCTestCase {
    /// YouTube's AAC is fragmented MP4 whose header declares the whole duration; saved as-is,
    /// AVFoundation reads it at twice its length. The saved file reads true, and carries its tags,
    /// cover and both lyrics fields.
    func testAYouTubeShapedDownloadReadsAtItsTrueLengthWithItsTags() async throws {
        let dir = try makeTemporaryDirectory()
        let body = try await TestAudio.youtubeShaped(seconds: 4, in: dir)
        let unpatched = dir.appending(path: "unpatched.m4a")
        try body.write(to: unpatched)
        let before = await EmbeddedTags.read(from: unpatched).durationSeconds ?? 0

        let harness = DownloadHarness(
            root: dir.appending(path: "store"), chunkBytes: 64 * 1024,
            lyrics: { _ in DownloadLyrics(plain: "[00:01.00]hello", enhanced: "[00:01.00]<00:01.00>hello") })
        harness.serveYouTube(body)
        harness.serveArtwork(TestImages.image(width: 1_600, height: 1_600, type: .png))
        harness.manager.enqueue(
            song(
                "yt", title: "Shaped", artist: "Uploader", album: "Record",
                thumbnail: "https://lh3.googleusercontent.com/cover=w120-h120"))
        await harness.manager.waitUntilIdle()

        let file = try XCTUnwrap(harness.library.savedFileURL(for: "yt"))
        let tags = await EmbeddedTags.read(from: file)
        XCTAssertTrue(tags.isPlayable)
        let duration = try XCTUnwrap(tags.durationSeconds)
        XCTAssertEqual(duration, 4, accuracy: 0.25, "declared \(before)s before the patch")
        XCTAssertEqual(tags.title, "Shaped")
        XCTAssertEqual(tags.artist, "Uploader")
        XCTAssertEqual(tags.album, "Record")
        XCTAssertEqual(tags.lyrics, "[00:01.00]hello")
        XCTAssertEqual(tags.wordLyrics, "[00:01.00]<00:01.00>hello")
        XCTAssertEqual(tags.artworkMime, "image/jpeg")
        let cover = try XCTUnwrap(tags.artwork)
        XCTAssertEqual(TestImages.size(of: cover), CGSize(width: 1_000, height: 1_000), "scaled to the cover ceiling")
        // The cover the Downloads page draws is a sidecar, so it doesn't re-read every file.
        XCTAssertTrue(try XCTUnwrap(harness.library.songs().first?.thumbnailUrl).hasPrefix("file://"))
        // The cover request asked for the 1200 px rendition.
        XCTAssertTrue(harness.stub.requests.contains { $0.url?.absoluteString.contains("w1200-h1200") == true })
    }

    /// The lyric services are only asked when the user allows lyric lookups at all.
    func testLyricsAreNotLookedUpWhenSyncedLyricsAreOff() async throws {
        let asked = LockedCounter()
        let harness = DownloadHarness(
            root: try makeTemporaryDirectory(),
            lyrics: { _ in
                _ = asked.next()
                return DownloadLyrics(plain: "[00:01.00]words")
            })
        harness.settings.syncedLyrics = false
        harness.serveYouTube(pattern(1_000))
        harness.manager.enqueue(song("quiet"))
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(asked.value, 0)
        XCTAssertNotNil(harness.library.savedFileURL(for: "quiet"))
    }

    /// A lyrics server that never answers costs the lyrics, not the download.
    func testALyricsLookupThatHangsCostsTheLyricsNotTheDownload() async throws {
        let dir = try makeTemporaryDirectory()
        let body = try await TestAudio.youtubeShaped(seconds: 2, in: dir)
        let harness = DownloadHarness(
            root: dir.appending(path: "store"), lyricsTimeout: 0.3,
            lyrics: { _ in
                try await AsyncSignal().wait(timeout: .seconds(30))
                return DownloadLyrics(plain: "[00:01.00]too late")
            })
        harness.serveYouTube(body)
        let started = Date()
        harness.manager.enqueue(song("slow", title: "Slow"))
        await harness.manager.waitUntilIdle()
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
        let tags = await EmbeddedTags.read(from: try XCTUnwrap(harness.library.savedFileURL(for: "slow")))
        XCTAssertEqual(tags.title, "Slow")
        XCTAssertNil(tags.lyrics)
    }

    /// Timestamps with no words (an instrumental) and oversized answers aren't lyrics to keep.
    func testLyricsWithoutWordsOrPastTheCeilingAreNotEmbedded() {
        XCTAssertNil(LyricsEmbedding.sanitized(DownloadLyrics(plain: "[00:01.00]\n[00:02.00]  ")))
        XCTAssertNil(
            LyricsEmbedding.sanitized(DownloadLyrics(plain: "[00:01.00]" + String(repeating: "a", count: 64_001))))
        let kept = LyricsEmbedding.sanitized(DownloadLyrics(plain: "[ar:x]\n[00:01.00]la", enhanced: "   "))
        XCTAssertEqual(kept, DownloadLyrics(plain: "[ar:x]\n[00:01.00]la", enhanced: nil))
    }

    /// A file already sitting under the name this download would write is adopted, not fetched again.
    func testAFileAlreadySavedUnderTheNameIsAdoptedNotFetchedAgain() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_000))
        try harness.library.store.prepare()
        let existing = harness.library.store.tracksDirectory.appending(path: "Artist - Adopted.m4a")
        try Data("already here".utf8).write(to: existing)

        harness.manager.enqueue(song("adopt", title: "Adopted"))
        await harness.manager.waitUntilIdle()
        XCTAssertTrue(ranges(harness.stub).isEmpty)
        XCTAssertEqual(harness.library.savedFileURL(for: "adopt")?.lastPathComponent, existing.lastPathComponent)
        XCTAssertEqual(harness.manager.session.item("adopt")?.progress, .done)
    }

    /// Two tracks with one artist and title (two albums' "Intro") each keep a file of their own:
    /// the second neither adopts the first one's audio nor overwrites it.
    func testASecondTrackWithTheSameNameGetsItsOwnFile() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_000))
        harness.manager.enqueue(song("first", title: "Intro"))
        await harness.manager.waitUntilIdle()
        harness.manager.enqueue(song("second", title: "Intro"))
        await harness.manager.waitUntilIdle()

        let first = try XCTUnwrap(harness.library.savedFileURL(for: "first"))
        let second = try XCTUnwrap(harness.library.savedFileURL(for: "second"))
        XCTAssertEqual(first.lastPathComponent, "Artist - Intro.m4a")
        XCTAssertEqual(second.lastPathComponent, "Artist - Intro [second].m4a")
        harness.library.delete("second")
        XCTAssertNotNil(harness.library.savedFileURL(for: "first"), "deleting one leaves the other's file")
    }

    /// The same, with both downloading at once: neither has finished to claim the name.
    func testTwoSameNameTracksDownloadingTogetherGetTheirOwnFiles() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_000))
        harness.manager.enqueue(song("first", title: "Intro"))
        harness.manager.enqueue(song("second", title: "Intro"))
        await harness.manager.waitUntilIdle()

        let first = try XCTUnwrap(harness.library.savedFileURL(for: "first"))
        let second = try XCTUnwrap(harness.library.savedFileURL(for: "second"))
        XCTAssertNotEqual(first, second)
    }

    /// At Lossless, a `.flac` already saved answers the whole question before any lookup; an
    /// `.m4a` can't, since it may be the AAC a High download wrote.
    func testALosslessRequestAdoptsAnExistingFlacWithoutAskingTheResolver() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.settings.downloadQuality = .lossless
        try harness.library.store.prepare()
        try Data("fLaC".utf8).write(to: harness.library.store.tracksDirectory.appending(path: "Artist - Lossless.flac"))
        harness.manager.enqueue(song("ll", title: "Lossless"))
        await harness.manager.waitUntilIdle()
        XCTAssertTrue(harness.resolver.requests.isEmpty)
        XCTAssertEqual(harness.library.savedFileURL(for: "ll")?.pathExtension, "flac")
    }

    /// WebM can't be played by AVPlayer, so a resolver that hands one over fails the row in words
    /// instead of saving a file nothing on the device opens.
    func testAWebmStreamIsRefusedRatherThanSaved() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.resolver.answer { song, _ in
            ResolvedStream(
                url: URL(
                    string:
                        """
                        https://rr1---sn-test.googlevideo.com/\
                        videoplayback?id=\(song.videoId)&itag=251&clen=10&c=WEB_REMIX
                        """
                )!,
                origin: .youtube, mimeType: "audio/webm; codecs=\"opus\"",
                format: StreamFormat(codec: "opus", kbps: 160))
        }
        harness.manager.enqueue(song("webm"))
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(
            harness.manager.active["webm"], .failed(reason: "Can't save WebM audio on this device — try again"))
        XCTAssertTrue(ranges(harness.stub).isEmpty)
    }
}

final class LockedList<Element: Sendable>: @unchecked Sendable {
    let lock = NSLock()
    var items: [Element] = []

    func append(_ item: Element) { lock.withLock { items.append(item) } }
    var values: [Element] { lock.withLock { items } }
}

final class LockedCounter: @unchecked Sendable {
    let lock = NSLock()
    var count = 0

    /// Increments and returns the new count.
    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
    var value: Int { lock.withLock { count } }
}

/// What a download does when the network isn't really there.
final class DownloadNetworkFailureTests: XCTestCase {
    /// A captive portal answers a source's plain-HTTP URL with its sign-in page: a 200 whose body
    /// passed every check (status, stated length, not empty). Saved, it became a finished track
    /// that can't play, and nothing would ever fetch it again.
    @MainActor
    func testACaptivePortalPageIsNeverSavedAsTheSong() async throws {
        // Labelled as a page, and (as some portals send it) labelled as a binary, opening with a comment.
        let answers: [(type: String, body: String)] = [
            ("text/html", "<!DOCTYPE html><html><body>Sign in to the Wi-Fi</body></html>"),
            ("application/octet-stream", "<!-- portal -->\n<html><body>Sign in to the Wi-Fi</body></html>")
        ]
        for (index, answer) in answers.enumerated() {
            let id = "portal\(index)"
            let dir = try makeTemporaryDirectory()
            let harness = DownloadHarness(
                root: dir.appending(path: "store"),
                resolver: FakeResolver { _, _ in
                    ResolvedStream(
                        url: URL(string: "http://cdn.example/track.mp3")!, origin: .module,
                        mimeType: "audio/mpeg", format: StreamFormat(codec: "mp3"))
                })
            harness.stub.register(host: "cdn.example") { _ in .text(answer.body, headers: ["Content-Type": answer.type])
            }
            harness.manager.enqueue(song(id, title: "Behind a portal"))
            await harness.manager.waitUntilIdle()
            XCTAssertNil(harness.library.savedFileURL(for: id), "\(answer.type): a web page is not the song")
            XCTAssertEqual(
                harness.manager.active[id],
                .failed(reason: "The network sent a web page, not the song. Sign in to the Wi-Fi, then try again"),
                answer.type)
        }

        // The other direction: real audio, sent with no Content-Type at all, still downloads.
        let dir = try makeTemporaryDirectory()
        let harness = DownloadHarness(
            root: dir.appending(path: "store"),
            resolver: FakeResolver { _, _ in
                ResolvedStream(
                    url: URL(string: "http://cdn.example/track.mp3")!, origin: .module,
                    mimeType: "audio/mpeg", format: StreamFormat(codec: "mp3"))
            })
        let audio =
            Data("ID3".utf8) + Data([0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]) + Data(repeating: 0x55, count: 4_000)
        harness.stub.register(host: "cdn.example") { _ in .data(audio) }
        harness.manager.enqueue(song("audio1", title: "Real audio"))
        await harness.manager.waitUntilIdle()
        XCTAssertNotNil(harness.library.savedFileURL(for: "audio1"), "a body that opens like audio is saved")
    }

    /// A background session retries a stalled or cut-off transfer on its own until its resource
    /// timeout, seven days by default: a download behind a stalled connection sat on "running"
    /// for a week with no error. The bound is what lets the downloader's own retries, and then a
    /// visible failure, happen. (A real background transfer can't run in a unit test; the
    /// session's configuration is the contract.)
    func testABackgroundTransferGivesUpWithinAnHour() {
        let configuration = URLSessionDownloadTransport.backgroundConfiguration(
            identifier: "tests.\(UUID().uuidString)")
        XCTAssertEqual(configuration.timeoutIntervalForResource, 60 * 60)
    }
}
