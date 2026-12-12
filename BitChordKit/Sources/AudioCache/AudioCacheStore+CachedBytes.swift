import BitChordCore
import CryptoKit
import Foundation

extension AudioCacheStore {

    // MARK: Queries

    /// Sum of every cached span.
    func cachedBytes() async -> Int64 {
        ensureLoaded()
        return evictor.currentSize
    }

    func keys() async -> [AudioCacheKey] {
        ensureLoaded()
        return Array(entries.keys)
    }

    func keys(ofTrack trackID: String) async -> [AudioCacheKey] {
        ensureLoaded()
        return entries.keys.filter { $0.belongs(toTrack: trackID) }.sorted()
    }

    func contentLength(of key: AudioCacheKey) async -> Int64? {
        ensureLoaded()
        return entries[key]?.contentLength
    }

    func storedInfo(of key: AudioCacheKey) async -> AudioContentInfo? {
        ensureLoaded()
        guard let entry = entries[key], let length = entry.contentLength else { return nil }
        return AudioContentInfo(contentLength: length, mimeType: entry.mimeType, contentType: entry.contentType)
    }

    /// The committed spans of `key`, in order.
    func spans(of key: AudioCacheKey) async -> [Range<Int64>] {
        ensureLoaded()
        return entries[key]?.spans.map { $0.start..<$0.end } ?? []
    }

    /// Media3's `getCachedLength`: from `position`, the length of the cached run (capped at
    /// `length`) when `position` is cached, otherwise minus the length of the hole.
    func cachedLength(_ key: AudioCacheKey, position: Int64, length: Int64) async -> Int64 {
        ensureLoaded()
        guard length > 0 else { return 0 }
        let end = position + length
        let runs = committedRuns(key)
        if let run = runs.first(where: { $0.lowerBound <= position && position < $0.upperBound }) {
            return min(run.upperBound, end) - position
        }
        let next = runs.first(where: { $0.lowerBound > position })?.lowerBound ?? end
        return -(min(next, end) - position)
    }

    /// Media3's `getCachedBytes`: every cached byte in the range, however scattered.
    func cachedBytes(_ key: AudioCacheKey, position: Int64, length: Int64) async -> Int64 {
        ensureLoaded()
        guard length > 0 else { return 0 }
        let end = position + length
        return (entries[key]?.spans ?? []).reduce(0) { total, span in
            total + max(0, min(span.end, end) - max(span.start, position))
        }
    }

    /// Bytes on disk contiguously from 0 (committed spans only), probed over the content length or
    /// ``headProbeBytes`` when that isn't known yet.
    func cachedPrefixBytes(_ key: AudioCacheKey) async -> Int64 {
        ensureLoaded()
        let probe = entries[key]?.contentLength.flatMap { $0 > 0 ? $0 : nil } ?? Self.headProbeBytes
        return max(0, await cachedLength(key, position: 0, length: probe))
    }

    func isFullyCached(_ key: AudioCacheKey) async -> Bool {
        ensureLoaded()
        guard let length = entries[key]?.contentLength, length > 0 else { return false }
        return await cachedPrefixBytes(key) >= length
    }

    func renditions(ofTrack trackID: String) async -> [AudioCacheRendition] {
        ensureLoaded()
        var found: [AudioCacheRendition] = []
        for key in await keys(ofTrack: trackID) {
            let prefix = await cachedPrefixBytes(key)
            guard prefix > 0 else { continue }
            found.append(
                AudioCacheRendition(
                    key: key, contentLength: max(0, entries[key]?.contentLength ?? 0), cachedPrefix: prefix))
        }
        return found.sorted { ($0.contentLength, $0.key) < ($1.contentLength, $1.key) }
    }

    /// Every rendition that is whole on disk, across all tracks.
    func completeRenditions() async -> [AudioCacheRendition] {
        ensureLoaded()
        var found: [AudioCacheRendition] = []
        // One pass with the actor held: no hop per entry for playback's reads to queue behind.
        for (key, entry) in entries {
            guard let length = entry.contentLength, length > 0,
                let opening = committedRuns(key).first, opening.lowerBound == 0, opening.upperBound >= length
            else { continue }
            found.append(AudioCacheRendition(key: key, contentLength: length, cachedPrefix: length))
        }
        return found
    }

    /// Committed spans merged into contiguous runs.
    private func committedRuns(_ key: AudioCacheKey) -> [Range<Int64>] {
        Self.merge((entries[key]?.spans ?? []).map { $0.start..<$0.end })
    }

    /// Bytes readable from disk: committed spans plus what in-flight fetches have written but not
    /// yet committed.
    func availableRuns(_ key: AudioCacheKey) -> [Range<Int64>] {
        guard let entry = entries[key] else { return [] }
        var ranges = entry.spans.map { $0.start..<$0.end }
        for fetch in fetches.values
        where fetch.key == key && fetch.persist && fetch.generation == entry.generation
            && fetch.position > fetch.fragmentStart
        {
            ranges.append(fetch.fragmentStart..<fetch.position)
        }
        return Self.merge(ranges)
    }

