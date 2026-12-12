import BitChordCore
import Foundation

extension SourceResolver {

    /// Opens the best of `matches` that can serve `tier`: rows advertising the tier first (see
    /// ``preferred(_:target:wantsLossless:atmosWanted:)``), and what comes back is checked — a
    /// module that can't serve lossless doesn't always say so and hands back a 128 kbps MP3 with
    /// the right title. The under-quality stream is kept as a floor (the best of what was refused).
    func streamBest(
        _ source: MusicSource,
        _ matches: [Song],
        _ target: TrackMatcher.Target,
        _ tier: StreamRequest.Tier,
        atmosWanted: Bool
    ) async throws -> ResolvedStream? {
        let wantsLossless = tier == .lossless
        var settleFor: ResolvedStream?
        for match in Self.preferred(matches, target: target, wantsLossless: wantsLossless, atmosWanted: atmosWanted)
            .prefix(Self.streamAttempts)
        {
            let trackId = SourceRegistry.parseTrackKey(match.videoId)?.trackId ?? match.videoId
            guard var stream = try await attempt(source, { try await source.stream(trackId: trackId, tier: tier) })
            else {
                SourcesLog.d(
                    """
                    \(source.displayName) has no stream for '\(match.title)' (\(trackId)); trying its next\
                     match, if any
                    """
                )
                continue
            }
            // The row knows how long the recording is; the URL doesn't.
            stream.durationSeconds = TrackMatcher.secondsOf(match.durationText) ?? stream.durationSeconds
            stream.sourceConfigId = source.configId
            let served = stream.format
            let row =
                "'\(match.title)' by '\(match.artist)' id='\(match.videoId)' album='\(match.albumName ?? "?")' "
                    + """
                    duration=\(match.durationText ?? "?")\
                     row=\(target.durationSec.map(TrackMatcher.durationText) ?? "?")\u{20}
                    """
                + "explicit=\(match.isExplicit.map(String.init) ?? "?")"
            if !wantsLossless || served.isLossless == true || served.isDolbyAtmos || Self.statesNothingLossy(served) {
                SourcesLog.d("\(source.displayName) matched \(row) → \(served.summary)")
                return stream
            }
            SourcesLog.d("\(source.displayName) offered \(served.summary) for \(row); looking further")
            stream.belowRequest = true
            if settleFor == nil || Self.isBetter(stream.format, than: settleFor!.format) { settleFor = stream }
        }
        return settleFor
    }

