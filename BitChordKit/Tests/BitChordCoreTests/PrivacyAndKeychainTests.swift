import BitChordTestSupport
import Foundation
import Testing

@testable import BitChordCore

@Suite("Privacy and Logging Hardening")
struct PrivacyAndKeychainTests {
    @Test("DiagnosticLog.setEnabled(false) prevents queued writes from recreating deleted logs")
    func disableCancelsQueuedWrites() throws {
        let tempDirectory = try TemporaryDirectory(prefix: "bitchord-log-race")
        defer { tempDirectory.remove() }
        let dir = tempDirectory.url

        let log = DiagnosticLog(directory: dir)
        for index in 0..<25 {
            log.setEnabled(true)
            log.record(.info, category: "Test", track: nil, message: "entry \(index)")
            log.setEnabled(false)
            log.waitUntilWritten()
            #expect(log.existingFileURLs.isEmpty)
        }
    }

    @Test("TrackLog scrubs query strings and bearer tokens before retaining lines")
    func trackLogScrubsSecrets() {
        let log = TrackLog(writesDiagnosticLog: false)
        log.log(
            .warning, "Net",
            "GET https://example.com/stream?token=SECRET_Q Authorization: Bearer SECRET_B api_key=SECRET_K",
            about: "v1")
        let held = log.heldLines.map(\.text).joined(separator: "\n")
        #expect(!held.contains("SECRET_Q"))
        #expect(!held.contains("SECRET_B"))
        #expect(!held.contains("SECRET_K"))
        #expect(held.contains("https://example.com/stream?***"))
    }
}

@Suite("Settings persistence")
@MainActor
struct SettingsPersistenceTests {
    private struct UnexpectedCredentials: CredentialStoring {
        func data(forKey key: String) throws -> Data? {
            Issue.record("Unexpected credential read during settings initialization")
            return nil
        }

        func setData(_ data: Data?, forKey key: String) throws {
            Issue.record("Unexpected credential write during settings initialization")
        }
    }

    @Test("Opening preferences leaves credentials untouched and preserves delimiters in playlist IDs")
    func restoreDetailSorts() {
        let suite = EphemeralDefaults()
        defer { suite.removeAll() }
        let settings = AppSettings(defaults: suite.defaults, credentials: UnexpectedCredentials())
        settings.setDetailSongSort(.titleDesc, for: "list,one=two")
        settings.setDetailSongSort(.dateAddedAsc, for: "list")
        let restored = AppSettings(defaults: suite.defaults, credentials: UnexpectedCredentials())
        #expect(restored.detailSongSorts == ["list,one=two": .titleDesc, "list": .dateAddedAsc])
    }
}
