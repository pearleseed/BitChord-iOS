import BitChordCore
import Foundation

// Ports data/sources/SourceResolver.kt, plus the playback race Android ran in
// PlaybackService.resolveWithModulePriority (so this type can be the app's one StreamResolving).
//
// Android derived the request inside (`requestForNow()` read the settings and the connection);
// here every entry point takes Core's StreamRequest, which the caller builds with
// `AppSettings.playbackStreamRequest(for:)` or `.downloadStreamRequest`.

public enum SourceResolutionError: LocalizedError, Equatable {
    /// Nothing enabled could serve the track, and there was no YouTube resolver to fall back to.
    case noSource(String)

    public var errorDescription: String? {
        switch self {
        case .noSource(let title): return "No source could play '\(title)'"
        }
    }
}

/// Turns a queued track into an openable stream, using whichever source can best serve it.
///
/// Two things happen here that no single ``MusicSource`` does: the quality question is answered
/// once, from the request, and the order is applied — a track is pinned to the source that produced
/// it, but a pin is a starting point: with lossless asked for, a higher-ranked source that can serve
/// the same recording bit-exact goes first, and a source that fails is stepped over.
///
/// Whether another source *has* the same recording is ``TrackMatcher``'s question, and every search
/// here goes through it, so the library, a playlist, radio and search all substitute on identical
/// terms.
///
/// As a ``StreamResolving`` (``resolveStream(for:request:)``) it is what the app hands Playback and
/// Downloads: source ladder first, YouTube (the injected resolver) as the fallback.
public final class SourceResolver: StreamResolving, @unchecked Sendable {
    let registry: SourceRegistry
    let environment: SourceEnvironment
    private let directSourceWait: TimeInterval
    private let aheadSourceWait: TimeInterval
    let substituteTimeout: TimeInterval
    let upgradeLookupTimeout: TimeInterval
    private let lookupsLock = NSLock()
    /// The ranked sources' lookups a YouTube win left running, by video id; see ``takeStillLooking(_:)``.
    private var stillLooking: [String: Task<ResolvedStream?, Never>] = [:]

    /// The optional waits replace the default caps of the same names for tests.
    public init(
        registry: SourceRegistry, directSourceWait: TimeInterval? = nil, aheadSourceWait: TimeInterval? = nil,
        substituteTimeout: TimeInterval? = nil, upgradeLookupTimeout: TimeInterval? = nil
    ) {
        self.registry = registry
        self.directSourceWait = directSourceWait ?? Self.directSourceWait
        self.aheadSourceWait = aheadSourceWait ?? Self.aheadSourceWait
        self.substituteTimeout = substituteTimeout ?? Self.substituteTimeout
        self.upgradeLookupTimeout = upgradeLookupTimeout ?? Self.upgradeLookupTimeout
        environment = registry.environment
    }

    // MARK: Constants

    /// Answers per query worth weighing: the matcher scores the whole list, so the album cut below
    /// three covers and a sped-up edit is still in reach.
    static let matchCandidates = 15
    /// Matching rows worth actually opening (each is a round trip).
    static let streamAttempts = 3
    /// How far a replacement's runtime may sit from the playing track's: rounding, nothing else.
    static let upgradeDriftSec = 2
    /// How far a copy's stated length may sit from a song row's and still start it. Measured against
    /// the add-ons on 222 tracks: 3 s turned away right masters with no nearer copy, and 4 s turned
    /// away a 3:30 row whose add-on copies run 3:25. The other versions 5 s off sit on rows with a nearer copy the
    /// matcher prefers;
    /// from 6 s up what comes in is mostly tributes, covers and other versions.
    static let startDriftSec = 5
    /// How close two runtimes have to be to be the same cut of a song.
    static let sameRecordingSec = 3
    /// The top of YouTube's AAC ladder (itag 141 at 256 kbps signed in).
    static let youTubeBestAacKbps = 256
    /// Sized off the two rates this decides between: YouTube around 160, a lossy module tier 320.
    static let upgradeMinGainKbps = 96
    /// How long answers arriving just after the first usable one still count as "together".
    static let coalesceWindow: TimeInterval = 0.03
    /// How long the second look waits on the other sources once it has a copy worth swapping: room
    /// for a slow catalogue's better answer, not for a dead one's timeouts. A lossy win that wasn't
    /// the lossless asked for gets a second pass, which finds a slower source's answer cached.
    static let upgradePatience: TimeInterval = 8
    /// The second look's source lookup limit when no usable copy arrives.
    static let upgradeLookupTimeout: TimeInterval = 20
    /// The range ``firstBytesArrive(_:)`` asks for. Only its first byte is waited for; the rest is
    /// there so a server that only answers ranges a player would ask for answers this one too.
    static let firstBytesRange = 16 * 1_024
    /// How long ``firstBytesArrive(_:)`` waits for that first byte: the YouTube probe's budget
    /// (`StreamURLProbe.timeout`). A server slower than that to start can't keep a track playing.
    static let firstBytesTimeout: TimeInterval = 6
    /// How long a ``StreamRequest/waitsForSources`` track holds YouTube's ready stream for a ranked
    /// source, counted from when YouTube's stream is ready. Past it YouTube plays and the upgrade
    /// takes over, so a slow catalogue costs a wait, never a stall.
    static let directSourceWait: TimeInterval = 12
    /// How long a look ahead in Queue only waits for the ranked sources (both their search and
    /// holding YouTube's stream for them): a track ahead isn't playing, so the wait costs nothing
    /// audible, and the track starts on their copy rather than YouTube's.
    static let aheadSourceWait: TimeInterval = 60
    /// Android `PlaybackService.SUBSTITUTE_TIMEOUT_MS`: long enough for a module's index, engine
    /// and search, short enough that a dead server costs a pause, not a stall.
    static let substituteTimeout: TimeInterval = 20
    /// Android `Downloads.SOURCE_LOOKUP_MS`.
    static let downloadLookupTimeout: TimeInterval = 60

}

