import AVFoundation
import AudioCache
import BitChordCore
import Playback
import PlaybackPolicy
import Sources
import os

/// What the source race answered for tracks ahead, by video id: the copy read-ahead found is the
/// one played, until it goes stale or a retry of the track forgets it.
final class ReadAheadStreams: Sendable {
    /// About how long an add-on's stream is held in its own cache, and how long read-ahead's
    /// warm-up stands: past it the URL may be dead, and YouTube starts the track instead.
    static let freshness: TimeInterval = 5 * 60
    /// How long a stale entry is remembered as having been found.
    static let staleKept: TimeInterval = 60 * 60

    private struct Entry: Sendable {
        var stream: ResolvedStream
        var request: StreamRequest
        var atmosAllowed: Bool
        var foundAt: Date
    }

    private struct Lookup: Sendable {
        var task: Task<ResolvedStream, Error>
        var request: StreamRequest
        var atmosAllowed: Bool
        var startedAt: ContinuousClock.Instant
        var token: UUID
        /// What to run on the answer once it lands: every asker's, so joining never drops one.
        var then: [@Sendable (ResolvedStream) async -> Void]
    }

    private struct State: Sendable {
        var entries: [String: Entry] = [:]
        var lookups: [String: Lookup] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func put(_ stream: ResolvedStream, for videoId: String, request: StreamRequest, atmosAllowed: Bool) {
        state.withLock { Self.keep(stream, for: videoId, request: request, atmosAllowed: atmosAllowed, in: &$0) }
    }

    private static func keep(
        _ stream: ResolvedStream, for videoId: String, request: StreamRequest, atmosAllowed: Bool,
        in state: inout State
    ) {
        guard !stream.belowRequest || (stream.origin != .youtube && !request.readsAheadFromSources) else { return }
        let now = Date()
        // Stale entries are kept a while, so ``wentStale(_:request:atmosAllowed:)`` can tell.
        state.entries = state.entries.filter { now.timeIntervalSince($0.value.foundAt) < Self.staleKept }
        state.entries[videoId] = Entry(stream: stream, request: request, atmosAllowed: atmosAllowed, foundAt: now)
    }

    /// The stream found for `videoId`, if it was found for this same request and Atmos switch (a
    /// change of connection or setting since asks again) and is still fresh.
    func stream(for videoId: String, request: StreamRequest, atmosAllowed: Bool) -> ResolvedStream? {
        state.withLock { Self.kept(videoId, request: request, atmosAllowed: atmosAllowed, in: $0) }
    }

    private static func kept(
        _ videoId: String, request: StreamRequest, atmosAllowed: Bool, in state: State
    ) -> ResolvedStream? {
        guard let entry = state.entries[videoId], entry.request == request, entry.atmosAllowed == atmosAllowed,
            Self.isFresh(entry)
        else { return nil }
        return entry.stream
    }

    /// A lookup may have finished since the initial cache miss. Check both states together.
    /// lookUp reuses a fresh entry and refreshes a stale one with the same source policy.
    func hasLookAhead(for videoId: String, request: StreamRequest, atmosAllowed: Bool) -> Bool {
        state.withLock { state in
            if let lookup = state.lookups[videoId], lookup.request == request,
                lookup.atmosAllowed == atmosAllowed
            {
                return true
            }
            guard let entry = state.entries[videoId] else { return false }
            return entry.request == request && entry.atmosAllowed == atmosAllowed
        }
    }

    /// Whether a copy was found for `videoId` under this request, and has gone past its freshness:
    /// the track looks again, rather than playing a dead URL or starting on YouTube.
    func wentStale(_ videoId: String, request: StreamRequest, atmosAllowed: Bool) -> Bool {
        guard let entry = state.withLock({ $0.entries[videoId] }), entry.request == request,
            entry.atmosAllowed == atmosAllowed
        else { return false }
        return !Self.isFresh(entry)
    }

    private static func isFresh(_ entry: Entry) -> Bool {
        Date().timeIntervalSince(entry.foundAt) < freshness && !entry.stream.isExpired()
    }

