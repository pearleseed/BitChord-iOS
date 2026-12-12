import BitChordCore
import Foundation

extension SourceResolver {

    // MARK: Entry points (Android's)

    /// A `bitchord://source?s=…&t=…&n=…` URI (``SourceRegistry/trackURI(configId:trackId:)`` or
    /// PlaybackPolicy's `PlaybackURI.source`), resolved; nil when nothing enabled could serve it.
    public func resolve(uri: String, request: StreamRequest) async throws -> ResolvedStream? {
        guard let components = URLComponents(string: uri),
            let configId = components.queryItems?.first(where: { $0.name == "s" })?.value,
            let trackId = components.queryItems?.first(where: { $0.name == "t" })?.value
        else { return nil }
        return try await resolve(configId: configId, trackId: trackId, target: Self.target(in: uri), request: request)
    }

    /// The recording a playback URI describes (`n` title, `a` artist, `d` seconds, `l` album,
    /// `e` explicit, `m` music video), for matching it elsewhere.
    public static func target(in uri: String) -> TrackMatcher.Target {
        let items = URLComponents(string: uri)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        return TrackMatcher.Target(
            value("n") ?? "",
            value("a") ?? "",
            durationSec: value("d").flatMap { Int($0) },
            album: value("l"),
            isExplicit: value("e").map { $0 == "1" },
            isVideo: value("m") == "1"
        )
    }

    /// A source-backed track: the pinned source, stepped over when it fails, with a lossless
    /// upgrade from a higher-ranked source first when lossless is asked for and the pin can't.
    public func resolve(
        configId: String, trackId: String, target: TrackMatcher.Target, request: StreamRequest
    ) async throws -> ResolvedStream? {
        try await AddonPolicy.$downloading.withValue(request.purpose == .download) {
            try await resolveSelection(configId: configId, trackId: trackId, target: target, request: request)
        }
    }

    private func resolveSelection(
        configId: String, trackId: String, target: TrackMatcher.Target, request: StreamRequest
    ) async throws -> ResolvedStream? {
        let tier = request.tier
        // Downloads aren't budgeted by the connection's ceiling (see forDownload).
        let active =
            request.purpose == .download ? registry.active(download: true) : registry.activeForPlayback(request)
        // A pin identifies where the row came from; it does not override the source switch. Looking
        // the instance up directly reopened disabled sources' tracks already in the queue.
        let pinned = active.first { $0.configId == configId }

        if tier == .lossless, pinned?.kind.canServeLossless != true {
            for source in Self.rankedAbove(configId, active) where source.kind.canServeLossless {
                guard let upgraded = try await matchAndStream(source, target, tier) else { continue }
                // Only a genuinely lossless answer beats the pin: a lossless-capable source that
                // settled for a transcode of this track has not beaten the listener's own source.
                guard upgraded.format.isLossless == true else { continue }
                SourcesLog.d("lossless upgrade: '\(target.title)' served by \(source.displayName)")
                return upgraded
            }
        }

        if let pinned, var stream = try await attempt(pinned, { try await pinned.stream(trackId: trackId, tier: tier) })
        {
            stream.sourceConfigId = pinned.configId
            return stream
        }

        // Last resort: a track whose own source is down is still a track the user asked for.
        guard let (source, stream) = try await bestAcross(active.filter { $0.configId != configId }, target, tier)
        else {
            return nil
        }
        SourcesLog.d("fallback: '\(target.title)' served by \(source.displayName)")
        return stream
    }

    /// The stream for a YouTube track from a source ranked above YouTube, or nil. Every ranked
    /// source is asked at once and the first playable answer taken — this is the latency-critical
    /// half, racing YouTube's own walk; ``upgradeFor(_:playing:servedBy:request:)`` is where a slow
    /// source's better answer gets its hearing.
    public func substituteForYouTube(
        _ target: TrackMatcher.Target, request: StreamRequest
    ) async throws
        -> ResolvedStream?
    {
        try await substituteForYouTube(target, request: request, lookupLimit: substituteTimeout)
    }

    func substituteForYouTube(
        _ target: TrackMatcher.Target, request: StreamRequest, lookupLimit: TimeInterval
    ) async throws -> ResolvedStream? {
        // Video rows keep YouTube's own stream: a catalogue match is another recording and can be a
        // wrong song altogether.
        guard target.title.nonBlank != nil, !target.isVideo else { return nil }
        let candidates = upgradeSources(request, excluding: nil)
        // Give the providers the deadline directly. An outer task group would still
        // wait for a cancelled provider when handing this lookup to the upgrade.
        guard
            let (source, stream) = try await bestAcross(
                candidates, target, request.tier, provesFirstBytes: true, lookupLimit: lookupLimit,
                isEligible: { self.isActive($0, for: request) }
            )
        else {
            return nil
        }
        SourcesLog.d(
            "substituted: '\(target.title)' served by \(source.displayName) over YouTube at \(stream.format.summary)"
                + (stream.belowRequest ? " (below request)" : ""))
        return stream
    }

