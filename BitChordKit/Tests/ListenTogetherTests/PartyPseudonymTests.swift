import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import ListenTogether

@Suite("Party Pseudonym")
struct PartyPseudonymTests {
    private struct Listener: PartyIdentityProvider {
        func partyIdentity() async -> PartyIdentity? {
            PartyIdentity(
                userId: "a:profile", deviceId: "local-id", displayName: "Alice", avatarUrl: "https://img.example/a")
        }
    }

    private func derive(_ base: String) -> String {
        PartyPseudonym.derive(secret: "secret", server: base, subject: "user:a:profile")
    }

    @Test("Server-scoped vector matches known digest and normalizes default port")
    func serverScopedVector() {
        #expect(derive("https://parties.example") == "b2b8f7dd5b94cf2615d5854709a70a30")
        #expect(derive(" HTTPS://PARTIES.example:443/ ") == derive("https://parties.example"))
    }

    @Test(
        "Distinct canonical URLs derive distinct pseudonyms",
        arguments: [
            ("https://a.example/a%2Fb", "https://a.example/a/b"),
            ("https://a.example/X", "https://a.example/x"),
            ("https://a.example", "https://a.example:444")
        ]
    )
    func distinctURLsDeriveDistinctPseudonyms(first: String, second: String) {
        #expect(derive(first) != derive(second))
    }

    @Test("Create fallback, join, and invite keep scoped pseudonyms after relaunch")
    func createFallbackJoinAndInviteAfterRelaunch() async throws {
        let dir = try TemporaryDirectory(prefix: "Party")
        defer { dir.remove() }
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
        if case .targetFailedRecovered = result {
        } else {
            Issue.record("lost current party: \(result)")
        }
        let switched = await next.switchParty(targetServer: "https://b.example", targetCode: "J4M001")
        #expect(switched == .success(partyCode: "J4M001"))
        await next.leaveParty()
        let bodies = try stub.requests.filter { $0.url?.path == "/api/parties" || $0.url?.lastPathComponent == "join" }
            .map { request in
                let data = try #require(request.httpBody)
                return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            }
        try #require(bodies.count == 5, "Expected 5 membership requests, got \(bodies.count)")
        for field in ["userId", "deviceId"] {
            let ids = try bodies.map { try #require($0[field] as? String) }
            #expect(ids[0] == ids[2])
            #expect(ids[1] == ids[3])
            #expect(ids[1] == ids[4])
            #expect(ids[0] != ids[1])
            #expect(ids.allSatisfy { $0.count == 32 })
        }
        #expect(bodies[0]["displayName"] as? String == "Alice")
        #expect(bodies[0]["avatarUrl"] as? String == "https://img.example/a")
    }

    @Test("Keychain failure stops request before hitting network")
    func keyFailureStopsRequest() async throws {
        let dir = try TemporaryDirectory(prefix: "Party")
        defer { dir.remove() }
        let store = PartyServerStore(
            files: JSONFileStore(directory: dir.url), defaultServer: "https://b.example",
            credentials: UnavailableCredentials())
        let stub = URLProtocolStub()
        let client = PartyClient(store: store, urlSession: stub.makeSession(), identityProvider: Listener())
        _ = await client.createParty()
        #expect(stub.requests.isEmpty)
    }
}
