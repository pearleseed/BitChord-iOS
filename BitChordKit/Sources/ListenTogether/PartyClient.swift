import BitChordCore
import Foundation

/// A refusal from the server, carrying the machine-readable half.
/// (Ports `ListenTogether.PartyException`.)
public struct PartyClientError: Error, Hashable, Sendable {
    public var code: String
    public var message: String
    public var statusCode: Int?

    public init(code: String, message: String, statusCode: Int? = nil) {
        self.code = code
        self.message = message
        self.statusCode = statusCode
    }

    /// What the listener is told when the transport fails.
    public var displayMessage: String {
        code == "__transport__" ? "Couldn’t reach the party server." : message
    }

    public static func transport(_ error: Error) -> PartyClientError {
        PartyClientError(code: "__transport__", message: error.localizedDescription)
    }
}

public enum PartySwitchResult: Hashable, Sendable {
    case success(partyCode: String)
    case targetFailedRecovered(partyCode: String, targetError: String)
    case targetFailedNoParty(targetError: String)
}

/// Listen together: one party, shared by up to five signed-in devices.
///
/// The whole client half of the feature — membership, the socket, the clock, and the
/// controls any member may send. It does **not** touch the player. What it publishes
/// instead is the session state, from which `PartySessionState/positionMs(serverNowMs:)`
/// answers where this device ought to be right now, on its own clock.
/// `PartySyncCoordinator` is what binds that to the player, and it lives outside this
/// actor, because everything above that line is testable and everything below it is not.
///
/// Backgrounding, the screen going off, a tunnel, a handover — none of those end a party;
/// the reconnect loop below exists for exactly that. The membership outlives the socket
/// (the server holds the slot through its 45 s grace period), so reconnecting is invisible
/// to everyone else, and the clock is re-sampled on arrival rather than trusted across
/// the gap. The app calls `noteResumed()` when it comes back; a socket kept alive by
/// background audio needs nothing. (Ports `ListenTogether` in
/// `data/listentogether/ListenTogether.kt`, over `URLSessionWebSocketTask` per PORTING.md §5.)
public actor PartyClient {
    static let logCategory = "ListenTogether"

    let store: PartyServerStore
    let session: URLSession
    let clock: PartyServerClock
    let identityProvider: (any PartyIdentityProvider)?
    let monotonicMs: @Sendable () -> Int64
    let decoder: JSONDecoder
    let encoder: JSONEncoder

    var storedState = PartySessionState()
    private var _activity: [PartyActivity] = []
    private var _connectionState: PartyServerConnectionState = .checking
    var storedIdleServer: String
    var storedAwaitingStart = false

    var token: String?
    var activeServerBase: String?
    var socketTask: Task<Void, Never>?
    var webSocket: URLSessionWebSocketTask?
    var lastControlSend: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<PartySessionState>.Continuation] = [:]
    /// False in offline tests: membership commits without opening a socket.
    var socketEnabled = true

    /// - Parameters:
    ///   - identityProvider: nil in tests that pass identities explicitly.
    public init(
        store: PartyServerStore,
        urlSession: URLSession = BitChordHTTP.session,
        clock: PartyServerClock = PartyServerClock(),
        identityProvider: (any PartyIdentityProvider)? = nil,
        monotonicMs: @escaping @Sendable () -> Int64 = PartyServerClock.systemMonotonicMs
    ) {
        self.store = store
        self.session = urlSession
        self.clock = clock
        self.identityProvider = identityProvider
        self.monotonicMs = monotonicMs
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
        self.storedIdleServer = store.customServer.isEmpty ? store.defaultServer : store.customServer
    }

    /// Observes outbound controls without a socket (offline sync tests).
    var controlSinkForTesting: (@Sendable (PartyControlMessage) -> Void)?

}

extension PartyClient {

    // MARK: - Observed state

    public var state: PartySessionState { storedState }
    public var activity: [PartyActivity] { _activity }
    public var serverConnection: PartyServerConnectionState { _connectionState }
    public var effectiveIdleServer: String { storedIdleServer }
    public var activePartyServer: String? { activeServerBase }

    /// Whether idle operations are currently falling back to the default server.
    public var isUsingDefaultFallback: Bool {
        let configured = store.customServer
        return !configured.isEmpty
            && storedIdleServer == store.defaultServer
            && configured != store.defaultServer
    }

    public var hasServer: Bool { !storedIdleServer.isEmpty }

