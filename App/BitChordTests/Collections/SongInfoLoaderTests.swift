import BitChordCore
import InnerTube
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class SongInfoLoaderTests: XCTestCase {
    private struct StubError: LocalizedError {
        var errorDescription: String? { "Network down" }
    }

    func testLoadsOnMenuDemandAndDistinguishesZeroFromMissing() async throws {
        await enableAccessibilityTree()
        let (model, _, _) = makeCollectionsTestModel(self)
        let song = CollectionsFixtures.song("info01", "Zero Likes")
        var requestedIDs: [String] = []

        let host = await host(
            SongInfoPanel(
                song: song,
                accent: .blue,
                divider: .gray,
                onBack: {},
                fetchInfo: { id in
                    requestedIDs.append(id)
                    return SongInfo(
                        videoId: id,
                        title: song.title,
                        artist: song.artist,
                        album: nil,
                        releaseDate: nil,
                        viewCount: 0,
                        likeCount: nil,
                        commentCount: 42,
                        creditGroups: []
                    )
                }
            ),
            model: model,
            inNavigation: false,
            inScene: true,
            settle: 0.6
        )

        XCTAssertEqual(requestedIDs, ["info01"])
        let labels = host.view.renderedLabels
        XCTAssertTrue(labels.contains { $0.contains(tr(.songInfoViews)) && $0.contains("0") }, "views=0: \(labels)")
        XCTAssertTrue(
            labels.contains { $0.contains(tr(.songInfoLikes)) && $0.contains(tr(.songInfoUnavailable)) },
            "likes=nil: \(labels)")
        XCTAssertTrue(
            labels.contains { $0.contains(tr(.songInfoComments)) && $0.contains("42") }, "comments: \(labels)")
        XCTAssertTrue(
            labels.contains { $0.contains(tr(.songInfoAlbum)) && $0.contains(tr(.songInfoUnavailable)) },
            "album=nil: \(labels)")
        XCTAssertTrue(
            labels.contains { $0.contains(tr(.songInfoReleaseDate)) && $0.contains(tr(.songInfoUnavailable)) },
            "date=nil: \(labels)")
        XCTAssertTrue(labels.contains(tr(.songInfoNoCredits)), "empty credits: \(labels)")
    }

    func testFailedFetchShowsRetryAndRecoversWithoutReplacingQueue() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        let queueSongs = try [harness.song("q1"), harness.song("q2")]
        harness.player.play(queueSongs, startAt: 0)
        await waitUntil("queue is playing") { harness.player.currentSong?.videoId == "q1" }

        let (model, _, _) = makeCollectionsTestModel(self)
        var attempts = 0
        let song = queueSongs[0]

        let host = await host(
            SongInfoPanel(
                song: song,
                accent: .orange,
                divider: .gray,
                onBack: {},
                fetchInfo: { id in
                    attempts += 1
                    if attempts == 1 { throw StubError() }
                    return SongInfo(
                        videoId: id,
                        title: song.title,
                        artist: song.artist,
                        album: "Discovery",
                        releaseDate: "2001-03-12",
                        viewCount: 1_234,
                        likeCount: 56,
                        commentCount: 0,
                        creditGroups: [CreditGroup(role: "Producer", names: ["Daft Punk"])]
                    )
                }
            ),
            model: model,
            player: harness.player,
            inNavigation: false,
            inScene: true,
            settle: 0.6
        )

        XCTAssertEqual(attempts, 1)
        XCTAssertTrue(host.view.renderedLabels.contains("Network down"), "\(host.view.renderedLabels)")
        let retryControl = await host.view.control(identifier: "songInfo.retry", label: tr(.retry))
        let retryButton = try XCTUnwrap(retryControl, "Retry button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(retryButton.accessibilityActivate())

        await waitUntil("retry succeeds") {
            host.view.renderedLabels.contains { $0.contains("Discovery") }
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertTrue(host.view.renderedLabels.contains { $0.contains("Daft Punk") })
        XCTAssertEqual(harness.player.songs.map(\.videoId), ["q1", "q2"])
        XCTAssertEqual(harness.player.currentSong?.videoId, "q1")
    }

    func testLateReplyIsDiscardedWhenInspectedVideoIdChanges() async {
        let loader = SongInfoLoader()
        var firstContinuation: CheckedContinuation<SongInfo, Error>?
        var secondContinuation: CheckedContinuation<SongInfo, Error>?

        let firstTask = Task {
            await loader.load(videoId: "trackA") { _ in
                try await withCheckedThrowingContinuation { continuation in
                    firstContinuation = continuation
                }
            }
        }
        await waitUntil("first fetch started") { firstContinuation != nil }

        let secondTask = Task {
            await loader.load(videoId: "trackB") { _ in
                try await withCheckedThrowingContinuation { continuation in
                    secondContinuation = continuation
                }
            }
        }
        await waitUntil("second fetch started") { secondContinuation != nil }

        let secondInfo = SongInfo(
            videoId: "trackB",
            title: "Track B",
            artist: "Artist B",
            album: "Album B",
            releaseDate: "2024",
            viewCount: 99,
            likeCount: 10,
            commentCount: 2,
            creditGroups: []
        )
        secondContinuation?.resume(returning: secondInfo)
        await secondTask.value
        XCTAssertEqual(loader.activeVideoId, "trackB")
        XCTAssertEqual(loader.state, .success(secondInfo))

        // Late reply (and late error in another scenario) from trackA must be discarded.
        let staleInfo = SongInfo(videoId: "trackA", title: "Stale", artist: "Old", album: "Old Album")
        firstContinuation?.resume(returning: staleInfo)
        await firstTask.value

        XCTAssertEqual(loader.activeVideoId, "trackB")
        XCTAssertEqual(loader.state, .success(secondInfo))
    }

    func testLateFailureIsDiscardedAfterNewerSuccess() async {
        let loader = SongInfoLoader()
        var firstContinuation: CheckedContinuation<SongInfo, Error>?

        let firstTask = Task {
            await loader.load(videoId: "trackA") { _ in
                try await withCheckedThrowingContinuation { continuation in
                    firstContinuation = continuation
                }
            }
        }
        await waitUntil("first fetch started") { firstContinuation != nil }

        let secondInfo = SongInfo(videoId: "trackB", title: "Track B", artist: "Artist B", viewCount: 0)
        await loader.load(videoId: "trackB") { _ in secondInfo }
        XCTAssertEqual(loader.state, .success(secondInfo))

        firstContinuation?.resume(throwing: StubError())
        await firstTask.value
        XCTAssertEqual(loader.activeVideoId, "trackB")
        XCTAssertEqual(loader.state, .success(secondInfo))
    }
}
