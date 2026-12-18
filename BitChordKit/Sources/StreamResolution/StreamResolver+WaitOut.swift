import BitChordCore
import Foundation

extension StreamResolver {

    /// The embedded player's URL asked again until it serves: now, then up to
    /// ``embeddedWarmUpRetries`` more times ``embeddedWarmUpInterval`` apart. Nil if it never does.
    func waitOut(_ found: ExtractedStream, videoId: String, started: Date) async -> ResolvedYouTubeStream? {
        TrackLog.d(
            Self.logCategory,
            "no other client could play it; waiting out \(found.profileId)'s URL (up to "
                + "\(Self.embeddedWarmUpRetries) × \(Self.embeddedWarmUpInterval) s)", about: videoId)
        for attempt in 0...Self.embeddedWarmUpRetries {
            if attempt > 0 { try? await Task.sleep(for: .seconds(Self.embeddedWarmUpInterval)) }
            let verdict = await probe.probe(found.url, headers: found.headers)
            // Only a refusal is the warm-up; anything else is the network, and waiting won't help.
            guard verdict == .reachable else {
                if verdict == .refused { continue } else { return nil }
            }
            await extractor.noteProbe(profileId: found.profileId, ok: true)
            let milliseconds = Int(now().timeIntervalSince(started) * 1000)
            streamLog.debug(
                """
                resolved \(videoId, privacy: .private) via \(found.profileId, privacy: .public) after its\
                 warm-up, in \(milliseconds)ms
                """
            )
            TrackLog.d(
                Self.logCategory,
                "YouTube: \(found.profileId) itag \(found.itag) @ \(found.kbps) kbps, probed, in \(milliseconds)ms",
                about: videoId)
            return found.resolved
        }
        // Refused through every retry; a network failure returned above without a strike.
        await extractor.noteProbe(profileId: found.profileId, ok: false)
        return nil
    }

    // MARK: - Memory

    func freshRemembered(_ videoId: String) -> ResolvedYouTubeStream? {
        guard let entry = recent[videoId] else { return nil }
        let current = now()
        let withinTTL = current.timeIntervalSince(entry.timestamp) < configuration.urlTTL
        let beforeExpiry =
            entry.stream.expiresAt.map { current.addingTimeInterval(configuration.expiryMargin) < $0 } ?? true
        if withinTTL && beforeExpiry { return entry.stream }
        recent[videoId] = nil
        return nil
    }

    func remember(_ stream: ResolvedYouTubeStream) {
        if recent.count >= Self.maxRemembered {
            let cutoff = now().addingTimeInterval(-configuration.urlTTL)
            recent = recent.filter { $0.value.timestamp >= cutoff }
            if recent.count >= Self.maxRemembered { recent.removeAll() }
        }
        recent[stream.videoId] = Remembered(stream: stream, timestamp: now())
    }

    func unplayableReason(_ videoId: String) -> String? {
        guard let entry = unplayable[videoId] else { return nil }
        if now().timeIntervalSince(entry.timestamp) < configuration.unplayableTTL { return entry.reason }
        unplayable[videoId] = nil
        return nil
    }

    func rememberUnplayable(_ videoId: String, reason: String) {
        if unplayable.count > Self.maxRemembered { unplayable.removeAll() }
        unplayable[videoId] = Verdict(reason: reason, timestamp: now())
    }
}