    /// A resume this device has accepted but is not allowed to perform yet. Written only by
    /// the sync engine, which owns the wait; held here because the player screen is the only
    /// thing that needs to see it and the player itself is not something the UI can reach.
    public var awaitingStart: Bool {
        get { storedAwaitingStart }
        set {
            storedAwaitingStart = newValue
            yieldState()
        }
    }

    public func setAwaitingStart(_ value: Bool) {
        storedAwaitingStart = value
        yieldState()
    }

    /// The server's clock, read from here. Nil until the first pong lands.
    public func serverClockNow() -> Int64? {
        clock.serverNowMs()
    }

    public func stateStream() -> AsyncStream<PartySessionState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PartySessionState>.makeStream()
        continuations[id] = continuation
        continuation.yield(storedState)
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    private func addContinuation(_ id: UUID, _ component: AsyncStream<PartySessionState>.Continuation) {
        continuations[id] = component
        component.yield(storedState)
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    func updateState(_ transform: (inout PartySessionState) -> Void) {
        transform(&storedState)
        yieldState()
    }

    func yieldState() {
        let snapshot = storedState
        for component in continuations.values { component.yield(snapshot) }
    }

    func recordActivity(_ entry: PartyActivity) {
        _activity = ([entry] + _activity).prefix(100).map { $0 }
    }

    // MARK: - Startup

    /// Hands a previous process's slot back, so the others see them leave now rather than
    /// when the server's disconnect grace sweeps it — then probes the idle server health.
    /// A party lasts as long as the app is open; closing the app ends it.
    public func start() async {
        if let saved = store.savedMembership() {
            store.clearMembership()
            await releaseSlotOnServer(server: saved.server, code: saved.code, token: saved.token)
        }
        await refreshServerHealth()
    }

    func releaseSlotOnServer(server: String, code: String, token: String) async {
        guard !server.isEmpty, !code.isEmpty, !token.isEmpty,
            let url = URL(string: "\(server)/api/parties/\(code)/leave")
        else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        _ = try? await session.data(for: request, delegate: PartyRedirectPolicy())
    }

    // MARK: - Server health

    public func setScreenActive(_ active: Bool) async {
        if active { await refreshServerHealth() }
    }

    public func refreshServerHealth() async {
        let custom = store.customServer
        let (effective, state) = await PartyServerConfig.resolveServerConnection(
            customServer: custom,
            defaultServer: store.defaultServer,
            probeCustom: { await self.probeHealthWithLatency(server: custom, timeout: 6) },
            probeDefault: {
                await self.probeHealthWithLatency(
                    server: self.store.defaultServer, timeout: 30)
            }
        )
        storedIdleServer = effective
        _connectionState = state
    }

    /// Points this install at another server, or back at the default one if blank.
    /// Accepts only canonical URLs produced by `parseAndNormalizeServerUrl`.
    public func setCustomServerUrl(_ normalizedUrl: String) async -> PartyServerConnectionState {
        // A caller's contract, but one that rides on user input: refuse an address that isn't
        // canonical rather than trap on it.
        guard PartyServerConfig.parseAndNormalizeServerUrl(normalizedUrl) == .valid(normalizedUrl: normalizedUrl) else {
            return _connectionState
        }
        store.setCustomServer(normalizedUrl)
        await refreshServerHealth()
        return _connectionState
    }

    func probeHealthWithLatency(server: String, timeout: TimeInterval) async -> PartyProbeResult {
        let raw = PartyServerConfig.resolveHttpBase(server, defaultServer: store.defaultServer)
        guard !raw.isEmpty, let url = URL(string: "\(raw)/healthz") else {
            return PartyProbeResult(isOnline: false)
        }
        let start = monotonicMs()
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        do {
            let (data, response) = try await session.data(for: request, delegate: PartyRedirectPolicy())
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return PartyProbeResult(isOnline: false)
            }
            let payload = try? decoder.decode(HealthResponse.self, from: data)
            guard payload?.ok == true else { return PartyProbeResult(isOnline: false) }
            return PartyProbeResult(isOnline: true, latencyMs: max(0, monotonicMs() - start))
        } catch {
            DebugLog.w(Self.logCategory, "health check failed: \(error.localizedDescription)")
            return PartyProbeResult(isOnline: false)
        }
    }
}

private struct HealthResponse: Decodable {
    let ok: Bool
}

/// A redirect could replay a membership request at a different server or base path.
final class PartyRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
