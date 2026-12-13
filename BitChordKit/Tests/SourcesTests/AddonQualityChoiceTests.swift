import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

final class AddonQualityChoiceTests: XCTestCase {
    func testRemovedOption() {
        XCTAssertEqual(AddonQualityChoice.selection(saved: "ultra", offered: ["high", "low"]), "high")
    }

    func testEmptyOfferedOmitsSelectionAndSurvivingOptionIsKept() {
        XCTAssertNil(AddonQualityChoice.selection(saved: "ultra", offered: []))
        XCTAssertEqual(AddonQualityChoice.selection(saved: "low", offered: ["high", "low"]), "low")
        XCTAssertEqual(AddonQualityChoice.selection(saved: "", offered: ["high", "low"]), "high")
    }

    func testManifestFixtureDecodesValuesAndOptionalLabelsAndPersistsPerServer() throws {
        let data = try FixtureLoader(bundle: .module).data("addon_manifest_quality.json")
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: data)
        XCTAssertEqual(
            manifest.qualityOptions,
            [
                AddonQualityOption(value: "lossless", label: "Hi-Res FLAC"),
                AddonQualityOption(value: "high", label: "High 320 kbps"),
                AddonQualityOption(value: "low", label: "Low 128 kbps")
            ])
        XCTAssertEqual(manifest.qualityOptions.map(\.displayLabel), ["Hi-Res FLAC", "High 320 kbps", "Low 128 kbps"])

        // Optional display label falls back to value when omitted or blank.
        let bareManifest = try JSONDecoder().decode(
            AddonManifest.self,
            from: Data(
                #"{"id":"b","name":"B","settings":[{"key":"quality","options":[{"value":"flac","label":"  "},{"value":"320"}]}]}"#
                    .utf8))
        XCTAssertEqual(bareManifest.qualityOptions.map(\.displayLabel), ["flac", "320"])

        // Persistence round-trip per server + backward compatibility without new keys.
        let directory = try makeTemporaryDirectory()
        let store = SourceConfigStore(store: JSONFileStore(directory: directory))
        let savedConfig = SourceConfig(
            id: "addon-1", kind: .addon, label: "Quality Addon", baseUrl: FakeAddonServer.base,
            quality: "high", qualityOptions: manifest.qualityOptions)
        store.save(.init(sources: [savedConfig], jioSaavnOptInV1: true))
        let loaded = try XCTUnwrap(try store.load())
        XCTAssertEqual(loaded.sources.first?.quality, "high")
        XCTAssertEqual(loaded.sources.first?.qualityOptions, manifest.qualityOptions)

