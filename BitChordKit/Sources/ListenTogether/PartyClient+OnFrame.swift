import BitChordCore
import Foundation

extension PartyClient {

    func onFrame(_ text: String) {
        let received = monotonicMs()
        guard let data = text.data(using: .utf8),
            let frame = try? decoder.decode(PartyServerMessage.self, from: data),
            let type = frame.type
        else { return }
        switch type {
        case .welcome:
            guard let party = frame.party else { return }
            updateState {
                $0.code = party.code
                if let you = frame.you { $0.you = you }
                $0.members = party.members
                $0.maxMembers = party.maxMembers
                $0.hostOnlyControl = party.hostOnlyControl
                $0.playback = party.playback
                // A snapshot is the one message that carries the queue unconditionally —
                // a device that has just arrived has no other way to learn it.
                $0.queue = party.queue
                $0.connection = .live
                $0.error = nil
            }
        case .pong:
            guard let sentAt = frame.clientMs, let serverMs = frame.serverMs else { return }
            clock.record(sentAtLocalMs: sentAt, serverMs: serverMs, receivedAtLocalMs: received)
            updateState {
                $0.clockSynced = clock.isSynced
                $0.roundTripMs = clock.roundTripMs
            }
        case .state:
            guard let playback = frame.playback else { return }
            // Older than what is already applied, so it says nothing: the guard that keeps
            // two simultaneous controllers from sending each other backwards.
            guard playback.seq >= storedState.playback.seq else { return }
            updateState { $0.playback = playback }
            // The queue does not ride along with the state — only its sequence number does.
            // Disagreeing with the copy held here means a queue frame was missed, which the
            // heartbeat therefore heals within seconds via an explicit re-request.
            if playback.queueSeq != storedState.queue.seq {
                sendSyncQueue()
            }
        case .queue:
            guard let queue = frame.queue else { return }
            guard queue.seq >= storedState.queue.seq else { return }
            updateState { $0.queue = queue }
        case .members:
            guard let members = frame.members else { return }
            updateState { current in
                current.members = members
                if let max = frame.maxMembers { current.maxMembers = max }
                // Absent on a server that predates the setting, which is not the same as
                // "off": keeping the value already held means an upgrade mid-party does not
                // silently unlock (or lock) the party.
                if let hostOnly = frame.hostOnlyControl { current.hostOnlyControl = hostOnly }
                // This frame is the only place a promotion is ever announced — the server
                // hands the host role to an arbitrary survivor when a host leaves and says
                // so nowhere else. Left unread, `you` keeps saying "not the host" for the
                // rest of the party, hiding the host's own controls — and, with the lock on,
                // locking them out of a party they now own.
                if let mine = current.you,
                    let promoted = members.first(where: { $0.memberId == mine.memberId })
                {
                    current.you = promoted
                }
            }
        case .activity:
            guard let action = frame.action, !action.isEmpty,
                let actorName = frame.actorName, !actorName.isEmpty
            else { return }
            recordActivity(
                PartyActivity(
                    action: action, by: actorName, atMs: frame.atMs ?? received,
                    detail: frame.detail ?? ""))
        case .error:
            let message = frame.message
            DebugLog.w(Self.logCategory, "party server refused a frame: \(frame.error ?? "")")
            updateState { $0.error = message }
            // Terminal: the reconnect loop cannot learn on its own that the party no
            // longer knows this device — it would keep dialling for as long as the app
            // is open. The ordinary way here is the server having restarted.
            if frame.error == "bad_token" || frame.error == "no_such_party" {
                Task { [weak self] in await self?.leaveParty() }
            }
        case .bye:
            // The server has let this membership go. Reconnecting would be answered with
            // failure forever, so the loop is stopped rather than left spinning. A removal
            // is the one kind worth remembering: the code goes on this device's own
            // shut-out list before the state carrying it is torn down.
            if frame.reason == "kicked", let code = storedState.code {
                store.recordKick(code: code)
            }
            Task { [weak self] in await self?.leaveParty() }
        }
    }

    private struct SyncQueueFrame: Encodable {
        let type = "syncQueue"
    }

