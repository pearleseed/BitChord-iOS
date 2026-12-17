import BitChordCore
import ListenTogether
import XCTest

@testable import BitChord

/// Verifies Share Extension handoff, 600-second inbox expiry, invite URL validation, and
/// confirmation-before-switch behavior (Phase 19 T04).
@MainActor
final class InviteDeliveryTests: XCTestCase {
    private let albumShare = URL(
        string: "https://music.youtube.com/playlist?list=OLAK5uy_kVyE3BHXL4Tzp7hVUbSgcUhOZpcj2GkpY&si=abc")!
    private let sharedTrackText = "Get Lucky - Daft Punk\nhttps://youtu.be/5NV6Rdv1a3I?si=x"

    private func makeIsolatedDefaults() throws -> UserDefaults {
        let suite = "bitchord.system.invite.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testConsumeOnce() async throws {
        let defaults = try makeIsolatedDefaults()
        let app = makeAppModel(self)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let albumHandoff = try XCTUnwrap(SharedLinkHandoff.appURL(link: albumShare, text: nil))
        let textHandoff = try XCTUnwrap(SharedLinkHandoff.appURL(link: nil, text: sharedTrackText))

        // 1. Successful Share Extension open leaves the App Group inbox empty.
        let openedDirectly = await SharedLinkHandoff.deliver(albumHandoff, open: { _ in true }, to: defaults, now: t0)
        XCTAssertTrue(openedDirectly)
        XCTAssertNil(SharedLinkHandoff.take(from: defaults, now: t0))
        XCTAssertFalse(SharedLinkInbox.shared.drain(defaults: defaults, model: app, now: t0))

        // 2. Refused launch saves the share; foregrounding at 599s delivers it once (album URL).
        let albumDeferred = await SharedLinkHandoff.deliver(
            albumHandoff, open: { _ in false }, to: defaults, now: t0)
        XCTAssertFalse(albumDeferred)
        let withinWindow = t0.addingTimeInterval(599)
        XCTAssertTrue(SharedLinkInbox.shared.drain(defaults: defaults, model: app, now: withinWindow))
        XCTAssertEqual(
            app.router.path(for: app.router.selectedTab).last,
            AppRoute.browse("VLOLAK5uy_kVyE3BHXL4Tzp7hVUbSgcUhOZpcj2GkpY"))
        XCTAssertFalse(
            SharedLinkInbox.shared.drain(defaults: defaults, model: app, now: withinWindow),
            "album share must only be delivered once")

        // Also verify shared text containing a youtu.be link delivers once within 599s.
        XCTAssertEqual(DeepLink.parse(textHandoff), .track(videoId: "5NV6Rdv1a3I"))
        let textDeferred = await SharedLinkHandoff.deliver(textHandoff, open: { _ in false }, to: defaults, now: t0)
        XCTAssertFalse(textDeferred)
        XCTAssertTrue(SharedLinkInbox.shared.drain(defaults: defaults, model: app, now: withinWindow))
        await waitUntil("shared text track starts playing and opens Now Playing") {
            app.player.currentSong?.videoId == "5NV6Rdv1a3I" && app.router.nowPlaying.isPresented
        }
        XCTAssertEqual(app.player.currentSong?.videoId, "5NV6Rdv1a3I")
        XCTAssertTrue(app.router.nowPlaying.isPresented)
        XCTAssertFalse(
            SharedLinkInbox.shared.drain(defaults: defaults, model: app, now: withinWindow),
            "shared text link must only be delivered once")

        // 3. Refused launch replayed at 601s expires, routes nothing, and clears the inbox.
        app.router.popToRoot()
        let expiredDeferred = await SharedLinkHandoff.deliver(
            albumHandoff, open: { _ in false }, to: defaults, now: t0)
        XCTAssertFalse(expiredDeferred)
        let pastWindow = t0.addingTimeInterval(601)
        XCTAssertFalse(SharedLinkInbox.shared.drain(defaults: defaults, model: app, now: pastWindow))
        XCTAssertTrue(app.router.path(for: app.router.selectedTab).isEmpty)
        XCTAssertFalse(
            SharedLinkInbox.shared.drain(defaults: defaults, model: app, now: t0),
            "expired share is cleared so an earlier clock later finds nothing")
    }

    func testInviteParsingInvalidHostsMalformedCodesAndSchemes() throws {
        // Valid invite shapes
        XCTAssertEqual(
            DeepLink.parse(try XCTUnwrap(URL(string: "bitchord://party/ABC123"))),
            .party(code: "ABC123", server: nil))
        XCTAssertEqual(
            DeepLink.parse(
                try XCTUnwrap(URL(string: "bitchord://party/ABC123?server=https%3A%2F%2Fparty.example.com"))),
            .party(code: "ABC123", server: "https://party.example.com"))
        XCTAssertEqual(
            DeepLink.parse(try XCTUnwrap(URL(string: "https://bitchord.kushagrasingh.in/invite/ABC123"))),
            .party(code: "ABC123", server: nil))

        // Rejected hosts, insecure scheme, and malformed codes
        let rejected = [
            "https://example.com/invite/ABC123",
            "http://bitchord.kushagrasingh.in/invite/ABC123",
            "https://bitchord.kushagrasingh.in/invite/ABC12",
            "https://bitchord.kushagrasingh.in/invite/ABC1234",
            "https://bitchord.kushagrasingh.in/invite/ABC123/",
            "https://bitchord.kushagrasingh.in/invite/ABC123/extra",
            "bitchord://party/ABC12",
            "bitchord://party/ABC1234",
            "bitchord://party/ABC123/extra"
        ]
        for raw in rejected {
            XCTAssertNil(JamInviteLink.parseInvite(raw), "expected JamInviteLink rejection for \(raw)")
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertNil(DeepLink.parse(url), "expected DeepLink rejection for \(raw)")
        }
    }

