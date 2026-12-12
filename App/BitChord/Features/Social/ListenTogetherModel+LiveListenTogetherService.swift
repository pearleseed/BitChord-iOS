import BitChordCore
import Foundation
import InnerTube
import ListenTogether
import Observation

// MARK: - Live service

/// The party layer as the app has it: ``ListenTogetherSession`` for membership and state, the
/// client for health and the playhead, the store for the server address and nickname.
@MainActor
final class LiveListenTogetherService: ListenTogetherService {
    private let session: ListenTogetherSession
    let store: PartyServerStore
    private let accounts: YouTubeAccountManager
    private let urlSession: URLSession
    var client: PartyClient { session.client }

    init(
        session: ListenTogetherSession, store: PartyServerStore, accounts: YouTubeAccountManager,
        urlSession: URLSession = BitChordHTTP.session
    ) {
        self.session = session
        self.store = store
        self.accounts = accounts
        self.urlSession = urlSession
    }

    convenience init(app: AppModel) {
        self.init(
            session: app.listenTogether, store: app.partyStore, accounts: app.accounts, urlSession: BitChordHTTP.session
        )
    }

    var state: PartySessionState { session.state }
    var activity: [PartyActivity] { session.activity }
    var signedIn: Bool { accounts.isSignedIn }
    var myAvatarUrl: String? { accounts.account?.thumbnailUrl }
    var defaultServer: String { store.defaultServer }
    var customServer: String { store.customServer }
    var nickname: String { store.nickname }
    func setNickname(_ value: String) { store.setNickname(value) }

    func hasServer() async -> Bool { await client.hasServer }
    func serverConnection() async -> PartyServerConnectionState { await client.serverConnection }
    func activePartyServer() async -> String? { await client.activePartyServer }
    func effectiveIdleServer() async -> String { await client.effectiveIdleServer }
    func refreshServerHealth() async { await client.setScreenActive(true) }
    func ensureConnected() async {
        session.start()
        await client.ensureConnected()
    }
    func partyPositionMs() async -> Int64? { await client.partyPositionMs() }

    func preview(code: String, server: String?) async -> Result<PartyPreview, PartyClientError> {
        await session.preview(code: code, server: server)
    }

    func createParty(nickname: String, maxMembers: Int) async -> Result<String, PartyClientError> {
        await session.createParty(nickname: nickname, maxMembers: maxMembers)
    }

    func joinParty(code: String, nickname: String) async -> Result<String, PartyClientError> {
        await session.joinParty(code: code, nickname: nickname)
    }

    func switchParty(server: String, code: String, nickname: String) async -> PartySwitchResult {
        await session.switchParty(server: server, code: code, nickname: nickname)
    }

    func leaveParty() async { await session.leaveParty() }
    func kick(memberId: String) {
        guard let member = session.members.first(where: { $0.memberId == memberId }) else { return }
        session.kick(member)
    }
    func setHostOnlyControl(_ enabled: Bool) { session.setHostOnlyControl(enabled) }
    func setMaxMembers(_ value: Int) { session.setMaxMembers(value) }

    func setCustomServer(_ normalizedUrl: String) async -> PartyServerConnectionState {
        if normalizedUrl.isEmpty {
            // Back to the built-in server: the client's setter takes canonical URLs only.
            store.setCustomServer("")
            await client.refreshServerHealth()
            return await client.serverConnection
        }
        return await client.setCustomServerUrl(normalizedUrl)
    }

    /// PartyServerEditor.kt's Test: `GET /healthz`, 8 s, and the body has to say `"ok":true`.
    /// Longer than the background check, because this one was asked for and is being watched.
    func probe(_ normalizedUrl: String) async -> PartyProbeResult {
        await PartyHealthProbe.probe(normalizedUrl, defaultServer: store.defaultServer, session: urlSession)
    }
}

/// The Test button's health check (`probeHealthWithLatency` with the editor's 8 s timeout). The
/// client's own probe is internal to the module, so the editor makes the same request here.
enum PartyHealthProbe {
    static let timeout: TimeInterval = 8

    static func probe(_ server: String, defaultServer: String, session: URLSession) async -> PartyProbeResult {
        let base = PartyServerConfig.resolveHttpBase(server, defaultServer: defaultServer)
        guard !base.isEmpty, let url = URL(string: "\(base)/healthz") else { return PartyProbeResult(isOnline: false) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        let start = ContinuousClock.now
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                String(data: data, encoding: .utf8)?.contains("\"ok\":true") == true
            else { return PartyProbeResult(isOnline: false) }
            let elapsed = ContinuousClock.now - start
            let milliseconds =
                elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000
            return PartyProbeResult(isOnline: true, latencyMs: max(0, milliseconds))
        } catch {
            return PartyProbeResult(isOnline: false)
        }
    }
}