    static func merge(_ ranges: [Range<Int64>]) -> [Range<Int64>] {
        var merged: [Range<Int64>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) where !range.isEmpty {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    // MARK: Content information

    /// What `key` is: from the index when it is known, otherwise from `source` (once, however many
    /// callers ask at the same time). A source that disagrees with the recorded length means the key
    /// now names a different file; the old bytes are discarded.
    ///
    /// - Parameter opening: asked for a player opening this key afresh, the one asker that may replace
    ///   a partial entry with another file. Anyone else (read-ahead, an analysis head, a player
    ///   already reading) leaves it: an asset opened on the old file holds that file's header, and
    ///   read-ahead replacing the bytes under it played a 16-bit FLAC to a decoder set up for 24-bit,
    ///   which ran in silence.
    func contentInfo(
        for key: AudioCacheKey, source: (any AudioRangeDataSource)?, opening: Bool = false
    ) async throws
        -> AudioContentInfo
    {
        ensureLoaded()
        // A source that states another length before it is asked anything is another file under
        // this key (a substitute's slot filled ahead by one add-on's copy, opened now on another's):
        // answered from the index, the player was handed the old file's length and opening, and the
        // new copy failed at the first hole, mid-track. An entry whole on disk is kept: it
        // plays as the file it is, and nothing of it is fetched again.
        if opening, let stated = source?.statedContentLength, let recorded = entries[key]?.contentLength,
            stated != recorded,
            committedRuns(key).first.map({ $0.lowerBound > 0 || $0.upperBound < recorded }) ?? true
        {
            TrackLog.w(
                Self.category, "\(key)'s new source is \(stated) bytes, not \(recorded); discarding the old copy",
                about: key.trackID)
            removeKey(key)
        }
        if let entry = entries[key], let length = entry.contentLength, let type = entry.contentType {
            return AudioContentInfo(contentLength: length, mimeType: entry.mimeType, contentType: type)
        }
        if let entry = entries[key], let length = entry.contentLength, entry.contentType == nil {
            // Length known (recorded by an analysis-head fetch) but never opened by a player:
            // the type is all that's missing, and the opening may already be on disk.
            let sniffed = try? await sniffType(key, length: length, source: source)
            if let type = entry.contentType ?? sniffed ?? AudioContentType.uti(mimeType: entry.mimeType) {
                entry.contentType = type
                markDirty(entry, persistNow: true)
                return AudioContentInfo(contentLength: length, mimeType: entry.mimeType, contentType: type)
            }
            if source == nil {
                return AudioContentInfo(
                    contentLength: length, mimeType: entry.mimeType, contentType: AudioContentType.mpeg4Audio)
            }
        }
        guard let source else { throw AudioCacheError.notCached(key) }
        let task: Task<AudioContentInfo, Error>
        if let running = infoTasks[key] {
            task = running
        } else {
            // Asked afresh: whatever length the source was told to expect no longer applies.
            source.expectContentLength(nil)
            task = Task { try await source.contentInfo() }
            infoTasks[key] = task
        }
        let info: AudioContentInfo
        do {
            info = try await task.value
            if infoTasks[key] == task { infoTasks[key] = nil }
        } catch {
            if infoTasks[key] == task { infoTasks[key] = nil }
            throw Self.attach(key, to: error)
        }
        guard info.contentLength > 0 else {
            throw AudioCacheError.badResponse("\(key) reported no length")
        }
        if let existing = entries[key], let recorded = existing.contentLength, recorded != info.contentLength {
            TrackLog.w(
                Self.category, "\(key) is now \(info.contentLength) bytes, not \(recorded); discarding the old copy",
                about: key.trackID)
            removeKey(key)
        }
        let entry = entry(for: key)
        if entry.contentLength == nil { entry.contentLength = info.contentLength }
        if entry.mimeType == nil { entry.mimeType = info.mimeType }
        if entry.contentType == nil {
            entry.contentType = info.contentType ?? AudioContentType.uti(mimeType: info.mimeType)
        }
        if entry.contentType == nil {
            entry.contentType = try await sniffType(key, length: info.contentLength, source: source)
        }
        markDirty(entry, persistNow: true)
        return AudioContentInfo(
            contentLength: info.contentLength,
            mimeType: entry.mimeType,
            // Nothing recognisable: MPEG-4 is what almost every stream this app sees is.
            contentType: entry.contentType ?? AudioContentType.mpeg4Audio
        )
    }

    private func sniffType(
        _ key: AudioCacheKey, length: Int64, source: (any AudioRangeDataSource)?
    ) async throws
        -> String?
    {
        let wanted = min(16, length)
        if await cachedLength(key, position: 0, length: wanted) < wanted {
            guard source != nil else { return nil }
            try await fill(key, range: 0..<wanted, source: source)
        }
        guard let prefix = readFromDisk(key, at: 0, length: wanted, touch: false) else { return nil }
        return AudioContentType.sniff(prefix)
    }

    /// Records a length learned elsewhere (a bounded fetch never describes the whole resource).
    func recordContentLength(_ key: AudioCacheKey, _ total: Int64) async {
        ensureLoaded()
        guard total > 0, let entry = entries[key], (entry.contentLength ?? 0) <= 0 else { return }
        entry.contentLength = total
        markDirty(entry, persistNow: true)
    }
}