    /// The lookup for `videoId`: one already running for the same request, the answer one kept, or
    /// `resolve` started now. Unstructured, so it outlives whoever asked: its answer is kept when it
    /// lands, and `then` runs on it after that, without holding up anyone waiting for the answer.
    ///
    /// Read-ahead and the engine's early open of the row both wait for the playing track to sound,
    /// then ask here. An answer that lands before the second one asks is that second one's too, or
    /// the sources would be asked twice.
    func lookUp(
        _ videoId: String, request: StreamRequest, atmosAllowed: Bool,
        resolve: @escaping @Sendable () async throws -> ResolvedStream,
        then: (@Sendable (ResolvedStream) async -> Void)? = nil
    ) -> (task: Task<ResolvedStream, Error>, startedAt: ContinuousClock.Instant) {
        state.withLock { state in
            if let running = state.lookups[videoId], running.request == request, running.atmosAllowed == atmosAllowed {
                if let then { state.lookups[videoId]?.then.append(then) }
                return (running.task, running.startedAt)
            }
            if let stream = Self.kept(videoId, request: request, atmosAllowed: atmosAllowed, in: state) {
                if let then { Task { await then(stream) } }
                return (Task<ResolvedStream, Error> { stream }, ContinuousClock.now)
            }
            let token = UUID()
            let task = Task<ResolvedStream, Error> {
                do {
                    var answer = try await resolve()
                    // A source's copy counts as expired past its freshness, so the byte source the
                    // track opens on finds it again before reading on (a long track can outlive it).
                    if answer.origin != .youtube {
                        answer.expiresAt = min(
                            answer.expiresAt ?? .distantFuture, Date().addingTimeInterval(Self.freshness))
                    }
                    let stream = answer
                    // Not when the track was forgotten meanwhile (its stream died): the retry asks afresh.
                    // Ended and kept under one lock: a forget() in between would otherwise be undone.
                    if let thens = self.end(videoId, token: token, keeping: stream) {
                        if !thens.isEmpty { Task { for then in thens { await then(stream) } } }
                    }
                    return stream
                } catch {
                    self.end(videoId, token: token)
                    throw error
                }
            }
            let startedAt = ContinuousClock.now
            state.lookups[videoId] = Lookup(
                task: task, request: request, atmosAllowed: atmosAllowed, startedAt: startedAt, token: token,
                then: then.map { [$0] } ?? [])
            return (task, startedAt)
        }
    }

    /// The lookup still running for `videoId` under this request, if any.
    func lookup(for videoId: String, request: StreamRequest, atmosAllowed: Bool) -> Task<ResolvedStream, Error>? {
        state.withLock { state in
            guard let running = state.lookups[videoId], running.request == request, running.atmosAllowed == atmosAllowed
            else { return nil }
            return running.task
        }
    }

    /// Ends the lookup `token` started, keeping `answer` if there is one, and hands back what to run
    /// on it; nil when it was no longer the current one (nothing is kept then).
    @discardableResult
    private func end(
        _ videoId: String, token: UUID, keeping answer: ResolvedStream? = nil
    ) -> [@Sendable (ResolvedStream) async -> Void]? {
        state.withLock { state in
            guard let running = state.lookups[videoId], running.token == token else { return nil }
            state.lookups[videoId] = nil
            if let answer {
                Self.keep(
                    answer, for: videoId, request: running.request, atmosAllowed: running.atmosAllowed, in: &state)
            }
            return running.then
        }
    }

    /// Drops what was found for `videoId`, and a lookup still running: a retry neither rejoins it
    /// nor has its answer put back.
    func forget(_ videoId: String) {
        state.withLock { state in
            state.entries[videoId] = nil
            state.lookups[videoId] = nil
        }
    }
}

/// The next track's own copy as read-ahead's byte source, before anyone knows what it is: `find`
/// waits for the look ahead and hands back the copy's source, or nil when there is nothing to put
/// under the sources' key (YouTube's stand-in). Found once, however often the cache asks (its
/// whole-file pass retries); only a lookup that failed is asked again.
final class LookAheadCopySource: AudioRangeDataSource, Sendable {
    struct NoCopy: Error, CustomStringConvertible {
        var description: String { "the look ahead found no copy of the sources' to fetch" }
    }

    private struct State: Sendable {
        var finding: Task<any AudioRangeDataSource, Error>?
        var found: (any AudioRangeDataSource)?
        var expected: Int64?
    }

    private let find: @Sendable () async throws -> (any AudioRangeDataSource)?
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(find: @escaping @Sendable () async throws -> (any AudioRangeDataSource)?) {
        self.find = find
    }

