import BitChordCore
import PlaybackQueue
import XCTest

@testable import BitChord

@MainActor
final class ReplayNavigationTests: XCTestCase {
    func testReplayLinksAndRoutesAreBlockedWhenReplayFeatureIsDisabled() throws {
        try XCTSkipIf(ReplayFeature.isEnabled, "Only applies when ReplayFeature is disabled")
        let replayURL = try XCTUnwrap(URL(string: "bitchord://replay"))
        XCTAssertNil(DeepLink.parse(replayURL))

        let router = AppRouter()
        router.open(.replay)
        router.open(.replay, in: .library)
        router.openPlaybackSource(QueueSource(title: "Replay", type: .replay))
        XCTAssertTrue(router.path(for: .home).isEmpty)
        XCTAssertTrue(router.path(for: .library).isEmpty)
    }
}