    private func sendSyncQueue() {
        // `onFrame` is synchronous; the request goes out on the socket task.
        guard let socket = webSocket,
            let data = try? JSONEncoder().encode(SyncQueueFrame()),
            let text = String(data: data, encoding: .utf8)
        else { return }
        Task { try? await socket.send(.string(text)) }
    }

    // MARK: - REST plumbing

    func get<Value: Decodable>(_ urlString: String, token: String? = nil) async throws -> Value {
        guard let url = URL(string: urlString) else {
            throw PartyClientError(code: "__transport__", message: "Invalid party server URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return try await perform(request)
    }

    func post<Body: Encodable, Value: Decodable>(_ urlString: String, body: Body) async throws -> Value {
        guard let url = URL(string: urlString) else {
            throw PartyClientError(code: "__transport__", message: "Invalid party server URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(body)
        return try await perform(request)
    }

    func perform<Value: Decodable>(_ request: URLRequest) async throws -> Value {
        // A transport failure keeps its `URLError` so `createParty` can tell an outage from
        // an answer; the `Result` entry points wrap it as `PartyClientError.transport`.
        let (data, response) = try await session.data(for: request, delegate: PartyRedirectPolicy())
        guard let http = response as? HTTPURLResponse else {
            throw PartyClientError(code: "__transport__", message: "No response from the party server.")
        }
        guard (200...299).contains(http.statusCode) else {
            throw partyError(statusCode: http.statusCode, data: data)
        }
        do {
            return try decoder.decode(Value.self, from: data)
        } catch {
            throw PartyClientError(
                code: "bad_response",
                message: "The party server answered in a way this build doesn't understand.",
                statusCode: http.statusCode)
        }
    }

    private func partyError(statusCode: Int, data: Data) -> PartyClientError {
        if let parsed = try? decoder.decode(PartyApiError.self, from: data), !parsed.code.isEmpty {
            return PartyClientError(
                code: parsed.code,
                message: parsed.message.isEmpty ? "The party server said \(statusCode)." : parsed.message,
                statusCode: statusCode)
        }
        let message =
            statusCode == 422
            ? "This account can't be used to jam."
            : "The party server said \(statusCode)."
        return PartyClientError(
            code: "http_\(statusCode)", message: message, statusCode: statusCode)
    }

    // MARK: - Test hooks

    /// Creates a party against an explicit server with an explicit identity (live tests).
    public func createParty(
        on serverBase: String,
        as identity: PartyIdentity,
        nickname: String? = nil,
        maxMembers: Int = PartyLimits.defaultMaxMembers,
        autoplayEnabled: Bool = true
    ) async throws -> String {
        try await doCreateOnServer(
            serverBase, nickname: nickname, maxMembers: maxMembers,
            autoplayEnabled: autoplayEnabled, identity: identity)
    }

    /// Joins a party against an explicit server with an explicit identity (live tests).
    public func joinParty(
        on serverBase: String,
        code: String,
        as identity: PartyIdentity,
        nickname: String? = nil
    ) async throws -> String {
        try await doJoinOnServer(serverBase, code: code, nickname: nickname, identity: identity)
    }

    /// Polls `state` until `predicate` holds or the timeout lapses (live tests).
    public func waitUntil(
        timeoutSeconds: Double = 15,
        pollIntervalMs: UInt64 = 100,
        _ predicate: @Sendable (PartySessionState) -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if predicate(storedState) { return true }
            try? await Task.sleep(nanoseconds: pollIntervalMs * 1_000_000)
        }
        return predicate(storedState)
    }

    /// Feeds a raw server frame through the handler (offline protocol tests).
    func receiveForTesting(_ text: String) {
        onFrame(text)
    }

    /// Opens the socket that `commitMembershipForTesting` left closed (offline tests that dial a
    /// local server).
    func connectForTesting() {
        socketEnabled = true
        connect()
    }

    /// Commits a membership without touching the network (offline state tests).
    func commitMembershipForTesting(serverBase: String, membership: PartyMembership) {
        socketEnabled = false
        socketTask?.cancel()
        socketTask = nil
        commitMembership(serverBase: serverBase, membership: membership)
        socketTask?.cancel()
        socketTask = nil
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
