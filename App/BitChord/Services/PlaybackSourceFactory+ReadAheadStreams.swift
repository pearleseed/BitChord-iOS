import AVFoundation
import AudioCache
import BitChordCore
import Playback
import PlaybackPolicy
import Sources
import os

/// What the source race answered for tracks ahead, by video id: the copy read-ahead found is the
/// one played, until it goes stale or a retry of the track forgets it.
final class ReadAheadStreams: @unchecked Sendable {
    /// About how long an add-on's stream is held in its own cache, and how long read-ahead's
    /// warm-up stands: past it the URL may be dead, and YouTube starts the track instead.
    static let freshness: TimeInterval = 5 * 60
    /// How long a stale entry is remembered as having been found.
    static let staleKept: TimeInterval = 60 * 60

    private struct Entry {
        var stream: ResolvedStream
        var request: StreamRequest
        var atmosAllowed: Bool
        var foundAt: Date
    }

    let lock = NSLock()
    private var entries: [String: Entry] = [:]

    func put(_ stream: ResolvedStream, for videoId: String, request: StreamRequest, atmosAllowed: Bool) {
        // YouTube's copy taken while the sources were still looking isn't the answer: kept, the
        // track would start on it. Left out, the track asks again when it plays, by when the
        // sources' late answer is usually in their cache; an answer already kept stands. Nor, in
        // Queue only, is a source's copy below the request: the look ahead gave up on a better one.
        // Off's quick copy is kept as it comes: it is what the track would start on anyway.
        lock.withLock { keep(stream, for: videoId, request: request, atmosAllowed: atmosAllowed) }
    }

    /// ``put(_:for:request:atmosAllowed:)`` with `lock` held.
    func keep(_ stream: ResolvedStream, for videoId: String, request: StreamRequest, atmosAllowed: Bool) {
        guard !stream.belowRequest || (stream.origin != .youtube && !request.readsAheadFromSources) else { return }
        let now = Date()
        // Stale entries are kept a while, so ``wentStale(_:request:atmosAllowed:)`` can tell.
        entries = entries.filter { now.timeIntervalSince($0.value.foundAt) < Self.staleKept }
        entries[videoId] = Entry(stream: stream, request: request, atmosAllowed: atmosAllowed, foundAt: now)
    }

    /// The stream found for `videoId`, if it was found for this same request and Atmos switch (a
    /// change of connection or setting since asks again) and is still fresh.
    func stream(for videoId: String, request: StreamRequest, atmosAllowed: Bool) -> ResolvedStream? {
        lock.withLock { kept(videoId, request: request, atmosAllowed: atmosAllowed) }
    }

    /// ``stream(for:request:atmosAllowed:)`` with `lock` held.
    func kept(_ videoId: String, request: StreamRequest, atmosAllowed: Bool) -> ResolvedStream? {
        guard let entry = entries[videoId], entry.request == request, entry.atmosAllowed == atmosAllowed,
            Self.isFresh(entry)
        else { return nil }
        return entry.stream
    }

    /// Whether a copy was found for `videoId` under this request, and has gone past its freshness:
    /// the track looks again, rather than playing a dead URL or starting on YouTube.
    func wentStale(_ videoId: String, request: StreamRequest, atmosAllowed: Bool) -> Bool {
        guard let entry = lock.withLock({ entries[videoId] }), entry.request == request,
            entry.atmosAllowed == atmosAllowed
        else { return false }
        return !Self.isFresh(entry)
    }

    private static func isFresh(_ entry: Entry) -> Bool {
        Date().timeIntervalSince(entry.foundAt) < freshness && !entry.stream.isExpired()
    }

    private struct Lookup {
        var task: Task<ResolvedStream, Error>
        var request: StreamRequest
        var atmosAllowed: Bool
        var startedAt: ContinuousClock.Instant
        var token: UUID
        /// What to run on the answer once it lands: every asker's, so joining never drops one.
        var then: [@Sendable (ResolvedStream) async -> Void]
    }

    private var lookups: [String: Lookup] = [:]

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
        lock.withLock {
            if let running = lookups[videoId], running.request == request, running.atmosAllowed == atmosAllowed {
                if let then { lookups[videoId]?.then.append(then) }
                return (running.task, running.startedAt)
            }
            if let stream = kept(videoId, request: request, atmosAllowed: atmosAllowed) {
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
            lookups[videoId] = Lookup(
                task: task, request: request, atmosAllowed: atmosAllowed, startedAt: startedAt, token: token,
                then: then.map { [$0] } ?? [])
            return (task, startedAt)
        }
    }

