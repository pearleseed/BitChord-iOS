import BitChordCore
import BitChordTestSupport
import XCTest

@testable import InnerTube

// MARK: Session isolation and client updates

extension YouTubeAccountManagerTests {
    func testARejectedChannelWithTheSameCookieLeavesTheActiveVisitorContextIntact() async throws {
        var active = captured()
        active.visitorData = "active-visitor"
        let initial = await manager.handleWebSession(active, mode: .signIn)
        XCTAssertTrue(initial)
        stub.on("account/account_menu", "{}", status: 403)

        var rejected = captured(pageId: "224466", dataSyncId: "224466")
        rejected.visitorData = "rejected-visitor"
        let accepted = await manager.handleWebSession(rejected, mode: .switchChannel)

        XCTAssertFalse(accepted)
        XCTAssertEqual(store.activeSession?.activeProfileId, "113355")
        XCTAssertEqual(store.activeSession?.profiles.map(\.profileId), ["113355"])
        let identity = await client.requestIdentity()
        XCTAssertEqual(identity.cookie, Self.cookieA)
        XCTAssertEqual(identity.pageId, "113355")
        XCTAssertEqual(identity.visitorData, "active-visitor")
        XCTAssertEqual(changes.count, 1)
    }

    func testPersonalSignInCanValidateAfterAClientVersionUpdateAndRestore() async throws {
        let menu = #"{"activeAccountHeaderRenderer":{"accountName":{"runs":[{"text":"Personal"}]}}}"#
        stub.stub.register(
            host: "music.youtube.com", path: "/",
            response: .text(
                #"{"LOGGED_IN":true,"DATASYNC_ID":"DIFFERENT","SESSION_INDEX":0,"#
                    + #""INNERTUBE_CLIENT_VERSION":"1.20261209.01.00"}"#
            ))
        stub.stub.register(host: "music.youtube.com", path: "/youtubei/v1/account/account_menu") { request in
            request.value(forHTTPHeaderField: "X-YouTube-Client-Version") == "1.20261209.01.00"
                ? .json(menu) : .json("{}", status: 400)
        }

        let accepted = await manager.handleWebSession(
            captured(pageId: nil, dataSyncId: "PERSONAL", authUser: "2"), mode: .signIn)
        XCTAssertTrue(accepted)
        XCTAssertEqual(store.activeSession?.activeProfile?.dataSyncId, "PERSONAL")
        XCTAssertEqual(stub.requests(to: "account/account_menu").count, 2)
        for request in stub.requests(to: "account/account_menu") {
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Goog-PageId"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-AuthUser"), "2")
        }
        let current = await client.requestIdentity()
        XCTAssertEqual(current.liveClientVersion, "1.20261209.01.00")

        let reopenedClient = stub.makeClient()
        let reopened = YouTubeAccountManager(
            client: reopenedClient, repository: YTMusicRepository(client: reopenedClient), store: store)
        await reopened.restore()
        let restored = await reopenedClient.requestIdentity()
        XCTAssertEqual(restored.onBehalfOfUser, "PERSONAL")
        XCTAssertEqual(restored.authUser, "2")
    }
}
