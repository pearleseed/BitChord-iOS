import BitChordCore
import Foundation

extension SourceResolver {

    // MARK: The race

    /// The best stream `sources` can serve for `target` — all asked at once — with the source that
    /// answered, or nil.
    ///
    /// Raced, not queued: measured on '9:45', JioSaavn answered in ~0.4 s and an addon in ~13.5 s,
    /// and queued behind it JioSaavn's 320 lost to YouTube every time. Rank still decides who is
    /// asked and breaks ties between answers that arrive together: once a usable answer is in, the
    /// others get ``coalesceWindow`` to cross the line and the best of those present wins (Android
    /// folded in whatever had already completed at that instant; Swift task groups can't poll, so
    /// "already completed" is "completed within a few milliseconds"). Then the rest are cancelled
    /// — unless `waitForAll`, the patient upgrade path, which must not let a fast lower tier cancel
    /// a later, better rendition.
    ///
    /// With `provesFirstBytes` (a track's start, and the copy an upgrade swaps in), an answer counts
    /// only once its server has sent audio (``firstBytesArrive(_:)``): a URL is not sound, and a
    /// dead one falls to the next source.
    func bestAcross(
        _ sources: [MusicSource],
        _ target: TrackMatcher.Target,
        _ tier: StreamRequest.Tier,
        waitForAll: Bool = false,
        strictLength: Bool = false,
        requireSharedArtist: Bool = false,
        provesFirstBytes: Bool = false,
        patience: TimeInterval? = nil,
        lookupLimit: TimeInterval? = nil,
        isEligible: @escaping @Sendable (MusicSource) -> Bool = { _ in true },
        accept: @escaping @Sendable (MusicSource, ResolvedStream) -> Bool = { _, _ in true }
    ) async throws -> (MusicSource, ResolvedStream)? {
        guard !sources.isEmpty else { return nil }
        enum Event: Sendable {
            case answer(Int, ResolvedStream?)
            case settle
        }
        let atmos = await environment.atmosWanted()
        return try await withThrowingTaskGroup(of: Event.self) { group in
            if let lookupLimit {
                group.addTask {
                    try await Task.sleep(for: .seconds(lookupLimit))
                    return .settle
                }
            }
            for (index, source) in sources.enumerated() {
                let resolve: @Sendable () async throws -> Event = {
                    // One line per source asked, answer or not: a source that had nothing, or was
                    // cut off by another's answer, otherwise leaves no trace at all.
                    let asked = ContinuousClock.now
                    do {
                        var stream = try await self.matchAndStream(
                            source, target, tier,
                            waitForAll: waitForAll, strictLength: strictLength,
                            requireSharedArtist: requireSharedArtist, atmosWanted: atmos
                        )
                        SourcesLog.d(
                            """
                            \(source.displayName) answered '\(target.title)' with\
                             \(stream?.format.summary ?? "nothing")\u{20}
                            """
                                + "in \(TrackLog.ms(since: asked))ms")
                        // Weighed before it is proved: no request for a copy that wouldn't be taken.
                        if let found = stream, !isEligible(source) || !accept(source, found) { stream = nil }
                        if provesFirstBytes, let found = stream {
                            let sounded = await self.firstBytesArrive(found)
                            try Task.checkCancellation()
                            SourcesLog.d(
                                "\(source.displayName)'s copy of '\(target.title)' "
                                    + (sounded ? "sent its first bytes" : "sent no audio; passing over it")
                                    + " at \(TrackLog.ms(since: asked))ms")
                            if !sounded { stream = nil }
                        }
                        return .answer(index, stream)
                    } catch {
                        SourcesLog.d(
                            """
                            \(source.displayName) stopped looking for '\(target.title)' after\
                             \(TrackLog.ms(since: asked))ms
                            """
                                + (error is CancellationError
                                    ? " (no longer needed)" : ": \(error.localizedDescription)"))
                        throw error
                    }
                }
                group.addTask {
                    guard lookupLimit != nil else { return try await resolve() }
                    // The playback upgrade can settle without waiting on a provider that
                    // continues working after cancellation. Only its answer is joined here.
                    let once = OneShotContinuation<Result<Event, Error>>()
                    let work = Task {
                        do { once.resume(returning: .success(try await resolve())) } catch {
                            once.resume(returning: .failure(error))
                        }
                    }
                    defer { work.cancel() }
                    let result = await withTaskCancellationHandler {
                        await withCheckedContinuation { once.wait($0) }
                    } onCancel: {
                        once.resume(returning: .failure(CancellationError()))
                    }
                    try Task.checkCancellation()
                    // A source invalidated by the registry can cancel its own lookup.
                    // That does not invalidate another provider's answer.
                    switch result {
                    case .failure(let error) where error is CancellationError: return .answer(index, nil)
                    default: return try result.get()
                    }
                }
            }
            defer { group.cancelAll() }
            var answers: [(index: Int, stream: ResolvedStream)] = []
            func bestAnswer() -> (MusicSource, ResolvedStream)? {
                let best = answers.filter { isEligible(sources[$0.index]) }.min { left, right in
                    if Self.isBetter(left.stream.format, than: right.stream.format) { return true }
                    if Self.isBetter(right.stream.format, than: left.stream.format) { return false }
                    return left.index < right.index
                }
                return best.map { (sources[$0.index], $0.stream) }
            }
            var settling = false
            var outstanding = sources.count
            while let event = try await group.next() {
                switch event {
                case .settle:
                    try Task.checkCancellation()
                    return bestAnswer()
                case .answer(let index, let stream):
                    outstanding -= 1
                    guard let stream, isEligible(sources[index]) else { break }
                    answers.append((index, stream))
                    // Waiting for all, a `patience` still bounds how long a usable answer waits on
                    // the rest: one source that stops answering mustn't hold it for its timeouts.
                    if let settleAfter = waitForAll ? patience : Optional(Self.coalesceWindow), !settling,
                        outstanding > 0
                    {
                        settling = true
                        group.addTask {
                            try await Task.sleep(for: .seconds(settleAfter))
                            return .settle
                        }
                    }
                }
                if outstanding == 0 { break }
            }
            try Task.checkCancellation()
            return bestAnswer()
        }
    }

