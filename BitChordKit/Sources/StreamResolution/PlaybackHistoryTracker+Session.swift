import BitChordCore
import Foundation
import os

private struct TrackerSessionState: Sendable {
    var reportedSeconds = 0
    /// Set before the network call, so a slow flush can't stack up behind itself.
    var flushingTo = 0
    var atrSent = false
}

extension PlaybackHistoryTracker {

    final class Session: Sendable {
        let videoId: String
        let cpn: String
        let tracking: PlaybackTrackingURLs
        let owner: StreamAuthSession
        private let state = OSAllocatedUnfairLock(initialState: TrackerSessionState())

        init(videoId: String, cpn: String, tracking: PlaybackTrackingURLs, owner: StreamAuthSession) {
            self.owner = owner
            self.videoId = videoId
            self.cpn = cpn
            self.tracking = tracking
        }

        func claimAtrIfDue(at positionSeconds: Int) -> Bool {
            state.withLock { state in
                guard !state.atrSent && positionSeconds >= tracking.atrAfterSeconds else { return false }
                state.atrSent = true
                return true
            }
        }

        func claimProgressFlushIfDue(at positionSeconds: Int, interval: Int) -> Bool {
            state.withLock { state in
                guard positionSeconds - max(state.reportedSeconds, state.flushingTo) >= interval else {
                    return false
                }
                state.flushingTo = max(state.flushingTo, positionSeconds)
                return true
            }
        }

        func beginFlush(to positionSeconds: Int, final: Bool) -> Bool {
            state.withLock { state in
                // A final report is worth sending even at a position already covered: it is the
                // `final=1` that matters, not the number.
                if !final && positionSeconds <= state.reportedSeconds { return false }
                state.flushingTo = max(state.flushingTo, positionSeconds)
                return true
            }
        }

        func markReported(_ seconds: Int) {
            state.withLock { state in
                state.reportedSeconds = max(state.reportedSeconds, seconds)
            }
        }
    }

    /// Every change of `registeredPlays`, for as long as the stream is iterated.
    public func registeredPlayUpdates() -> AsyncStream<Int> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<Int>.makeStream()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    /// Call when `videoId` becomes audible — on play/resume and when the queue moves on. A
    /// no-op while the same track is already being tracked, so a pause/resume does not register
    /// a second play.
    public func onPlaying(_ videoId: String) async {
        guard YouTubeVideoId.isValid(videoId) else { return }
        // A downloaded track plays perfectly well with the radio off; nothing here is urgent
        // enough to wait for connectivity, so an offline play is skipped outright.
        guard isNetworkAvailable() else { return }
        if current?.videoId == videoId || opening?.videoId == videoId { return }
        let play = Opening(videoId: videoId)
        opening = play
        guard let owner = await auth.streamAuthSession(), opening == play, !Task.isCancelled else {
            finishOpening(play)
            return
        }
        spawn {
            await self.openWithRetries(play, owner: owner)
            await self.finishOpening(play)
        }
    }

    /// Call when the queue moves to a different track. The previous session's watched time is
    /// flushed before it is dropped, so a track skipped at two minutes is reported as two minutes.
    public func onTrackChanged(positionSeconds: Int) async {
        opening = nil
        guard let closing = current else { return }
        current = nil
        spawn { await self.flush(closing, positionSeconds: positionSeconds, final: true) }
    }

    /// Periodic progress for the current track, in seconds played. Cheap to call often — it only
    /// hits the network every `reportIntervalSeconds` of new audio.
    public func onProgress(videoId: String, positionSeconds: Int) async {
        guard let session = current, session.videoId == videoId else { return }
        if session.claimAtrIfDue(at: positionSeconds) {
            if let atr = session.tracking.atrURL {
                spawn { await self.pingAtr(atr, cpn: session.cpn, videoId: videoId, owner: session.owner) }
            }
        }
        // Against `flushingTo`, not `reportedSeconds`: a ping can take longer than the sampling
        // interval, and gating on a value written only after the request returned fired the same
        // report several times over.
        guard session.claimProgressFlushIfDue(at: positionSeconds, interval: Self.reportIntervalSeconds) else {
            return
        }
        spawn { await self.flush(session, positionSeconds: positionSeconds, final: false) }
    }

