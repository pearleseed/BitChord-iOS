import BitChordCore
import XCTest

@testable import Sources

final class AddonRoutePolicyTests: XCTestCase {
    @MainActor
    func testUnknownOutputSkipsHealthAndSearch() async throws {
        let server = FakeAddonServer()
        server.route("/manifest.json", .json(#"{"id":"a","name":"A","checkValidLossless":1}"#))
        let output = LockedBox<Bool?>(nil)
        let environment = SourceEnvironment(
            verifiedLosslessOutput: { output.value }, session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)
        let config = try await registry.identify(FakeAddonServer.base)
        registry.add(config)
        let count = server.stub.requests.count
        _ = await registry.refreshHealth()
        _ = await registry.check(FakeAddonServer.base, editing: config, save: false)
        _ = try await SourceResolver(registry: registry).forDownload(.init("Song", "Artist"))
        XCTAssertFalse(registry.active().contains { $0.configId == config.id })
        XCTAssertEqual(server.stub.requests.count, count)
        let resolver = SourceResolver(registry: registry)
        var cached = ResolvedStream(
            url: URL(string: "https://cdn.test/song.flac")!, origin: .addon, sourceConfigId: config.id)
        cached.addonBaseDigest = AddonPolicy.digest(config.baseUrl)
        XCTAssertFalse(resolver.permitsDownload(cached))
        XCTAssertFalse(resolver.permitsPlayback(sourceID: config.id))
        output.value = true
        XCTAssertTrue(resolver.permitsDownload(cached))
        XCTAssertTrue(resolver.permitsPlayback(sourceID: config.id))
        XCTAssertTrue(registry.active().contains { $0.configId == config.id })
        _ = await registry.refreshHealth()
        XCTAssertGreaterThan(server.stub.requests.count, count)
        output.value = false
        XCTAssertFalse(resolver.permitsPlayback(sourceID: config.id))
        XCTAssertFalse(resolver.permitsDownload(cached))
        let before = server.stub.requests.count
        _ = await registry.refreshHealth()
        _ = try await registry.instance(config.id)?.stream(trackId: "a", tier: .lossless)
        XCTAssertEqual(server.stub.requests.count, before)
    }
}