    /// The lookup still running for `videoId` under this request, if any.
    func lookup(for videoId: String, request: StreamRequest, atmosAllowed: Bool) -> Task<ResolvedStream, Error>? {
        lock.withLock {
            guard let running = lookups[videoId], running.request == request, running.atmosAllowed == atmosAllowed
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
        lock.withLock {
            guard let running = lookups[videoId], running.token == token else { return nil }
            lookups[videoId] = nil
            if let answer { keep(answer, for: videoId, request: running.request, atmosAllowed: running.atmosAllowed) }
            return running.then
        }
    }

    /// Drops what was found for `videoId`, and a lookup still running: a retry neither rejoins it
    /// nor has its answer put back.
    func forget(_ videoId: String) {
        lock.withLock {
            entries[videoId] = nil
            lookups[videoId] = nil
        }
    }
}

/// The next track's own copy as read-ahead's byte source, before anyone knows what it is: `find`
/// waits for the look ahead and hands back the copy's source, or nil when there is nothing to put
/// under the sources' key (YouTube's stand-in). Found once, however often the cache asks (its
/// whole-file pass retries); only a lookup that failed is asked again.
final class LookAheadCopySource: AudioRangeDataSource, @unchecked Sendable {
    struct NoCopy: Error, CustomStringConvertible {
        var description: String { "the look ahead found no copy of the sources' to fetch" }
    }

    private let find: @Sendable () async throws -> (any AudioRangeDataSource)?
    let lock = NSLock()
    var finding: Task<any AudioRangeDataSource, Error>?
    var found: (any AudioRangeDataSource)?
    private var expected: Int64?

    init(find: @escaping @Sendable () async throws -> (any AudioRangeDataSource)?) {
        self.find = find
    }

    func copy() async throws -> any AudioRangeDataSource {
        let task = lock.withLock { () -> Task<any AudioRangeDataSource, Error> in
            if let finding { return finding }
            let find = self.find
            let task = Task<any AudioRangeDataSource, Error> {
                guard let source = try await find() else { throw NoCopy() }
                return source
            }
            finding = task
            return task
        }
        let source: any AudioRangeDataSource
        do {
            source = try await task.value
        } catch {
            // A failed lookup is asked again on the cache's next retry; a copy that isn't the
            // sources' stays the answer, rather than a fresh race on every retry.
            if !(error is NoCopy) { lock.withLock { if finding == task { finding = nil } } }
            throw error
        }
        let expected = lock.withLock { () -> Int64? in
            found = source
            return self.expected
        }
        source.expectContentLength(expected)
        return source
    }

    func expectContentLength(_ length: Int64?) {
        let source = lock.withLock { () -> (any AudioRangeDataSource)? in
            expected = length
            return found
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
        lock.withLock { found }?.maxRangeBytes ?? 1_024 * 1_024
    }
}

/// Which cache key each video id is being played from, readable from any thread.
///
/// Kept per engine item, so a row the engine plays again from the audio it still holds (a return
/// to a row a swap moved off) is put back on the key it was opened under when it becomes current
/// (``becameCurrent(_:videoId:)``): no factory runs for it, and the key left behind named the copy
/// swapped in. The oldest items go past ``limit``; the map used to be wiped instead, taking
/// the playing row's key with it.
final class PlayingCacheKeys: @unchecked Sendable {
    struct Opened {
        var item: String
        var videoId: String
        var key: String
        /// Whether the bytes came off the disk rather than from a resolve this process made.
        var fromCache: Bool
    }

    /// How many items are remembered: the row playing is the newest, a reused one is a few back.
    static let limit = 64
    let lock = NSLock()
    /// Oldest first.
    var opened: [Opened] = []
    /// The item each video id's playing copy belongs to.
    private var current: [String: String] = [:]

    func set(_ key: String, for videoId: String, item: String, fromCache: Bool = false) {
        lock.withLock { remember(Opened(item: item, videoId: videoId, key: key, fromCache: fromCache)) }
    }

    /// The engine made `item` current. One it plays from the audio it already opened runs no
    /// factory, so its own key is put back.
    func becameCurrent(_ item: String, videoId: String) {
        lock.withLock {
            guard let known = opened.last(where: { $0.item == item }), known.videoId == videoId else { return }
            remember(known)
        }
    }

    func key(for videoId: String) -> String? {
        lock.withLock { playing(videoId)?.key }
    }

    func clearCurrent(for videoId: String, item: String) {
        lock.withLock {
            opened.removeAll { $0.item == item }
            current[videoId] = nil
        }
    }

    /// Whether the row's playing copy was served whole from the disk cache, without resolving.
    func playedFromCache(_ videoId: String) -> Bool {
        lock.withLock { playing(videoId)?.fromCache ?? false }
    }

    private func remember(_ copy: Opened) {
        opened.removeAll { $0.item == copy.item }
        opened.append(copy)
        current[copy.videoId] = copy.item
        guard opened.count > Self.limit else { return }
        let dropped = opened.removeFirst()
        if current[dropped.videoId] == dropped.item { current[dropped.videoId] = nil }
    }

    func playing(_ videoId: String) -> Opened? {
        guard let item = current[videoId] else { return nil }
        return opened.last { $0.item == item }
    }
}