    /// Close out the current play for good — the queue running dry, or playback going away.
    /// Neither fires a track transition, so without this a session that ended by finishing its
    /// last song reported everything except the part that says it finished.
    public func onPlaybackFinished(positionSeconds: Int) async {
        await onTrackChanged(positionSeconds: positionSeconds)
    }

    /// Waits until every ping started so far has finished. For tests and orderly shutdown.
    func waitUntilIdle() async {
        while let entry = tasks.first {
            await entry.value.value
        }
    }

    // MARK: - Internals

    private func spawn(_ work: @escaping @Sendable () async -> Void) {
        let id = UUID()
        let task = Task {
            await work()
            self.taskFinished(id)
        }
        tasks[id] = task
    }

    private func taskFinished(_ id: UUID) { tasks[id] = nil }

    private func finishOpening(_ play: Opening) {
        if opening == play { opening = nil }
    }

    /// `open`, given more than one chance. Stops early on the answers that will not change:
    /// another track having become current, the session having opened, and YouTube declining
    /// to issue a tracking block at all. Only genuine failures are repeated.
    private func openWithRetries(_ play: Opening, owner: StreamAuthSession) async {
        let videoId = play.videoId
        for attempt in 0..<Self.openAttempts {
            if opening != play || Task.isCancelled { return }
            let settled: Bool
            do {
                settled = try await open(play, owner: owner)
            } catch is CancellationError {
                // Not a failure, and not ours to swallow: stop retrying and end promptly,
                // as Android's `openWithRetries` rethrowing `CancellationException` did.
                return
            } catch {
                streamLog.warning(
                    """
                    history registration failed for \(videoId, privacy: .private) (attempt\
                     \(attempt + 1)/\(Self.openAttempts)): \(error.localizedDescription, privacy: .private)
                    """
                )
                settled = false
            }
            if settled || opening != play { return }
            if attempt < Self.openAttempts - 1 {
                try? await Task.sleep(nanoseconds: UInt64(openRetryDelay * 1_000_000_000))
            }
        }
    }

    /// - Returns: whether there is anything left to try. False means worth repeating.
    private func open(_ play: Opening, owner: StreamAuthSession) async throws -> Bool {
        let videoId = play.videoId
        return try await gate.run {
            guard await self.opening == play else { return true }
            guard let sts = await self.signatureTimestamp() else {
                streamLog.warning("no signature timestamp yet; retrying history for \(videoId, privacy: .private)")
                return false
            }
            guard let auth = await self.auth.streamAuthSession(), auth == owner else { return true }
            let visitor = await self.visitorData(for: auth)
            guard await self.opening == play else { return true }
            guard
                let tracking = try await self.fetchTracking(
                    videoId: videoId, signatureTimestamp: sts, auth: auth, visitorData: visitor)
            else {
                // A verdict, not a failure — asking again with the same timestamp gets the same answer.
                streamLog.debug("no playback tracking for \(videoId, privacy: .private) (the player declined)")
                return true
            }
            guard await self.opening == play else { return true }
            let fresh = Session(
                videoId: videoId, cpn: InnerTubeStreamExtractor.newCpn(), tracking: tracking, owner: owner)
            let status = try await self.pingStats(
                tracking.playbackURL, cpn: fresh.cpn, auth: auth, visitorData: visitor, extras: [])
            await self.install(fresh, for: play)
            streamLog.debug("history entry created for \(videoId, privacy: .private) (HTTP \(status))")
            return true
        }
    }

    private func install(_ session: Session, for play: Opening) {
        guard opening == play else { return }
        current = session
        registeredPlays += 1
        for continuation in subscribers.values { continuation.yield(registeredPlays) }
    }