extension SourceResolver {

    // MARK: StreamResolving

    public func permitsPlayback(sourceID: String) -> Bool {
        registry.active().contains { $0.configId == sourceID }
    }

    public func permitsDownload(_ stream: ResolvedStream) -> Bool {
        guard stream.origin == .addon else { return true }
        guard let id = stream.sourceConfigId else { return false }
        return registry.active(download: true).contains { source in
            guard source.configId == id, source.kind == .addon, let config = source.config else { return false }
            return stream.addonBaseDigest == AddonPolicy.digest(config.baseUrl)
        }
    }

    /// The app-facing entry point.
    ///
    /// - A source-backed track (`src:` id) resolves through ``resolve(configId:trackId:target:request:)``,
    ///   then YouTube's matching row (``youtubeFallback(_:)``).
    /// - A YouTube track, for playback, races ``substituteForYouTube(_:request:)`` against YouTube's
    ///   own resolve: the first to produce a stream wins (Android `resolveWithModulePriority`). A
    ///   source's stream has to be sending audio before it counts, as YouTube's has already been
    ///   probed: the race is to sound, not to a URL.
    ///   A YouTube answer that won while ranked sources were still looking comes back
    ///   ``ResolvedStream/belowRequest`` — the signal for Playback's quality upgrade to call
    ///   ``upgradeFor(_:playing:servedBy:request:)`` once audio is running. The sources' lookup is
    ///   not cancelled but handed to that second look (``takeStillLooking(_:)``), which takes its
    ///   answer before searching again.
    ///   With ``StreamRequest/waitsForSources`` YouTube's stream is held instead, for up to
    ///   ``directSourceWait`` after it is ready: a ranked source that answers in that time starts the
    ///   track, ranked sources that find nothing release YouTube's stream at once, and the cap running
    ///   out releases it ``ResolvedStream/belowRequest``.
    /// - A download (`request.purpose == .download`) asks ``forDownload(_:request:)`` first.
    public func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
        if song.privateUploadOwner != nil { return try await youTube(song, request: request) }
        let target = TrackMatcher.targetOf(song)
        if let key = SourceRegistry.parseTrackKey(song.videoId) {
            if let stream = try await resolve(
                configId: key.configId, trackId: key.trackId, target: target, request: request)
            {
                return stream
            }
            if let stream = try await youtubeFallback(target) { return stream }
            throw SourceResolutionError.noSource(song.title)
        }
        if request.purpose == .download {
            if let stream = try await withTimeout(
                Self.downloadLookupTimeout, { try await self.forDownload(target, request: request) }) ?? nil
            {
                return stream
            }
            return try await youTube(song, request: request)
        }
        return try await raceYouTube(song, target: target, request: request)
    }

    private func youTube(_ song: Song, request: StreamRequest) async throws -> ResolvedStream {
        guard let resolver = environment.youTubeStreams else { throw SourceResolutionError.noSource(song.title) }
        return try await resolver.resolveStream(for: song, request: request)
    }

    /// First past the post between the ranked sources and YouTube's own walk.
    private func raceYouTube(
        _ song: Song, target: TrackMatcher.Target, request: StreamRequest
    ) async throws
        -> ResolvedStream
    {
        guard let resolver = environment.youTubeStreams else {
            if let stream = try await substituteForYouTube(target, request: request) { return stream }
            throw SourceResolutionError.noSource(song.title)
        }
        guard canSubstituteForYouTube(request), !target.isVideo, target.title.nonBlank != nil else {
            return try await resolver.resolveStream(for: song, request: request)
        }
        enum Leg: Sendable {
            case substitute(ResolvedStream?)
            case youTube(Result<ResolvedStream, Error>)
            case waitedLongEnough
        }
        let started = ContinuousClock.now
        func note(_ what: String) {
            SourcesLog.d("race for '\(target.title)': \(what) at \(TrackLog.ms(since: started))ms")
        }
        // Queue only's look at a track ahead: nobody is waiting to hear it, so the ranked sources
        // get as long as a slow catalogue needs (a cold lossless file can take an add-on well past
        // the play-time limits) for the track to start on their copy.
        let ahead = request.waitsForSources && request.readsAheadFromSources
        // Ahead, the hold is counted from the race's start, as the sources' limit is, and runs out
        // before it: a look that gives up still marks YouTube's copy for the upgrade however late
        // YouTube was ready.
        let holdCap = ahead ? self.aheadSourceWait : self.directSourceWait
        let sourcesTimeout =
            ahead ? self.aheadSourceWait + (self.substituteTimeout - self.directSourceWait) : self.substituteTimeout
        // The sources' lookup runs outside the race, so a YouTube win can hand it, still running, to
        // the second look (Android `DirectSourceGate.startedOnYouTube`) instead of cancelling it.
        // Their limit still bounds it. Every other way out of the race cancels it.
        let lookup = Task<ResolvedStream?, Never> {
            try? await self.substituteForYouTube(target, request: request, lookupLimit: sourcesTimeout)
        }
        var handedOff = false
        defer { if !handedOff { lookup.cancel() } }
        return try await withThrowingTaskGroup(of: Leg.self) { group in
            group.addTask {
                let found = await Self.answer(of: lookup)
                try Task.checkCancellation()
                return .substitute(found)
            }
            group.addTask {
                do { return .youTube(.success(try await resolver.resolveStream(for: song, request: request))) } catch {
                    return .youTube(.failure(error))
                }
            }
            defer { group.cancelAll() }
            var youTubeResult: Result<ResolvedStream, Error>?
            var substituteDone = false
            var held: ResolvedStream?
            while let leg = try await group.next() {
                switch leg {
                case .substitute(let stream?):
                    note("a ranked source won with \(stream.format.summary)")
                    return stream
                case .substitute(nil):
                    substituteDone = true
                    note("no ranked source had it" + (youTubeResult == nil ? "; waiting on YouTube" : ""))
                    if let youTubeResult { return try youTubeResult.get() }
                    if let held {
                        note("releasing YouTube's held stream")
                        return held
                    }
                case .youTube(.success(var stream)):
                    if request.waitsForSources, !substituteDone {
                        held = stream
                        note("YouTube ready with \(stream.format.summary); holding it for the ranked sources")
                        let spent = started.duration(to: .now)
                        let hold =
                            ahead
                            ? max(
                                0,
                                holdCap - Double(spent.components.seconds) - Double(spent.components.attoseconds) / 1e18
                            ) : holdCap
                        group.addTask {
                            try await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
                            return .waitedLongEnough
                        }
                        continue
                    }
                    // The sources are still looking: sound now, quality shortly after.
                    if !substituteDone {
                        stream.belowRequest = true
                        handOff(lookup, for: song.videoId)
                        handedOff = true
                    }
                    note(
                        "YouTube won with \(stream.format.summary)"
                            + (substituteDone ? "" : "; ranked sources still looking, handed to the second look"))
                    return stream
                case .youTube(let failure):
                    // A YouTube walk that ended without a URL has not won anything: an age-gated
                    // track YouTube will never serve may be one a catalogue has.
                    youTubeResult = failure
                    note("YouTube failed" + (substituteDone ? "" : "; waiting on the ranked sources"))
                    if substituteDone { return try failure.get() }
                case .waitedLongEnough:
                    guard var stream = held else { continue }
                    stream.belowRequest = true
                    handOff(lookup, for: song.videoId)
                    handedOff = true
                    note("no ranked source in time; YouTube plays and the upgrade carries on with their lookup")
                    return stream
                }
            }
            if let youTubeResult { return try youTubeResult.get() }
            throw SourceResolutionError.noSource(song.title)
        }
    }

    /// The ranked sources' lookup for `videoId` that was still running when YouTube won its race,
    /// handed over once (Android `DirectSourceGate.stillLooking`): whoever takes it owns it, and
    /// cancels it if it no longer wants the answer. Nil once it has finished untaken.
    public func takeStillLooking(_ videoId: String) -> Task<ResolvedStream?, Never>? {
        lookupsLock.withLock { stillLooking.removeValue(forKey: videoId) }
    }

    private func handOff(_ lookup: Task<ResolvedStream?, Never>, for videoId: String) {
        lookupsLock.withLock { stillLooking[videoId] = lookup }
        // Kept only while it runs, as Android's is: one nobody took finishes into the sources'
        // caches, where a later search finds its answer.
        Task { [weak self] in
            _ = await lookup.value
            guard let self else { return }
            self.lookupsLock.withLock {
                if self.stillLooking[videoId] == lookup { self.stillLooking[videoId] = nil }
            }
        }
    }

    /// `lookup`'s answer, or nil as soon as the caller is cancelled: the wait is let go of, the
    /// lookup isn't.
    static func answer(of lookup: Task<ResolvedStream?, Never>) async -> ResolvedStream? {
        // Boxed: the gate keeps an early value in an optional, where a bare nil would read as none.
        struct Answer: Sendable { var stream: ResolvedStream? }
        if Task.isCancelled { return nil }
        let gate = ResumeOnce<Answer>()
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Answer, Never>) in
                gate.install(continuation)
                Task { gate.resume(with: Answer(stream: await lookup.value)) }
            }
        } onCancel: {
            gate.resume(with: Answer(stream: nil))
        }
        return answer.stream
    }
}
