import BitChordCore
import Foundation

extension PartyClient {

    // MARK: - Recently kicked

    func refuseIfRecentlyKicked(_ code: String) throws {
        if store.isKickedOut(of: code) {
            throw PartyClientError(
                code: "recently_kicked",
                message: "Couldn’t let you in — you’ve recently been kicked out of this party.")
        }
    }

    /// REST plumbing throws the session's own error for a transport failure, so the
    /// outage is still visible here; a `PartyClientError` is an answer from the server.
    static func isEligibleForFallback(_ error: Error) -> Bool {
        if let failure = error as? PartyClientError {
            return PartyServerConfig.isEligibleForFallback(statusCode: failure.statusCode)
        }
        return PartyServerConfig.isEligibleForFallback(statusCode: nil, transportError: error)
    }

    // MARK: - Preview

    /// Who is in a party, before committing a slot to it. Unauthenticated on both sides —
    /// what it discloses is exactly what joining would disclose a second later.
    public func previewParty(code: String, server: String? = nil) async -> Result<PartyPreview, PartyClientError> {
        let cleaned = PartyCode.normalize(code)
        guard PartyCode.isValid(cleaned) else {
            return .failure(PartyClientError(code: "bad_code", message: "A party code is six letters or digits."))
        }
        if store.isKickedOut(of: cleaned) {
            return .failure(
                PartyClientError(
                    code: "recently_kicked",
                    message: "Couldn’t let you in — you’ve recently been kicked out of this party."))
        }
        let base = PartyServerConfig.resolveHttpBase(
            server ?? storedIdleServer, defaultServer: store.defaultServer)
        guard !base.isEmpty else {
            return .failure(PartyClientError(code: "no_server", message: "Set the party server address first."))
        }
        do {
            let preview: PartyPreview = try await get("\(base)/api/parties/\(cleaned)/preview")
            return .success(preview)
        } catch let failure as PartyClientError {
            // A server that predates the endpoint answers the unknown route as plain-text
            // 404, which parses with no machine code — that is "cannot be looked at", not
            // "does not exist", so the confirmation still confirms.
            if failure.statusCode == 404, failure.code == "http_404" {
                return .success(PartyPreview(code: cleaned))
            }
            return .failure(failure)
        } catch {
            return .failure(PartyClientError.transport(error))
        }
    }

    // MARK: - Controls

    public func play(at positionMs: Int64? = nil) { sendControl(.play(at: positionMs)) }
    public func pause(at positionMs: Int64? = nil) { sendControl(.pause(at: positionMs)) }
    public func seek(to positionMs: Int64) { sendControl(.seek(to: positionMs)) }
    public func next() { sendControl(.next()) }
    public func previous() { sendControl(.previous()) }

    public func setTrack(_ track: PartyTrack, positionMs: Int64 = 0, isPlaying: Bool = true) {
        sendControl(.setTrack(track, positionMs: positionMs, isPlaying: isPlaying))
    }

    public func setQueue(_ queue: [PartyTrack], index: Int) {
        sendControl(.setQueue(queue, index: index))
    }

    public func queueAdd(_ tracks: [PartyTrack], playNext: Bool = false) {
        sendControl(.queueAdd(tracks, playNext: playNext))
    }

    public func queueRemove(videoId: String) { sendControl(.queueRemove(videoId: videoId)) }
    public func queueClear() { sendControl(.queueClear()) }

    public func queueMove(from fromIndex: Int, to toIndex: Int, videoId: String? = nil) {
        sendControl(.queueMove(from: fromIndex, to: toIndex, videoId: videoId))
    }

    public func setMaxMembers(_ value: Int) { sendControl(.setMaxMembers(value)) }
    public func kick(memberId: String) { sendControl(.kick(memberId: memberId)) }
    public func setAutoplay(_ enabled: Bool) { sendControl(.setAutoplay(enabled)) }

    /// Host only, and refused by the server from anybody else.
    public func setHostOnlyControl(_ enabled: Bool) {
        sendControl(.setHostOnlyControl(enabled))
    }

    private func sendControl(_ message: PartyControlMessage) {
        controlSinkForTesting?(message)
        guard let socket = webSocket else { return }
        guard let data = try? encoder.encode(message),
            let text = String(data: data, encoding: .utf8)
        else { return }
        let previous = lastControlSend
        lastControlSend = Task {
            _ = await previous?.result
            do { try await socket.send(.string(text)) } catch {
                DebugLog.w(Self.logCategory, "control not sent: \(message.action.rawValue)")
            }
        }
    }

    // MARK: - Playhead

    /// Where this device should be in the current track, right now.
    public func partyPositionMs() -> Int64? {
        storedState.positionMs(serverNowMs: clock.serverNowMs())
    }

    /// How far in the future the party's next resume is scheduled, or 0 if under way.
    public func msUntilStart() -> Int64 {
        storedState.msUntilStart(serverNowMs: clock.serverNowMs())
    }

    // MARK: - Socket

    /// Opens the socket for a live membership. Idempotent — returns immediately when a
    /// socket task is already up or when there is no party. The app calls this on resume;
    /// the server's 45 s grace period keeps the slot meanwhile. (PORTING.md §4.)
    public func ensureConnected() {
        guard storedState.code != nil, token != nil, socketTask == nil else { return }
        connect()
    }

    public func noteResumed() {
        ensureConnected()
    }

