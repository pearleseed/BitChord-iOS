import AVFoundation
import AudioCache
import BitChordCore
import Playback
import PlaybackPolicy
import Sources
import os

extension PlaybackSourceFactory {

    /// Whether `song` plays YouTube's own upload because the listener pinned it there, or because a
    /// copy above YouTube broke it (``fallBackToYouTube(_:)``). Without a `youTube` resolver (tests)
    /// there is no pin to honour, and a source-backed row isn't a YouTube id at all.
    func isPinnedToYouTube(_ song: Song) -> Bool {
        (isPinnedToOriginal(song.videoId) || streamChoice.substitutesRefused(for: song.videoId))
            && youTube != nil && SourceRegistry.parseTrackKey(song.videoId) == nil
    }

    /// The read-ahead plan for the tracks following the one playing, in play order, up to
    /// ``AudioStreamCache/queueDepth``. Applies Android's `prefetchQueue` filters, because bytes
    /// spent under a key playback will not read are bytes wasted:
    ///
    /// - a row with a parsable track key plays from its own server (or a local/network copy), never
    ///   googlevideo;
    /// - a downloaded or pinned-to-YouTube row plays a file (or a rendition read-ahead does not
    ///   fill);
    /// - the stream URL warmed is YouTube's, never an add-on's answer (see `warmer` below), except
    ///   with Direct source stream's Queue only, where the whole race runs and waits for the ranked
    ///   sources, and its answer is kept for the track to start on (its copy then goes onto disk:
    ///   the next track's whole on an unmetered connection, otherwise only the opening);
    /// - when a source outranks YouTube for this request, only the stream URL is warmed: read-ahead
    ///   resolving to YouTube on its own would write Opus into the entry a substitute is about to
    ///   fill from another server, under the same key. Except Off's next track, when a quick source
    ///   has it (``quickCopy``, Android's `prefetchSubstitute`): the track's open asks it first and
    ///   starts on its answer, and read-ahead fetches that same copy whole;
    /// - with Always and a source ranked above YouTube, nothing: the track's open asks the sources
    ///   itself, and a YouTube URL warmed for it would go unused (Android switches ordinary
    ///   read-ahead off in Direct mode).
    ///
    /// A row whose copy above YouTube broke (``fallBackToYouTube(_:)``) only has YouTube's URL warmed.
    func prefetchItems(for songs: [Song]) -> [AudioCachePrefetchItem] {
        guard let cache else { return [] }
        let request = request()
        let needsSource = !canSubstitute(request)
        if request.waitsForSources, !needsSource { return [] }
        let resolver = self.resolver
        // The URL warm-up goes to YouTube's own resolver, as Android's `prefetchQueue` does: through
        // `resolver` it would be the whole race, every add-on searched and asked for a stream of a
        // track that may never play, with URLs minted minutes before they're used.
        let warmer = youTube ?? resolver
        let onRefused = self.onRefused
        let session = self.session
        let atmos = atmosAllowed()
        let readAheadStreams = self.readAheadStreams
        let scope = readAheadScope()
        let segmented = self.segmented
        let queueChanges = self.queueChanges
        let soundingWait = self.soundingWait
        let unmetered = isUnmetered()
        let wantsPremium = premiumEnabled() && (request.maxKbps ?? Int.max) >= 256
        // Queue only: an add-on's stream for a track ahead is the point, so the race waits for the
        // ranked sources as Always does at play time; the track then starts on what it found.
        let waiting = {
            var asked = request
            asked.waitsForSources = true
            return asked
        }()
        // The sources' copy of a track ahead as the cache fetches it, or nil: YouTube's plays under
        // its own key, and a playlist the cache can't lay out isn't cached at all.
        let copySource: @Sendable (ResolvedStream) async -> (any AudioRangeDataSource)? = { stream in
            guard stream.origin != .youtube else { return nil }
            if let id = stream.sourceConfigId, !resolver.permitsPlayback(sourceID: id) { return nil }
            // Nobody is listening to a track ahead, so no deadline: a wait cut short ends this pass
            // with nothing fetched, though the layout lands moments later.
            if SegmentedAudioSource.handles(stream) {
                return await segmented?.source(for: stream, listening: nil)
            }
            if SourcePlaylistLoader.handles(stream.url) { return nil }
            return HTTPAudioSource(stream: stream, session: session, onRefused: onRefused)
        }
        // Whether the track playing sounds yet (or `videoId` is the one playing, after a skip).
        let sounding: @Sendable (String) async -> Bool = { [weak self] videoId in
            let factory = self
            return await MainActor.run { factory.map { $0.isSounding() || $0.isPlaying(videoId) } ?? true }
        }
        // The first row read-ahead fetches bytes for (rows that play from elsewhere are left out).
        var isNext = true
        return songs.prefix(AudioStreamCache.queueDepth).compactMap { song in
            guard song.privateUploadOwner == nil else { return nil }
            guard SourceRegistry.parseTrackKey(song.videoId) == nil,
                Self.localFileURL(of: song) == nil,
                networkSource(song) == nil,
                savedFile(song) == nil,
                !isPinnedToOriginal(song.videoId)
            else { return nil }
            defer { isNext = false }
            let key = AudioCacheKey.youtube(videoId: song.videoId)
            // Where the open reads the sources' copy.
            let copyKey = AudioCacheKey.substitute(videoId: song.videoId, atmosAllowed: atmos)
            let refused = streamChoice.substitutesRefused(for: song.videoId)
            // Started after the playing track's start, not alongside it: on a weak link the start
            // has the connection to itself (Android waits 8 s before reading ahead at all).
            let holdForStart: @Sendable () async -> Void = {
                await PlaybackSourceFactory.held(
                    until: { await sounding(song.videoId) }, atMost: soundingWait, changes: queueChanges)
            }
            let warmUp: @Sendable () async throws -> Void
            if request.readsAheadFromSources, !refused {
                // A lookup of its own, not this warm-up's: read-ahead is replaced on every queue
                // edit (AutoPlay appending, most often), and a slow add-on's answer must outlive that.
                let lookUp: @Sendable () -> Task<ResolvedStream, Error> = {
                    let lookup = readAheadStreams.lookUp(song.videoId, request: request, atmosAllowed: atmos) {
                        try await resolver.resolveStream(for: song, request: waiting)
                    } then: { stream in
                        // Its opening onto disk where the open reads it, so a skip onto the track
                        // plays the sources' copy from the first byte.
                        guard !stream.belowRequest, let source = await copySource(stream) else { return }
                        await cache.warmRange(copyKey, source: source, range: 0..<PlaybackSourceFactory.openingBytes)
                    }
                    return lookup.task
                }
                // Held outside the lookup, so the wait isn't counted against a skip's join
                // (`lookupJoinWait`).
                warmUp = {
                    await holdForStart()
                    _ = try await lookUp().value
                }
                // By design, the whole copy only on an unmetered connection; on cellular or in
                // Low Data Mode the next track gets its opening, like the tracks after it.
                if isNext, !needsSource, unmetered {
                    // The next track: its whole copy onto disk, so a skip onto it starts from disk
                    // rather than on what a slow link delivers past the opening. Read-ahead's own
                    // pass for the next track fetches it (no byte twice, and it stops when the
                    // queue moves on), from whatever the look ahead finds.
                    let copy = LookAheadCopySource {
                        let stream: ResolvedStream
                        if let kept = readAheadStreams.stream(for: song.videoId, request: request, atmosAllowed: atmos)
                        {
                            stream = kept
                        } else {
                            await holdForStart()
                            stream = try await lookUp().value
                        }
                        guard !stream.belowRequest else { return nil }
                        return await copySource(stream)
                    }
                    return AudioCachePrefetchItem(key: copyKey, source: copy, warmUp: warmUp)
                }
            } else {
                warmUp = {
                    await holdForStart()
                    _ = try await warmer.resolveStream(for: song, request: request)
                }
                if isNext, !needsSource, !request.readsAheadFromSources, !refused, quickCopy != nil {
                    // Off: the quick sources' copy of the next track, whole onto disk. Only the
                    // track's open (the engine's gapless preload) asks them, and it starts on what
                    // it keeps, so read-ahead never fetches a copy the open didn't choose.
                    let copy = LookAheadCopySource {
                        // The open asks once the playing track sounds; give it that long to start.
                        let deadline = ContinuousClock.now + soundingWait + .seconds(5)
                        while readAheadStreams.stream(for: song.videoId, request: request, atmosAllowed: atmos) == nil,
                            ContinuousClock.now < deadline
                        {
                            if let running = readAheadStreams.lookup(
                                for: song.videoId, request: request, atmosAllowed: atmos)
                            {
                                _ = try? await running.value
                                break
                            }
                            try await Task.sleep(for: .milliseconds(250))
                        }
                        // Only a kept answer: one the open let go of (it started the row on another
                        // copy, under the same key) isn't. Without one, YouTube's URL is warmed, as
                        // for the tracks after it.
                        guard
                            let kept = readAheadStreams.stream(for: song.videoId, request: request, atmosAllowed: atmos)
                        else {
                            await cache.warmPrefetchURL(key, scope: scope, operation: warmUp)
                            return nil
                        }
                        return await copySource(kept)
                    }
                    return AudioCachePrefetchItem(key: copyKey, source: copy, warmUp: warmUp)
                }
            }
            guard needsSource, !wantsPremium else {
                return AudioCachePrefetchItem(
                    key: request.readsAheadFromSources && !refused ? copyKey : key, source: nil, warmUp: warmUp)
            }
            // YouTube's next track: its first bytes wait for the playing track's start too, not just
            // read-ahead's own 2 s grace.
            let source = HTTPAudioSource(session: session, onRefused: onRefused) {
                await holdForStart()
                return try await resolver.resolveStream(for: song, request: request)
            }
            return AudioCachePrefetchItem(key: key, source: source, warmUp: warmUp)
        }
    }

