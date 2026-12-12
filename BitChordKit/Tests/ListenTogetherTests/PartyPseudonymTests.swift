import BitChordCore
import BitChordTestSupport
import XCTest

@testable import ListenTogether

final class PartyPseudonymTests: XCTestCase {
    private struct Listener: PartyIdentityProvider {
        func partyIdentity() async -> PartyIdentity? {
            PartyIdentity(
                userId: "a:profile", deviceId: "local-id", displayName: "Alice", avatarUrl: "https://img.example/a")
        }
    }

    func testServerScopedVector() {
        func derive(_ base: String) -> String {
            PartyPseudonym.derive(secret: "secret", server: base, subject: "user:a:profile")
        }
        XCTAssertEqual(derive("https://parties.example"), "b2b8f7dd5b94cf2615d5854709a70a30")
        XCTAssertEqual(derive(" HTTPS://PARTIES.example:443/ "), derive("https://parties.example"))
        XCTAssertNotEqual(derive("https://a.example/a%2Fb"), derive("https://a.example/a/b"))
        XCTAssertNotEqual(derive("https://a.example/X"), derive("https://a.example/x"))
        XCTAssertNotEqual(derive("https://a.example"), derive("https://a.example:444"))
    }

    func testCreateFallbackJoinAndInviteAfterRelaunch() async throws {
        let dir = try TemporaryDirectory(prefix: "Party")
        let keys = InMemoryCredentialStore()
        let stub = URLProtocolStub()
        func client() -> PartyClient {
            let store = PartyServerStore(
                files: JSONFileStore(directory: dir.url), defaultServer: "https://b.example", credentials: keys)
            store.setCustomServer("https://a.example")
            return PartyClient(store: store, urlSession: stub.makeSession(), identityProvider: Listener())
        }
        let response = try URLProtocolStub.Response.json(encoding: PartyTestFixtures.membership())
        stub.register(host: "a.example", path: "/api/parties", response: .failure(.cannotConnectToHost))
        stub.register(host: "b.example", path: "/api/parties", response: response)
        for host in ["a.example", "b.example"] {
            stub.register(host: host, path: "/api/parties/J4M001/join", response: response)
        }
        let first = client()
        _ = try await first.createParty().get()
        await first.leaveParty()
        let next = client()
        _ = try await next.joinParty(code: "J4M001").get()
        let result = await next.switchParty(targetServer: "https://b.example", targetCode: "ABC123")
        // A refused switch still has to use the target server's identity.
        if case .targetFailedRecovered = result {} else { XCTFail("lost current party") }
        let switched = await next.switchParty(targetServer: "https://b.example", targetCode: "J4M001")
        XCTAssertEqual(switched, .success(partyCode: "J4M001"))
        await next.leaveParty()
        let bodies = try stub.requests.filter { $0.url?.path == "/api/parties" || $0.url?.lastPathComponent == "join" }
            .map {
                try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap($0.httpBody)) as? [String: Any])
            }
        guard bodies.count == 5 else { return XCTFail("Expected 5 membership requests, got \(bodies.count)") }
        for field in ["userId", "deviceId"] {
            let ids = try bodies.map { try XCTUnwrap($0[field] as? String) }
            XCTAssertEqual(ids[0], ids[2])
            XCTAssertEqual(ids[1], ids[3])
            XCTAssertEqual(ids[1], ids[4])
            XCTAssertNotEqual(ids[0], ids[1])
            XCTAssertTrue(ids.allSatisfy { $0.count == 32 })
        }
        XCTAssertEqual(bodies[0]["displayName"] as? String, "Alice")
        XCTAssertEqual(bodies[0]["avatarUrl"] as? String, "https://img.example/a")
    }

    func testKeyFailureStopsRequest() async throws {
        let dir = try TemporaryDirectory(prefix: "Party")
        let store = PartyServerStore(
            files: JSONFileStore(directory: dir.url), defaultServer: "https://b.example",
            credentials: UnavailableCredentials())
        let stub = URLProtocolStub()
        let client = PartyClient(store: store, urlSession: stub.makeSession(), identityProvider: Listener())
        _ = await client.createParty()
        XCTAssertTrue(stub.requests.isEmpty)
    }
}
