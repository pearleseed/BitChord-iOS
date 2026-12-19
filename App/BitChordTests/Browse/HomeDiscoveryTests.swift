import BitChordCore
import XCTest

@testable import BitChord

@MainActor
final class HomeDiscoveryTests: XCTestCase {
    private func songs(_ count: Int) -> HomeShelf {
        HomeShelf(
            title: "Songs",
            items: (0..<count).map {
                ShelfItem(title: "Song \($0)", subtitle: "", thumbnailUrl: nil, videoId: String($0), browseId: nil)
            })
    }

    func testPagesAndRemainingSongsPreserveUniqueOrder() {
        for (count, expected) in [(8, 0), (9, 9), (15, 9), (22, 18), (33, 27)] {
            var shelf = songs(count)
            let original = shelf.items
            shelf.items.append(original[0])
            let grid = HomeDiscovery.picks(shelf)
            XCTAssertEqual(grid.count, expected)
            if !grid.isEmpty {
                XCTAssertEqual(grid + HomeDiscovery.remaining(shelf, excluding: grid).items, original)
            }
        }
    }

    func testOrderingKeepsRecentsAndMixedShelvesIntact() {
        var history = songs(12)
        history.title = "Recents"
        var mixed = songs(12)
        mixed.items[0].videoId = nil
        mixed.items[0].browseId = "UCtest"
        let feed = [history, mixed, songs(14)]
        XCTAssertEqual(HomeDiscovery.ordered(feed, enableGrid: true), [feed[2], history, mixed])
        XCTAssertEqual(HomeDiscovery.ordered(feed, enableGrid: false), feed)
    }
}
