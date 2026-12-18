import Foundation
import Testing

@testable import InnerTube

@Suite("PrivateUploadContext & Read-Only Scan")
struct PrivateUploadContextTests {
    @Test
    func contextResolvesOwnerAndEmptySentinel() {
        #expect(PrivateUploadContext.empty.owner == nil)
        #expect(PrivateUploadContext.empty.videoIDs.isEmpty)
        #expect(PrivateUploadContext.empty.owner(for: "v1", isUploadRow: false) == nil)
        #expect(PrivateUploadContext.empty.owner(for: "v1", isUploadRow: true) == "")

        let context = PrivateUploadContext(owner: "hashed-owner", videoIDs: ["priv-1"])
        #expect(context.owner(for: "priv-1", isUploadRow: false) == "hashed-owner")
        #expect(context.owner(for: "pub-1", isUploadRow: true) == "")
        #expect(context.owner(for: "pub-1", isUploadRow: false) == nil)
    }

    @Test
    func recordAndContextScansReadOnlyAndIsolatesAccounts() throws {
        let menuCommand =
            #""menu":{"menuRenderer":{"items":[{"menuNavigationItemRenderer":{"navigationEndpoint":{"confirmDialogEndpoint":{"content":{"confirmDialogRenderer":{"confirmButton":{"buttonRenderer":{"command":{"musicDeletePrivatelyOwnedEntityCommand":{"entityId":"e1"}}}}}}}}}}]}}"#
        let payloadString = """
            [
              {"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"priv-a"},
               "flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Private Track"}]}}}],
               \(menuCommand)}},
              {"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"   "},
               "flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Blank ID"}]}}}],
               \(menuCommand)}},
              {"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"pub-a"},
               "flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Public Track"}]}}}]}}
            ]
            """
        let json = try InnerTubeJSON.parse(payloadString)
        let snapshot = json

        var accountA = PrivateUploadIndex(account: "account-a")
        let contextA = accountA.recordAndContext(in: json)
        #expect(json == snapshot)
        #expect(contextA.videoIDs == Set(["priv-a"]))
        #expect(contextA.owner == accountA.owner)
        #expect(accountA.contains(videoID: "priv-a", account: "account-a"))
        #expect(!accountA.contains(videoID: "priv-a", account: "account-b"))

        var accountB = PrivateUploadIndex(account: "account-b")
        let contextB = accountB.recordAndContext(in: json)
        #expect(contextB.owner != contextA.owner)

        var anonymous = PrivateUploadIndex(account: nil)
        #expect(anonymous.recordAndContext(in: json) == .empty)
    }
}
