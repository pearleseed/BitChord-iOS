import BitChordCore
import XCTest

@testable import Sources

final class AddonAccessTests: XCTestCase {
    @MainActor
    func testAdvertisedAuthStillAllowsPublicResponseWithoutCredentials() async throws {
        let server = FakeAddonServer()
        server.route("/manifest.json", .json(#"{"id":"a","name":"A","bitchordAuth":1}"#))
        server.route("/stream/t", .json(#"{"url":"https://cdn.test/a.flac"}"#))
        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)
        let config = try await registry.identify(FakeAddonServer.base)
        registry.add(config)
        let stream = try await registry.instance(config.id)?.stream(trackId: "t", tier: .lossless)
        XCTAssertNotNil(stream)
        XCTAssertTrue(config.addonPolicy.bitchordAuth)
        XCTAssertFalse(config.addonPolicy.accessDenied)
        for request in server.stub.requests {
            for header in ["Authorization", "X-BitChord-Token", "X-BitChord-Proof"] {
                XCTAssertNil(request.value(forHTTPHeaderField: header))
            }
        }
    }

    @MainActor
    func testManifestDenialNeverFallsThroughToSearch() async {
        let server = FakeAddonServer()
        server.route("/manifest.json", .status(403))
        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)
        let check = await registry.check(FakeAddonServer.base, save: true)
        XCTAssertFalse(check.saved)
        XCTAssertEqual(check.message, AddonError.accessDenied.localizedDescription)
        XCTAssertEqual(server.stub.requests.count, 1)
    }

    @MainActor
    func testManifestlessProbeReportsItsDenial() async {
        let server = FakeAddonServer()
        server.route("/search", .status(401))
        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)
        let check = await registry.check(FakeAddonServer.base, save: true)
        XCTAssertFalse(check.saved)
        XCTAssertEqual(check.message, AddonError.accessDenied.localizedDescription)
        XCTAssertEqual(server.requests(to: "/search").count, 1)
    }

    @MainActor
    func testDeniedCandidateCannotBeSavedAsPublicAfterProbe() async {
        let server = FakeAddonServer()
        server.route("/manifest.json") { [weak server] _ in
            guard server?.requests(to: "/manifest.json").count == 1 else { return .status(401) }
            return .json(#"{"id":"a","name":"A"}"#)
        }
        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)
        let check = await registry.check(FakeAddonServer.base, save: true)
        XCTAssertEqual(check.config?.addonPolicy.accessDenied, true)
        XCTAssertFalse(registry.active().contains { $0.kind == .addon })
        let count = server.stub.requests.count
        _ = await registry.check(FakeAddonServer.base + "/manifest.json", save: false)
        XCTAssertEqual(server.stub.requests.count, count)
    }

    @MainActor
    func testDeniedSourceIsNotRetried() async throws {
        let server = FakeAddonServer()
        server.route("/manifest.json", .json(#"{"id":"a","name":"A","bitchordAuth":true}"#))
        server.route("/stream/t", .status(401))
        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)
        let config = try await registry.identify(FakeAddonServer.base)
        registry.add(config)
        server.route("public.test/manifest.json", .json(#"{"id":"b","name":"B"}"#))
        server.route("public.test/search", .json(#"{"tracks":[{"id":"p","title":"Song","artist":"Artist"}]}"#))
        server.route("public.test/stream/p", .json(#"{"url":"https://cdn.test/public.flac"}"#))
        let fallback = try await registry.identify("https://public.test")
        registry.add(fallback)
        let resolver = SourceResolver(registry: registry)
        for _ in 0..<2 {
            let stream = try await resolver.resolve(
                configId: config.id, trackId: "t", target: .init("Song", "Artist"), request: .playback(.lossless))
            XCTAssertEqual(stream?.sourceConfigId, fallback.id)
        }
        XCTAssertEqual(server.requests(to: "/stream/t").count, 1)
        XCTAssertFalse(registry.active().contains { $0.configId == config.id })
    }
}
