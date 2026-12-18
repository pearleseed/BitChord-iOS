import BitChordCore
import Foundation
import os

extension DiscordGatewaySocket {

    public struct Configuration: Hashable, Sendable {
        public var initialBackoffNanoseconds: UInt64
        public var maxBackoffNanoseconds: UInt64
        public var sessionWaitNanoseconds: UInt64
        public var staleGraceNanoseconds: UInt64

        public init(
            initialBackoffNanoseconds: UInt64 = 1_000_000_000,
            maxBackoffNanoseconds: UInt64 = 60_000_000_000,
            sessionWaitNanoseconds: UInt64 = 20_000_000_000,
            staleGraceNanoseconds: UInt64 = 15_000_000_000
        ) {
            self.initialBackoffNanoseconds = initialBackoffNanoseconds
            self.maxBackoffNanoseconds = maxBackoffNanoseconds
            self.sessionWaitNanoseconds = sessionWaitNanoseconds
            self.staleGraceNanoseconds = staleGraceNanoseconds
        }
    }

    // MARK: - Lifecycle

    /// Starts the connection loop if it isn't already running.
    public func connect() {
        guard !closed, !authenticationRejected, loopTask == nil else { return }
        loopTask = Task { [weak self] in await self?.runConnectionLoop() }
    }

    /// Collapses the reconnect backoff so the loop tries now. A track change
    /// is evidence the user is listening and shouldn't wait on a timer set
    /// when the last attempt failed.
    public func retryNow() {
        guard !closed else { return }
        if let waiter = retryWaiter {
            retryWaiter = nil
            waiter.continuation.resume()
        }
    }

    public func close() async {
        closed = true
        sessionReady = false
        lastPresence = nil
        deliveredPresence = nil
        presenceGeneration &+= 1
        heartbeatTask?.cancel()
        heartbeatTask = nil
        loopTask?.cancel()
        loopTask = nil
        if let waiter = retryWaiter {
            retryWaiter = nil
            waiter.continuation.resume()
        }
        for (_, waiter) in sessionWaiters { waiter.resume(returning: false) }
        sessionWaiters.removeAll()
        await currentTransport?.close()
        currentTransport = nil
    }

    public func isConnected() -> Bool {
        sessionReady && !isStale()
    }

    /// Whether Discord refused the token. The socket has stopped for good; the owner of the token
    /// should ask the user to sign in again.
    public func isAuthenticationRejected() -> Bool {
        authenticationRejected
    }

    // MARK: - Presence

    /// Clears any pending replay state before a newer track begins resolving its presence payload,
    /// so a reconnect arriving mid-resolution cannot replay the previous track.
    public func invalidateDisconnectedPresence(clientGeneration: UInt64? = nil) {
        if let clientGeneration {
            guard clientGeneration >= latestClientGeneration else { return }
            latestClientGeneration = clientGeneration
        }
        presenceGeneration &+= 1
        lastPresence = nil
    }

    /// Publishes `presence`, waiting for a usable session if there isn't one
    /// yet. Bounded: a push that times out is not lost — it becomes the
    /// presence `onSessionReady` replays when a session comes back.
    public func sendActivity(_ presence: DiscordPresence, clientGeneration: UInt64? = nil) async {
        if let clientGeneration {
            guard clientGeneration >= latestClientGeneration else { return }
            latestClientGeneration = clientGeneration
        }
        guard !closed, !authenticationRejected else { return }
        presenceGeneration &+= 1
        let generation = presenceGeneration
        lastPresence = presence
        if sessionReady, isStale() { await dropSocket(why: "stale before a presence push") }
        guard !closed, !authenticationRejected, presenceGeneration == generation, lastPresence == presence else {
            return
        }
        connect()
        retryNow()
        let ready = await waitForSession(timeoutNanoseconds: configuration.sessionWaitNanoseconds)
        guard !closed, !authenticationRejected, !Task.isCancelled,
            presenceGeneration == generation, lastPresence == presence
        else { return }
        guard ready else {
            logger.warning("Gateway: no session for presence push; it will be replayed on reconnect")
            return
        }
        await sendPresence(presence)
    }

    /// Publishes an activity-less presence (how Discord is told to clear the
    /// card) without waiting for a session. With the socket already down there
    /// is nothing left on Discord to clear; recording it as `lastPresence` is
    /// what matters, so a later reconnect replays the *clear* rather than a
    /// stopped track.
    public func clearActivity(clientGeneration: UInt64? = nil) async {
        if let clientGeneration {
            guard clientGeneration >= latestClientGeneration else { return }
            latestClientGeneration = clientGeneration
        }
        presenceGeneration &+= 1
        guard !closed else {
            lastPresence = nil
            return
        }
        let presence = DiscordPresence(activities: [])
        lastPresence = presence
        guard sessionReady, !isStale() else { return }
        await sendPresence(presence)
    }

    // MARK: - Connection loop

