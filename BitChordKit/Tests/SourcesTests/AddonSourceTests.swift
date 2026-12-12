import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

/// A tiny addon server over `URLProtocolStub`: per-path answers set by each test, 404 for anything
/// else, and every request recorded — the same shape as Android's MockWebServer dispatcher.
final class FakeAddonServer: @unchecked Sendable {
    static let base = "https://addon.test"
    let stub = URLProtocolStub()
    private let lock = NSLock()
    private var routes: [String: URLProtocolStub.Response] = [:]
    private var responders: [String: URLProtocolStub.Responder] = [:]

    init() {
        stub.register(
            matching: { _ in true },
            { [weak self] request in
                guard let self, let url = request.url else { return .status(404) }
                let key = (url.host() ?? "") + url.path(percentEncoded: true)
                let path = url.path(percentEncoded: true)
                if let responder = self.lock.withLock({
                    self.responders[key] ?? (url.host() == "addon.test" ? self.responders[path] : nil)
                }) {
                    return try responder(request)
                }
                return self.lock.withLock { self.routes[key] ?? (url.host() == "addon.test" ? self.routes[path] : nil) }
                    ?? .status(404)
            })
    }

    /// `path` on the addon, or `host/path` for another server (a CDN, a manifest host).
    func route(_ path: String, _ response: URLProtocolStub.Response) {
        lock.withLock { routes[path] = response }
    }

    func route(_ path: String, _ responder: @escaping URLProtocolStub.Responder) {
        lock.withLock { responders[path] = responder }
    }

    func requests(to path: String) -> [URLRequest] {
        stub.requests.filter { $0.url?.host() == "addon.test" && $0.url?.path(percentEncoded: true) == path }
    }

