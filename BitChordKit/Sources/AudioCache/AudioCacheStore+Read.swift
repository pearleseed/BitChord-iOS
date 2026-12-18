import BitChordCore
import CryptoKit
import Foundation

extension AudioCacheStore {

    // MARK: Reading

    /// Up to `maxLength` contiguous bytes of `key` from `position` that are already on disk, or nil
    /// when `position` isn't.
    func read(_ key: AudioCacheKey, at position: Int64, maxLength: Int64) -> Data? {
        ensureLoaded()
        guard maxLength > 0 else { return nil }
        let runs = availableRuns(key)
        guard let run = runs.first(where: { $0.lowerBound <= position && position < $0.upperBound }) else { return nil }
        let length = min(maxLength, run.upperBound - position, Self.readPieceBytes)
        return readFromDisk(key, at: position, length: length, touch: true)
    }

    func readFromDisk(_ key: AudioCacheKey, at position: Int64, length: Int64, touch: Bool) -> Data? {
        guard let entry = entries[key], length > 0 else { return nil }
        let localDescriptor = descriptor(for: entry)
        guard localDescriptor >= 0 else { return nil }
        var data = Data(count: Int(length))
        var done = 0
        let succeeded: Bool = data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            while done < raw.count {
                let count = pread(localDescriptor, base + done, raw.count - done, off_t(position) + off_t(done))
                if count < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if count == 0 { break }
                done += count
            }
            return true
        }
        guard succeeded, done == data.count else {
            // The index promised bytes the file doesn't have: the file was truncated or replaced
            // underneath us. Forget the entry rather than serve zeros.
            TrackLog.w(Self.category, "\(key) is shorter on disk than its index; dropping it", about: key.trackID)
            removeKey(key)
            return nil
        }
        if touch { touchSpans(entry, overlapping: position..<(position + length)) }
        return data
    }

    private func touchSpans(_ entry: Entry, overlapping range: Range<Int64>) {
        let now = timestamp()
        var evicted: [AudioCacheSpan] = []
        for index in entry.spans.indices
        where entry.spans[index].start < range.upperBound && range.lowerBound < entry.spans[index].end {
            let old = entry.spans[index]
            guard old.touched != now else { continue }
            let new = old.touched(at: now)
            entry.spans[index] = new
            evicted += evictor.spanTouched(old, new)
        }
        markDirty(entry, persistNow: false)
        remove(evicted: evicted)
    }

    // MARK: Fetching

    private func subscriptionEntry(
        _ key: AudioCacheKey, info: AudioContentInfo?, hasSource: Bool
    ) throws -> (Entry, Int64) {
        if entries[key]?.contentLength == nil, let info, hasSource {
            let fresh = entry(for: key)
            fresh.contentLength = info.contentLength
            fresh.mimeType = info.mimeType
            fresh.contentType = info.contentType
        }
        guard let entry = entries[key], let length = entry.contentLength else {
            throw !hasSource
                ? AudioCacheError.notCached(key) : AudioCacheError.badResponse("\(key) has no length yet")
        }
        return (entry, length)
    }

    /// Subscribes to the bytes of `key` from `position` onwards, joining a fetch already heading
    /// there or starting one. The stream finishes when the fetch stops (the caller checks the disk
    /// and subscribes again for anything still missing) or when `wantEnd` is reached. Callers must
    /// ``release(_:cancelled:)`` the subscription when they stop reading it.
    ///
    /// `info` re-creates the entry if it was removed after the caller learned it (a clear while a
    /// track plays must not fail the player).
    func subscribe(
        _ key: AudioCacheKey,
        at position: Int64,
        wantEnd: Int64,
        source: (any AudioRangeDataSource)?,
        info: AudioContentInfo? = nil,
        exact: Bool = false,
        background: Bool = false
    ) async throws -> Subscription {
        // Another reader can commit a fragment after the caller's cache miss. Recheck on
        // this actor without suspending before registering the fetch, including on retries.
        if let cached = read(key, at: position, maxLength: wantEnd - position) {
            let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
            continuation.yield(cached)
            continuation.finish()
            nextID += 1
            return Subscription(fetchID: nextID, subscriberID: nextID, stream: stream)
        }
        let (entry, length) = try subscriptionEntry(key, info: info, hasSource: source != nil)
        guard position < length else {
            throw AudioCacheError.unexpectedEndOfStream(key: key, position: position)
        }
        let target = min(length, max(wantEnd, position + 1))
        let live = fetches.values.filter { $0.key == key && !$0.finished }

        if let joinable = live.first(where: {
            !$0.cancelled && $0.generation == entry.generation
                && $0.position <= position && position < $0.requestEnd && position - $0.position <= Self.joinSlackBytes
        }) {
            let desiredStop = exact ? target : Self.plannedStop(start: joinable.start, target: target, length: length)
            joinable.stopAt = max(joinable.stopAt, min(joinable.requestEnd, desiredStop))
            return addSubscriber(to: joinable, at: position, wantEnd: target)
        }
        let desiredStop = exact ? target : Self.plannedStop(start: position, target: target, length: length)
        guard let source else { throw AudioCacheError.notCached(key) }

        // A fetch that is headed here but still far off stops where this one starts, so the two
        // never write the same bytes.
        for fetch in live where fetch.position < position && position < fetch.stopAt {
            fetch.stopAt = position
        }
        // The hole ends where bytes already are (on disk, or on their way from a fetch that is
        // writing them) so no byte is fetched twice.
        let availableNext = availableRuns(key).first(where: { $0.lowerBound > position })?.lowerBound ?? length
        let fetchNext =
            live
            .filter { !$0.cancelled && $0.persist && $0.generation == entry.generation && $0.position > position }
            .map(\.position).min() ?? length
        let holeEnd = min(length, availableNext, fetchNext)
        var requestEnd = holeEnd <= position ? min(length, position + 1) : holeEnd
        // An exact fetch asks the server for what it wants and no more: the hole can run to the
        // end of the file, and a request cancelled at `stopAt` still has its overshoot in flight.
        if exact { requestEnd = min(requestEnd, target) }
        let bounded =
            source.maxRangeBytes >= requestEnd - position ? requestEnd : position + max(1, source.maxRangeBytes)

        nextID += 1
        let fetch = Fetch(
            id: nextID, key: key, generation: entry.generation, start: position,
            requestEnd: bounded, stopAt: min(bounded, desiredStop), persist: source.isCacheable
        )
        fetch.keepsEntryWhenFileDiffers = background
        fetches[fetch.id] = fetch
        refreshCeiling()
        remove(evicted: evictor.startFile(length: min(Self.fragmentBytes, fetch.stopAt - position)))
        let subscription = addSubscriber(to: fetch, at: position, wantEnd: target)
        fetch.task = Task { await self.run(fetch, source: source) }
        return subscription
    }

    /// Where a fetch from `start` should stop to serve `target`: rounded up to a whole
    /// ``lingerBytes`` from `start`, and never past the end.
    static func plannedStop(start: Int64, target: Int64, length: Int64) -> Int64 {
        let wanted = max(1, target - start)
        let rounded = (wanted + lingerBytes - 1) / lingerBytes * lingerBytes
        return min(length, start + rounded)
    }

    private func addSubscriber(to fetch: Fetch, at position: Int64, wantEnd: Int64) -> Subscription {
        nextID += 1
        let id = nextID
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        fetch.subscribers[id] = Subscriber(position: position, wantEnd: wantEnd, continuation: continuation)
        return Subscription(fetchID: fetch.id, subscriberID: id, stream: stream)
    }

    /// Ends a subscription. The last subscriber leaving because it was *cancelled* (a skip, a
    /// seek, a replaced read-ahead) stops the fetch; one that simply got what it wanted lets it
    /// run on to its planned end.
    func release(_ subscription: Subscription, cancelled: Bool) async {
        ensureLoaded()
        guard let fetch = fetches[subscription.fetchID],
            let subscriber = fetch.subscribers.removeValue(forKey: subscription.subscriberID)
        else { return }
        subscriber.continuation.finish()
        if cancelled, fetch.subscribers.isEmpty, !fetch.finished {
            fetch.cancelled = true
            fetch.stopAt = fetch.position
            fetch.task?.cancel()
        }
    }

    func run(_ fetch: Fetch, source: any AudioRangeDataSource) async {
        // Bytes for this entry must be of the file it recorded, not another one under its key. An
        // entry replaced since this fetch began isn't its to compare with (accept drops its bytes).
        let entry = entries[fetch.key]
        source.expectContentLength(entry?.generation == fetch.generation ? entry?.contentLength : nil)
        // Only a fetch from byte 0 can hold the init segment back; one starting later is past it.
        // The flag is read per piece rather than once up front: a lazily-resolved source only
        // knows its origin after its first request, which is also when the first piece arrives.
        var gate: InitSegmentGate? = fetch.start == 0 ? InitSegmentGate() : nil
        do {
            for try await piece in source.stream(fetch.start..<fetch.requestEnd) {
                var ready = piece
                if var held = gate {
                    let patch: (inout Data) -> Int =
                        source.requiresYouTubeDurationFix
                        ? { FragmentedMP4Durations.patchYouTubeInitSegment(&$0) } : { _ in 0 }
                    guard let released = held.feed(piece, patch: patch) else {
                        gate = held
                        continue
                    }
                    gate = nil
                    ready = released
                }
                if !accept(ready, into: fetch) { break }
            }
            // A stream shorter than an init segment: what arrived is all there is.
            if var held = gate {
                _ = accept(held.release(), into: fetch)
            }
            finish(fetch, error: nil)
        } catch {
            // Bytes still held back were never released unpatched; they're fetched again later.
            finish(fetch, error: error)
        }
    }

    private func accept(_ piece: Data, into fetch: Fetch) -> Bool {
        guard !fetch.finished, fetch.position < fetch.stopAt else { return false }
        guard !piece.isEmpty else { return true }
        let room = fetch.stopAt - fetch.position
        let data = Int64(piece.count) > room ? piece.prefix(Int(room)) : piece
        let pieceStart = fetch.position

        if fetch.persist {
            if let entry = entries[fetch.key], entry.generation == fetch.generation {
                if !write(data, to: entry, at: pieceStart) {
                    // Commit what landed, then stream the rest past the disk.
                    commitFragment(of: fetch)
                    fetch.persist = false
                }
            } else {
                fetch.persist = false
            }
        }
        fetch.position += Int64(data.count)
        fetch.receivedAny = true

        for (id, var subscriber) in fetch.subscribers where subscriber.position < fetch.position {
            let offset = subscriber.position - pieceStart
            guard offset >= 0 else { continue }
            let slice = offset == 0 ? Data(data) : Data(data.dropFirst(Int(offset)))
            subscriber.position = fetch.position
            fetch.subscribers[id] = subscriber
            subscriber.continuation.yield(slice)
            if subscriber.position >= subscriber.wantEnd {
                // Satisfied: its stream ends here, the fetch lingers on.
                fetch.subscribers.removeValue(forKey: id)
                subscriber.continuation.finish()
            }
        }

        if fetch.persist, fetch.position - fetch.fragmentStart >= Self.fragmentBytes {
            commitFragment(of: fetch)
            refreshCeiling()
            remove(evicted: evictor.startFile(length: min(Self.fragmentBytes, fetch.stopAt - fetch.position)))
        }
        return fetch.position < fetch.stopAt
    }
}