    func copy() async throws -> any AudioRangeDataSource {
        let task = state.withLock { state -> Task<any AudioRangeDataSource, Error> in
            if let finding = state.finding { return finding }
            let find = self.find
            let task = Task<any AudioRangeDataSource, Error> {
                guard let source = try await find() else { throw NoCopy() }
                return source
            }
            state.finding = task
            return task
        }
        let source: any AudioRangeDataSource
        do {
            source = try await task.value
        } catch {
            // A failed lookup is asked again on the cache's next retry; a copy that isn't the
            // sources' stays the answer, rather than a fresh race on every retry.
            if !(error is NoCopy) {
                state.withLock { state in
                    if state.finding == task { state.finding = nil }
                }
            }
            throw error
        }
        let expected = state.withLock { state -> Int64? in
            state.found = source
            return state.expected
        }
        source.expectContentLength(expected)
        return source
    }

    func expectContentLength(_ length: Int64?) {
        let source = state.withLock { state -> (any AudioRangeDataSource)? in
            state.expected = length
            return state.found
        }
        source?.expectContentLength(length)
    }

    func contentInfo() async throws -> AudioContentInfo {
        try await copy().contentInfo()
    }

    func read(_ range: Range<Int64>) async throws -> Data {
        try await copy().read(range)
    }

    func stream(_ range: Range<Int64>) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let source = try await self.copy()
                    try Task.checkCancellation()
                    for try await piece in source.stream(range) { continuation.yield(piece) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The copy's own, once found; until then the cache's default.
    var maxRangeBytes: Int64 {
        state.withLock { $0.found }?.maxRangeBytes ?? 1_024 * 1_024
    }
}

/// Which cache key each video id is being played from, readable from any thread.
///
/// Kept per engine item, so a row the engine plays again from the audio it still holds (a return
/// to a row a swap moved off) is put back on the key it was opened under when it becomes current
/// (``becameCurrent(_:videoId:)``): no factory runs for it, and the key left behind named the copy
/// swapped in. The oldest items go past ``limit``; the map used to be wiped instead, taking
/// the playing row's key with it.
final class PlayingCacheKeys: Sendable {
    struct Opened: Sendable {
        var item: String
        var videoId: String
        var key: String
        /// Whether the bytes came off the disk rather than from a resolve this process made.
        var fromCache: Bool
    }

    private struct State: Sendable {
        /// Oldest first.
        var opened: [Opened] = []
        /// The item each video id's playing copy belongs to.
        var current: [String: String] = [:]
    }

    /// How many items are remembered: the row playing is the newest, a reused one is a few back.
    static let limit = 64
    private let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ key: String, for videoId: String, item: String, fromCache: Bool = false) {
        state.withLock { Self.remember(Opened(item: item, videoId: videoId, key: key, fromCache: fromCache), in: &$0) }
    }

    /// The engine made `item` current. One it plays from the audio it already opened runs no
    /// factory, so its own key is put back.
    func becameCurrent(_ item: String, videoId: String) {
        state.withLock { state in
            guard let known = state.opened.last(where: { $0.item == item }), known.videoId == videoId else { return }
            Self.remember(known, in: &state)
        }
    }

    func key(for videoId: String) -> String? {
        state.withLock { Self.playing(videoId, in: $0)?.key }
    }

    func clearCurrent(for videoId: String, item: String) {
        state.withLock { state in
            state.opened.removeAll { $0.item == item }
            state.current[videoId] = nil
        }
    }

    /// Whether the row's playing copy was served whole from the disk cache, without resolving.
    func playedFromCache(_ videoId: String) -> Bool {
        state.withLock { Self.playing(videoId, in: $0)?.fromCache ?? false }
    }

    private static func remember(_ copy: Opened, in state: inout State) {
        state.opened.removeAll { $0.item == copy.item }
        state.opened.append(copy)
        state.current[copy.videoId] = copy.item
        guard state.opened.count > Self.limit else { return }
        let dropped = state.opened.removeFirst()
        if state.current[dropped.videoId] == dropped.item { state.current[dropped.videoId] = nil }
    }

    private static func playing(_ videoId: String, in state: State) -> Opened? {
        guard let item = state.current[videoId] else { return nil }
        return state.opened.last { $0.item == item }
    }
}
