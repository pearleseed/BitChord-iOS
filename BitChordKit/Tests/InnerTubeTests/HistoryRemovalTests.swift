import BitChordCore
import BitChordTestSupport
import XCTest

@testable import InnerTube

final class HistoryRemovalTests: XCTestCase {
    private let stub = InnerTubeStub()

    private func repository() async throws -> YTMusicRepository {
        stub.stub.register(
            host: "music.youtube.com", path: "/",
            response: .text(try Fixtures.text("signed_in/music_shell_signed_in_personal.html")))
        let client = stub.makeClient()
        await client.setCookie("SID=1; SAPISID=secret")
        func row(_ token: String) -> String {
            #"""
            {"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"vid00000001"},
              "flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Repeat"}]}}}],
              "menu":{"menuRenderer":{"items":[
                {"menuServiceItemRenderer":{"icon":{"iconType":"BLOCK"},
                  "serviceEndpoint":{"feedbackEndpoint":{"feedbackToken":"unrelated"}}}},
                {"menuServiceItemRenderer":{"icon":{"iconType":"DELETE"},
                  "serviceEndpoint":{"feedbackEndpoint":{"feedbackToken":"\#(token)"}}}}
              ]}}}}
            """#
        }
        let rows = ["first", "second", " "].map(row).joined(separator: ",")
        stub.on("browse", #"{"contents":[\#(rows)]}"#)
        return YTMusicRepository(client: client)
    }

    func testRepeatedPlaysUseTheirOwnDeletionAction() async throws {
        let repository = try await repository()
        let entries = try await repository.historyEntries()
        XCTAssertEqual(entries.map(\.song.videoId), Array(repeating: "vid00000001", count: 3))
        XCTAssertEqual(Set(entries.map(\.id)).count, 3)
        XCTAssertEqual(entries.map(\.canRemove), [true, true, false])
        stub.on("feedback", #"{"feedbackResponses":[{"isProcessed":true}]}"#)
        let second = try XCTUnwrap(entries.dropFirst().first)
        try await repository.removeFromHistory(second)
        let request = try XCTUnwrap(stub.requests(to: "feedback").first)
        XCTAssertEqual(InnerTubeStub.body(of: request).a("feedbackTokens")?.map(\.primitiveContent), ["second"])
    }

    func testFailedMutation() async throws {
        let repository = try await repository()
        let entries = try await repository.historyEntries()
        let first = try XCTUnwrap(entries.first)
        for body in [#"{"feedbackResponses":[{"isProcessed":false}]}"#, "{}"] {
            stub.on("feedback", body)
            do {
                try await repository.removeFromHistory(first)
                XCTFail("An unacknowledged deletion must leave the original list intact")
            } catch InnerTubeError.refused {}
        }
    }

    func testProfileChangeInvalidatesPreviouslyLoadedActions() async throws {
        let repository = try await repository()
        let entries = try await repository.historyEntries()
        let first = try XCTUnwrap(entries.first)
        await repository.client.selectChannel(pageId: "brand", dataSyncId: "brand-id")
        do {
            try await repository.removeFromHistory(first)
            XCTFail("The previous listener's token must not be sent")
        } catch is CancellationError {}
        XCTAssertTrue(stub.requests(to: "feedback").isEmpty)
    }
}