    func runConnectionLoop() async {
        var backoff = configuration.initialBackoffNanoseconds
        while !closed, !Task.isCancelled {
            let url = resumeGatewayURL ?? gatewayURL
            var closeCode: Int?
            sessionOpened = false
            do {
                let transport = try await makeTransport(url)
                guard !closed, !Task.isCancelled else {
                    await transport.close()
                    return
                }
                currentTransport = transport
                // Connected means a session opened (READY or RESUMED), not that a frame arrived:
                // URLSessionWebSocketTask connects lazily, and a resume URL can answer HELLO and then
                // hang up. Counting either as connected kept the loop on a dead resume URL, and kept the
                // backoff at its floor.
                closeCode = await pump(transport)
                if sessionOpened { backoff = configuration.initialBackoffNanoseconds }
            } catch {
                if Task.isCancelled || closed { return }
                logger.error("Gateway: could not connect: \(error.localizedDescription, privacy: .private)")
            }
            await teardownSocket()
            if closed { return }
            if closeCode == DiscordCloseCode.authenticationFailed {
                rejectToken()
                return
            }
            // 4007 and 4009 say the session is gone. Only a resume can be refused for that, so when
            // there was state to drop the identify that follows is a new attempt and goes at once;
            // with none, the identify itself was refused and the backoff applies.
            let sessionGone =
                closeCode == DiscordCloseCode.invalidSequence
                || closeCode == DiscordCloseCode.sessionTimedOut
            let retryAtOnce = sessionGone && sessionId != nil
            // An attempt that died before a session opened suggests a stale
            // resume URL as often as a dead network; the base gateway always
            // takes a fresh identify.
            if sessionGone || !sessionOpened { forgetSession() }
            if immediateRetry || retryAtOnce {
                immediateRetry = false
                continue
            }
            await waitBackoff(backoff)
            backoff = min(backoff * 2, configuration.maxBackoffNanoseconds)
        }
    }

    /// Reads frames until the socket goes away; returns the close code Discord gave, if any.
    private func pump(_ transport: any DiscordGatewayTransport) async -> Int? {
        while !closed, !Task.isCancelled {
            do {
                let text = try await transport.receive()
                if text.isEmpty { continue }
                if let payload = try? DiscordGatewayPayload.decode(text) {
                    await onMessage(payload)
                } else {
                    logger.warning("Gateway: unreadable message (\(text.utf8.count) bytes) dropped")
                }
            } catch {
                // Named, not swallowed: a socket that dies on every READY looked exactly like a quiet
                // one, and presence silently never appeared.
                let code = (error as? DiscordTransportClosed)?.code
                if !closed, !Task.isCancelled {
                    logger.error(
                        """
                        Gateway: socket closed (code \(code ?? 0, privacy: .public)):\
                         \(error.localizedDescription, privacy: .private)
                        """
                    )
                }
                return code
            }
        }
        return nil
    }

    /// Stops for good after Discord refused the token, and frees any presence push waiting on a
    /// session that will now never come.
    private func rejectToken() {
        logger.error("Gateway: Discord rejected the token (close code 4004); not reconnecting")
        authenticationRejected = true
        loopTask = nil
        for (_, waiter) in sessionWaiters { waiter.resume(returning: false) }
        sessionWaiters.removeAll()
    }

    private func teardownSocket() async {
        sessionReady = false
        awaitingAck = false
        deliveredPresence = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        await currentTransport?.close()
        currentTransport = nil
    }

    func forgetSession() {
        resumeGatewayURL = nil
        sessionId = nil
        sequence = 0
    }

    func dropSocket(why: String) async {
        logger.warning("Gateway: dropping socket (\(why, privacy: .private))")
        sessionReady = false
        await currentTransport?.close()
        // The pump observes the close and returns, ending this attempt.
    }

    private func waitBackoff(_ nanoseconds: UInt64) async {
        let id = UUID()
        let sleepTask = Task { [weak self] in
            guard let self else { return }
            await self.backoffSleep(nanoseconds)
            await self.finishBackoff(id)
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume()
                    return
                }
                retryWaiter = (id, continuation)
            }
        } onCancel: {
            sleepTask.cancel()
            Task { [weak self] in await self?.finishBackoff(id) }
        }
        sleepTask.cancel()
    }

    /// Ends the backoff wait `id` when its timer fires, unless retryNow() or close() already ended
    /// it. Checking the id, not just "is a wait stored", matters: by the time an old timer fires,
    /// the stored wait can be a newer one, and resuming the old continuation again crashes.
    private func finishBackoff(_ id: UUID) {
        guard let waiter = retryWaiter, waiter.id == id else { return }
        retryWaiter = nil
        waiter.continuation.resume()
    }

    private func waitForSession(timeoutNanoseconds: UInt64) async -> Bool {
        if sessionReady { return true }
        if closed || authenticationRejected { return false }
        let id = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeoutNanoseconds)
            await self?.expireSessionWaiter(id)
        }
        let ready = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                if self.closed || self.authenticationRejected || Task.isCancelled {
                    continuation.resume(returning: false)
                } else if self.sessionReady {
                    continuation.resume(returning: true)
                } else {
                    self.sessionWaiters[id] = continuation
                }
            }
        } onCancel: {
            timeoutTask.cancel()
            Task { [weak self] in await self?.expireSessionWaiter(id) }
        }
        timeoutTask.cancel()
        return ready
    }

    private func expireSessionWaiter(_ id: UUID) {
        guard let waiter = sessionWaiters.removeValue(forKey: id) else { return }
        waiter.resume(returning: false)
    }

    func markSessionReady() {
        sessionReady = true
        sessionOpened = true
        lastAckAt = .now
        let waiters = sessionWaiters
        sessionWaiters.removeAll()
        for (_, waiter) in waiters { waiter.resume(returning: true) }
    }
}
