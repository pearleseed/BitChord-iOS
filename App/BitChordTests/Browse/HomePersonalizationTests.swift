import BitChordCore
import Replay
import XCTest

@testable import BitChord

@MainActor
final class HomePersonalizationTests: XCTestCase {
    private func song(_ id: String) -> Song { Song(videoId: id, title: id, artist: "Artist") }
    private func item(_ id: String) -> ShelfItem { HomePersonalization.item(song(id)) }
    private func ranked(_ id: String, _ count: Int) -> ReplayRankedSong {
        ReplayRankedSong(song: song(id), plays: count)
    }

    func testReplayRestrictedToListenerAndExcludesCurrentFavorites() {
        var profile = HomePersonalization()
        profile.rank(
            recent: [item("a")], liked: [item("b"), item("c"), item("d")],
            month: [ranked("a", 2), ranked("unknown", 6), ranked("b", 4), ranked("c", 1)],
            all: [ranked("a", 5), ranked("c", 5), ranked("d", 3), ranked("unknown", 9)])
        XCTAssertEqual(profile.repeats, [item("b"), item("a")])
        XCTAssertEqual(profile.rediscover, [item("d")])
    }

    func testDeduplicationPreservesRecentsAndPrefersServer() {
        let profile = HomePersonalization(repeats: [item("local")])
        let server = HomeShelf(title: "100% on repeat", items: [item("a")])
        let recent = HomeShelf(title: "Recents", items: [item("a")])
        let feed = profile.compose(
            [recent, server, HomeShelf(title: "Other", items: [item("a"), item("b")])],
            imported: [], preferences: .init(), grid: true)
        XCTAssertEqual(feed, [recent, server, HomeShelf(title: "Other", items: [item("b")])])
    }

    func testPreferencesAndLibrary() {
        let profile = HomePersonalization(
            repeats: [item("a")], rediscover: [item("b")],
            related: HomeShelf(title: "Similar to Artist", items: [item("c")]))
        let list = ShelfItem(title: "List", subtitle: "", thumbnailUrl: nil, videoId: nil, browseId: "VLPL1")
        let feed = profile.compose([], imported: [list, list], preferences: .init(showTopPicks: false), grid: false)
        XCTAssertEqual(feed, [HomeShelf(title: "From your library", items: [list])])
        XCTAssertTrue(HomePersonalization.previewable(feed[0]))
        XCTAssertFalse(HomePersonalization.previewable(HomeShelf(title: "Mixed", items: [list, item("a")])))
    }
}
