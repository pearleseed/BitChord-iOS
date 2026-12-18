import Foundation
import Testing

@testable import Integrations

@Suite("Last.fm Transport Security")
struct LastFMTransportSecurityTests {
    @Test("LastFMConfiguration rejects cleartext HTTP endpoints")
    func rejectsHTTP() {
        #expect(throws: LastFMError.self) {
            _ = try LastFMConfiguration.normalizeEndpoint("http://ws.audioscrobbler.com/2.0/")
        }
        #expect(throws: LastFMError.self) {
            _ = try LastFMConfiguration.normalizeEndpoint("http://libre.fm/")
        }
    }
}