    /// Whether `stream`'s server starts sending audio within ``firstBytesTimeout``: one small range
    /// with the stream's own headers, read to its first byte and dropped. A lossless copy behind a
    /// slow server (an add-on fronting another service can take seconds to its first byte) must not
    /// win a start YouTube's copy could already have made, and one whose server refuses it, or
    /// hasn't answered by then, is not one to start on or swap to. For a remote playlist it is the
    /// playlist's server that answers. A file this device converted or holds has nothing to prove.
    func firstBytesArrive(_ stream: ResolvedStream) async -> Bool {
        if let id = stream.sourceConfigId, !permitsPlayback(sourceID: id) { return false }
        guard let scheme = stream.url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return true }
        var request = URLRequest(url: stream.url)
        for (name, value) in stream.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-\(Self.firstBytesRange - 1)", forHTTPHeaderField: "Range")
        let session = environment.session
        let sounded = try? await withDeadline(Self.firstBytesTimeout) { @Sendable [request] () async throws -> Bool in
            let (bytes, response) = try await session.bytes(for: request)
            guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
                return false
            }
            for try await _ in bytes { return true }
            return false
        }
        return sounded ?? false
    }

    /// Runs `block`, turning a failure into nil and a log line: a source that throws costs the
    /// *source* its turn, not the track its playback. Cancellation is rethrown.
    func attempt<T>(_ source: MusicSource, _ block: () async throws -> T?) async throws -> T? {
        do {
            return try await block()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            SourcesLog.w("\(source.displayName) failed: \(error.localizedDescription)")
            return nil
        }
    }

    func withTimeout<T: Sendable>(
        _ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T? {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }

    // MARK: Rules (pure)

    /// The matching rows in the order worth opening. Length decides which recording first: when any
    /// candidate agrees with the runtime to within ``sameRecordingSec``, only those are eligible (a
    /// 185 s DJ edit once beat the 180 s album track on the strength of the word `flac`). Then,
    /// when immersive audio is wanted, the Atmos row first — a catalogue may publish the mix as its
    /// own row, and picking the row is the only way to hear it. Then lossless between equals.
    /// Stable throughout, so the matcher's confidence order survives inside each tier.
    public static func preferred(
        _ matches: [Song], target: TrackMatcher.Target, wantsLossless: Bool, atmosWanted: Bool
    ) -> [Song] {
        let sameLength = matches.filter { TrackMatcher.withinSeconds($0, target, sameRecordingSec) }
        let eligible = sameLength.isEmpty ? matches : sameLength
        if atmosWanted, let immersive = SourceQuality.immersive {
            let immersiveFirst =
                eligible.filter { $0.sourceQuality == immersive } + eligible.filter { $0.sourceQuality != immersive }
            if immersiveFirst.first?.sourceQuality == immersive { return immersiveFirst }
        }
        guard wantsLossless else { return eligible }
        return eligible.filter { $0.sourceQuality == .lossless } + eligible.filter { $0.sourceQuality != .lossless }
    }

    /// Whether `candidate` is a better rendition than `current`: immersive first (an Atmos stream
    /// is E-AC-3 and answers `isLossless == false`, so testing lossless first made the Atmos rule
    /// unreachable), then lossless, then bitrate. Nil `current` is beaten by anything.
    public static func isBetter(_ candidate: StreamFormat, than current: StreamFormat?) -> Bool {
        guard let current else { return true }
        if candidate.isDolbyAtmos != current.isDolbyAtmos { return candidate.isDolbyAtmos }
        if candidate.isLossless != current.isLossless { return candidate.isLossless == true }
        return (candidate.kbps ?? 0) > (current.kbps ?? 0)
    }

    /// Whether `candidate` is enough better than `playing` to be worth a seam in the audio. Never
    /// away from an immersive mix; lossless and Atmos always; lossy only with a gain of
    /// ``upgradeMinGainKbps`` (160 → 320 clears it; 128 → 192 does not). An unmeasured side is a no.
    public static func worthSwapping(_ candidate: StreamFormat, playing: StreamFormat?) -> Bool {
        if playing?.isDolbyAtmos == true, !candidate.isDolbyAtmos { return false }
        if candidate.isLossless == true || candidate.isDolbyAtmos { return true }
        guard let gained = candidate.kbps, let base = playing?.kbps else { return false }
        return gained - base >= upgradeMinGainKbps
    }

    /// Whether two runtimes are close enough to swap one into the other mid-play. Unknown is a no.
    public static func sameRecordingAs(_ candidateSec: Int?, _ playingSec: Int?) -> Bool {
        guard let candidateSec, let playingSec else { return false }
        return abs(candidateSec - playingSec) <= upgradeDriftSec
    }

    /// Whether a lossy candidate is worth keeping as a file over YouTube's AAC: it must beat the top
    /// of YouTube's ladder. An unstated bitrate is a no — a download names its file before the
    /// first byte lands.
    public static func beatsYouTubeAac(_ candidate: StreamFormat) -> Bool {
        (candidate.kbps ?? 0) > youTubeBestAacKbps
    }

    /// Unknown is not lossy: a source that states neither a codec nor a bitrate has declined to
    /// describe the stream. A stated bitrate is different — nothing states a bitrate for a FLAC.
    static func statesNothingLossy(_ format: StreamFormat) -> Bool {
        format.isLossless == nil && format.kbps == nil
    }

    /// The sources ranked above `configId`; one not in `active` ranks last.
    static func rankedAbove(_ configId: String, _ active: [MusicSource]) -> [MusicSource] {
        let index = active.firstIndex { $0.configId == configId } ?? active.count
        return Array(active.prefix(index))
    }
}
