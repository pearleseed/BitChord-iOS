import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

final class AddonPermissionsTests: XCTestCase {
    @MainActor
    func testReplacingProviderInvalidatesOutstandingDownloadURLs() async throws {
        let server = FakeAddonServer()
        server.route("/manifest.json", .json(#"{"id":"a","name":"A"}"#))
        server.route("/stream/t", .json(#"{"url":"https://cdn.test/a.flac"}"#))
        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)
        var config = try await registry.identify(FakeAddonServer.base)
        registry.add(config)
        let resolver = SourceResolver(registry: registry)
        let answer = try await resolver.resolve(
            configId: config.id, trackId: "t", target: .init("Song", "Artist"), request: .download(.lossless))
        let stream = try XCTUnwrap(answer)
        XCTAssertTrue(resolver.permitsDownload(stream))
        config.baseUrl = "https://replacement.example"
        registry.update(config)
        XCTAssertFalse(resolver.permitsDownload(stream))
    }

    func testManifestFormsAndLegacyDefaults() throws {
        for value in ["false", "0", #""0""#, #""false""#, #""OFF""#, #"" no ""#] {
            let body = #"{"allowDownloads":\#(value)}"#
            XCTAssertFalse(try JSONDecoder().decode(AddonManifest.self, from: Data(body.utf8)).policy.allowDownloads)
        }
        for body in ["{}", #"{"allowDownloads":"sometimes","checkValidLossless":null}"#] {
            XCTAssertEqual(try JSONDecoder().decode(AddonManifest.self, from: Data(body.utf8)).policy, AddonPolicy())
        }
    }

    @MainActor
    func testFirstManifestDuringDownloadBlocksTheVeryFirstStream() async throws {
        let server = FakeAddonServer()
        server.route("/manifest.json", .json(#"{"id":"a","name":"A","allowDownloads":0}"#))
        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)
        let config = SourceConfig(kind: .addon, baseUrl: FakeAddonServer.base)
        registry.add(config)
        _ = try await SourceResolver(registry: registry).resolve(
            configId: config.id, trackId: "t", target: .init("Song", "Artist"), request: .download(.lossless))
        XCTAssertEqual(server.stub.requests.map { $0.url?.path }, ["/manifest.json"])
        XCTAssertEqual(registry.config(config.id)?.addonPolicy.allowDownloads, false)
    }

    @MainActor
    func testDownloadsRespectRefreshedPolicyAfterReopen() async throws {
        let server = FakeAddonServer()
        let store = SourceConfigStore(store: JSONFileStore(directory: try makeTemporaryDirectory()))
        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: store, environment: environment)
        server.route("/manifest.json", .json(#"{"id":"a","name":"A"}"#))
        let config = try await registry.identify(FakeAddonServer.base)
        registry.add(config)
        let reopened = SourceRegistry(store: store, environment: environment)
        _ = await reopened.refreshHealth()
        server.route("/manifest.json", .json(#"{"id":"a","name":"A","allowDownloads":"0"}"#))
        server.route("/stream/t", .json(#"{"url":"https://cdn.test/a.flac"}"#))
        _ = await reopened.refreshHealth()
        let resolver = SourceResolver(registry: SourceRegistry(store: store, environment: environment))
        let target = TrackMatcher.Target("Song", "Artist")
        let denied = try await resolver.resolve(
            configId: config.id, trackId: "t", target: target, request: .download(.lossless))
        XCTAssertNil(denied)
        _ = try await resolver.forDownload(target)
        XCTAssertEqual(server.requests(to: "/search").count, 0)
        XCTAssertEqual(server.requests(to: "/stream/t").count, 0)
        let played = try await resolver.resolve(
            configId: config.id, trackId: "t", target: target, request: .playback(.lossless))
        XCTAssertEqual(played?.sourceConfigId, config.id)
    }
}