    /// An asset for a stream played without the cache, headers and MIME hint attached.
    nonisolated static func plainAsset(for stream: ResolvedStream) -> AVURLAsset {
        var options: [String: Any] = [:]
        if !stream.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = stream.headers }
        if let mime = stream.mimeType?.split(separator: ";").first.map(String.init), !mime.isEmpty {
            options[AVURLAssetOverrideMIMETypeKey] = mime
        }
        return AVURLAsset(url: stream.url, options: options)
    }
}

extension PlaybackSourceFactory {
    struct NoQuickCopy: Error, CustomStringConvertible {
        var description: String { "no quick source has a copy" }
    }

    /// The quick sources' copy of `song` as a lookup ``ReadAheadStreams`` can share; nil without
    /// `quickCopy`. Throws when no quick source has the track, so nothing is kept.
    nonisolated static func quickFind(
        _ quickCopy: (@Sendable (Song, StreamRequest) async throws -> ResolvedStream?)?,
        song: Song, request: StreamRequest
    ) -> HTTPAudioSource.Resolver? {
        guard let quickCopy else { return nil }
        return {
            guard let stream = try await TrackLog.about(song.videoId, operation: { try await quickCopy(song, request) })
            else { throw NoQuickCopy() }
            return stream
        }
    }

    /// Returns once `ready` says so, `cap` has passed, or the caller is cancelled.
    nonisolated static func held(
        until ready: @escaping @Sendable () async -> Bool, atMost cap: Duration,
        poll: Duration = .milliseconds(250), changes: QueueChangeSignal? = nil
    ) async {
        await QueueChangeSignal.wait(until: ready, deadline: .now + cap, poll: poll, changes: changes)
    }