    /// Query item `name` of the first request to `path`.
    func query(_ name: String, of path: String) -> String? {
        guard let url = requests(to: path).first?.url else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

/// The addon protocol end to end: what BitChord puts on the wire and what it does with what comes
/// back. Ported from Android's AddonSourceTest (which ran a real MockWebServer); every payload in
/// the "real addon" section is the verbatim capture from a live multi-backend addon (Sept 2026).
/// iOS-specific: DASH answers are converted (see `DashToHLSTests` for the conversion itself).
final class AddonSourceTests: XCTestCase {
    var server: FakeAddonServer!
    var manifestDirectory: URL!
    let codecs = DeviceCodecs.fixed(true)
    let atmosSetting = LockedBox(true)

    override func setUpWithError() throws {
        server = FakeAddonServer()
        manifestDirectory = try makeTemporaryDirectory()
    }

}

extension AddonSourceTests {

    func environment() -> SourceEnvironment {
        let setting = atmosSetting
        return SourceEnvironment(
            session: server.stub.makeSession(),
            deviceCodecs: codecs,
            dolbyAtmosEnabled: { setting.value },
            manifestFiles: SourceManifestFiles(directory: manifestDirectory)
        )
    }

    private func config() -> SourceConfig { SourceConfig(kind: .addon, baseUrl: FakeAddonServer.base) }
    func source() -> AddonSource { AddonSource(config: config(), environment: environment()) }
    func manifest() -> URLProtocolStub.Response {
        .json(#"{"id":"com.test.addon","name":"Test Addon","version":"2.1.0","resources":["search","stream"]}"#)
    }

    // MARK: URL handling

    /// Numbers from an add-on or a module, as JSON numbers or numeric strings ("inf",
    /// "1e300"), went straight into `Int(...)`, which traps on infinity and past Int's range.
    func testHostileNumbersFromAnAddonOrModuleAreDroppedNotTrapped() throws {
        let decoder = JSONDecoder()
        let track = try decoder.decode(AddonTrack.self, from: Data(#"{"id":"t","duration":"1e300"}"#.utf8))
        XCTAssertNil(track.durationSec)
        for value in [#""inf""#, #""1e300""#, "1e300"] {
            let json = #"{"url":"https://x","sampleRate":\#(value),"bitDepth":\#(value),"bitrate":\#(value)}"#
            let stream = try decoder.decode(AddonStream.self, from: Data(json.utf8))
            XCTAssertNil(stream.sampleRateHz, value)
            XCTAssertNil(stream.bits, value)
            XCTAssertNil(stream.kbps, value)
            let module = try decoder.decode(ModuleStreamTrack.self, from: Data(#"{"sampleRate":\#(value)}"#.utf8))
            XCTAssertNil(module.sampleRate, value)
        }
        let label = try decoder.decode(
            AddonStream.self, from: Data(#"{"url":"https://x","quality":"999999999999999999999 kHz"}"#.utf8))
        XCTAssertNil(label.sampleRateHz)
    }

    func testNormalizeBaseAcceptsEveryFormOfTheAddressAUserMightPaste() {
        let expected = "https://addon.example.com"
        XCTAssertEqual(AddonClient.normalizeBase("https://addon.example.com"), expected)
        XCTAssertEqual(AddonClient.normalizeBase("https://addon.example.com/"), expected)
        XCTAssertEqual(AddonClient.normalizeBase("  https://addon.example.com//  "), expected)
        XCTAssertEqual(AddonClient.normalizeBase("https://addon.example.com/manifest.json"), expected)
        XCTAssertEqual(AddonClient.normalizeBase("https://addon.example.com/MANIFEST.JSON"), expected)
    }

    func testNormalizeBaseKeepsATokenBearingPathIntact() {
        XCTAssertEqual(
            AddonClient.normalizeBase("https://addon.example.com/abc123/manifest.json"),
            "https://addon.example.com/abc123")
    }

    /// The path is the credential, so the path is what a log line must not carry.
    func testRedactHidesTheTokenInThePathAndKeepsTheHost() {
        XCTAssertEqual(
            AddonClient.redact("https://addon.example.com/secret-token/stream/42"), "https://addon.example.com/***")
        XCTAssertEqual(AddonClient.redact("not a url"), "***")
    }

    // MARK: Manifest

    func testAWellFormedManifestReportsHealthyWithItsNameAndVersion() async {
        server.route("/manifest.json", manifest())
        let health = await source().health()
        XCTAssertEqual(health, .available(detail: "Test Addon v2.1.0"))
    }

    /// The string Android 1.8 sends, so an add-on's allow-list needs no change for this app.
    func testAnAddonIsSentAndroidsUserAgent() async {
        server.route("/manifest.json", manifest())
        _ = await source().health()
        let agent = server.requests(to: "/manifest.json").first?.value(forHTTPHeaderField: "User-Agent")
        XCTAssertEqual(agent, "BitChord/v1.8")
    }

    /// Rejected, not unreachable: retrying will never change it.
    func testAnAddonThatCannotBeSearchedIsRejectedNotMerelyUnreachable() async {
        server.route("/manifest.json", .json(#"{"id":"x","name":"X","resources":["stream"]}"#))
        let health = await source().health()
        guard case .rejected(let reason) = health else { return XCTFail("expected rejected, got \(health)") }
        XCTAssertTrue(reason.contains("needs search"))
    }

    func testAnAddonThatDeclaresSearchButNotStreamIsAccepted() async {
        server.route("/manifest.json", .json(#"{"id":"x","name":"X","resources":["search"]}"#))
        let health = await source().health()
        XCTAssertTrue(health.isOk)
    }

    func testAnAddonWithNoManifestIsHealthyWhenItsSearchEndpointAnswers() async {
        server.route("/search", .json(#"{"tracks":[{"id":"t1","title":"S","artist":"A"}]}"#))
        let health = await source().health()
        XCTAssertEqual(health, .available(detail: "No manifest · search works"))
    }

    func testAURLThatAnswersWithSomethingOtherThanAManifestIsRejected() async {
        server.route("/manifest.json", .json(#"{"hello":"world"}"#))
        guard case .rejected = await source().health() else { return XCTFail("expected rejected") }
    }

    /// The one 404 that is not a miss: no manifest means no addon here.
    func testNoManifestAtTheURLIsRejectedRatherThanReportedAsAMiss() async {
        guard case .rejected = await source().health() else { return XCTFail("expected rejected") }
    }

    func testAServerErrorReadsAsUnreachable() async {
        server.route("/manifest.json", .status(503))
        guard case .unreachable = await source().health() else { return XCTFail("expected unreachable") }
    }

    // MARK: Search

    func testSearchMapsRowsToSongsTaggedWithThisSource() async throws {
        server.route("/manifest.json", manifest())
        server.route(
            "/search",
            .json(
                """
                {"tracks":[
                  {"id":"t1","title":"Song One","artist":"Artist","album":"Album","duration":245,"artworkURL":\
                "https://cdn/x.jpg","format":"flac"},
                  {"id":"t2","title":"Song Two","artist":"Artist","duration":61,"format":"mp3"}
                ]}
                """))
        let config = config()
        let songs = try await AddonSource(config: config, environment: environment()).search("song", limit: 10)
        XCTAssertEqual(songs.count, 2)
        XCTAssertEqual(songs[0].title, "Song One")
        XCTAssertEqual(songs[0].albumName, "Album")
        XCTAssertEqual(songs[0].thumbnailUrl, "https://cdn/x.jpg")
        XCTAssertEqual(songs[0].durationText, "4:05")
        XCTAssertEqual(songs[0].sourceQuality, .lossless)
        XCTAssertEqual(songs[1].durationText, "1:01")
        XCTAssertEqual(songs[1].sourceQuality, .high)
        XCTAssertTrue(songs[0].videoId.hasPrefix("src:\(config.id)::"))
        XCTAssertTrue(songs[0].videoId.hasSuffix("::t1"))
    }

    func testSearchDropsRowsWithNoIdOrNoTitle() async throws {
        server.route("/manifest.json", manifest())
        server.route(
            "/search",
            .json(#"{"tracks":[{"id":"","title":"No id"},{"id":"t","title":""},{"id":"ok","title":"Fine"}]}"#))
        let songs = try await source().search("x", limit: 10)
        XCTAssertEqual(songs.map(\.title), ["Fine"])
    }

    func testSearchHonoursTheCallersLimit() async throws {
        server.route("/manifest.json", manifest())
        let rows = (1...20).map { #"{"id":"t\#($0)","title":"Song \#($0)","artist":"A"}"# }.joined(separator: ",")
        server.route("/search", .json(#"{"tracks":[\#(rows)]}"#))
        let songs = try await source().search("x", limit: 3)
        XCTAssertEqual(songs.count, 3)
    }

    func testAnUnreachableAddonReturnsNoResultsRatherThanThrowing() async throws {
        server.route("/manifest.json", manifest())
        let songs = try await source().search("x", limit: 5)
        XCTAssertTrue(songs.isEmpty)
    }

    func testManualRefreshAsksAgainAfterACachedEmptySearch() async throws {
        server.route("/manifest.json", manifest())
        server.route("/search", .json(#"{"tracks":[]}"#))
        let source = source()
        let first = try await source.search("song", limit: 5)
        XCTAssertTrue(first.isEmpty)
        server.route("/search", .json(#"{"tracks":[{"id":"recovered","title":"Song","artist":"Artist"}]}"#))
        let cached = try await source.search("song", limit: 5)
        XCTAssertTrue(cached.isEmpty, "the ordinary path still sees the cached empty answer")
        await source.clearCompletedTrackCalls()
        let refreshed = try await source.search("song", limit: 5)
        XCTAssertEqual(refreshed.map(\.title), ["Song"])
        XCTAssertEqual(server.requests(to: "/search").count, 2)
    }

    func testManualRefreshAsksAgainForACachedStreamURL() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/track", .json(#"{"url":"https://cdn.test/old.flac","codec":"flac"}"#))
        let source = source()
        let first = try await source.stream(trackId: "track", tier: .lossless)
        XCTAssertEqual(first?.url.absoluteString, "https://cdn.test/old.flac")
        server.route("/stream/track", .json(#"{"url":"https://cdn.test/new.flac","codec":"flac"}"#))
        let cached = try await source.stream(trackId: "track", tier: .lossless)
        XCTAssertEqual(cached?.url.absoluteString, "https://cdn.test/old.flac")
        await source.clearCompletedTrackCalls()
        let refreshed = try await source.stream(trackId: "track", tier: .lossless)
        XCTAssertEqual(refreshed?.url.absoluteString, "https://cdn.test/new.flac")
        XCTAssertEqual(server.requests(to: "/stream/track").count, 2)
    }

    // MARK: Settings passthrough

    /// Declared defaults travel; `quality` overrides its default and is negotiated against the
    /// options the addon enumerates.
    func testDeclaredSettingDefaultsTravelWithTheRequestAndQualityOverridesThem() async throws {
        server.route(
            "/manifest.json",
            .json(
                """
                {"id":"a","name":"A","resources":["search","stream","settings"],
                 "settings":[
                   {"key":"quality","type":"select","default":"normal","options":[{"value":"lossless"},{"value":\
                "high"},{"value":"normal"}]},
                   {"key":"region","type":"text","default":"US"},
                   {"key":"preferOpus","type":"toggle","default":true}
                 ]}
                """))
        server.route("/search", .json(#"{"tracks":[]}"#))
        _ = try await source().search("hello", limit: 5)
        XCTAssertEqual(server.query("q", of: "/search"), "hello")
        XCTAssertEqual(server.query("region", of: "/search"), "US")
        XCTAssertEqual(server.query("preferOpus", of: "/search"), "true")
        XCTAssertEqual(server.query("quality", of: "/search"), "lossless")
    }

    func testAnAddonThatEnumeratesNoOptionsIsSentTheTierVerbatim() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.flac"}"#))
        _ = try await source().stream(trackId: "t1", tier: .lossless)
        XCTAssertEqual(server.query("quality", of: "/stream/t1"), "LOSSLESS")
    }

    func testACappedRequestAsksForTheAddonsSmallTier() async throws {
        server.route("/manifest.json", manifest())
        server.route("/stream/t1", .json(#"{"url":"https://cdn.test/a.mp3"}"#))
        _ = try await source().stream(trackId: "t1", tier: .capped(kbps: 64))
        XCTAssertEqual(server.query("quality", of: "/stream/t1"), "LOW")
    }

    func testASearchBehindACappedRequestAsksTheAddonAtThatTier() async throws {
        server.route("/manifest.json", manifest())
        server.route("/search", .json(#"{"tracks":[]}"#))
        _ = try await source().search("x", limit: 5, waitForAll: false, tier: .capped(kbps: 64))
        XCTAssertEqual(server.query("quality", of: "/search"), "LOW")
    }

    func testASearchWithNoRequestBehindItStillAsksForLossless() async throws {
        server.route("/manifest.json", manifest())
        server.route("/search", .json(#"{"tracks":[]}"#))
        _ = try await source().search("x", limit: 5)
        XCTAssertEqual(server.query("quality", of: "/search"), "LOSSLESS")
    }

    /// A query with `+`, `&` and non-ASCII reaches the addon intact.
    func testTheQueryIsEncodedSoPunctuationSurvives() async throws {
        server.route("/manifest.json", manifest())
        server.route("/search", .json(#"{"tracks":[]}"#))
        _ = try await source().search("Rock & Roll + São Paulo", limit: 5)
        XCTAssertEqual(server.query("q", of: "/search"), "Rock & Roll + São Paulo")
    }
}
