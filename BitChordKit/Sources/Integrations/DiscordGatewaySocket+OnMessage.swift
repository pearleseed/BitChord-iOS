import BitChordCore
import Foundation
import os

extension DiscordGatewaySocket {

    // MARK: - Frames

    func onMessage(_ payload: DiscordGatewayPayload) async {
        if let seq = payload.sequenceNumber { sequence = seq }
        switch payload.operation {
        case .dispatch:
            await handleDispatch(payload)
        case .heartbeat:
            await sendHeartbeat()
        case .heartbeatAck:
            awaitingAck = false
            lastAckAt = .now
        case .reconnect:
            immediateRetry = true
            await dropSocket(why: "gateway asked us to reconnect")
        case .invalidSession:
            await handleInvalidSession()
        case .hello:
            await handleHello(payload)
        default:
            break
        }
    }

    private func handleDispatch(_ payload: DiscordGatewayPayload) async {
        switch payload.eventName {
        case "READY":
            if let data = try? DiscordGatewayPayload.encoder.encode(payload.payloadData),
                let ready = try? JSONDecoder().decode(DiscordReady.self, from: data)
            {
                sessionId = ready.sessionId
                if let resumeString = ready.resumeGatewayUrl,
                    let resumeURL = URL(string: resumeString + "/?v=9&encoding=json")
                {
                    resumeGatewayURL = resumeURL
                }
            }
            onSessionReady()
        case "RESUMED":
            onSessionReady()
        default:
            break
        }
    }

    func onSessionReady() {
        guard !closed, !authenticationRejected else { return }
        markSessionReady()
        let generation = presenceGeneration
        guard let presence = lastPresence else { return }
        Task { await self.replayPresenceIfCurrent(presence, generation: generation) }
    }

    private func replayPresenceIfCurrent(_ presence: DiscordPresence, generation: UInt64) async {
        guard !closed, !authenticationRejected, sessionReady,
            presenceGeneration == generation, lastPresence == presence
        else { return }
        await sendPresence(presence)
    }

    private func handleInvalidSession() async {
        // The session these named is the one Discord just invalidated;
        // resuming against it again would loop.
        forgetSession()
        try? await Task.sleep(nanoseconds: 150_000_000)
        guard !closed, !authenticationRejected, !Task.isCancelled else { return }
        await sendIdentify()
    }

    private func handleHello(_ payload: DiscordGatewayPayload) async {
        guard let interval = DiscordHello.interval(from: payload) else { return }
        heartbeatIntervalMs = interval
        // Handshake first, then heartbeats — the order Discord's own client
        // uses. A gateway answering the handshake with silence is still
        // caught: the watchdog drops the socket after one unanswered interval.
        if sequence > 0, sessionId != nil {
            await sendResume()
        } else {
            await sendIdentify()
        }
        startHeartbeatJob(intervalMs: interval)
    }

    private func sendHeartbeat() async {
        await send(DiscordGatewayFrames.heartbeat(sequence: sequence))
    }

    private func sendIdentify() async {
        guard
            let text = try? DiscordGatewayFrames.identify(
                token: token, os: operatingSystem, browser: browser, device: device)
        else {
            return
        }
        await send(text)
    }

    private func sendResume() async {
        guard let text = try? DiscordGatewayFrames.resume(seq: sequence, sessionId: sessionId, token: token) else {
            return
        }
        await send(text)
    }

    func send(_ text: String) async {
        guard !closed, !authenticationRejected, let transport = currentTransport else { return }
        try? await transport.send(text)
    }

    func sendPresence(_ presence: DiscordPresence) async {
        guard !closed, !authenticationRejected, sessionReady, let transport = currentTransport else { return }
        // Discord rate-limits presence updates and both this call and the
        // fresh-session replay fire with the same payload; the second is dropped.
        if deliveredPresence == presence { return }
        guard let text = try? DiscordGatewayFrames.presenceUpdate(presence) else { return }
        // Recorded before the send suspends. A new session reaches here twice at once, from the push
        // that was waiting for it and from the replay, and a check that only saw finished sends let
        // both through.
        deliveredPresence = presence
        do {
            try await transport.send(text)
        } catch {
            // Not delivered after all, so the next session still replays it.
            if deliveredPresence == presence { deliveredPresence = nil }
        }
    }

    private func startHeartbeatJob(intervalMs: Int64) {
        heartbeatTask?.cancel()
        awaitingAck = false
        lastAckAt = .now
        heartbeatTask = Task { [weak self] in
            let intervalNs = UInt64(max(intervalMs, 0)) * 1_000_000
            while !Task.isCancelled {
                guard let self else { return }
                if await self.takeHeartbeatTurn() == false { return }
                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }
    }

    /// One heartbeat turn. Returns `false` when the socket was dropped.
    private func takeHeartbeatTurn() async -> Bool {
        if awaitingAck {
            await dropSocket(why: "heartbeat went unacknowledged")
            return false
        }
        awaitingAck = true
        await sendHeartbeat()
        return true
    }

    func isStale() -> Bool {
        guard heartbeatIntervalMs > 0, let lastAck = lastAckAt else { return false }
        let elapsed = ContinuousClock.now - lastAck
        let staleWindow =
            Duration.milliseconds(heartbeatIntervalMs)
            + .nanoseconds(configuration.staleGraceNanoseconds)
        return elapsed > staleWindow
    }
}