    /// The reliable last rung for a source-backed item whose stream failed in the player: YouTube
    /// only (the failed source must not return the same URL), found by metadata, strictly.
    public func youtubeFallback(_ target: TrackMatcher.Target) async throws -> ResolvedStream? {
        guard target.title.nonBlank != nil, !target.isVideo else { return nil }
        guard let youtube = registry.active().first(where: { $0.kind == .youtube }) else { return nil }
        let stream = try await matchAndStream(
            youtube, target, .best,
            strictLength: target.durationSec != nil,
            requireSharedArtist: true
        )
        if stream != nil {
            SourcesLog.d("YouTube fallback matched '\(target.title)' after its higher-quality source failed")
        }
        return stream
    }

    /// The copy of `target` held by a source quick enough to ask before the track plays
    /// (``SourceKind/worthPrefetching``), or nil. The caller must pin what it gets (PlaybackPolicy's
    /// StreamChoice) before caching a byte, or playback re-runs the race and may write a second
    /// source's bytes into the same cache entry.
    public func prefetchSubstitute(
        _ target: TrackMatcher.Target, request: StreamRequest
    ) async throws
        -> ResolvedStream?
    {
        guard target.title.nonBlank != nil, !target.isVideo else { return nil }
        let active = registry.activeForPlayback(request)
        guard let youtube = active.first(where: { $0.kind == .youtube }) else { return nil }
        let quick = Self.rankedAbove(youtube.configId, active).filter { $0.kind.worthPrefetching }
        guard !quick.isEmpty, let (source, stream) = try await bestAcross(quick, target, request.tier) else {
            return nil
        }
        SourcesLog.d("warmed: '\(target.title)' from \(source.displayName) at \(stream.format.summary)")
        return stream
    }

    /// A stream that genuinely beats what is playing, for a track already playing — or nil.
    ///
    /// Every ranked source is asked at once, patiently (`waitForAll`), including lossy ones: the
    /// bar is ``worthSwapping(_:playing:)``, not "satisfies the request", and a 320 kbps AAC clears
    /// it over YouTube's AAC. `target` must carry the runtime of the track actually playing: length
    /// is the check a title can't fake. `servedBy` is left out (asking it again only reproduces the
    /// stream playing). A copy whose server won't send it (a 502, a dead link) is passed over for
    /// the next source's, rather than chosen and then dropped by the upgrade's own warm-up.
    public func upgradeFor(
        _ target: TrackMatcher.Target,
        playing: StreamFormat?,
        servedBy: String? = nil,
        request: StreamRequest
    ) async throws -> ResolvedStream? {
        guard target.title.nonBlank != nil, target.durationSec != nil, !target.isVideo else { return nil }
        let candidates = upgradeSources(request, excluding: servedBy)
        guard
            let (source, chosen) = try await bestAcross(
                candidates, target, request.tier,
                waitForAll: true, strictLength: true, requireSharedArtist: true, provesFirstBytes: true,
                patience: Self.upgradePatience, lookupLimit: upgradeLookupTimeout,
                isEligible: { self.isActive($0, for: request) },
                accept: { candidate, stream in
                    let worth = Self.worthSwapping(stream.format, playing: playing)
                    if !worth {
                        // Named rather than skipped silently: a silent skip reads like a source having
                        // nothing.
                        SourcesLog.d(
                            "\(candidate.displayName)'s \(stream.format.summary) isn't worth swapping "
                                + "'\(target.title)' off \(playing?.summary ?? "an unmeasured stream")")
                    }
                    return worth
                }
            )
        else { return nil }
        SourcesLog.d("upgrade found: '\(target.title)' at \(chosen.format.summary) from \(source.displayName)")
        return chosen
    }

