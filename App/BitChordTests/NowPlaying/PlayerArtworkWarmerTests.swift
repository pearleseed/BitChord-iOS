import BitChordCore
import PlaybackQueue
import Theming
import UIKit
import XCTest

@testable import BitChord

/// A skip finds the next and previous tracks' cover, mesh, tint and blur already read, from one
/// download each.
@MainActor
final class PlayerArtworkWarmerTests: XCTestCase {
    private func song(_ id: String) -> Song {
        Song(
            videoId: id, title: id, artist: "a",
            thumbnailUrl: "https://covers.test/\(UUID().uuidString)/\(id)-w120-h120.png")
    }

    func testCancelledLoadCannotPublishLateArtwork() async throws {
        let url = try XCTUnwrap(PlayerArtworkLoader.url(for: song("repeat")))
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let loader = PlayerArtworkLoader { _ in
            signal.yield()
            try? await Task.sleep(for: .seconds(10))
            return UIImage()
        }
        let task = Task { await loader.load(url) }
        var iterator = entered.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        await task.value
        XCTAssertNil(loader.image)
        XCTAssertEqual(loader.attempt, 0)
    }

    func testOnlyTheNeighboursOfTheCurrentTrackAreWarmed() {
        let songs = ["a", "b", "c", "d", "e"].map(song)
        let state = PlaybackQueueState(songs: songs, currentIndex: 2)
        XCTAssertEqual(PlayerArtworkWarmer.neighbours(in: state).map(\.videoId), ["b", "d"])
        XCTAssertEqual(
            PlayerArtworkWarmer.neighbours(in: PlaybackQueueState(songs: songs, currentIndex: 0)).map(\.videoId), ["b"])
        XCTAssertTrue(PlayerArtworkWarmer.neighbours(in: PlaybackQueueState()).isEmpty)
        // Repeat all wraps: the first track's previous is the last, and the last's next the first.
        let wrapped = PlaybackQueueState(songs: songs, currentIndex: 0, repeatMode: .all)
        XCTAssertEqual(PlayerArtworkWarmer.neighbours(in: wrapped).map(\.videoId), ["e", "b"])
    }

    func testAWarmedNeighbourIsInEveryCacheAtTheSizeThePlayerAsksForAfterOneDownload() async throws {
        let images = ArtworkImageCache(directory: makeTemporaryDirectory(self), session: CoverServer.session())
        let palettes = ArtworkPaletteCache(loader: ArtworkCacheLoader(cache: images))
        let warmer = PlayerArtworkWarmer(images: images, palettes: palettes)
        let next = song("next")
        let later = song("later")
        let url = try XCTUnwrap(PlayerArtworkLoader.url(for: next))

        await warmer.warm([next])

        // What the player reads on the swap: the cover unsized, the mesh, tint and blur by URL.
        XCTAssertNotNil(images.memoryImage(for: url))
        XCTAssertNotNil(palettes.cachedMesh(for: url))
        XCTAssertNotNil(palettes.cachedSeed(for: url))
        XCTAssertNotNil(palettes.cachedBlurredArtwork(for: url))
        XCTAssertEqual(CoverServer.requests(for: url), 1)
        // The colour reads join that download; a read at another size would be a second one.
        for pixels in [ArtworkSize.row, ArtworkSize.card] {
            let other = try XCTUnwrap(Artwork.resized(next.thumbnailUrl, to: pixels).flatMap(URL.init(string:)))
            XCTAssertEqual(CoverServer.requests(for: other), 0)
        }
        XCTAssertEqual(CoverServer.requests(for: try XCTUnwrap(PlayerArtworkLoader.url(for: later))), 0)
    }

    func testTargetsPutCurrentTrackFirstBeforeUniqueNeighbours() {
        let songs = ["a", "b", "c", "d"].map(song)
        let state = PlaybackQueueState(songs: songs, currentIndex: 1)
        XCTAssertEqual(PlayerArtworkWarmer.targets(in: state).map(\.videoId), ["b", "a", "c"])

        // When repeat wraps on a 2-song queue, current + previous/next still deduplicate cleanly.
        let twoSongs = ["x", "y"].map(song)
        let wrappedTwo = PlaybackQueueState(songs: twoSongs, currentIndex: 0, repeatMode: .all)
        XCTAssertEqual(PlayerArtworkWarmer.targets(in: wrappedTwo).map(\.videoId), ["x", "y"])

        XCTAssertTrue(PlayerArtworkWarmer.targets(in: PlaybackQueueState()).isEmpty)
    }

    func testPlayerArtworkLoaderHydratesSynchronouslyFromMemoryCache() throws {
        let url = try XCTUnwrap(URL(string: "https://covers.test/\(UUID().uuidString)/hydrate.png"))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        ArtworkImageCache.shared.seedMemory(image, for: url)
        defer { ArtworkImageCache.shared.removeMemory(for: url) }

        let loader = PlayerArtworkLoader(initialURL: url)
        XCTAssertTrue(loader.loaded)
        XCTAssertTrue(loader.image === image)
        XCTAssertEqual(loader.url, url)
    }

    func testStandInUsesRetainedThumbnailAfterMemoryPurgeWithoutStaleArtOrDiskDecode() throws {
        defer { PlayerArtworkLoader.clearStandIn() }
        let first = song("standinA")
        let second = song("standinB")
        let firstURL = try XCTUnwrap(
            Artwork.resized(first.thumbnailUrl, to: ArtworkSize.row).flatMap(URL.init(string:)))
        let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }

        // Cold miss returns nil without synchronously reading or decoding from disk.
        ArtworkImageCache.shared.memory.removeAllObjects()
        XCTAssertNil(PlayerArtworkLoader.standIn(for: first))

        // Retained thumbnail survives memory cache purges (background pressure).
        PlayerArtworkLoader.retainStandIn(thumbnail, for: first, url: firstURL)
        ArtworkImageCache.shared.memory.removeAllObjects()
        XCTAssertTrue(PlayerArtworkLoader.standIn(for: first) === thumbnail)

        // Skipping to another song never returns the previous track's retained artwork.
        XCTAssertNil(PlayerArtworkLoader.standIn(for: second))
    }
}
