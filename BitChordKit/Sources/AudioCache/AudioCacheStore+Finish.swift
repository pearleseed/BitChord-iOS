import BitChordCore
import CryptoKit
import Foundation

extension AudioCacheStore {

    func finish(_ fetch: Fetch, error: Error?) {
        guard !fetch.finished else { return }
        fetch.finished = true
        fetches[fetch.id] = nil
        commitFragment(of: fetch)

        var failure: Error?
        if let error, !Self.isCancellation(error) {
            failure = Self.attach(fetch.key, to: error)
            if case AudioCacheError.contentChanged? = failure, !fetch.keepsEntryWhenFileDiffers {
                removeKey(fetch.key)
            }
            TrackLog.d(
                Self.category,
                "fetch of \(fetch.key) [\(fetch.start), \(fetch.requestEnd)) stopped at \(fetch.position): \(failure!)",
                about: fetch.key.trackID)
        } else if error == nil, !fetch.receivedAny, fetch.stopAt > fetch.start {
            failure = AudioCacheError.unexpectedEndOfStream(key: fetch.key, position: fetch.start)
        }
        for subscriber in fetch.subscribers.values {
            if let failure {
                subscriber.continuation.finish(throwing: failure)
            } else {
                subscriber.continuation.finish()
            }
        }
        fetch.subscribers.removeAll()
    }

    func commitFragment(of fetch: Fetch) {
        let length = fetch.position - fetch.fragmentStart
        defer { fetch.fragmentStart = fetch.position }
        guard length > 0, fetch.persist, let entry = entries[fetch.key], entry.generation == fetch.generation else {
            return
        }
        entry.needsBarrierSync = true
        let span = AudioCacheSpan(key: fetch.key, start: fetch.fragmentStart, length: length, touched: timestamp())
        let index = entry.spans.firstIndex(where: { $0.start > span.start }) ?? entry.spans.count
        entry.spans.insert(span, at: index)
        // Defer barrier fsync and JSON index persistence off hot fragment commits so cold playback
        // delivers initial frames immediately; flushDirty() issues F_BARRIERFSYNC before index save.
        markDirty(entry, persistNow: false)
        remove(evicted: evictor.spanAdded(span))
    }

    /// Fills `range` of `key` (skipping what is already there), for read-ahead and the analysis
    /// head. Throws what the fetch threw; cancellation stops it and whatever it started.
    ///
    /// With `exact` the fetches stop at the end of `range` instead of lingering on to a whole
    /// ``lingerBytes`` (a warm-up of a header or a swap point, where the bytes past it are not
    /// about to be read).
    func fill(
        _ key: AudioCacheKey, range: Range<Int64>, source: (any AudioRangeDataSource)?, info: AudioContentInfo? = nil,
        exact: Bool = false
    ) async throws {
        ensureLoaded()
        var position = range.lowerBound
        while position < range.upperBound {
            try Task.checkCancellation()
            if let run = availableRuns(key).first(where: { $0.lowerBound <= position && position < $0.upperBound }) {
                position = run.upperBound
                continue
            }
            let subscription = try await subscribe(
                key, at: position, wantEnd: range.upperBound, source: source, info: info, exact: exact, background: true
            )
            do {
                for try await piece in subscription.stream {
                    position += Int64(piece.count)
                    if position >= range.upperBound { break }
                }
            } catch {
                await release(subscription, cancelled: Task.isCancelled)
                throw error
            }
            await release(subscription, cancelled: Task.isCancelled)
        }
    }

    /// Whether anything is fetching into `key` right now.
    func isFetching(_ key: AudioCacheKey) async -> Bool {
        ensureLoaded()
        return fetches.values.contains { $0.key == key && !$0.finished }
    }

    // MARK: Removing

    /// Drops `key` from disk. A fetch still filling it keeps feeding whoever is listening, but
    /// writes nothing more, so the bytes really are gone.
    func remove(_ key: AudioCacheKey) async {
        ensureLoaded()
        removeKey(key)
    }

    /// The synchronous half of ``remove``: safe to call from other isolated methods that have
    /// already awaited the load (reads, writes, and eviction are always post-load).
    func removeKey(_ key: AudioCacheKey) {
        guard let entry = entries.removeValue(forKey: key) else { return }
        for span in entry.spans { evictor.spanRemoved(span) }
        for fetch in fetches.values where fetch.key == key { fetch.persist = false }
        closeDescriptor(of: entry)
        try? FileManager.default.removeItem(at: dataURL(entry.base))
        try? FileManager.default.removeItem(at: recordURL(entry.base))
    }

    /// Drops everything, including files the index doesn't know about.
    func removeAll() async {
        ensureLoaded()
        for key in Array(entries.keys) { removeKey(key) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        for name in names {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    /// Spans the evictor picked: out of the index, their blocks handed back to the file system.
    func remove(evicted spans: [AudioCacheSpan]) {
        for span in spans {
            guard let entry = entries[span.key],
                let index = entry.spans.firstIndex(where: { $0.start == span.start && $0.length == span.length })
            else { continue }
            entry.spans.remove(at: index)
            if entry.spans.isEmpty, !fetches.values.contains(where: { $0.key == span.key && !$0.finished }) {
                entries[span.key] = nil
                closeDescriptor(of: entry)
                try? FileManager.default.removeItem(at: dataURL(entry.base))
                try? FileManager.default.removeItem(at: recordURL(entry.base))
            } else {
                punchHole(entry, span.start..<span.end)
                markDirty(entry, persistNow: true)
            }
        }
    }

    /// Frees the whole file-system blocks inside `range` (APFS supports holes; partial blocks at
    /// the edges may hold a neighbouring span's bytes and stay).
    private func punchHole(_ entry: Entry, _ range: Range<Int64>) {
        let localDescriptor = descriptor(for: entry)
        guard localDescriptor >= 0 else { return }
        var info = stat()
        let block = fstat(localDescriptor, &info) == 0 && info.st_blksize > 0 ? Int64(info.st_blksize) : 4_096
        let start = (range.lowerBound + block - 1) / block * block
        let end = range.upperBound / block * block
        guard end > start else { return }
        var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off_t(start), fp_length: off_t(end - start))
        _ = fcntl(localDescriptor, F_PUNCHHOLE, &hole)
    }

    // MARK: Disk usage

    /// Bytes the cache directory actually occupies (allocated blocks, index files included).
    func diskUsage() async -> Int64 {
        await flushDirty()
        return Self.allocatedSize(of: directory)
    }

    nonisolated static func allocatedSize(of directory: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys))
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    func entryCount() async -> Int {
        ensureLoaded()
        return entries.count
    }
}