        let legacyDecoded = try JSONDecoder().decode(
            SourceConfig.self,
            from: Data(
                #"{"id":"old","kind":"ADDON","label":"Legacy","baseUrl":"https://old.test","enabled":true}"#.utf8))
        XCTAssertNil(legacyDecoded.quality)
        XCTAssertTrue(legacyDecoded.qualityOptions.isEmpty)
    }

    @MainActor
    func testServerRemovingSelectedOptionFallsBackOnRefreshAndAppliesInRequests() async throws {
        let server = FakeAddonServer()
        server.route(
            "/manifest.json",
            .json(
                """
                {"id":"a","name":"Quality Addon","resources":["search","stream","settings"],
                 "settings":[{"key":"quality","type":"select","options":[
                   {"value":"ultra","label":"Ultra Master"},
                   {"value":"high","label":"High 320"},
                   {"value":"low","label":"Low 128"}
                 ]}]}
                """))
        server.route("/search", .json(#"{"tracks":[{"id":"t1","title":"Song","artist":"Artist"}]}"#))
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.mp3","format":"mp3","bitrate":320}"#))

        let directory = try makeTemporaryDirectory()
        let store = SourceConfigStore(store: JSONFileStore(directory: directory))
        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: store, environment: environment)

        var config = try await registry.identify(FakeAddonServer.base)
        config.quality = "ultra"
        registry.add(config)

        // Server removes "ultra" from offered options.
        server.route(
            "/manifest.json",
            .json(
                """
                {"id":"a","name":"Quality Addon","resources":["search","stream","settings"],
                 "settings":[{"key":"quality","type":"select","options":[
                   {"value":"high","label":"High 320"},
                   {"value":"low","label":"Low 128"}
                 ]}]}
                """))
        await registry.refreshAddonMetadata(config.id)

        let refreshed = try XCTUnwrap(registry.config(config.id))
        XCTAssertEqual(refreshed.qualityOptions.map(\.value), ["high", "low"])
        XCTAssertEqual(refreshed.quality, "high")

        // Relaunch reads persisted selection and labels.
        let reopened = SourceRegistry(store: store, environment: environment)
        XCTAssertEqual(reopened.config(config.id)?.quality, "high")
        XCTAssertEqual(reopened.config(config.id)?.qualityOptions.map(\.displayLabel), ["High 320", "Low 128"])

        _ = try await reopened.instance(config.id)?.stream(trackId: "t1", tier: .lossless)
        XCTAssertEqual(server.query("quality", of: "/stream/t1"), "high")
    }

    @MainActor
    func testLegacyManifestWithNoChoicesOmitsSavedSelectionAndSendsTierVerbatim() async throws {
        let server = FakeAddonServer()
        server.route("/manifest.json", .json(#"{"id":"a","name":"Legacy Addon","resources":["search","stream"]}"#))
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.flac","codec":"flac"}"#))

        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)
        let config = SourceConfig(
            id: "legacy", kind: .addon, label: "Legacy Addon", baseUrl: FakeAddonServer.base,
            quality: "ultra",
            qualityOptions: [AddonQualityOption(value: "ultra", label: "Ultra")])
        registry.add(config)

        await registry.refreshAddonMetadata(config.id)
        let updated = try XCTUnwrap(registry.config(config.id))
        XCTAssertTrue(updated.qualityOptions.isEmpty)
        XCTAssertNil(updated.quality)

        _ = try await registry.instance(config.id)?.stream(trackId: "t1", tier: .lossless)
        XCTAssertEqual(server.query("quality", of: "/stream/t1"), "LOSSLESS")
    }

    @MainActor
    func testGlobalPlaybackAndDownloadLimitsClampSavedLosslessSelectionAndNetworkSwitchSkipsAddon() async throws {
        let server = FakeAddonServer()
        let fixtureData = try FixtureLoader(bundle: .module).data("addon_manifest_quality.json")
        server.route("/manifest.json", .data(fixtureData, headers: ["Content-Type": "application/json"]))
        server.route("/search", .json(#"{"tracks":[{"id":"t1","title":"Song","artist":"Artist","duration":180}]}"#))
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.mp3","format":"mp3","bitrate":320}"#))

        let environment = SourceEnvironment(session: server.stub.makeSession(), dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)
        var config = try await registry.identify(FakeAddonServer.base)
        config.quality = "lossless"
        registry.add(config)

        let source = try XCTUnwrap(registry.instance(config.id))
        // Download quality High (.best) clamps saved "lossless" down to "high".
        _ = try await source.stream(trackId: "t1", tier: .best)
        XCTAssertEqual(server.query("quality", of: "/stream/t1"), "high")

        // Capped tier (.capped(64)) clamps saved "lossless" down to "low".
        _ = try await source.stream(trackId: "t1", tier: .capped(kbps: 64))
        XCTAssertEqual(
            URLComponents(url: server.requests(to: "/stream/t1").last!.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "quality" }?.value,
            "low")

        // Network switch: Wi-Fi (Lossless) uses the add-on; Cellular (High) excludes it completely.
        let settings = AppSettings(defaults: makeEphemeralDefaults(), credentials: InMemoryCredentialStore())
        settings.audioQualityWifi = .lossless
        settings.audioQualityCellular = .high

        let wifiRequest = settings.playbackStreamRequest(for: .wifi)
        let cellularRequest = settings.playbackStreamRequest(for: .cellular)
        XCTAssertTrue(registry.activeForPlayback(wifiRequest).contains { $0.configId == config.id })
        XCTAssertFalse(registry.activeForPlayback(cellularRequest).contains { $0.configId == config.id })

        // Resolver also respects DownloadQuality.high (.best) and cellular exclusion end-to-end.
        server.route("/search", .json(#"{"tracks":[{"id":"t2","title":"Song","artist":"Artist","duration":180}]}"#))
        server.route("/stream/t2", .json(#"{"url":"https://cdn.test/a2.mp3","format":"mp3","bitrate":320}"#))
        let resolver = SourceResolver(registry: registry)
        let target = TrackMatcher.Target("Song", "Artist", durationSec: 180)
        let downloaded = try await resolver.forDownload(target, request: .download(.high))
        XCTAssertEqual(downloaded?.url.absoluteString, "https://cdn.test/a2.mp3")
        XCTAssertEqual(server.query("quality", of: "/search"), "high")
        XCTAssertEqual(server.query("quality", of: "/stream/t2"), "high")

        // When a server offers only lossless choices, a lower global tier sends the tier ceiling verbatim.
        XCTAssertEqual(
            AddonQualityChoice.effectiveQuality(
                saved: "ultra",
                offered: [AddonQualityOption(value: "ultra", label: "Ultra Lossless")],
                tierName: "HIGH"),
            nil)
    }

    @MainActor
    func testGatedSourcesAreNotContactedWhenRefreshingMetadata() async throws {
        let server = FakeAddonServer()
        server.route(
            "/manifest.json",
            .json(
                """
                {"id":"a","name":"Gated","checkValidLossless":1,"resources":["search","stream"],
                 "settings":[{"key":"quality","options":[{"value":"lossless","label":"Lossless"},{"value":"high","label":"High"}]}]}
                """))

        let verifiedOutput = LockedBox<Bool?>(true)
        let environment = SourceEnvironment(
            verifiedLosslessOutput: { verifiedOutput.value },
            session: server.stub.makeSession(),
            dolbyAtmosEnabled: { false })
        let registry = SourceRegistry(store: nil, environment: environment)

        var config = try await registry.identify(FakeAddonServer.base)
        config.quality = "lossless"
        registry.add(config)

        // Output becomes unverified/blocked -> gated source must not be contacted.
        verifiedOutput.value = false
        let requestsBeforeOutputBlock = server.stub.requests.count
        XCTAssertTrue(registry.isGated(config))
        await registry.refreshAddonMetadata(config.id)
        XCTAssertEqual(server.stub.requests.count, requestsBeforeOutputBlock)
        XCTAssertEqual(registry.config(config.id)?.qualityOptions.map(\.value), ["lossless", "high"])

        // Access-denied source must not be contacted either.
        verifiedOutput.value = true
        server.route("/stream/t1", .status(401))
        _ = try await registry.instance(config.id)?.stream(trackId: "t1", tier: .lossless)
        let deniedConfig = try XCTUnwrap(registry.config(config.id))
        XCTAssertTrue(deniedConfig.addonPolicy.accessDenied)
        XCTAssertTrue(registry.isGated(deniedConfig))
        let requestsBeforeDeniedRefresh = server.stub.requests.count
        await registry.refreshAddonMetadata(config.id)
        XCTAssertEqual(server.stub.requests.count, requestsBeforeDeniedRefresh)
        XCTAssertEqual(registry.config(config.id)?.qualityOptions.map(\.value), ["lossless", "high"])
    }

    func testWordBoundaryMatchingDoesNotMisclassifySubstringsAsLowQuality() {
        let highStreaming = AddonQualityOption(value: "stream", label: "High Streaming")
        let noMetadata = AddonQualityOption(value: "nometa", label: "No Metadata")
        let lowDataSaver = AddonQualityOption(value: "saver", label: "Data Saver")
        let hiRes = AddonQualityOption(value: "hires", label: "24-bit / 96 kHz Hi-Res")
        let max192 = AddonQualityOption(value: "ultra192", label: "192 kHz")

        // "High Streaming" ("min" substring) and "No Metadata" ("data" substring) must NOT classify as .low.
        XCTAssertNil(AddonQualityChoice.matchTier(AddonClient.tierLow, options: [highStreaming, noMetadata]))
        XCTAssertEqual(
            AddonQualityChoice.matchTier(AddonClient.tierHigh, options: [noMetadata, highStreaming]), "stream")
        XCTAssertEqual(
            AddonQualityChoice.effectiveQuality(
                saved: "stream",
                offered: [highStreaming, lowDataSaver],
                tierName: AddonClient.tierLow
            ),
            "saver"
        )
        XCTAssertEqual(
            AddonQualityChoice.effectiveQuality(
                saved: "nometa",
                offered: [noMetadata, lowDataSaver],
                tierName: AddonClient.tierLow
            ),
            "saver"
        )
        // Standalone tokens ("min", "data", "saver") still match .low, while compound lossless phrases stay .lossless.
        XCTAssertEqual(AddonQualityChoice.matchTier(AddonClient.tierLow, options: [lowDataSaver]), "saver")
        XCTAssertNil(AddonQualityChoice.matchTier(AddonClient.tierHigh, options: [hiRes, max192]))
        XCTAssertEqual(AddonQualityChoice.matchTier(AddonClient.tierLossless, options: [hiRes]), "hires")
    }
}
