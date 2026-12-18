import BitChordCore
import Foundation
import os

/// Transport behind the gateway socket, so tests can run the full handshake
/// without a network. Production uses `URLSessionWebSocketTransport`.
public protocol DiscordGatewayTransport: Sendable {
    func send(_ text: String) async throws
    /// Returns the next text message, or throws when the socket closes.
    func receive() async throws -> String
    func close() async
}

/// `URLSessionWebSocketTask`-backed transport.
public final class URLSessionWebSocketTransport: DiscordGatewayTransport, Sendable {
    private let taskBox: UncheckedSendableBox<URLSessionWebSocketTask>
    private var task: URLSessionWebSocketTask { taskBox.value }

    /// Discord's READY for a real account carries its guilds, relationships and settings and runs
    /// to several megabytes; URLSessionWebSocketTask refuses any message over 1 MiB by default, so
    /// READY never arrived and no presence could be published. OkHttp (Android's Kizzy) has no
    /// such cap.
    public static let maximumMessageSize = 64 * 1024 * 1024

    public init(task: URLSessionWebSocketTask) {
        self.taskBox = UncheckedSendableBox(task)
        task.maximumMessageSize = Self.maximumMessageSize
        task.resume()
    }

    public func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    public func receive() async throws -> String {
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await task.receive()
        } catch {
            // The error itself only says the socket is gone; Discord's reason is the close code, which
            // URLSession keeps on the task. 0 is `.invalid`: closed without a code (a dropped network).
            let code = task.closeCode.rawValue
            throw DiscordTransportClosed(code: code == 0 ? nil : code)
        }
        switch message {
        case .string(let text): return text
        case .data(let data): return String(data: data, encoding: .utf8) ?? ""
        @unknown default: return ""
        }
    }

    public func close() async {
        task.cancel(with: .normalClosure, reason: nil)
    }
}

/// A socket that has closed. `code` is the WebSocket close code the server gave, when it gave one:
/// Discord uses 4000-4999 to say why it hung up (see `DiscordCloseCode`).
public struct DiscordTransportClosed: Error {
    public let code: Int?

    public init(code: Int? = nil) {
        self.code = code
    }
}

/// The gateway close codes the connection loop acts on; any other code gets the ordinary backoff.
enum DiscordCloseCode {
    /// The token was refused. Redialling with it can only be refused again.
    static let authenticationFailed = 4004
    /// The resume's sequence number was invalid, or the session timed out: the session is gone and
    /// resuming it again fails the same way. Identify afresh.
    static let invalidSequence = 4007
    static let sessionTimedOut = 4009
}

/// The Discord gateway socket (ports `DiscordWebSocket.kt`) on
/// `URLSessionWebSocketTask`.
///
/// The whole lifecycle lives in one `Task` — `runConnectionLoop` — which
/// connects, pumps frames until the connection goes away for any reason,
/// waits out a backoff and goes round again. Two failures the loop alone
/// does not cover, handled here as in the Kotlin:
///
/// - **Zombie sockets.** A connection that dies while the radio sleeps is not
///   reported as closed. Every heartbeat therefore requires Discord's
///   `HEARTBEAT_ACK`; one going unanswered for a whole interval drops the
///   socket so the loop builds a new one.
/// - **A presence lost with its session.** Discord holds a presence for the
///   gateway session's lifetime and discards it when the session ends, so the
///   last presence (`lastPresence`) is replayed as soon as a new session is
///   ready.
///
/// iOS backgrounding: the system suspends sockets when the app is suspended.
/// Presence updates therefore only flow while the app runs — in practice,
/// while audio plays under the `"Audio"` background mode. A suspended socket
/// looks exactly like a dead one to the watchdog, so backgrounding costs a
/// reconnect and a replayed presence, not a stuck state.
public actor DiscordGatewaySocket {
    public static let defaultGatewayURL = URL(string: "wss://gateway.discord.gg/?v=9&encoding=json")!

    /// The socket's session: the app's HTTP policy (``BitChordHTTP``: no cookie jar, no URL
    /// cache) with the minute of idle time `URLSession.shared` gave it. The request timeout can
    /// also bound a WebSocket task's wait for the next frame, and Discord's heartbeat interval
    /// (about 41 s) is longer than BitChordHTTP's 30 s.
    public static let defaultSession: URLSession = {
        let configuration = BitChordHTTP.makeConfiguration()
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration)
    }()

    let token: String
    let gatewayURL: URL
    let operatingSystem: String
    let browser: String
    let device: String
    let configuration: Configuration
    let makeTransport: @Sendable (URL) async throws -> any DiscordGatewayTransport
    let backoffSleep: @Sendable (UInt64) async -> Void
    let logger = BitChordLogging.logger("Integrations")

    var loopTask: Task<Void, Never>?
    var heartbeatTask: Task<Void, Never>?
    /// The backoff wait in progress, tagged so a timer from an earlier wait can never resume a
    /// later one (that double resume aborted the app when Wi-Fi dropped).
    var retryWaiter: (id: UUID, continuation: CheckedContinuation<Void, Never>)?
    var sessionWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    var closed = false
    /// Discord refused the token (close code 4004). Terminal: the token is fixed for this socket's
    /// life, so nothing is redialled and presence pushes return at once. A new token needs a new socket.
    var authenticationRejected = false
    var sessionReady = false
    /// Whether the current connection attempt got as far as READY or RESUMED. HELLO alone proves only
    /// that the server answered.
    var sessionOpened = false
    var sequence = 0
    var sessionId: String?
    var resumeGatewayURL: URL?
    var heartbeatIntervalMs: Int64 = 0
    var lastAckAt: ContinuousClock.Instant?
    var awaitingAck = false
    var immediateRetry = false
    var currentTransport: (any DiscordGatewayTransport)?
    var lastPresence: DiscordPresence?
    var deliveredPresence: DiscordPresence?
    /// Monotonic counter incremented on every `sendActivity`, `clearActivity`, and `close` so a
    /// stale `READY` replay or timed-out `waitForSession` can never overwrite a newer state.
    var presenceGeneration: UInt64 = 0
    /// Monotonic client-side generation so a `sendActivity` delayed across an actor hop cannot
    /// overtake a newer `invalidateDisconnectedPresence` or `clearActivity`.
    var latestClientGeneration: UInt64 = 0

    var lastPresenceDetails: String? {
        lastPresence?.activities?.first??.details
    }

    public init(
        token: String,
        gatewayURL: URL = defaultGatewayURL,
        session: URLSession = DiscordGatewaySocket.defaultSession,
        os operatingSystem: String = "iOS",
        browser: String = "Discord iOS",
        device: String = "iOS Device",
        configuration: Configuration = Configuration(),
        makeTransport: (@Sendable (URL) async throws -> any DiscordGatewayTransport)? = nil,
        // Tests fire backoff timers by hand: the double-resume crash needs an old wait's timer to go off
        // during a newer wait, an order real time can't pin down.
        backoffSleep: @escaping @Sendable (UInt64) async -> Void = { nanoseconds in
            _ = try? await Task.sleep(nanoseconds: nanoseconds)
        }
    ) {
        self.token = token
        self.gatewayURL = gatewayURL
        self.operatingSystem = operatingSystem
        self.browser = browser
        self.device = device
        self.configuration = configuration
        self.backoffSleep = backoffSleep
        if let makeTransport {
            self.makeTransport = makeTransport
        } else {
            self.makeTransport = { url in
                URLSessionWebSocketTransport(task: session.webSocketTask(with: url))
            }
        }
    }

}
