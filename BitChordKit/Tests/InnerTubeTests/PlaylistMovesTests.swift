import BitChordCore
import BitChordTestSupport
import XCTest

@testable import InnerTube

final class PlaylistMovesTests: XCTestCase {

    private final class StubPlaylistState: @unchecked Sendable {
        private let lock = NSLock()
        private var serverOrder: [(videoId: String, setVideoId: String, title: String)]
        private var editAttempt = 0
        private let failAtAttempt: Int?

        init(
            initial: [(videoId: String, setVideoId: String, title: String)],
            failAtAttempt: Int? = nil
        ) {
            self.serverOrder = initial
            self.failAtAttempt = failAtAttempt
        }

        func handleEdit(moveSetId: String?, beforeSetId: String?) -> String {
            lock.withLock {
                editAttempt += 1
                if editAttempt == failAtAttempt {
                    return #"{"responseContext":{},"status":"STATUS_FAILED"}"#
                }
                if let moveSetId,
                    let fromIndex = serverOrder.firstIndex(where: { $0.setVideoId == moveSetId })
                {
                    let item = serverOrder.remove(at: fromIndex)
                    if let beforeSetId,
                        let toIndex = serverOrder.firstIndex(where: { $0.setVideoId == beforeSetId })
                    {
                        serverOrder.insert(item, at: toIndex)
                    } else {
                        serverOrder.append(item)
                    }
                }
                return #"{"responseContext":{},"status":"STATUS_SUCCEEDED"}"#
            }
        }

        func pageSlice(_ range: Range<Int>) -> [(videoId: String, setVideoId: String, title: String)] {
            lock.withLock {
                let lower = min(range.lowerBound, serverOrder.count)
                let upper = min(range.upperBound, serverOrder.count)
                return Array(serverOrder[lower..<upper])
            }
        }
    }

    // MARK: - Planner

    func testSameOrder() {
        XCTAssertEqual(PlaylistMoves.moveCount(original: ["a1", "b", "a2"], desired: ["a1", "b", "a2"]), 0)
        XCTAssertEqual(PlaylistMoves.plan(original: ["a1", "b", "a2"], desired: ["a1", "b", "a2"]), [])
    }

    func testMoveToEndUsesNilSuccessor() {
        let original = ["a1", "b", "a2"]
        let desired = ["b", "a2", "a1"]
        XCTAssertEqual(PlaylistMoves.moveCount(original: original, desired: desired), 1)
        let moves = PlaylistMoves.plan(original: original, desired: desired)
        XCTAssertEqual(moves, [PlaylistMove(setVideoId: "a1", movedSetVideoIdSuccessor: nil)])
        XCTAssertEqual(applyMoves(moves, to: original), desired)
    }

    func testReversedDuplicatesWithDistinctSetVideoIds() {
        let original = ["a1", "b", "a2"]
        let desired = ["a2", "b", "a1"]
        XCTAssertEqual(PlaylistMoves.moveCount(original: original, desired: desired), 2)
        let moves = PlaylistMoves.plan(original: original, desired: desired)
        XCTAssertEqual(moves.count, 2)
        XCTAssertEqual(applyMoves(moves, to: original), desired)
    }

    func testInvalidInputsProduceNoMoves() {
        XCTAssertEqual(PlaylistMoves.plan(original: ["a", "a"], desired: ["a", "a"]), [])
        XCTAssertEqual(PlaylistMoves.plan(original: ["a", "b"], desired: ["a", "c"]), [])
        XCTAssertEqual(PlaylistMoves.plan(original: ["a"], desired: ["a", "b"]), [])
    }

    func testAllFourElementPermutationsReachDesiredInMinimumMoves() {
        let original = ["s1", "s2", "s3", "s4"]
        for desired in permutations(of: original) {
            let moves = PlaylistMoves.plan(original: original, desired: desired)
            XCTAssertEqual(
                moves.count,
                PlaylistMoves.moveCount(original: original, desired: desired),
                "desired=\(desired)"
            )
            XCTAssertEqual(applyMoves(moves, to: original), desired, "desired=\(desired)")
        }
    }

    // MARK: - Sequential execution & partial-save refetch

    func testFullReorderConfirmedAfterMultiPageRefetchWithDuplicates() async throws {
        let (stub, repository, state) = try await makeSignedInRepository(failAtAttempt: nil)
        let original = ["s1", "s2", "s3", "s4"]
        let desired = ["s3", "s2", "s4", "s1"]

        try await repository.reorderPlaylist(
            playlistId: "PLdup", originalSetVideoIds: original, desiredSetVideoIds: desired)

        XCTAssertEqual(
            stub.requests(to: "browse/edit_playlist").count,
            PlaylistMoves.moveCount(original: original, desired: desired))
        let refetched = try await repository.playlistEntries(browseId: "VLPLdup")
        XCTAssertEqual(refetched.compactMap(\.setVideoId), desired)
        XCTAssertEqual(refetched.filter { $0.videoId == "dupVid" }.count, 2)
        XCTAssertEqual(state.pageSlice(0..<4).map(\.setVideoId), desired)
    }

