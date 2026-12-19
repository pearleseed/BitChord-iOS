import BitChordCore
import XCTest

@testable import BitChord

@MainActor
final class HomeIdentityTests: XCTestCase {
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64 = 42
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return state
        }
    }

    private struct TimeCase {
        let weekday: Int
        let hour: Int
        let expected: HomeDiscoverContext.Slot
    }

    private func date(weekday: Int, hour: Int) throws -> (Calendar, Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        // 2026-12-13 is Sunday (weekday 1).
        let day = 12 + weekday
        let components = DateComponents(year: 2026, month: 12, day: day, hour: hour)
        let value = try XCTUnwrap(calendar.date(from: components))
        return (calendar, value)
    }

    func testDiscoverContextTimeWindows() throws {
        let cases: [TimeCase] = [
            TimeCase(weekday: 2, hour: 8, expected: .morning),
            TimeCase(weekday: 3, hour: 14, expected: .afternoon),
            TimeCase(weekday: 4, hour: 19, expected: .evening),
            TimeCase(weekday: 5, hour: 23, expected: .night),
            TimeCase(weekday: 5, hour: 2, expected: .night),
            TimeCase(weekday: 7, hour: 13, expected: .weekend),
            TimeCase(weekday: 1, hour: 20, expected: .weekend),
            TimeCase(weekday: 7, hour: 22, expected: .night)
        ]
        for sample in cases {
            let (calendar, value) = try date(weekday: sample.weekday, hour: sample.hour)
            XCTAssertEqual(HomeDiscoverContext.current(date: value, calendar: calendar).slot, sample.expected)
        }
    }

    func testSurpriseQueuePrefersFreshAndDeduplicates() {
        func songItem(_ id: String) -> ShelfItem {
            ShelfItem(title: id, subtitle: "Artist", thumbnailUrl: nil, videoId: id, browseId: nil)
        }
        let shelves = [
            HomeShelf(title: "Recents", items: [songItem("r1")]),
            HomeShelf(title: "Picks", items: [songItem("r1"), songItem("n1"), songItem("n2"), songItem("n1")])
        ]
        var rng = SeededGenerator()
        let queue = HomeDiscoverContext.surpriseQueue(from: shelves, recentIDs: ["r1"], limit: 5, using: &rng)
        XCTAssertEqual(queue.count, 3)
        XCTAssertEqual(Set(queue.prefix(2).map(\.videoId)), ["n1", "n2"])
        XCTAssertEqual(queue.last?.videoId, "r1")
    }

    func testContentTypeFilteringAndCustomSectionOrder() {
        let song = ShelfItem(title: "S1", subtitle: "Song", thumbnailUrl: nil, videoId: "v1", browseId: nil)
        let artist = ShelfItem(title: "A1", subtitle: "Artist", thumbnailUrl: nil, videoId: nil, browseId: "UC1")
        let album = ShelfItem(title: "AL1", subtitle: "Album", thumbnailUrl: nil, videoId: nil, browseId: "MPREb1")
        let playlist = ShelfItem(title: "P1", subtitle: "Playlist", thumbnailUrl: nil, videoId: nil, browseId: "VL1")
        let shelves = [
            HomeShelf(title: "Songs", items: [song]),
            HomeShelf(title: "Artists", items: [artist]),
            HomeShelf(title: "New releases", items: [album]),
            HomeShelf(title: "Featured playlists", items: [playlist])
        ]
        let hidden = HomeVisibility.filterShelves(
            shelves,
            preferences: HomeVisibilityPreferences(hiddenContentTypes: [.artists, .albums]))
        XCTAssertEqual(hidden.map(\.title), ["Songs", "Featured playlists"])

        let ordered = HomePersonalization().compose(
            shelves,
            imported: [],
            preferences: HomeVisibilityPreferences(
                sectionOrder: [.artists, .playlists, .albums, .quickPicks, .mixes, .recents, .discover, .library]),
            grid: false)
        XCTAssertEqual(ordered.map(\.title), ["Artists", "Featured playlists", "New releases", "Songs"])
    }
}