    /// Searches `source` for `target` and streams it if an answer really is that recording.
    ///
    /// Each matcher query is tried in turn: the first failing is usually the catalogue disagreeing
    /// about how a track is *filed*. A source that throws gets no second chance — that is its
    /// server having a problem.
    func matchAndStream(
        _ source: MusicSource,
        _ target: TrackMatcher.Target,
        _ tier: StreamRequest.Tier,
        waitForAll: Bool = false,
        strictLength: Bool = false,
        requireSharedArtist: Bool = false,
        atmosWanted: Bool? = nil
    ) async throws -> ResolvedStream? {
        let atmos: Bool
        if let atmosWanted { atmos = atmosWanted } else { atmos = await environment.atmosWanted() }
        for query in TrackMatcher.queries(target) {
            guard
                let candidates = try await attempt(
                    source,
                    {
                        try await source.search(query, limit: Self.matchCandidates, waitForAll: waitForAll, tier: tier)
                    })
            else { return nil }
            var matches = TrackMatcher.ranked(candidates, target)
            if requireSharedArtist {
                matches = matches.filter { TrackMatcher.sharesArtist(target.artist, $0.artist) }
            }
            // JioSaavn can hold different audio under one title and artist on different releases.
            // With no album on the requested track there is no honest way to choose; a unique
            // fullest credit may, otherwise this source is a miss and the known-correct fallback
            // stands.
            if source.kind == .jioSaavn, TrackMatcher.hasConflictingAlbums(matches, target) {
                guard let canonical = TrackMatcher.uniquelyMostCreditedCloseMatch(matches, target) else {
                    SourcesLog.w(
                        "\(source.displayName) returned conflicting albums for '\(target.title)'; refusing to guess")
                    continue
                }
                SourcesLog.d(
                    """
                    \(source.displayName) resolved conflicting albums for '\(target.title)' using the\
                     uniquely fullest credit: '\(canonical.artist)'
                    """
                )
                matches = [canonical]
            }
            // Standing in for one specific recording: the same length to the second or so.
            if strictLength {
                matches = matches.filter { TrackMatcher.withinSeconds($0, target, Self.upgradeDriftSec) }
            } else if !target.isVideo {
                matches = matches.filter { Self.mayStartSongRow($0, target, from: source) }
            }
            if matches.isEmpty { continue }
            return try await streamBest(source, matches, target, tier, atmosWanted: atmos)
        }
        return nil
    }

    /// Whether `match` is near enough to a song row's length to start it (``startDriftSec``). The
    /// matcher's 30 s, and 90 s for a credited artist, are for a video's intro and outro, and let a
    /// same-titled recording 35 s longer take the row from the right copy that answered 7 ms later.
    /// A row or a copy stating no length has nothing to compare, and stays as it was.
    private static func mayStartSongRow(
        _ match: Song, _ target: TrackMatcher.Target, from source: MusicSource
    ) -> Bool {
        guard let wanted = target.durationSec, let got = TrackMatcher.secondsOf(match.durationText),
            abs(wanted - got) > startDriftSec
        else { return true }
        SourcesLog.d(
            "\(source.displayName) has '\(match.title)' at \(TrackMatcher.durationText(got)), "
                + "too far from the row's \(TrackMatcher.durationText(wanted)) to start it")
        return false
    }
}
