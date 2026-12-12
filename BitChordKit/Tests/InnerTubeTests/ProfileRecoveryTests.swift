import BitChordCore
import BitChordTestSupport
import XCTest

@testable import InnerTube

/// Restart cases from AccountTransitionJournalTest.kt and AccountTransitionRulesTest.kt.
/// Each snapshot is all a new process would have if the switch stopped at that write.
@MainActor
final class ProfileRecoveryTests: XCTestCase {
    private let stub = InnerTubeStub()
    private let personal = YouTubeProfile(profileId: "personal", name: "Ada", dataSyncId: "personal", authUser: "0")

    override func setUp() async throws {
        stub.stub.register(
            host: "music.youtube.com", path: "/",
            response: .text(try Fixtures.text("signed_in/music_shell_signed_in_personal.html")))
    }

    func testUncommittedSwitchKeepsTheSourceUntilTheActiveAccountChanges() async throws {
        try await checkSwitch(to: "b")
    }

    func testSwitchWithinOneAccountRestoresTheSessionProfileDespiteAStaleProfileKey() async throws {
        try await checkSwitch(to: "a")
    }

    func testMissingTargetRestoresTheRemainingLoginAndRepairsBothKeys() async {
        let credentials = InMemoryCredentialStore()
        let store = YouTubeAuthStore(credentials: credentials)
        store.replaceSessions([
            GoogleAccountSession(
                accountId: "a", cookie: "SAPISID=a", profiles: [personal], activeProfileId: "personal")
        ])
        store.select(accountId: "b", profileId: "brand")

        let reopened = YouTubeAuthStore(credentials: credentials)
        let client = stub.makeClient()
        let manager = makeManager(reopened, client)
        await manager.restore()
        let identity = await client.requestIdentity()
        XCTAssertEqual(manager.listenerKey, "a:personal")
        XCTAssertEqual(reopened.activeAccountId, "a")
        XCTAssertEqual(reopened.activeProfileId, "personal")
        XCTAssertEqual(identity.cookie, "SAPISID=a")
        XCTAssertEqual(identity.onBehalfOfUser, "personal")
        XCTAssertNil(identity.pageId)
    }

    private func checkSwitch(to target: String) async throws {
        let credentials = RecordingCredentials()
        let store = YouTubeAuthStore(credentials: credentials)
        let brand = YouTubeProfile(
            profileId: "brand", name: "Radio", pageId: "brand", dataSyncId: "radio", authUser: "1",
            isBrandAccount: true)
        store.replaceSessions(
            ["a", "b"].map { id in
                GoogleAccountSession(
                    accountId: id, cookie: "SAPISID=\(id)", profiles: id == target ? [personal, brand] : [personal],
                    activeProfileId: "personal")
            })
        store.select(accountId: "a", profileId: "personal")
        let client = stub.makeClient()
        let manager = makeManager(store, client)
        await manager.restore()
        let start = credentials.snapshots.count
        let initial = try XCTUnwrap(credentials.snapshots.last)
        var beforeFeedRefresh: [String: Data]?
        manager.onIdentityChange = { _ in beforeFeedRefresh = credentials.snapshots.last }
        await manager.selectProfile(accountId: target, profileId: "brand")
        let activated = await client.requestIdentity()
        XCTAssertEqual(activated.cookie, "SAPISID=\(target)")
        XCTAssertEqual(activated.pageId, "brand")

        // For a channel switch, the session write commits the selection. For another Google
        // login, its session may be updated while the old login is still the active one.
        let checkpoints = [initial] + credentials.snapshots[start...] + [try XCTUnwrap(beforeFeedRefresh)]
        XCTAssertGreaterThanOrEqual(checkpoints.count, 5)
        for (index, snapshot) in checkpoints.enumerated() {
            let committed = index >= (target == "a" ? 1 : 2)
            let account = committed ? target : "a"
            let profile = committed ? "brand" : "personal"
            let reopened = YouTubeAuthStore(credentials: RecordingCredentials(snapshot))
            let fresh = stub.makeClient()
            let restored = makeManager(reopened, fresh)
            await restored.restore()
            await fresh.ensureSessionScope()
            let identity = await fresh.requestIdentity()
            let boundary = "checkpoint \(index)"
            XCTAssertEqual(restored.listenerKey, "\(account):\(profile)", boundary)
            XCTAssertEqual(reopened.activeAccountId, account, boundary)
            XCTAssertEqual(reopened.activeProfileId, profile, boundary)
            XCTAssertEqual(identity.cookie, "SAPISID=\(account)", boundary)
            XCTAssertEqual(identity.pageId, committed ? "brand" : nil, boundary)
            XCTAssertEqual(identity.onBehalfOfUser, committed ? "radio" : "personal", boundary)
            XCTAssertEqual(identity.authUser, committed ? "1" : "0", boundary)
        }
    }

    private func makeManager(_ store: YouTubeAuthStore, _ client: InnerTubeClient) -> YouTubeAccountManager {
        YouTubeAccountManager(
            client: client, repository: YTMusicRepository(client: client, likeState: LikeState()), store: store)
    }
}

private final class RecordingCredentials: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data]
    private var writes: [[String: Data]] = []

    init(_ values: [String: Data] = [:]) { self.values = values }

    var snapshots: [[String: Data]] { lock.withLock { writes } }

    func data(forKey key: String) -> Data? { lock.withLock { values[key] } }

    func setData(_ data: Data?, forKey key: String) {
        lock.withLock {
            values[key] = data
            writes.append(values)
        }
    }
}