    func connect() {
        guard socketEnabled else { return }
        socketTask?.cancel()
        socketTask = Task { [weak self] in await self?.runSocketLoop() }
    }

    /// Connect, pump frames until the connection goes away for any reason, back off, go
    /// round again. The loop is the design, not error handling bolted onto one: a socket
    /// held by a backgrounded music app is dropped repeatedly over a session — the radio
    /// sleeping, a Wi-Fi handover, a captive portal — and every one of those has to heal
    /// without anyone reopening the app.
    private func runSocketLoop() async {
        var backoffNs: UInt64 = 1_000_000_000
        var refusals = 0
        while !Task.isCancelled {
            guard let code = storedState.code, let held = token else { return }
            let base =
                activeServerBase
                ?? PartyServerConfig.resolveHttpBase(
                    storedIdleServer, defaultServer: store.defaultServer)
            updateState { $0.connection = .connecting }
            guard let wsURL = URL(string: "\(PartyServerConfig.wsBase(httpBase: base))/ws/parties/\(code)") else {
                updateState {
                    $0.connection = .offline
                    $0.error = "Invalid party server URL."
                }
                return
            }
            var request = URLRequest(url: wsURL)
            request.setValue("Bearer \(held)", forHTTPHeaderField: "Authorization")
            // Tokens ride the handshake header, never the URL, so they stay out of logs.
            let socket = session.webSocketTask(with: request)
            webSocket = socket
            socket.resume()
            let pingTask = Task { [weak self] in await self?.pingLoop(socket) }
            let reportTask = Task { [weak self] in await self?.reportLoop(socket) }
            var heardFrame = false
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    // Live means the server answered, not that the handshake was started: a
                    // refused one only surfaces here, and would flash "live" every backoff cycle.
                    if !heardFrame {
                        heardFrame = true
                        refusals = 0
                        backoffNs = 1_000_000_000
                        updateState {
                            $0.connection = .live
                            $0.error = nil
                        }
                    }
                    switch message {
                    case .string(let text): onFrame(text)
                    case .data: break
                    @unknown default: break
                    }
                }
            } catch {
                // Cancellation unwinds the receive; anything else is a drop worth logging.
                if !Task.isCancelled, (error as NSError).code != NSURLErrorCancelled {
                    DebugLog.w(Self.logCategory, "party socket dropped")
                }
                // A server that restarted refuses the handshake itself, so the in-band
                // `no_such_party` / `bad_token` frames never get sent.
                let status = (socket.response as? HTTPURLResponse)?.statusCode
                refusals = !heardFrame && (status == 401 || status == 404) ? refusals + 1 : 0
            }
            pingTask.cancel()
            reportTask.cancel()
            socket.cancel()
            if webSocket === socket { webSocket = nil }
            if Task.isCancelled { return }
            if refusals >= PartyLimits.handshakeRefusalLimit {
                DebugLog.w(Self.logCategory, "party socket refused as unknown, leaving the party")
                Task { [weak self] in await self?.leaveParty() }
                return
            }
            updateState { $0.connection = .connecting }
            // The clock is not carried across a gap. Whatever the offset was before the
            // socket died, the only honest thing to say afterwards is that it has not been
            // measured since.
            clock.reset()
            updateState { $0.clockSynced = false }
            try? await Task.sleep(nanoseconds: backoffNs)
            backoffNs = min(backoffNs * 2, 20_000_000_000)
        }
    }

    /// A burst on arrival, then a slow trickle. The burst is what makes the first seconds
    /// of a party accurate: the best of several quick round trips is a far better offset
    /// than the first one. After that the offset only has to keep up with clock drift.
    private func pingLoop(_ socket: URLSessionWebSocketTask) async {
        for _ in 0..<4 {
            if Task.isCancelled { return }
            await sendPing(socket)
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        while !Task.isCancelled {
            try? await Task.sleep(
                nanoseconds: UInt64(PartyLimits.pingIntervalMs) * 1_000_000)
            if Task.isCancelled { return }
            await sendPing(socket)
        }
    }

    private struct PingFrame: Encodable {
        let type = "ping"
        let clientMs: Int64
    }

    private struct ReportFrame: Encodable {
        let type = "report"
        let positionMs: Int64
        let isPlaying: Bool
    }

    private func sendPing(_ socket: URLSessionWebSocketTask) async {
        let sentAt = monotonicMs()
        guard let data = try? JSONEncoder().encode(PingFrame(clientMs: sentAt)),
            let text = String(data: data, encoding: .utf8)
        else { return }
        try? await socket.send(.string(text))
    }

    /// Tells the server where this device actually is. Nothing is decided by it — the
    /// server's state is the truth, and a party averaged towards its slowest member would
    /// be a party that drags. It keeps the membership alive and makes real drift visible
    /// in the server log, the only place the two halves of this feature can be compared.
    private func reportLoop(_ socket: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            try? await Task.sleep(
                nanoseconds: UInt64(PartyLimits.reportIntervalMs) * 1_000_000)
            if Task.isCancelled { return }
            guard let position = partyPositionMs() else { continue }
            let playing = storedState.playback.isPlaying
            guard let data = try? JSONEncoder().encode(ReportFrame(positionMs: position, isPlaying: playing)),
                let text = String(data: data, encoding: .utf8)
            else { continue }
            try? await socket.send(.string(text))
        }
    }
}