    func testPartialServerSaveTriggersAuthoritativeMultiPageRefetchWithDuplicates() async throws {
        let (stub, repository, _) = try await makeSignedInRepository(failAtAttempt: 2)
        let original = ["s1", "s2", "s3", "s4"]
        let desired = ["s4", "s3", "s2", "s1"]
        let planned = PlaylistMoves.plan(original: original, desired: desired)
        XCTAssertEqual(planned.count, 3)
        let expectedAfterFirstMove = applyMoves(Array(planned.prefix(1)), to: original)

        do {
            try await repository.reorderPlaylist(
                playlistId: "PLdup", originalSetVideoIds: original, desiredSetVideoIds: desired)
            XCTFail("Expected partial reorder failure")
        } catch let error as PlaylistReorderError {
            XCTAssertEqual(error.completedMoves, 1)
            XCTAssertEqual(error.totalMoves, 3)
            let refreshed = try XCTUnwrap(error.refreshedSongs)
            XCTAssertEqual(refreshed.compactMap(\.setVideoId), expectedAfterFirstMove)
            XCTAssertEqual(refreshed.filter { $0.videoId == "dupVid" }.count, 2)
        }

        XCTAssertEqual(stub.requests(to: "browse/edit_playlist").count, 2)
        let browseRequests = stub.requests(to: "browse")
        XCTAssertEqual(browseRequests.count, 2)
        XCTAssertEqual(InnerTubeStub.bodyField("browseId", of: browseRequests[0]), "VLPLdup")
        XCTAssertEqual(InnerTubeStub.bodyField("continuation", of: browseRequests[1]), "PAGE_2")
    }

    // MARK: - Helpers

    private func makeSignedInRepository(
        failAtAttempt: Int?
    ) async throws -> (InnerTubeStub, YTMusicRepository, StubPlaylistState) {
        let stub = InnerTubeStub()
        stub.stub.register(
            host: "music.youtube.com", path: "/",
            response: .text(try Fixtures.text("signed_in/music_shell_signed_in_personal.html")))
        let client = stub.makeClient()
        await client.setCookie("SID=1; SAPISID=secret")
        let repository = YTMusicRepository(client: client)

        let state = StubPlaylistState(
            initial: [
                ("dupVid", "s1", "First Dup"),
                ("v2", "s2", "Two"),
                ("dupVid", "s3", "Second Dup"),
                ("v3", "s4", "Three")
            ],
            failAtAttempt: failAtAttempt
        )

        stub.stub.register(
            matching: { $0.url?.path() == "/youtubei/v1/browse/edit_playlist" },
            { request in
                let body = InnerTubeStub.body(of: request)
                let action = body.a("actions")?.first
                return .json(
                    state.handleEdit(
                        moveSetId: action?.s("setVideoId"), beforeSetId: action?.s("movedSetVideoIdSuccessor")))
            })

        @Sendable func playlistRow(_ entry: (videoId: String, setVideoId: String, title: String)) -> String {
            #"""
            {"musicResponsiveListItemRenderer":{
              "playlistItemData":{"videoId":"\#(entry.videoId)","playlistSetVideoId":"\#(entry.setVideoId)"},
              "flexColumns":[
                {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"\#(entry.title)"}]}}},
                {"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Artist"}]}}}
              ]
            }}
            """#
        }

        stub.stub.register(
            matching: { request in
                request.url?.path() == "/youtubei/v1/browse"
                    && InnerTubeStub.bodyField("browseId", of: request) == "VLPLdup"
            },
            { _ in
                let pageOneRows = state.pageSlice(0..<2).map(playlistRow).joined(separator: ",")
                return .json(
                    #"""
                    {"header":{"musicEditablePlaylistDetailHeaderRenderer":{
                      "header":{"musicResponsiveHeaderRenderer":{"title":{"runs":[{"text":"Dupes"}]}}}
                    }},
                    "contents":{"twoColumnBrowseResultsRenderer":{"secondaryContents":{"sectionListRenderer":{"contents":[
                      {"musicPlaylistShelfRenderer":{
                        "contents":[\#(pageOneRows)],
                        "continuations":[{"nextContinuationData":{"continuation":"PAGE_2"}}]
                      }}
                    ]}}}}}
                    """#)
            })

        stub.stub.register(
            matching: { request in
                request.url?.path() == "/youtubei/v1/browse"
                    && InnerTubeStub.bodyField("continuation", of: request) == "PAGE_2"
            },
            { _ in
                let pageTwoRows = state.pageSlice(2..<4).map(playlistRow).joined(separator: ",")
                return .json(
                    #"""
                    {"onResponseReceivedActions":[
                      {"appendContinuationItemsAction":{"continuationItems":[\#(pageTwoRows)]}}
                    ]}
                    """#)
            })

        return (stub, repository, state)
    }

    private func applyMoves(_ moves: [PlaylistMove], to original: [String]) -> [String] {
        var order = original
        for move in moves {
            guard let sourceIndex = order.firstIndex(of: move.setVideoId) else { continue }
            let item = order.remove(at: sourceIndex)
            if let successor = move.movedSetVideoIdSuccessor,
                let targetIndex = order.firstIndex(of: successor)
            {
                order.insert(item, at: targetIndex)
            } else {
                order.append(item)
            }
        }
        return order
    }

    private func permutations(of items: [String]) -> [[String]] {
        guard items.count > 1 else { return [items] }
        var result: [[String]] = []
        for (index, item) in items.enumerated() {
            var remaining = items
            remaining.remove(at: index)
            for tail in permutations(of: remaining) {
                result.append([item] + tail)
            }
        }
        return result
    }
}