    /// The copy of a track about to be downloaded that is worth keeping over YouTube's, or nil.
    ///
    /// 1. **Bit-exact, in rank order** — on the lossless tier only. The first genuinely lossless
    ///    (or Dolby Atmos) file wins outright.
    /// 2. **The best lossy copy otherwise**, raced across everything else at once, weighed with
    ///    ``isBetter(_:than:)``. JioSaavn's 320 comes in here.
    /// 3. **YouTube**, by returning nil — also when the best lossy copy doesn't clear
    ///    ``beatsYouTubeAac(_:)``.
    ///
    /// The capped tier (Standard, 128 kbps) returns nil at once: a source can't be asked for *that*
    /// rung, only for its best. On the best tier (High) a bit-exact answer is refused — someone who
    /// chose High chose the smaller file. Uses ``SourceRegistry/active()``, not the playback list:
    /// a download isn't budgeted by the streaming ceiling.
    public func forDownload(
        _ target: TrackMatcher.Target, request: StreamRequest = .download(.lossless)
    ) async throws
        -> ResolvedStream?
    {
        guard target.title.nonBlank != nil else { return nil }
        return try await AddonPolicy.$downloading.withValue(true) {
            try await downloadCandidate(target, request: request)
        }
    }

    private func downloadCandidate(_ target: TrackMatcher.Target, request: StreamRequest) async throws
        -> ResolvedStream?
    {
        let wantsLossless: Bool
        switch request.tier {
        case .lossless: wantsLossless = true
        case .best: wantsLossless = false
        case .capped: return nil
        }
        let active = registry.active(download: true)
        // An absent (disabled) YouTube means everything enabled outranks it.
        let youtubeId = active.first { $0.kind == .youtube }?.configId ?? ""
        let ranked = Self.rankedAbove(youtubeId, active)
        let strictLength = target.durationSec != nil
        let bitExact = wantsLossless ? ranked.filter { $0.kind.canServeLossless } : []
        let elsewhere = ranked.filter { source in !bitExact.contains { $0 === source } }

        // Asked now, read at the end, raced: these differ in speed by two orders of magnitude and
        // the whole lookup is on a clock.
        async let elsewhereBest = bestAcross(
            elsewhere, target, .best,
            waitForAll: true, strictLength: strictLength,
            accept: { source, stream in
                let succeeded = wantsLossless || stream.format.isLossless != true
                if !succeeded {
                    SourcesLog.d(
                        "\(source.displayName) offered \(stream.format.summary); more than this download asked for")
                }
                return succeeded
            }
        )

        var best: (MusicSource, ResolvedStream)?
        for source in bitExact {
            guard
                let stream = try await matchAndStream(
                    source, target, request.tier, waitForAll: true, strictLength: strictLength)
            else {
                continue
            }
            // Atmos is not bit-exact PCM but it is the premium rendition playback prefers.
            if stream.format.isLossless == true || stream.format.isDolbyAtmos {
                SourcesLog.d("download: '\(target.title)' from \(source.displayName) at \(stream.format.summary)")
                return stream
            }
            SourcesLog.d("\(source.displayName) offered \(stream.format.summary) to download; not lossless or Dolby")
            if Self.isBetter(stream.format, than: best?.1.format) { best = (source, stream) }
        }
        if let (source, stream) = try await elsewhereBest, Self.isBetter(stream.format, than: best?.1.format) {
            best = (source, stream)
        }
        guard let (winner, chosen) = best else { return nil }
        guard Self.beatsYouTubeAac(chosen.format) else {
            SourcesLog.d(
                """
                best offered for '\(target.title)' is \(winner.displayName)'s \(chosen.format.summary);\
                 taking YouTube's AAC over that
                """
            )
            return nil
        }
        SourcesLog.d(
            "download: '\(target.title)' from \(winner.displayName) at \(chosen.format.summary), over YouTube's AAC")
        return chosen
    }

    /// Whether anything outranks YouTube right now — answerable from the source list alone, which
    /// lets the cache and read-ahead decide how to treat a YouTube id before asking anyone.
    public func canSubstituteForYouTube(_ request: StreamRequest) -> Bool {
        (registry.activeForPlayback(request).firstIndex { $0.kind == .youtube } ?? 0) > 0
    }

    public func hasUpgradeSource(_ request: StreamRequest, excluding servedBy: String?) -> Bool {
        guard let servedBy else { return canSubstituteForYouTube(request) }
        return !upgradeSources(request, excluding: servedBy).isEmpty
    }

    private func upgradeSources(_ request: StreamRequest, excluding servedBy: String?) -> [MusicSource] {
        let active = registry.activeForPlayback(request)
        guard let youtube = active.first(where: { $0.kind == .youtube }) else { return [] }
        return Self.rankedAbove(youtube.configId, active).filter { $0.configId != servedBy }
    }

    private func isActive(_ source: MusicSource, for request: StreamRequest) -> Bool {
        registry.activeForPlayback(request).contains { $0 === source }
    }
}
