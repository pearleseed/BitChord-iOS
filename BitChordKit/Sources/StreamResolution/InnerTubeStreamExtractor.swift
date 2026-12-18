import BitChordCore
import Foundation

/// A stream one client offered, and the identity its media fetch has to wear.
/// Port of `InnerTubeXResolver.Extracted`.
struct ExtractedStream: Sendable, Equatable {
    var videoId: String
    var url: URL
    var itag: Int
    var kbps: Int
    var mimeType: String
    var loudnessDb: Double?
    var contentLength: Int64?
    var approxDurationMs: Int64?
    var clientName: String
    var profileId: String
    var headers: [String: String]
    var expiresAt: Date?

    var isPremium: Bool { itag == 141 }

    var resolved: ResolvedYouTubeStream {
        ResolvedYouTubeStream(
            videoId: videoId, url: url, itag: itag, kbps: kbps, mimeType: mimeType, loudnessDb: loudnessDb,
            contentLength: contentLength, approxDurationMs: approxDurationMs, clientName: clientName,
            profileId: profileId, mediaHeaders: headers, expiresAt: expiresAt
        )
    }
}

/// How a walk over the catalog ended.
enum ExtractionOutcome: Sendable, Equatable {
    case found(ExtractedStream)
    /// No client produced a usable stream.
    /// - permanent: a verdict about the track, when the answers support one.
    /// - offered: whether any client listed a format of the wanted container at all.
    case exhausted(permanent: PermanentReason?, offered: Bool, detail: String)
}

/// Walks the client catalog for one videoId and returns the first usable stream. Port of
/// `InnerTubeXResolver` — the part of InnerTubeX this app used — with NewPipe's failsafe folded
/// in as the catalog's cipher tier.
///
/// Also the memory of what it minted: each URL's exact headers (so the media fetch is dressed
/// as the client that asked) and which client to bench when googlevideo refuses one mid-play.
actor InnerTubeStreamExtractor {
    let session: URLSession
    private let catalog: [StreamClientProfile]
    let visitorData: StreamVisitorDataStore
    let cipher: StreamCipherSolver?
    let poTokens: StreamPoTokenProvider?
    let auth: StreamAuthProvider?
    let language: @Sendable () -> String
    let now: @Sendable () -> Date

    /// What each minted URL was, so its fetch can be dressed and its refusal attributed.
    private var minted: [URL: ExtractedStream] = [:]
    private var mintedOrder: [URL] = []
    /// Clients refused a track mid-playback, by videoId, and until when.
    private var excluded: [String: [String: Date]] = [:]
    /// Tracks whose Premium rendition was refused mid-playback, and until when.
    private var premiumRefused: [String: Date] = [:]
    /// Clients whose URLs keep failing the probe across tracks, and until when. See `noteProbe`.
    private var benchedUntil: [String: Date] = [:]
    private var consecutiveProbeFailures: [String: Int] = [:]

    static let excludeDuration: TimeInterval = 10 * 60
    static let benchDuration: TimeInterval = 10 * 60
    /// Refusals in a row, across different tracks, before a client sits the walk out.
    static let benchAfterFailures = 3
    static let maxRemembered = 64
    static let requestTimeout: TimeInterval = 10

    init(
        session: URLSession, catalog: [StreamClientProfile], visitorData: StreamVisitorDataStore,
        cipher: StreamCipherSolver?, poTokens: StreamPoTokenProvider?, auth: StreamAuthProvider?,
        language: @escaping @Sendable () -> String, now: @escaping @Sendable () -> Date
    ) {
        self.session = session
        self.catalog = catalog
        self.visitorData = visitorData
        self.cipher = cipher
        self.poTokens = poTokens
        self.auth = auth
        self.language = language
        self.now = now
    }

    // MARK: - Nonces

    static let nonceAlphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")

}

extension InnerTubeStreamExtractor {

    /// The first client in the catalog, not excluded or skipped, whose answer holds a usable
    /// format for `selection`.
    func extract(videoId: String, selection: StreamSelection, skip: Set<String>) async -> ExtractionOutcome {
        await extract(
            videoId: videoId, selection: selection, skip: skip,
            session: auth?.streamAuthSession(), privateUpload: false)
    }

