import BitChordCore
import XCTest

@testable import InnerTube

final class PrivateUploadIndexTests: XCTestCase {
    func testAccountIsolation() {
        var sut = PrivateUploadIndex(account: "A")
        sut.mark("private1")
        sut.mark("  ")
        XCTAssertTrue(sut.contains(videoID: "private1", account: "A"))
        XCTAssertFalse(sut.contains(videoID: "private1", account: "B"))
        XCTAssertFalse(sut.contains(videoID: "  ", account: "A"))
        sut = PrivateUploadIndex(account: "B")
        XCTAssertFalse(sut.contains(videoID: "private1", account: "A"))
    }

    func testSameTitleCatalogueCopyAndQueueRoundTrip() throws {
        var index = PrivateUploadIndex(account: "A")
        let menu =
            #""menu":{"menuRenderer":{"items":[{"menuNavigationItemRenderer":{"navigationEndpoint":{"confirmDialogEndpoint":{"content":{"confirmDialogRenderer":{"confirmButton":{"buttonRenderer":{"command":{"musicDeletePrivatelyOwnedEntityCommand":{"entityId":"e1"}}}}}}}}}}]}}"#
        let type =
            #""overlay":{"musicItemThumbnailOverlayRenderer":{"content":{"musicPlayButtonRenderer":{"playNavigationEndpoint":{"watchEndpoint":{"watchEndpointMusicSupportedConfigs":{"watchEndpointMusicConfig":{"musicVideoType":"MUSIC_VIDEO_TYPE_PRIVATELY_OWNED_TRACK"}}}}}}}}"#
        func row(_ id: String, _ extra: String = "") -> String {
            """
            {"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"\(id)"},
             "flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Same title"}]}}}]
             \(extra.isEmpty ? "" : "," + extra)}}
            """
        }
        let rows = [row("private1", menu), row("public1"), row("private2", type), row("  ", menu)]
        let json = try InnerTubeJSON.parse("[" + rows.joined(separator: ",") + "]")
        let firstContext = index.recordAndContext(in: json)
        let songs = InnerTubeParser.collectSongsDeep(json, uploads: firstContext)
        XCTAssertEqual(songs.map(\.videoId), ["private1", "public1", "private2"])
        XCTAssertEqual(songs.map(\.privateUploadOwner), [index.owner, nil, index.owner])
        XCTAssertNotNil(index.owner)
        XCTAssertTrue(index.contains(videoID: "private1", account: "A"))
        let repeated = try InnerTubeJSON.parse(row("private1"))
        let repeatedContext = index.recordAndContext(in: repeated)
        XCTAssertEqual(
            InnerTubeParser.collectSongsDeep(repeated, uploads: repeatedContext).first?.privateUploadOwner,
            index.owner
        )
        XCTAssertEqual(try JSONDecoder().decode([Song].self, from: JSONEncoder().encode(songs)), songs)
    }
}
