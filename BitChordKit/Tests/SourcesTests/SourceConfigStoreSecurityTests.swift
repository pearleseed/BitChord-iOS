import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import Sources

@Suite("SourceConfigStore Security")
struct SourceConfigStoreSecurityTests {
    @Test("Addon and customModule URLs are stored in CredentialStoring with keychain placeholders on disk")
    func storesServerUrlsInKeychainOnly() throws {
        let tempDirectory = try TemporaryDirectory(prefix: "bitchord-sources-sec")
        defer { tempDirectory.remove() }
        let dir = tempDirectory.url

        let credentials = InMemoryCredentialStore()
        let store = SourceConfigStore(store: JSONFileStore(directory: dir), credentials: credentials)
        let addon = SourceConfig(
            id: "addon-1", kind: .addon, label: "My Addon", baseUrl: "https://addon.example/private-tok")
        let custom = SourceConfig(
            id: "mod-1", kind: .customModule, label: "Custom", baseUrl: "https://mod.example/secret.json")

        store.save(.init(sources: [addon, custom], jioSaavnOptInV1: true))

        let diskURL = dir.appending(path: SourceConfigStore.fileName)
        let diskText = String(decoding: try Data(contentsOf: diskURL), as: UTF8.self)
        #expect(!diskText.contains("private-tok"))
        #expect(!diskText.contains("secret.json"))
        let raw = try JSONDecoder().decode(SourceConfigStore.Contents.self, from: Data(contentsOf: diskURL))
        #expect(raw.sources.first { $0.id == "addon-1" }?.baseUrl == "keychain://addon-1")
        #expect(raw.sources.first { $0.id == "mod-1" }?.baseUrl == "keychain://mod-1")

        let loaded = try #require(try store.load())
        #expect(loaded.sources.first { $0.id == "addon-1" }?.baseUrl == "https://addon.example/private-tok")
        #expect(loaded.sources.first { $0.id == "mod-1" }?.baseUrl == "https://mod.example/secret.json")
    }

    @Test("Legacy plaintext sources.json migrates server URLs into CredentialStoring on load")
    func migratesPlaintextUrlsOnLoad() throws {
        let tempDirectory = try TemporaryDirectory(prefix: "bitchord-sources-mig")
        defer { tempDirectory.remove() }
        let dir = tempDirectory.url

        let legacy = SourceConfigStore.Contents(
            sources: [SourceConfig(id: "legacy-1", kind: .addon, baseUrl: "https://legacy.example/secret")],
            jioSaavnOptInV1: true)
        try JSONFileStore.makeEncoder().encode(legacy).write(to: dir.appending(path: SourceConfigStore.fileName))

        let credentials = InMemoryCredentialStore()
        let store = SourceConfigStore(store: JSONFileStore(directory: dir), credentials: credentials)
        let loaded = try #require(try store.load())
        #expect(loaded.sources.first?.baseUrl == "https://legacy.example/secret")

        let diskURL = dir.appending(path: SourceConfigStore.fileName)
        let diskText = String(decoding: try Data(contentsOf: diskURL), as: UTF8.self)
        #expect(!diskText.contains("https://legacy.example/secret"))
        let raw = try JSONDecoder().decode(SourceConfigStore.Contents.self, from: Data(contentsOf: diskURL))
        #expect(raw.sources.first?.baseUrl == "keychain://legacy-1")
    }
}