    private func flush(_ target: Session, positionSeconds: Int, final: Bool) async {
        guard let url = target.tracking.watchtimeURL else { return }
        guard target.beginFlush(to: positionSeconds, final: final) else { return }
        do {
            try await gate.run {
                guard let auth = await self.auth.streamAuthSession(), auth == target.owner else { return }
                let visitor = await self.visitorData(for: auth)
                var extras = [
                    URLQueryItem(name: "st", value: "0"),
                    URLQueryItem(name: "et", value: String(positionSeconds)),
                    // Where the playhead is, as distinct from how much was watched: `et` bounds a
                    // segment, `cmt` is a position.
                    URLQueryItem(name: "cmt", value: String(positionSeconds)),
                    URLQueryItem(name: "state", value: final ? "paused" : "playing")
                ]
                if final { extras.append(URLQueryItem(name: "final", value: "1")) }
                let status = try await self.pingStats(
                    url, cpn: target.cpn, auth: auth, visitorData: visitor, extras: extras)
                target.markReported(positionSeconds)
                streamLog.debug(
                    """
                    watchtime \(positionSeconds)s reported for\
                     \(target.videoId, privacy: .private)\(final ? " (final)" : "", privacy: .public) (HTTP\
                     \(status))
                    """
                )
            }
        } catch {
            streamLog.warning(
                """
                watchtime ping failed for \(target.videoId, privacy: .private):\
                 \(error.localizedDescription, privacy: .private)
                """
            )
        }
    }

    private func markReported(_ target: Session, _ seconds: Int) {
        target.markReported(seconds)
    }

    func pingAtr(_ url: URL, cpn: String, videoId: String, owner: StreamAuthSession) async {
        do {
            guard let auth = await auth.streamAuthSession(), auth == owner else { return }
            let visitor = await visitorData(for: auth)
            // Its base URL already carries `ver`, `c` and `cver`, so unlike the others it is sent as-is.
            var request = URLRequest(url: Self.appending([URLQueryItem(name: "cpn", value: cpn)], to: url))
            statsHeaders(&request, auth: auth, visitorData: visitor)
            _ = try await session.data(for: request)
        } catch {
            streamLog.warning(
                "atr ping failed for \(videoId, privacy: .private): \(error.localizedDescription, privacy: .private)")
        }
    }

    func visitorData(for auth: StreamAuthSession) async -> String? {
        if let own = auth.visitorData, !own.isEmpty { return own }
        return await anonymousVisitorData()
    }

    /// The player response fetched *with* the session, purely to read back `playbackTracking`.
    ///
    /// `signatureTimestamp` is not optional in practice: without a current one Google answers
    /// HTTP 200, `UNPLAYABLE`, "The page needs to be reloaded", and simply omits the tracking
    /// block — so no ping is ever sent and nothing fails loudly enough to notice.
    func fetchTracking(
        videoId: String, signatureTimestamp: Int, auth: StreamAuthSession, visitorData: String?
    ) async throws -> PlaybackTrackingURLs? {
        let request = try Self.trackingRequest(
            videoId: videoId, signatureTimestamp: signatureTimestamp, auth: auth, visitorData: visitorData,
            language: language(), now: now()
        )
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw StreamResolutionError.noPlayableStream(detail: "tracking request HTTP \(status)")
        }
        let decoded = try PlayerResponse.decode(data)
        guard let tracking = PlaybackTrackingURLs(decoded.playbackTracking) else {
            let playability = decoded.playabilityStatus
            streamLog.warning(
                """
                player response has no playbackTracking for \(videoId, privacy: .private)\
                 (status=\(playability?.status ?? "-", privacy: .public),\
                 reason=\(playability?.explanation ?? "-", privacy: .private), sts=\(signatureTimestamp))
                """
            )
            return nil
        }
        return tracking
    }
}