    /// `waiting`'s answer, or nil as soon as `isPlaying` says the row has started (or `waiting`
    /// failed). Returns on whichever comes first: abandoning the wait leaves `waiting` running, so
    /// its answer is still kept. (Not a task group, which would wait for `waiting` regardless:
    /// awaiting a task's value ignores the waiter's cancellation.)
    nonisolated static func waitedFor(
        _ waiting: Task<ResolvedStream, Error>, until isPlaying: @escaping @Sendable () async -> Bool,
        poll: Duration = .milliseconds(150), changes: QueueChangeSignal? = nil
    ) async -> ResolvedStream? {
        await waitForSharedSource({ try? await waiting.value }, until: isPlaying, poll: poll, changes: changes)
    }
}

/// One waiter for the shared task, regardless of how long preloading lasts. Only the
/// caller's deadline is cancelled when the source arrives or the caller moves on.
nonisolated func waitForSharedSource<Value: Sendable>(
    _ resolve: @escaping @Sendable () async -> Value?,
    until listening: (@Sendable () async -> Bool)?,
    poll: Duration = .milliseconds(150),
    grace: Duration = .zero, changes: QueueChangeSignal? = nil
) async -> Value? {
    guard !Task.isCancelled else { return nil }
    let once = OneShotContinuation<Value?>()
    let watcher = listening.map { listening in
        Task {
            do {
                await QueueChangeSignal.wait(until: listening, deadline: nil, poll: poll, changes: changes)
                if grace > .zero { try await Task.sleep(for: grace) }
                guard !Task.isCancelled else { return }
                once.resume(returning: nil)
            } catch { return }
        }
    }
    defer { watcher?.cancel() }
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            once.wait(continuation)
            Task { once.resume(returning: await resolve()) }
        }
    } onCancel: {
        once.resume(returning: nil)
    }
}

/// Wake outstanding preload checks on a skip. Polling still covers changes in playback
/// position and callers without a controller. Only timers are cancelled, never shared resolves.
nonisolated final class QueueChangeSignal: Sendable {
    private struct State: Sendable {
        var generation = 0
        var timers: [UUID: Task<Void, Error>] = [:]
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func notify() {
        let timers = state.withLock { state in
            state.generation &+= 1
            return state.timers.values
        }
        for timer in timers { timer.cancel() }
    }

    static func wait(
        until ready: @Sendable () async -> Bool, deadline: ContinuousClock.Instant?,
        poll: Duration, changes: QueueChangeSignal?
    ) async {
        while !Task.isCancelled {
            if let deadline, deadline <= .now { return }
            // Snapshot before testing readiness so a skip during the actor hop is not lost.
            let generation = changes?.state.withLock { $0.generation }
            if await ready() { return }
            let next = ContinuousClock.now + poll
            let wake = min(deadline ?? next, next)
            guard let changes else {
                try? await Task.sleep(until: wake, clock: .continuous)
                continue
            }
            let id = UUID()
            let timer = changes.state.withLock { state -> Task<Void, Error>? in
                guard state.generation == generation else { return nil }
                let timer = Task { try await Task.sleep(until: wake, clock: .continuous) }
                state.timers[id] = timer
                return timer
            }
            guard let timer else { continue }
            await withTaskCancellationHandler {
                _ = await timer.result
            } onCancel: {
                timer.cancel()
            }
            changes.state.withLock { $0.timers[id] = nil }
        }
    }
}