    func testPartyInviteRequiresConfirmationBeforeChangingParties() async throws {
        let router = AppRouter()
        let service = FakePartyService()
        let model = ListenTogetherModel(service: service)
        model.inviteDelay = .zero
        model.sheetDismissDelay = .zero

        // 1. Same-server invite while idle opens the preview/confirm sheet without joining.
        let sameServerLink = try XCTUnwrap(
            DeepLink.parse(try XCTUnwrap(URL(string: "https://bitchord.kushagrasingh.in/invite/ABC123"))))
        router.handle(sameServerLink, player: nil) { _ in nil }
        XCTAssertEqual(router.path(for: router.selectedTab).last, .listenTogether)
        let firstInvite = try XCTUnwrap(router.pendingPartyInvite)

        let firstConsumed = await model.handleInvite(code: firstInvite.code, server: firstInvite.server)
        XCTAssertTrue(firstConsumed)
        XCTAssertNil(model.pendingServerSwitch)
        XCTAssertEqual(service.previews.map(\.code), ["ABC123"])
        XCTAssertTrue(service.joins.isEmpty)
        XCTAssertTrue(service.switches.isEmpty)
        guard case .confirm(let preview, let server)? = model.sheet else {
            return XCTFail("expected confirmation sheet for same-server invite")
        }
        XCTAssertEqual(preview.code, "ABC123")
        XCTAssertNil(server)
        model.sheetDismissed()

        // 2. Same-server invite while already in a party still requires confirmation before switching.
        service.state = FakePartyService.party(code: "OLD111", host: false)
        service.active = service.defaultServer
        service.previewResult = .success(
            PartyPreview(code: "XYZ789", hostName: "Other", memberCount: 3, maxMembers: 5))
        let inPartySameServer = try XCTUnwrap(
            DeepLink.parse(try XCTUnwrap(URL(string: "bitchord://party/XYZ789"))))
        router.handle(inPartySameServer, player: nil) { _ in nil }
        let secondInvite = try XCTUnwrap(router.pendingPartyInvite)

        let secondConsumed = await model.handleInvite(code: secondInvite.code, server: secondInvite.server)
        XCTAssertTrue(secondConsumed)
        XCTAssertNil(model.pendingServerSwitch)
        XCTAssertEqual(service.previews.last?.code, "XYZ789")
        XCTAssertEqual(model.state.code, "OLD111", "must remain in current party until user confirms")
        XCTAssertTrue(service.switches.isEmpty)
        XCTAssertTrue(service.joins.isEmpty)
        guard case .confirm(let switchPreview, _)? = model.sheet else {
            return XCTFail("expected confirmation sheet before switching parties on same server")
        }
        XCTAssertEqual(switchPreview.code, "XYZ789")
        model.sheetDismissed()

        // 3. Different-server invite while already in a party surfaces server-switch consent first,
        //    and accepting consent still opens the confirm sheet without auto-switching parties.
        let otherServerLink = try XCTUnwrap(
            DeepLink.parse(
                try XCTUnwrap(URL(string: "bitchord://party/NEW999?server=https%3A%2F%2Fparty.friend.example"))))
        router.handle(otherServerLink, player: nil) { _ in nil }
        let thirdInvite = try XCTUnwrap(router.pendingPartyInvite)

        let previewCountBefore = service.previews.count
        let thirdConsumed = await model.handleInvite(code: thirdInvite.code, server: thirdInvite.server)
        XCTAssertTrue(thirdConsumed)
        XCTAssertEqual(
            model.pendingServerSwitch,
            PendingServerSwitch(code: "NEW999", server: "https://party.friend.example"))
        XCTAssertEqual(service.previews.count, previewCountBefore, "must ask consent before contacting another server")
        XCTAssertEqual(model.state.code, "OLD111")
        XCTAssertTrue(service.switches.isEmpty)
        XCTAssertTrue(service.joins.isEmpty)

        service.previewResult = .success(
            PartyPreview(code: "NEW999", hostName: "Friend", memberCount: 2, maxMembers: 4))
        await model.acceptServerSwitch()
        XCTAssertNil(model.pendingServerSwitch)
        XCTAssertEqual(model.state.code, "OLD111", "accepting server switch opens confirm sheet, does not auto-switch")
        XCTAssertTrue(service.switches.isEmpty)
        XCTAssertTrue(service.joins.isEmpty)
        guard case .confirm(let otherPreview, let otherServer)? = model.sheet else {
            return XCTFail("expected confirmation sheet after accepting server switch")
        }
        XCTAssertEqual(otherPreview.code, "NEW999")
        XCTAssertEqual(otherServer, "https://party.friend.example")
    }
}
