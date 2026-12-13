import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

final class SourceSearchOrderTests: XCTestCase {
    func testRankAroundYouTube() {
        XCTAssertEqual(
            SourceSearchOrder.orderedIDs(ranked: ["nas", "youtube", "slow"], available: ["youtube", "nas"]),
            ["nas", "youtube"])
    }

    @MainActor
    func testLateProvidersCannotOverwriteANewerQuery() async throws {
        let gate = AsyncGate()
        let firstProvider = ScriptedSearchSource("nas", kind: .addon) { query, _ in
            if query == "first" {
                await gate.wait()
                return [Song(videoId: "stale-1", title: "Stale Song", artist: "Old Artist")]
            }
            return [Song(videoId: "fresh-1", title: "Fresh Song", artist: "New Artist")]
        }
        let session = SourceSearchSession(timeout: .seconds(4))

        session.start(query: "first", sources: [firstProvider], tier: .lossless) {}
        try await Task.sleep(for: .milliseconds(20))

        session.start(query: "second", sources: [firstProvider], tier: .lossless) {}
        let deadline = ContinuousClock.now + .seconds(2)
        while session.isSearching && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.orderedSections.flatMap(\.songs).map(\.title), ["Fresh Song"])

        await gate.open()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(session.activeQuery, "second")
        XCTAssertEqual(session.orderedSections.flatMap(\.songs).map(\.title), ["Fresh Song"])
        XCTAssertEqual(
            session.orderedSections.flatMap(\.songs).map(\.videoId),
            ["src:nas::fresh-1"])
    }

    @MainActor
    func testIndependentDeadlineAndTwelveResultCapPerSource() async throws {
        let fast = ScriptedSearchSource("nas", kind: .addon) { _, _ in
            (1...20).map { index in
                Song(videoId: "track-\(index)", title: "Song \(index)", artist: "Artist")
            }
        }
        let slow = ScriptedSearchSource("slow", kind: .addon) { _, _ in
            try? await Task.sleep(for: .seconds(5))
            return [Song(videoId: "too-late", title: "Late Song", artist: "Artist")]
        }
        let jio = ScriptedSearchSource("jio", kind: .jioSaavn) { _, _ in
            [
                Song(
                    videoId: SourceRegistry.trackKey(configId: "jio", trackId: "s1"), title: "Jio Song",
                    artist: "Artist")
            ]
        }

        let started = ContinuousClock.now
        let session = SourceSearchSession(timeout: .milliseconds(80))
        session.start(query: "daft", sources: [fast, slow, jio], tier: .lossless) {}

        let waitDeadline = ContinuousClock.now + .seconds(2)
        while session.isSearching && ContinuousClock.now < waitDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let elapsed = ContinuousClock.now - started

        XCTAssertFalse(session.isSearching)
        XCTAssertLessThan(elapsed, .seconds(1), "independent deadline cuts off slow source quickly")
        XCTAssertEqual(session.orderedSections.map(\.id), ["nas", "jio"])
        XCTAssertEqual(session.orderedSections.first?.songs.count, 12)
        XCTAssertEqual(session.orderedSections.first?.songs.first?.videoId, "src:nas::track-1")
        XCTAssertEqual(session.orderedSections.last?.songs.first?.videoId, "src:jio::s1")
    }

    @MainActor
    func testEligibilityHonorsPolicyRouteQualityAndPerAddonQualityAndDiscardsStaleGeneration() async throws {
        let server = FakeAddonServer()
        server.route(
            "/manifest.json",
            .json(
                """
                {"id":"a","name":"NAS","checkValidLossless":1,"resources":["search","stream"],
                 "settings":[{"key":"quality","options":[{"value":"lossless","label":"Lossless"},{"value":"high","label":"High"}]}]}
                """))
        let searchGate = AsyncGate()
        server.route(
            "/search", .json(#"{"tracks":[{"id":"a1","title":"Addon Track","artist":"Artist","duration":180}]}"#))

        let outputVerified = LockedBox<Bool?>(nil)
        let environment = SourceEnvironment(
            verifiedLosslessOutput: { outputVerified.value },
            session: server.stub.makeSession(),
            dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)

        var addonConfig = try await registry.identify(FakeAddonServer.base)
        addonConfig.quality = "high"
        registry.add(addonConfig)
        let jioId = try XCTUnwrap(registry.configs.first { $0.kind == .jioSaavn }?.id)
        registry.setEnabled(jioId, true)

        // Unknown output route gates checkValidLossless addon -> zero search requests hit the add-on.
        let session = SourceSearchSession(timeout: .seconds(4))
        session.start(query: "test", registry: registry, request: .playback(.lossless)) {}
        let wait1 = ContinuousClock.now + .seconds(1)
        while session.isSearching && ContinuousClock.now < wait1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(server.requests(to: "/search").isEmpty)
        XCTAssertFalse(session.orderedSections.contains { $0.id == addonConfig.id })

        // Verified output + Lossless request -> addon is searched with its saved per-addon quality ("high").
        outputVerified.value = true
        session.start(query: "test", registry: registry, request: .playback(.lossless)) {}
        let wait2 = ContinuousClock.now + .seconds(2)
        while session.isSearching && ContinuousClock.now < wait2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(session.orderedSections.map(\.id), [addonConfig.id])
        XCTAssertEqual(server.query("quality", of: "/search"), "high")

        // 401/403 from add-on marks accessDenied and prevents subsequent requests to that add-on.
        server.route("/search", .status(401))
        session.start(query: "denied-query", registry: registry, request: .playback(.lossless)) {}
        let waitDenied = ContinuousClock.now + .seconds(2)
        while session.isSearching && ContinuousClock.now < waitDenied {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(registry.config(addonConfig.id)?.addonPolicy.accessDenied, true)
        let requestsAfterDenial = server.requests(to: "/search").count
        session.start(query: "after-denied", registry: registry, request: .playback(.lossless)) {}
        let waitAfterDenied = ContinuousClock.now + .seconds(1)
        while session.isSearching && ContinuousClock.now < waitAfterDenied {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(server.requests(to: "/search").count, requestsAfterDenial)

        // Mid-search quality downgrade from Lossless -> High cancels/discards in-flight addon generation.
        let heldAddon = ScriptedSearchSource(addonConfig.id, kind: .addon) { _, _ in
            await searchGate.wait()
            return [Song(videoId: "late-addon", title: "Late Addon", artist: "Artist")]
        }
        let activeJio = ScriptedSearchSource(jioId, kind: .jioSaavn) { _, _ in
            [Song(videoId: "j1", title: "Jio Track", artist: "Artist")]
        }
        session.start(query: "midchange", sources: [heldAddon, activeJio], tier: .lossless) {}
        try await Task.sleep(for: .milliseconds(20))

        // Switch quality to .high (addons excluded) before heldAddon responds.
        session.updateEligibility(sources: [activeJio], tier: .best) {}
        let wait3 = ContinuousClock.now + .seconds(1)
        while session.isSearching && ContinuousClock.now < wait3 {
            try await Task.sleep(for: .milliseconds(10))
        }
        await searchGate.open()
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(session.orderedSections.map(\.id), [jioId])
        XCTAssertFalse(session.orderedSections.flatMap(\.songs).contains { $0.title == "Late Addon" })
    }

    @MainActor
    func testFastFailingRealProvidersMarkSessionIncompleteAndExcludeEmptySections() async throws {
        let server = FakeAddonServer()
        server.route("/manifest.json", .json(#"{"id":"a","name":"NAS","resources":["search"]}"#))
        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let addonConfig = SourceConfig(id: "nas", kind: .addon, label: "NAS", baseUrl: FakeAddonServer.base)
        let addon = AddonSource(config: addonConfig, environment: environment)

        func runSession(_ sources: [MusicSource], query: String) async throws -> SourceSearchSession {
            let session = SourceSearchSession(timeout: .seconds(4))
            session.start(query: query, sources: sources, tier: .lossless) {}
            let deadline = ContinuousClock.now + .seconds(2)
            while session.isSearching && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertFalse(session.isSearching)
            return session
        }

        // Fast HTTP 503 from AddonSource must mark incomplete rather than empty-completed.
        server.route("/search", .status(503))
        let http503Session = try await runSession([addon], query: "fail-503")
        XCTAssertTrue(http503Session.hadIncomplete)
        XCTAssertTrue(http503Session.orderedSections.isEmpty)

        // Offline URLError from AddonSource must also mark incomplete.
        server.route("/search") { _ in throw URLError(.notConnectedToInternet) }
        let offlineSession = try await runSession([addon], query: "fail-offline")
        XCTAssertTrue(offlineSession.hadIncomplete)
        XCTAssertTrue(offlineSession.orderedSections.isEmpty)

        // A valid HTTP 200 empty track list is complete so healthy empty answers remain cacheable.
        server.route("/search") { _ in .json(#"{"tracks":[]}"#) }
        let healthyEmptySession = try await runSession([addon], query: "healthy-empty")
        XCTAssertFalse(healthyEmptySession.hadIncomplete)
        XCTAssertTrue(healthyEmptySession.orderedSections.isEmpty)

        // JioSaavnSource failing with HTTP 503 must mark incomplete.
        let jioStub = URLProtocolStub()
        jioStub.register(host: "www.jiosaavn.com", path: "/api.php", response: .status(503))
        let jio = JioSaavnSource(
            config: SourceConfig(id: "jio", kind: .jioSaavn, label: "JioSaavn", baseUrl: ""),
            service: JioSaavnService(session: jioStub.makeSession()))
        let jioSession = try await runSession([jio], query: "fail-jio")
        XCTAssertTrue(jioSession.hadIncomplete)
        XCTAssertTrue(jioSession.orderedSections.isEmpty)

        // ModuleSource failing index fetch or module load with HTTP 503 must mark incomplete.
        let moduleStub = URLProtocolStub()
        moduleStub.register(matching: { _ in true }, { _ in .status(503) })
        let moduleSource = ModuleSource(
            config: SourceConfig(
                id: "mod", kind: .module, label: "Modules", baseUrl: "https://modules.example.com/index.json"),
            environment: SourceEnvironment(session: moduleStub.makeSession(), dolbyAtmosEnabled: { false }))
        let moduleIndexFail = try await runSession([moduleSource], query: "fail-mod-index")
        XCTAssertTrue(moduleIndexFail.hadIncomplete)
        XCTAssertTrue(moduleIndexFail.orderedSections.isEmpty)

        moduleStub.register(
            url: URL(string: "https://modules.example.com/index.json")!,
            response: .json(#"[{"id":"m1","name":"One","src":"m1.js","version":"1.0"}]"#))
        let moduleLoadFail = try await runSession([moduleSource], query: "fail-mod-load")
        XCTAssertTrue(moduleLoadFail.hadIncomplete)
        XCTAssertTrue(moduleLoadFail.orderedSections.isEmpty)
    }
}

private final class ScriptedSearchSource: MusicSource, @unchecked Sendable {
    let configId: String
    let kind: SourceKind
    let displayName: String
    private let handler: @Sendable (String, StreamRequest.Tier?) async -> [Song]

    init(
        _ id: String,
        kind: SourceKind,
        displayName: String? = nil,
        handler: @escaping @Sendable (String, StreamRequest.Tier?) async -> [Song]
    ) {
        self.configId = id
        self.kind = kind
        self.displayName = displayName ?? id
        self.handler = handler
    }

    func health() async -> SourceHealth { .available() }

    func search(_ query: String, limit: Int, waitForAll: Bool, tier: StreamRequest.Tier?) async throws -> [Song] {
        await handler(query, tier)
    }

    func stream(trackId: String, tier: StreamRequest.Tier) async throws -> ResolvedStream? { nil }
}

private actor AsyncGate {
    private var openFlag = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if openFlag { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        openFlag = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }
}