    func extract(
        videoId: String, selection: StreamSelection, skip: Set<String>,
        session authSession: StreamAuthSession?, privateUpload: Bool
    ) async -> ExtractionOutcome {
        guard !privateUpload || authSession?.sapisid != nil else {
            return .exhausted(permanent: nil, offered: false, detail: "private upload requires sign-in")
        }
        let allowPremium = selection.requestsPremium && !isPremiumRefused(for: videoId)
        let preferPremium = PremiumAudioPolicy.shouldRequest(
            optedIn: allowPremium && authSession?.premiumAudioEnabled == true,
            signedIn: authSession?.sapisid != nil, canDecode: true, ceilingKbps: selection.maxKbps)
        let candidates = StreamClientProfile.playbackCatalog(
            catalog, privateUpload: privateUpload, preferAuthenticated: preferPremium)
        let ruledOut = excludedClients(for: videoId).union(skip)
        var permanent: [PermanentReason] = []
        var answers = 0
        var offered = false
        var refreshedVisitorData = false
        var timeouts = 0
        var details: [String] = []

        var queue = candidates.filter { !ruledOut.contains($0.id) && !isBenched($0.id) }
        if queue.isEmpty {
            // Everything benched: better to ask a benched client than nobody.
            queue = candidates.filter { !ruledOut.contains($0.id) }
        }
        var index = 0
        while index < queue.count {
            let profile = queue[index]
            if profile.usesPlayerScript && cipher == nil {
                index += 1
                continue
            }
            let response: PlayerResponse
            do {
                response = try await requestPlayer(profile, videoId: videoId, auth: authSession)
            } catch is CancellationError {
                break
            } catch {
                if Task.isCancelled { break }
                details.append("\(profile.id): \(error.localizedDescription)")
                streamLog.warning(
                    """
                    \(profile.id, privacy: .public) player request failed for \(videoId, privacy: .private):\
                     \(error.localizedDescription, privacy: .private)
                    """
                )
                // No network, or one that stopped answering: every other client would fail the
                // same way, each after a request timeout of its own. One timeout alone may
                // be one slow host, so it takes a second in a row, from the next client, to end
                // the walk: a client that answers in between shows the network is up.
                if Self.isOffline(error) { break }
                if (error as? URLError)?.code == .timedOut {
                    timeouts += 1
                    if timeouts >= 2 { break }
                }
                index += 1
                continue
            }
            answers += 1
            timeouts = 0
            switch PlayabilityVerdict.classify(response.playabilityStatus) {
            case .botCheck:
                details.append("\(profile.id): bot check")
                if !refreshedVisitorData {
                    // Once per walk: an id can be burned while the session around it is fine.
                    refreshedVisitorData = true
                    _ = await visitorData.visitorData(refresh: true)
                    continue
                }
            case .refused(let why):
                details.append("\(profile.id): \(why)")
            case .permanent(let reason):
                details.append("\(profile.id): \(reason)")
                permanent.append(reason)
            case .playable:
                let formats = response.audioFormats
                let selection =
                    selection.requestsPremium && !(preferPremium && response.authenticated)
                    ? StreamSelection.playback(maxKbps: selection.maxKbps) : selection
                if selection.offersContainer(formats) { offered = true }
                guard let format = selection.pick(from: formats) else {
                    details.append("\(profile.id): no usable format")
                    break
                }
                do {
                    let stream = try await makeStream(format, response: response, profile: profile, videoId: videoId)
                    remember(stream)
                    return .found(stream)
                } catch is CancellationError {
                    break
                } catch {
                    if Task.isCancelled { break }
                    details.append("\(profile.id): \(error.localizedDescription)")
                    streamLog.warning(
                        """
                        \(profile.id, privacy: .public) format for \(videoId, privacy: .private) unusable:\
                         \(error.localizedDescription, privacy: .private)
                        """
                    )
                }
            }
            index += 1
        }
        return .exhausted(
            permanent: Self.verdict(permanent, answers: answers), offered: offered,
            detail: details.isEmpty ? "no client to ask" : details.joined(separator: "; ")
        )
    }

    /// The device has no network at all. Fast, possibly host-specific failures (a refused
    /// connection, an unknown host) and a dropped connection (a Wi-Fi to cellular switch, after
    /// which the next request may well go through) still let the walk try the next client.
    static func isOffline(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(error.code)
    }

    /// A permanent verdict needs support. An age gate or region block from any client that
    /// answered stands (the ones that did not say so said something vaguer, like WEB_REMIX's
    /// "Video unavailable" for anything that is not music). "Removed" needs every answer to agree.
    static func verdict(_ reasons: [PermanentReason], answers: Int) -> PermanentReason? {
        let specific = reasons.filter { $0 != .removed }
        if let strongest = specific.min() { return strongest }
        if !reasons.isEmpty, reasons.count == answers { return .removed }
        return nil
    }

    // MARK: - Minted URLs

    /// Headers the media fetch for `url` must carry, when this extractor minted it.
    func headers(for url: URL) -> [String: String]? { minted[url]?.headers }

    /// Records that googlevideo refused `url` mid-playback.
    /// - Returns: the videoId it was minted for, or nil when this extractor did not mint it.
    func onRefused(_ url: URL) async -> String? {
        guard let refused = minted.removeValue(forKey: url) else { return nil }
        if refused.isPremium {
            refusePremium(videoId: refused.videoId)
            return refused.videoId
        }
        exclude(videoId: refused.videoId, profileId: refused.profileId)
        // A refused deciphered URL is the signal the cipher config may be stale; it has its own cooldown.
        if let profile = catalog.first(where: { $0.id == refused.profileId }), profile.usesPlayerScript {
            await cipher?.refreshAfterStreamRejection()
        }
        return refused.videoId
    }

