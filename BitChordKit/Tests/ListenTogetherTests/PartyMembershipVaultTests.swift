import BitChordCore
import BitChordTestSupport
import XCTest

@testable import ListenTogether

struct UnavailableCredentials: CredentialStoring {
    func data(forKey key: String) throws -> Data? { nil }
    func setData(_ data: Data?, forKey key: String) throws { throw CocoaError(.fileWriteNoPermission) }
}

final class PartyMembershipVaultTests: XCTestCase {
    private let server = "https://a.example"
    private let other = "https://b.example"
    private let keys = InMemoryCredentialStore()

    private func seed(_ dir: TemporaryDirectory, custom: String = "") throws -> JSONFileStore {
        let files = JSONFileStore(directory: dir.url)
        let json =
            #"{"customServer":"\#(custom)","nickname":"","partyCode":"ABC123","partyToken":"legacy","kickedUntil":{}}"#
        try Data(json.utf8).write(to: files.url(for: "party-server.json"))
        return files
    }

    func testRelaunchAfterLeave() throws {
        let dir = try TemporaryDirectory(prefix: "Party")
        let files = try seed(dir)
        let store = PartyServerStore(files: files, defaultServer: server, credentials: keys)
        XCTAssertEqual(store.savedMembership()?.token, "legacy")
        let json = try String(contentsOf: files.url(for: "party-server.json"), encoding: .utf8)
        XCTAssertFalse(json.contains("partyToken"))
        let vault = PartyMembershipVault(credentials: keys)
        XCTAssertNil(try vault.load(server: other, code: "ABC123"))
        store.setCustomServer(other)
        let reopened = PartyServerStore(files: files, defaultServer: server, credentials: keys)
        XCTAssertEqual(reopened.savedMembership()?.server, server)
        reopened.clearMembership()
        XCTAssertNil(try vault.load(server: server, code: "ABC123"))
        XCTAssertNil(PartyServerStore(files: files, defaultServer: server, credentials: keys).savedMembership())
    }

    func testFailedWriteCanRetryEvenAfterPreferenceChange() throws {
        let dir = try TemporaryDirectory(prefix: "Party")
        let files = try seed(dir)
        let store = PartyServerStore(files: files, defaultServer: server, credentials: UnavailableCredentials())
        XCTAssertNil(store.savedMembership())
        store.setCustomServer(other)
        let retry = PartyServerStore(files: files, defaultServer: server, credentials: keys)
        XCTAssertEqual(retry.savedMembership()?.token, "legacy")
        XCTAssertEqual(retry.savedMembership()?.server, server)
    }

    func testLockedKeychainDefersDeletionWithoutRestoringTheSlot() throws {
        let dir = try TemporaryDirectory(prefix: "Party")
        let files = try seed(dir)
        let original = PartyServerStore(files: files, defaultServer: server, credentials: keys)
        XCTAssertNotNil(original.savedMembership())
        let locked = PartyServerStore(files: files, defaultServer: server, credentials: UnavailableCredentials())
        locked.clearMembership()
        let reopened = PartyServerStore(files: files, defaultServer: server, credentials: keys)
        XCTAssertNil(reopened.savedMembership())
        XCTAssertTrue(keys.keys.isEmpty)
    }

    func testStartupOnlyReleasesTheOriginalServerSlot() async throws {
        let dir = try TemporaryDirectory(prefix: "Party")
        let files = try seed(dir)
        let store = PartyServerStore(files: files, defaultServer: server, credentials: keys)
        store.setCustomServer(other)
        let stub = URLProtocolStub()
        stub.register(host: "a.example", response: .status(200))
        stub.register(host: "b.example", response: .status(200))
        let reopened = PartyServerStore(files: files, defaultServer: server, credentials: keys)
        await PartyClient(store: reopened, urlSession: stub.makeSession()).start()
        let authenticated = stub.requests.filter { $0.value(forHTTPHeaderField: "Authorization") != nil }
        XCTAssertEqual(authenticated.map { $0.url?.absoluteString }, [server + "/api/parties/ABC123/leave"])
        XCTAssertTrue(keys.keys.isEmpty)
        XCTAssertNil(reopened.savedMembership())
    }

    func testAmbiguousFallbackIsNeverSubmitted() throws {
        let dir = try TemporaryDirectory(prefix: "Party")
        let files = try seed(dir, custom: other)
        XCTAssertNil(PartyServerStore(files: files, defaultServer: server, credentials: keys).savedMembership())
        XCTAssertTrue(keys.keys.isEmpty)
    }
}
