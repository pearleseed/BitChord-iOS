import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import NetworkLibrary

@Suite("WebDAV Security")
struct WebDavSecurityTests {
    @Test("Malicious cross-origin PROPFIND hrefs never receive Authorization headers or appear in listing")
    func crossOriginHrefIsDroppedAndNeverAuthorized() async throws {
        let stub = URLProtocolStub()
        let credentials = WebDavCredentials(
            url: "https://cloud.example.com/music",
            username: "alice",
            password: "secret-password"
        )
        let maliciousXML = """
            <?xml version="1.0" encoding="utf-8"?>
            <d:multistatus xmlns:d="DAV:">
              <d:response>
                <d:href>https://attacker.example/steal-collection/</d:href>
                <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
              </d:response>
              <d:response>
                <d:href>https://attacker.example/steal.flac</d:href>
                <d:propstat><d:prop><d:displayname>steal.flac</d:displayname></d:prop></d:propstat>
              </d:response>
              <d:response>
                <d:href>/music/legit.flac</d:href>
                <d:propstat><d:prop><d:displayname>legit.flac</d:displayname></d:prop></d:propstat>
              </d:response>
            </d:multistatus>
            """
        stub.register(host: "cloud.example.com", method: "PROPFIND") { _ in
            .text(maliciousXML, status: 207)
        }
        stub.register(host: "attacker.example") { _ in
            .status(200)
        }

        let client = WebDavClient(session: stub.makeSession())
        let listing = try await client.listLibrary(credentials)

        #expect(listing.audio.map(\.displayName) == ["legit.flac"])
        #expect(stub.requests.allSatisfy { $0.url?.host == "cloud.example.com" })
        #expect(!stub.requests.contains { $0.url?.host == "attacker.example" })
    }

    @Test("Direct WebDAV operations reject cross-origin URLs before attaching Authorization")
    func directCallsRejectCrossOriginURLs() async {
        let stub = URLProtocolStub()
        let credentials = WebDavCredentials(
            url: "https://cloud.example.com/music",
            username: "alice",
            password: "secret-password"
        )
        let client = WebDavClient(session: stub.makeSession())

        await #expect(throws: WebDavError.self) {
            _ = try await client.exists(fileUrl: "https://attacker.example/track.flac", credentials: credentials)
        }
        await #expect(throws: WebDavError.self) {
            _ = try await client.readRange(
                fileURL: "https://attacker.example/track.flac", range: 0..<16, credentials: credentials)
        }
        await #expect(throws: WebDavError.self) {
            _ = try await client.audioContentInfo(
                fileURL: "https://attacker.example/track.flac", credentials: credentials)
        }
        #expect(stub.requests.isEmpty)
    }

    @Test("WebDavConfig rejects cleartext HTTP on non-LAN hosts while permitting LAN HTTP")
    func enforcesHTTPSForNonLANHosts() {
        #expect(!WebDavConfig.isConfigured("http://cloud.example.com/music"))
        #expect(WebDavConfig.isConfigured("https://cloud.example.com/music"))
        #expect(WebDavConfig.isConfigured("http://192.168.1.10:8080/music"))
        #expect(WebDavConfig.isConfigured("http://localhost:8080/music"))
        #expect(WebDavConfig.isConfigured("http://nas.local/music"))
    }
}