    private func refusePremium(videoId: String) {
        streamLog.warning("Premium audio refused for \(videoId, privacy: .private); falling back to standard")
        if premiumRefused.count >= Self.maxRemembered, premiumRefused[videoId] == nil {
            let current = now()
            premiumRefused = premiumRefused.filter { $0.value > current }
            if premiumRefused.count >= Self.maxRemembered,
                let oldest = premiumRefused.min(by: { $0.value < $1.value })?.key
            {
                premiumRefused[oldest] = nil
            }
        }
        premiumRefused[videoId] = now().addingTimeInterval(Self.excludeDuration)
    }

    private func isPremiumRefused(for videoId: String) -> Bool {
        guard let until = premiumRefused[videoId] else { return false }
        if now() < until { return true }
        premiumRefused[videoId] = nil
        return false
    }

    func clearPremiumRefusals() {
        premiumRefused.removeAll()
    }

    func exclude(videoId: String, profileId: String) {
        streamLog.warning(
            "\(profileId, privacy: .public) refused \(videoId, privacy: .private); skipping it for this track")
        if excluded.count >= Self.maxRemembered, excluded[videoId] == nil {
            let current = now()
            excluded = excluded.filter { entry in entry.value.values.contains { $0 > current } }
            // Still full of live entries: the one that lapses soonest goes, the rest keep their word.
            if excluded.count >= Self.maxRemembered,
                let oldest = excluded.min(by: {
                    ($0.value.values.max() ?? .distantPast) < ($1.value.values.max() ?? .distantPast)
                })?.key
            {
                excluded[oldest] = nil
            }
        }
        excluded[videoId, default: [:]][profileId] = now().addingTimeInterval(Self.excludeDuration)
    }

    /// A new cookie or visitor means a new hearing for every client.
    func onSessionChanged() {
        excluded.removeAll()
        premiumRefused.removeAll()
        minted.removeAll()
        mintedOrder.removeAll()
        benchedUntil.removeAll()
        consecutiveProbeFailures.removeAll()
    }

    /// Feeds the probe's verdict back. A client whose URLs are refused on three different tracks
    /// in a row sits the walk out for ten minutes, so a whole-catalog regression (ANDROID_VR's
    /// one-minute URLs, today) costs three tracks a wasted request each rather than every track.
    /// One success clears the count.
    func noteProbe(profileId: String, ok succeeded: Bool) {
        if succeeded {
            consecutiveProbeFailures[profileId] = nil
            benchedUntil[profileId] = nil
            return
        }
        let failures = (consecutiveProbeFailures[profileId] ?? 0) + 1
        if consecutiveProbeFailures.count >= Self.maxRemembered, consecutiveProbeFailures[profileId] == nil,
            let victim = consecutiveProbeFailures.min(by: { $0.value < $1.value })?.key
        {
            consecutiveProbeFailures.removeValue(forKey: victim)
        }
        consecutiveProbeFailures[profileId] = failures
        if failures >= Self.benchAfterFailures {
            streamLog.warning("\(profileId, privacy: .public) benched after \(failures) refused URLs in a row")
            if benchedUntil.count >= Self.maxRemembered, benchedUntil[profileId] == nil {
                let current = now()
                benchedUntil = benchedUntil.filter { $0.value > current }
                if benchedUntil.count >= Self.maxRemembered,
                    let earliestExpiry = benchedUntil.min(by: { $0.value < $1.value })?.key
                {
                    benchedUntil.removeValue(forKey: earliestExpiry)
                }
            }
            benchedUntil[profileId] = now().addingTimeInterval(Self.benchDuration)
            consecutiveProbeFailures[profileId] = 0
        }
    }

    func isBenched(_ profileId: String) -> Bool {
        guard let until = benchedUntil[profileId] else { return false }
        if now() < until { return true }
        benchedUntil[profileId] = nil
        return false
    }

    private func excludedClients(for videoId: String) -> Set<String> {
        guard var entries = excluded[videoId] else { return [] }
        let current = now()
        entries = entries.filter { $0.value > current }
        excluded[videoId] = entries.isEmpty ? nil : entries
        return Set(entries.keys)
    }

    private func remember(_ stream: ExtractedStream) {
        let current = now()
        if minted[stream.url] != nil {
            mintedOrder.removeAll { $0 == stream.url }
        }
        minted[stream.url] = stream
        mintedOrder.append(stream.url)
        if minted.count > Self.maxRemembered {
            // Evict expired streams first, then oldest-inserted entries up to the capacity bound.
            var remaining: [URL] = []
            remaining.reserveCapacity(mintedOrder.count)
            for url in mintedOrder {
                if let exp = minted[url]?.expiresAt, exp <= current {
                    minted.removeValue(forKey: url)
                } else {
                    remaining.append(url)
                }
            }
            while minted.count > Self.maxRemembered, !remaining.isEmpty {
                let oldest = remaining.removeFirst()
                minted.removeValue(forKey: oldest)
            }
            mintedOrder = remaining
        }
    }
}
