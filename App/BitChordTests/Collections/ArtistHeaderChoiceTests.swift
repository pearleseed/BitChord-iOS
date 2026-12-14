import BitChordCore
import Canvas
import InnerTube
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class ArtistHeaderChoiceTests: XCTestCase {
    private static let signatureHost = "signatures.example.com"
    private static let appleHost = "amp-api.music.apple.com"

    override func tearDown() {
        StubHeaderURLProtocol.reset()
        super.tearDown()
    }

    func testLogoBeforeSignature() {
        XCTAssertEqual(ArtistHeaderChoice.artwork(logo: "logo", signature: "signature", optedIn: true), "logo")
    }

    func testArtworkPrefersTrimmedLogoAndGatedSignature() {
        XCTAssertEqual(
            ArtistHeaderChoice.artwork(
                logo: "  https://cdn.example/logo.png  ", signature: "https://sig.example/a.png", optedIn: true),
            "https://cdn.example/logo.png"
        )
        XCTAssertNil(
            ArtistHeaderChoice.artwork(logo: nil, signature: "https://sig.example/a.png", optedIn: false)
        )
        XCTAssertNil(
            ArtistHeaderChoice.artwork(logo: "   ", signature: "   ", optedIn: true)
        )
        XCTAssertEqual(
            ArtistHeaderChoice.artwork(logo: "  ", signature: " https://sig.example/a.png ", optedIn: true),
            "https://sig.example/a.png"
        )
    }

    func testOptedOutNeverQueriesSignatureService() async {
        var signatureRequests = 0
        let loader = ArtistHeaderLoader(
            catalogueLookup: { _, _ in ArtistHeaderMedia(photoURL: nil, logoURL: nil) },
            signatureLookup: { _, _, _ in
                signatureRequests += 1
                return "https://signatures.example.com/daft-punk.png"
            }
        )

        await loader.load(
            browseId: "UCartist",
            artistName: "Daft Punk",
            existingPhotoURL: "https://yt.example/photo.jpg",
            existingLogoURL: nil,
            signatureOptedIn: false,
            signatureAPIURL: "https://signatures.example.com/api"
        )

        XCTAssertEqual(signatureRequests, 0)
        XCTAssertNil(loader.signatureURL)
        XCTAssertNil(
            ArtistHeaderChoice.artwork(
                logo: loader.logoURL,
                signature: loader.signatureURL,
                optedIn: false
            )
        )
    }

    func testSignatureServiceQueriedOverHTTPSOnlyWhenOptedInAndMissingLogo() async {
        let session = makeStubSession()
        StubHeaderURLProtocol.reply(
            host: Self.signatureHost,
            path: "/v1/signature",
            json: #"{"signatureUrl":"https://cdn.signatures.example.com/daft-punk.png"}"#
        )

        let loader = ArtistHeaderLoader(
            session: session,
            catalogueLookup: { _, _ in ArtistHeaderMedia(photoURL: nil, logoURL: nil) }
        )

        await loader.load(
            browseId: "UCartist",
            artistName: "Daft Punk",
            existingPhotoURL: "https://yt.example/photo.jpg",
            existingLogoURL: nil,
            signatureOptedIn: true,
            signatureAPIURL: "https://signatures.example.com/v1/signature"
        )

        XCTAssertEqual(loader.signatureURL, "https://cdn.signatures.example.com/daft-punk.png")
        XCTAssertEqual(
            ArtistHeaderChoice.artwork(
                logo: loader.logoURL,
                signature: loader.signatureURL,
                optedIn: true
            ),
            "https://cdn.signatures.example.com/daft-punk.png"
        )
        let requests = StubHeaderURLProtocol.recordedRequests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertTrue(requests.first?.url?.absoluteString.contains("Daft") == true)

        // When a catalogue logo already exists, the signature service must not be asked.
        StubHeaderURLProtocol.reset()
        await loader.load(
            browseId: "UCartist",
            artistName: "Daft Punk",
            existingPhotoURL: "https://yt.example/photo.jpg",
            existingLogoURL: "https://yt.example/logo.png",
            signatureOptedIn: true,
            signatureAPIURL: "https://signatures.example.com/v1/signature"
        )
        XCTAssertEqual(StubHeaderURLProtocol.recordedRequests().count, 0)
        XCTAssertEqual(
            ArtistHeaderChoice.artwork(
                logo: loader.logoURL,
                signature: loader.signatureURL,
                optedIn: true
            ),
            "https://yt.example/logo.png"
        )
    }

    func testCataloguePhotographyPreferenceAndFallback() async {
        XCTAssertEqual(
            ArtistHeaderChoice.photo(
                primary: " https://yt.example/primary.jpg ",
                catalogueFallback: "https://apple.example/fallback.jpg"
            ),
            "https://yt.example/primary.jpg"
        )
        XCTAssertEqual(
            ArtistHeaderChoice.photo(
                primary: "  ",
                catalogueFallback: " https://apple.example/fallback.jpg "
            ),
            "https://apple.example/fallback.jpg"
        )
        XCTAssertNil(ArtistHeaderChoice.photo(primary: nil, catalogueFallback: ""))

        // Primary photo + existing logo present -> catalogue lookup is skipped.
        var catalogueLookups = 0
        let skipLoader = ArtistHeaderLoader(
            catalogueLookup: { _, _ in
                catalogueLookups += 1
                return ArtistHeaderMedia(
                    photoURL: "https://apple.example/fallback.jpg",
                    logoURL: "https://apple.example/logo.png"
                )
            },
            signatureLookup: { _, _, _ in nil }
        )
        await skipLoader.load(
            browseId: "UC1",
            artistName: "Daft Punk",
            existingPhotoURL: "https://yt.example/primary.jpg",
            existingLogoURL: "https://yt.example/logo.png",
            signatureOptedIn: false,
            signatureAPIURL: ""
        )
        XCTAssertEqual(catalogueLookups, 0)
        XCTAssertEqual(
            ArtistHeaderChoice.photo(
                primary: "https://yt.example/primary.jpg", catalogueFallback: skipLoader.cataloguePhotoURL),
            "https://yt.example/primary.jpg"
        )

        // Primary photo present, logo missing -> catalogue lookup still runs to check for a title
        // logo, keeps primary photo, and suppresses opted-in signature API when a logo is found.
        var logoLookupCount = 0
        var signatureLookupCount = 0
        let logoCheckLoader = ArtistHeaderLoader(
            catalogueLookup: { _, _ in
                logoLookupCount += 1
                return ArtistHeaderMedia(
                    photoURL: "https://apple.example/fallback.jpg",
                    logoURL: "https://apple.example/title-logo.png"
                )
            },
            signatureLookup: { _, _, _ in
                signatureLookupCount += 1
                return "https://signatures.example.com/sig.png"
            }
        )
        await logoCheckLoader.load(
            browseId: "UC1",
            artistName: "Daft Punk",
            existingPhotoURL: "https://yt.example/primary.jpg",
            existingLogoURL: nil,
            signatureOptedIn: true,
            signatureAPIURL: "https://signatures.example.com/api"
        )
        XCTAssertEqual(logoLookupCount, 1)
        XCTAssertEqual(signatureLookupCount, 0)
        XCTAssertEqual(
            ArtistHeaderChoice.photo(
                primary: "https://yt.example/primary.jpg", catalogueFallback: logoCheckLoader.cataloguePhotoURL),
            "https://yt.example/primary.jpg"
        )
        XCTAssertEqual(
            ArtistHeaderChoice.artwork(
                logo: logoCheckLoader.logoURL, signature: logoCheckLoader.signatureURL, optedIn: true),
            "https://apple.example/title-logo.png"
        )

        // Primary photo missing -> Apple catalogue lookup resolves photo (and logo if present).
        let session = makeStubSession()
        let tokenStore = CanvasAppleTokenStore(session: session)
        let headerB64 = Data(#"{"alg":"ES256","kid":"WebPlayKid"}"#.utf8)
            .base64EncodedString().replacingOccurrences(of: "=", with: "")
        let payloadB64 = Data(#"{"iss":"AMPWebPlay","exp":4102444800}"#.utf8)
            .base64EncodedString().replacingOccurrences(of: "=", with: "")
        let jwt = "\(headerB64).\(payloadB64).sig"
        StubHeaderURLProtocol.reply(
            host: "music.apple.com",
            path: "/us/browse",
            json: #"<script src="/assets/index-stub.js"></script>"#,
            contentType: "text/html"
        )
        StubHeaderURLProtocol.reply(
            host: "music.apple.com",
            path: "/assets/index-stub.js",
            json: "const t=\"\(jwt)\";",
            contentType: "application/javascript"
        )
        StubHeaderURLProtocol.reply(
            host: Self.appleHost,
            path: "/v1/catalog/us/search",
            json: """
                {
                  "results": {
                    "artists": {
                      "data": [
                        {
                          "id": "5468295",
                          "attributes": {
                            "name": "Daft Punk",
                            "editorialArtwork": {
                              "centeredFullScreenBackground": {
                                "url": "https://is1-ssl.mzstatic.com/image/thumb/artist/{w}x{h}sr.jpg"
                              },
                              "titleLogo": {
                                "url": "https://is1-ssl.mzstatic.com/image/thumb/logo/{w}x{h}bb.png"
                              }
                            }
                          }
                        }
                      ]
                    }
                  }
                }
                """
        )

        let appleLoader = ArtistHeaderLoader(
            session: session,
            appleTokens: tokenStore,
            storefront: "us"
        )
        await appleLoader.load(
            browseId: "UC1",
            artistName: "Daft Punk",
            existingPhotoURL: nil,
            signatureOptedIn: false,
            signatureAPIURL: ""
        )
        XCTAssertEqual(
            appleLoader.cataloguePhotoURL,
            "https://is1-ssl.mzstatic.com/image/thumb/artist/1200x1200sr.jpg"
        )
        XCTAssertEqual(
            appleLoader.logoURL,
            "https://is1-ssl.mzstatic.com/image/thumb/logo/1200x1200bb.png"
        )
    }

    func testStaleArtistLoadIsCancelledAndDiscarded() async {
        var artistAContinuation: CheckedContinuation<ArtistHeaderMedia, Never>?
        var artistASigCalled = false

        let loader = ArtistHeaderLoader(
            catalogueLookup: { _, browseId in
                if browseId == "UC_A" {
                    return await withCheckedContinuation { continuation in
                        artistAContinuation = continuation
                    }
                }
                return ArtistHeaderMedia(
                    photoURL: "https://apple.example/artistB.jpg",
                    logoURL: "https://apple.example/logoB.png"
                )
            },
            signatureLookup: { _, _, browseId in
                if browseId == "UC_A" { artistASigCalled = true }
                return nil
            }
        )

        let taskA = Task {
            await loader.load(
                browseId: "UC_A",
                artistName: "Artist A",
                existingPhotoURL: nil,
                signatureOptedIn: true,
                signatureAPIURL: "https://signatures.example.com/api"
            )
        }
        await waitUntil("artist A catalogue fetch started") { artistAContinuation != nil }

        let taskB = Task {
            await loader.load(
                browseId: "UC_B",
                artistName: "Artist B",
                existingPhotoURL: nil,
                signatureOptedIn: true,
                signatureAPIURL: "https://signatures.example.com/api"
            )
        }
        await taskB.value

        XCTAssertEqual(loader.activeBrowseId, "UC_B")
        XCTAssertEqual(loader.cataloguePhotoURL, "https://apple.example/artistB.jpg")
        XCTAssertEqual(loader.logoURL, "https://apple.example/logoB.png")

        // Now release artist A's late response; it must be discarded completely.
        artistAContinuation?.resume(
            returning: ArtistHeaderMedia(
                photoURL: "https://apple.example/artistA.jpg",
                logoURL: nil
            )
        )
        await taskA.value

        XCTAssertFalse(artistASigCalled)
        XCTAssertEqual(loader.activeBrowseId, "UC_B")
        XCTAssertEqual(loader.cataloguePhotoURL, "https://apple.example/artistB.jpg")
        XCTAssertEqual(loader.logoURL, "https://apple.example/logoB.png")
        XCTAssertNil(loader.signatureURL)
    }

    func testOfflineAndAccessibilityModesAlwaysPreserveArtistName() async throws {
        await enableAccessibilityTree()

        // Offline / failing artist load keeps seed title readable.
        let offlineService = FakeCollectionsService()
        let (offlineModel, _, _) = makeCollectionsTestModel(self, service: offlineService)
        let seed = BrowseItem(
            browseId: "UCoffline",
            title: "Offline Artist",
            subtitle: "",
            thumbnailUrl: nil,
            type: .artist
        )
        let offlineHost = await host(
            ArtistScreen(browseId: "UCoffline", seed: seed),
            model: offlineModel,
            inNavigation: false,
            inScene: true,
            settle: 0.6
        )
        await waitUntil("offline artist title rendered") {
            offlineHost.view.renderedLabels.contains("Offline Artist")
        }
        XCTAssertTrue(
            offlineHost.view.renderedLabels.contains("Offline Artist"),
            "Readable artist title missing in offline mode: \(offlineHost.view.renderedLabels)"
        )
        let titleElement = offlineHost.view.element(labelContaining: "Offline Artist")
        XCTAssertNotNil(titleElement)
        XCTAssertTrue(titleElement?.accessibilityTraits.contains(.header) == true)

        // Accessibility size + rotation keeps readable title while normal size renders the artwork.
        let onlineService = FakeCollectionsService()
        onlineService.artistPages[CollectionsFixtures.artistId] = CollectionsFixtures.artistPage
        let (onlineModel, _, _) = makeCollectionsTestModel(self, service: onlineService)
        onlineModel.settings.artistSignatureEnabled = true
        onlineModel.settings.artistSignatureApiUrl = "https://signatures.example.com/api"

        let logoURLString = "https://apple.example/daft-logo.png"
        let logoURL = try XCTUnwrap(URL(string: logoURLString))
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
        let stubLogo = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        ArtworkImageCache.shared.seedMemory(stubLogo, for: logoURL, pixels: ArtworkSize.header)
        addTeardownBlock {
            ArtworkImageCache.shared.removeMemory(for: logoURL, pixels: ArtworkSize.header)
        }

        let normalLoader = ArtistHeaderLoader(
            catalogueLookup: { _, _ in
                ArtistHeaderMedia(photoURL: nil, logoURL: logoURLString)
            },
            signatureLookup: { _, _, _ in "https://signatures.example.com/daft.png" }
        )
        let normalView = ArtistScreen(
            browseId: CollectionsFixtures.artistId,
            seed: nil,
            headerLoader: normalLoader
        )
        .environment(\.dynamicTypeSize, .large)
        let normalHost = await host(normalView, model: onlineModel, inNavigation: false, inScene: true, settle: 0.6)
        await waitUntil("header artwork identifier rendered at normal size") {
            Self.allAccessibilityIdentifiers(in: normalHost.view).contains("detail.titleArtwork")
        }
        let normalIds = Self.allAccessibilityIdentifiers(in: normalHost.view)
        XCTAssertTrue(normalIds.contains("detail.titleArtwork"), "Expected artwork at .large, got: \(normalIds)")
        XCTAssertFalse(normalIds.contains("detail.title"), "Text fallback should hide while artwork is displayed")

        let a11yLoader = ArtistHeaderLoader(
            catalogueLookup: { _, _ in
                ArtistHeaderMedia(photoURL: nil, logoURL: logoURLString)
            },
            signatureLookup: { _, _, _ in "https://signatures.example.com/daft.png" }
        )
        let a11yView = ArtistScreen(
            browseId: CollectionsFixtures.artistId,
            seed: nil,
            headerLoader: a11yLoader
        )
        .environment(\.dynamicTypeSize, .accessibility3)

        let a11yHost = await host(a11yView, model: onlineModel, inNavigation: false, inScene: true, settle: 0.6)
        await waitUntil("readable artist title rendered at accessibility3") {
            a11yHost.view.renderedLabels.contains("Daft Punk")
                && Self.allAccessibilityIdentifiers(in: a11yHost.view).contains("detail.title")
        }
        let a11yIds = Self.allAccessibilityIdentifiers(in: a11yHost.view)
        XCTAssertTrue(
            a11yHost.view.renderedLabels.contains("Daft Punk"),
            "Readable artist title missing in accessibility mode: \(a11yHost.view.renderedLabels)"
        )
        XCTAssertTrue(a11yIds.contains("detail.title"), "Expected readable Text fallback, got: \(a11yIds)")
        XCTAssertFalse(
            a11yIds.contains("detail.titleArtwork"),
            "Logo/signature artwork should yield to readable text at accessibility sizes"
        )

        // Simulate landscape rotation with accessibility text size.
        a11yHost.view.frame = CGRect(x: 0, y: 0, width: 852, height: 393)
        a11yHost.view.setNeedsLayout()
        a11yHost.view.layoutIfNeeded()
        XCTAssertGreaterThan(a11yHost.view.bounds.width, a11yHost.view.bounds.height)
    }

    func testSignatureRequestURLPercentEncodesReservedCharactersInTemplate() throws {
        let queryTemplate = try XCTUnwrap(URL(string: "https://signatures.example.com/artist?name={artist}&fmt=png"))
        let simonURL = try XCTUnwrap(
            ArtistHeaderLoader.signatureRequestURL(endpoint: queryTemplate, artistName: "Simon & Garfunkel")
        )
        XCTAssertTrue(
            simonURL.absoluteString.contains("name=Simon%20%26%20Garfunkel&fmt=png"),
            "Unexpected query template encoding: \(simonURL.absoluteString)"
        )
        let simonItems = URLComponents(url: simonURL, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(simonItems?.first(where: { $0.name == "name" })?.value, "Simon & Garfunkel")
        XCTAssertEqual(simonItems?.first(where: { $0.name == "fmt" })?.value, "png")

        let pathTemplate = try XCTUnwrap(URL(string: "https://signatures.example.com/v1/{artist}/signature"))
        let acdcURL = try XCTUnwrap(
            ArtistHeaderLoader.signatureRequestURL(endpoint: pathTemplate, artistName: "AC/DC")
        )
        XCTAssertEqual(acdcURL.absoluteString, "https://signatures.example.com/v1/AC%2FDC/signature")

        let encodedTemplate = try XCTUnwrap(URL(string: "https://signatures.example.com/v1/%7Bartist%7D/logo"))
        let questionURL = try XCTUnwrap(
            ArtistHeaderLoader.signatureRequestURL(endpoint: encodedTemplate, artistName: "Q?uestion+1")
        )
        XCTAssertEqual(questionURL.absoluteString, "https://signatures.example.com/v1/Q%3Fuestion%2B1/logo")
    }

    func testSignatureAPIURLValidationAndClear() {
        XCTAssertEqual(
            ArtistHeaderChoice.validatedEndpointURL("  https://signatures.example.com/v1/artist  ")?.absoluteString,
            "https://signatures.example.com/v1/artist"
        )
        XCTAssertNil(ArtistHeaderChoice.validatedEndpointURL("http://signatures.example.com/v1/artist"))
        XCTAssertNil(ArtistHeaderChoice.validatedEndpointURL("ftp://signatures.example.com/v1/artist"))
        XCTAssertNil(ArtistHeaderChoice.validatedEndpointURL("https://"))
        XCTAssertNil(ArtistHeaderChoice.validatedEndpointURL("not a url"))
        XCTAssertNil(ArtistHeaderChoice.validatedEndpointURL("   "))

        let settings = makeSettingsTestSettings()
        var editor = SignatureApiEditorState(settings: settings)
        XCTAssertFalse(editor.enabled)
        XCTAssertEqual(editor.urlText, "")
        XCTAssertTrue(editor.canSave)

        editor.enabled = true
        editor.urlText = "http://insecure.example.com"
        XCTAssertFalse(editor.canSave)
        XCTAssertNotNil(editor.validationError)

        editor.urlText = " https://signatures.example.com/api "
        XCTAssertTrue(editor.canSave)
        XCTAssertNil(editor.validationError)
        XCTAssertTrue(editor.save(to: settings))
        XCTAssertTrue(settings.artistSignatureEnabled)
        XCTAssertEqual(settings.artistSignatureApiUrl, "https://signatures.example.com/api")

        editor.clear(in: settings)
        XCTAssertFalse(settings.artistSignatureEnabled)
        XCTAssertEqual(settings.artistSignatureApiUrl, "")
    }

    func testSignatureEditorSheetRendersAndArtistScreenSwitchesBrowseId() async {
        let settings = makeSettingsTestSettings()
        settings.artistSignatureEnabled = true
        settings.artistSignatureApiUrl = "https://signatures.example.com/api"
        let app = makeSettingsTestApp(settings: settings)
        for mode in [ColorScheme.dark, .light] {
            settingsHostAndLayOut(
                SignatureApiEditorSheet()
                    .settingsTestEnvironment(app)
                    .preferredColorScheme(mode)
            )
        }

        let service = FakeCollectionsService()
        service.artistPages["UC_1"] = ArtistPage(
            songs: [CollectionsFixtures.song("s1", "First Song")],
            moreSongsBrowseId: nil,
            sections: [],
            name: "Artist One"
        )
        service.artistPages["UC_2"] = ArtistPage(
            songs: [CollectionsFixtures.song("s2", "Second Song")],
            moreSongsBrowseId: nil,
            sections: [],
            name: "Artist Two"
        )
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let loader = ArtistHeaderLoader(
            catalogueLookup: { _, _ in
                ArtistHeaderMedia(photoURL: nil, logoURL: nil)
            },
            signatureLookup: { _, _, _ in nil }
        )

        let controller = await host(
            ArtistScreen(browseId: "UC_1", seed: nil, headerLoader: loader),
            model: model,
            inNavigation: false
        )
        XCTAssertEqual(store.page("UC_1")?.title, "Artist One")
        XCTAssertEqual(loader.activeBrowseId, "UC_1")

        controller.rootView = AnyView(
            ArtistScreen(browseId: "UC_2", seed: nil, headerLoader: loader)
                .environment(model)
                .environment(model.router)
                .environment(model.player)
                .environment(model.settings)
                .environment(model.likeState)
                .environment(model.searchHistory)
        )
        await waitUntil("second artist loads") {
            store.page("UC_2")?.title == "Artist Two" && loader.activeBrowseId == "UC_2"
        }
        XCTAssertEqual(store.page("UC_2")?.title, "Artist Two")
        XCTAssertEqual(loader.activeBrowseId, "UC_2")
    }

    func testArtistScreenRejectsNonHTTPSHeaderArtworkURL() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.artistPages[CollectionsFixtures.artistId] = CollectionsFixtures.artistPage
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        model.settings.showDetailArtwork = true
        model.settings.artistSignatureEnabled = false

        let insecureURLString = "http://insecure.example/logo.png"
        let insecureURL = try XCTUnwrap(URL(string: insecureURLString))
        let stubLogo = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
        ArtworkImageCache.shared.seedMemory(stubLogo, for: insecureURL, pixels: ArtworkSize.header)
        addTeardownBlock {
            ArtworkImageCache.shared.removeMemory(for: insecureURL, pixels: ArtworkSize.header)
        }

        let loader = ArtistHeaderLoader(
            catalogueLookup: { _, _ in ArtistHeaderMedia(photoURL: nil, logoURL: insecureURLString) },
            signatureLookup: { _, _, _ in nil }
        )
        let hosted = await host(
            ArtistScreen(browseId: CollectionsFixtures.artistId, seed: nil, headerLoader: loader)
                .environment(\.dynamicTypeSize, .large),
            model: model,
            inNavigation: false,
            inScene: true,
            settle: 0.6
        )
        await waitUntil("fallback artist title rendered") {
            Self.allAccessibilityIdentifiers(in: hosted.view).contains("detail.title")
        }
        let ids = Self.allAccessibilityIdentifiers(in: hosted.view)
        XCTAssertTrue(ids.contains("detail.title"))
        XCTAssertFalse(ids.contains("detail.titleArtwork"))
    }

    private func makeStubSession() -> URLSession {
        let configuration = BitChordHTTP.makeConfiguration()
        configuration.protocolClasses = [StubHeaderURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private static func allAccessibilityIdentifiers(in root: UIView) -> Set<String> {
        var found = Set<String>()
        let selector = #selector(getter: UIView.accessibilityIdentifier)
        func walk(_ element: Any) {
            if let view = element as? UIView {
                if let id = view.accessibilityIdentifier, !id.isEmpty { found.insert(id) }
                view.subviews.forEach(walk)
            }
            if let object = element as? NSObject {
                if let id = (object as? UIAccessibilityIdentification)?.accessibilityIdentifier, !id.isEmpty {
                    found.insert(id)
                } else if object.responds(to: selector),
                    let id = object.perform(selector)?.takeUnretainedValue() as? String,
                    !id.isEmpty
                {
                    found.insert(id)
                }
                for child in object.accessibilityElements ?? [] { walk(child) }
            }
        }
        walk(root)
        return found
    }
}

private final class StubHeaderURLProtocol: URLProtocol {
    struct Reply {
        var status = 200
        var body: Data
        var contentType = "application/json"
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]
    nonisolated(unsafe) private static var requests: [URLRequest] = []

    static func reply(
        host: String, path: String, json: String, status: Int = 200, contentType: String = "application/json"
    ) {
        lock.withLock {
            replies[host + path] = Reply(status: status, body: Data(json.utf8), contentType: contentType)
        }
    }

    static func recordedRequests() -> [URLRequest] {
        lock.withLock { requests }
    }

    static func reset() {
        lock.withLock {
            replies = [:]
            requests = []
        }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let key = (url.host() ?? "") + url.path(percentEncoded: true)
        let reply =
            Self.lock.withLock {
                Self.requests.append(request)
                return Self.replies[key]
            } ?? Reply(status: 404, body: Data())
        let response = HTTPURLResponse(
            url: url,
            statusCode: reply.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": reply.contentType]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
