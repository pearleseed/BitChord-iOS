@preconcurrency import AVFoundation
import BitChordCore
import Foundation
import Observation

extension AudioStreamCache {

    // MARK: Inspecting

    /// True once every byte of `key` is on disk, contiguously from the start. Holes count: a
    /// decoder stops at the first one, and the Android analyzer once read a four-minute track as
    /// ending at 61 seconds because a scattered total looked complete.
    public func isFullyCached(_ key: AudioCacheKey) async -> Bool {
        await store.isFullyCached(key)
    }

    /// The full size of `key`'s rendition in bytes, or 0 when it isn't known yet. Recorded the first
    /// time anything opened it, so it is available well before the bytes are.
    public func contentLength(of key: AudioCacheKey) async -> Int64 {
        await store.contentLength(of: key) ?? 0
    }

    /// Bytes on disk contiguously from the start: the only measure a head-only decode can act on.
    /// Probed over 8 MB when the length isn't known, because the tracks this matters for are the
    /// ones nothing has opened yet.
    public func cachedPrefixBytes(of key: AudioCacheKey) async -> Int64 {
        await store.cachedPrefixBytes(key)
    }

    /// The byte ranges of `key` on disk, merged.
    public func cachedRanges(of key: AudioCacheKey) async -> [Range<Int64>] {
        AudioCacheStore.merge(await store.spans(of: key))
    }

    /// What is actually on disk for `key`, as a log line. "The audition cached it" is an assumption
    /// that has already been wrong once, and this is the only place it can be checked.
    public func cachedSummary(of key: AudioCacheKey) async -> String {
        let spans = await store.spans(of: key)
        guard !spans.isEmpty else { return "\(key) holds nothing" }
        let total = spans.reduce(Int64(0)) { $0 + ($1.upperBound - $1.lowerBound) }
        let ranges = spans.map { "[\($0.lowerBound),\($0.upperBound))" }.joined(separator: " ")
        return "\(key) holds \(total / 1_024)kB in \(spans.count) spans: \(ranges)"
    }

    /// Every rendition of `trackID` with an opening on disk, smallest first (decode time tracks
    /// bytes, and the lightest complete rendition was usually available earliest). Callers must
    /// still check durations agree before treating two as interchangeable: a substitute (`#alt`)
    /// can be a different cut of the same song.
    public func renditions(ofTrack trackID: String) async -> [AudioCacheRendition] {
        await store.renditions(ofTrack: trackID)
    }

    /// Every rendition that is whole on disk, across all tracks: what plays with no connection.
    public func completeRenditions() async -> [AudioCacheRendition] {
        await store.completeRenditions()
    }

    /// A random-access reader over `key`'s cached bytes that never fetches. With
    /// `requireComplete` it is nil unless the whole rendition is on disk (analysis treats anything
    /// less as "not ready"); without it, nil only when there is no opening at all, and reads stop
    /// where the cached prefix does.
    public func reader(for key: AudioCacheKey, requireComplete: Bool) async -> AudioCacheReader? {
        if requireComplete {
            guard await store.isFullyCached(key) else { return nil }
        } else {
            guard await store.cachedPrefixBytes(key) > 0 else { return nil }
        }
        return AudioCacheReader(key: key, store: store, size: await store.contentLength(of: key) ?? -1)
    }

    // MARK: Storage

    /// What the cache holds. ``AudioCacheUsage/diskBytes`` is what Settings should show: it is what
    /// ``clear()`` frees.
    public func usage() async -> AudioCacheUsage {
        AudioCacheUsage(
            cachedBytes: await store.cachedBytes(),
            diskBytes: await store.diskUsage(),
            entryCount: await store.entryCount(),
            limitBytes: await store.limit,
            ceilingBytes: await store.effectiveCeiling()
        )
    }

    /// Moves the ceiling. A lower one is applied at once rather than on the next write, otherwise a
    /// lowered limit only takes effect whenever the listener next plays something.
    public func setLimit(_ bytes: Int64) async {
        await store.setLimit(bytes)
    }

    /// Keeps the limit in step with ``AppSettings/audioCacheLimitBytes`` until the returned task is
    /// cancelled.
    @MainActor
    public func followLimit(of settings: AppSettings) -> Task<Void, Never> {
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        @MainActor func current() -> Int64 {
            withObservationTracking {
                settings.audioCacheLimitBytes
            } onChange: {
                continuation.yield()
            }
        }
        let first = current()
        return Task { @MainActor [weak self] in
            await self?.setLimit(first)
            for await _ in changes {
                let limit = current()
                await self?.setLimit(limit)
            }
        }
    }

    /// Drops everything on disk. The listener asked; no grace period. Read-ahead stops and the
    /// analysis bookkeeping is reset with it: a remembered head size is a size for a file that is
    /// gone. A track still playing keeps playing (its fetch streams on without writing).
    /// Returns the bytes freed.
    @discardableResult
    public func clear() async -> Int64 {
        await readAhead.cancel()
        await heads.reset()
        let before = await store.diskUsage()
        await store.removeAll()
        let after = await store.diskUsage()
        TrackLog.d(AudioCacheStore.category, "cleared the audio cache: \(before - after) bytes freed")
        return max(0, before - after)
    }

    /// Throws away every rendition of `trackID`, so the next open fetches it again from the top.
    /// For when what is on disk is the problem rather than the network: a half-written entry, or one
    /// filled from two different files and unreadable at the seam. Nothing can tell which, so every
    /// rendition goes; the cost is a re-download rather than a track that can't be played at all.
    ///
    /// - Parameter keepComplete: spares every rendition that is on disk in full, for a failure that
    ///   was the network's rather than the file's (a dropped connection, an expired URL, no
    ///   connection at all). A complete entry is never written to again, so it can't be the seam
    ///   this clears, and throwing it away for a network error deleted the very copies offline
    ///   playback and the offline backup play (Android's `AudioCache.discard(keepComplete)`).
    public func discard(trackID: String, keepComplete: Bool = false) async {
        let why = keepComplete ? "a network failure" : "a failure that may be the bytes'"
        for key in await store.keys(ofTrack: trackID) {
            if keepComplete, await store.isFullyCached(key) {
                TrackLog.d(AudioCacheStore.category, "kept complete cache entry \(key) through \(why)", about: trackID)
                continue
            }
            await store.remove(key)
            TrackLog.d(AudioCacheStore.category, "discarded cache entry \(key) after \(why)", about: trackID)
        }
    }

    /// Drops every substitute's copy (`#alt…`: an add-on's or JioSaavn's) and upgrade copy
    /// (`#hifi…`) that is only partly on disk, except those of `keepingTracks` (the tracks around
    /// the playhead, still being read, seeked through or looked ahead for). Android's
    /// `dropForeignEntries`. Nothing is left to finish such an entry once its track is behind: its
    /// URL has expired, and the next lookup may land on another file, whose different length fails
    /// that open first (``AudioCacheError/contentChanged(key:expected:actual:)``) before the entry
    /// is dropped anyway. A whole copy is never written to again, so it stays and plays straight
    /// off disk next time. Returns how many entries went.
    @discardableResult
    public func dropPartialAddonEntries(keepingTracks: Set<String>) async -> Int {
        var dropped = 0
        for key in await store.keys() where key.isSubstitute || key.rendition?.hasPrefix("hifi") == true {
            guard !keepingTracks.contains(key.trackID), !(await store.isFullyCached(key)) else { continue }
            await store.remove(key)
            await heads.forget(key)
            dropped += 1
        }
        if dropped > 0 { TrackLog.d(AudioCacheStore.category, "dropped \(dropped) partial add-on cache entries") }
        return dropped
    }

    /// Throws away only `key`, leaving the track's other renditions (an upgrade that was fetched
    /// and then not used must not leave a prefix for the next upgrade to be spliced onto, but the
    /// stream still playing is fine).
    public func discardRendition(_ key: AudioCacheKey) async {
        await store.remove(key)
        TrackLog.d(AudioCacheStore.category, "discarded unused rendition \(key)", about: key.trackID)
    }

    /// Throws away `key` because its bytes can't be decoded, unless it is `playing` (whose bytes
    /// are by definition fine: the decode that failed was of a sibling copy). Re-arms the
    /// analysis head for the track, so the discard leads to a clean pull rather than to nothing.
    /// - Returns: whether the bytes are gone, which the caller must treat as "stop holding this key
    ///   against the track".
    @discardableResult
    public func discardBadRendition(_ key: AudioCacheKey, playing: AudioCacheKey?) async -> Bool {
        if key == playing {
            TrackLog.d(
                AudioCacheStore.category, "keeping undecodable rendition \(key): it is the one playing",
                about: key.trackID)
            return false
        }
        await store.remove(key)
        await heads.forget(key)
        TrackLog.d(AudioCacheStore.category, "discarded undecodable rendition \(key)", about: key.trackID)
        return true
    }

    /// Records a length learned elsewhere, for an entry filled by bounded fetches only.
    public func recordContentLength(_ key: AudioCacheKey, _ total: Int64) async {
        await store.recordContentLength(key, total)
    }

    /// Writes back pending index updates (last-used times). Call when the app goes to the
    /// background; they are written within seconds anyway.
    public func flush() async {
        await store.flushDirty()
    }

    // MARK: Analysis head

    /// Pulls `key`'s opening onto disk for Automix (sized once from the real length; see
    /// ``AudioCacheAnalysisHeads``), falling back to `fallback` when the pinned copy won't come.
    public func requestAnalysisHead(
        for key: AudioCacheKey,
        source: any AudioRangeDataSource,
        fallback: (key: AudioCacheKey, source: any AudioRangeDataSource)? = nil
    ) async {
        await heads.request(key, source: source, fallback: fallback)
    }

    /// Requests the analysis head if needed and waits until enough of the opening is on disk to
    /// align two versions of a track. False once no further round can improve on it.
    public func awaitAnalysisHead(
        for key: AudioCacheKey,
        source: any AudioRangeDataSource,
        fallback: (key: AudioCacheKey, source: any AudioRangeDataSource)? = nil,
        timeout: Duration = .seconds(20)
    ) async -> Bool {
        await heads.waitForHead(key, source: source, fallback: fallback, timeout: timeout)
    }
}

/// How much the cache holds, for Settings.
public struct AudioCacheUsage: Hashable, Sendable {
    /// Audio bytes in the index.
    public var cachedBytes: Int64
    /// Allocated bytes of the cache directory (audio, holes excluded, plus the index files): what
    /// clearing frees.
    public var diskBytes: Int64
    public var entryCount: Int
    /// The user's limit.
    public var limitBytes: Int64
    /// The limit after free-space awareness: what eviction is working to right now.
    public var ceilingBytes: Int64
}

/// One rendition of a recording, as the analyzer sees it. `key` names the entry, not a URL: the
/// point is to name a rendition the player is not using.
public struct AudioCacheRendition: Hashable, Sendable {
    public var key: AudioCacheKey
    /// 0 when not known yet.
    public var contentLength: Int64
    /// Bytes on disk contiguously from the start.
    public var cachedPrefix: Int64

    public var isComplete: Bool { contentLength > 0 && cachedPrefix >= contentLength }

    public init(key: AudioCacheKey, contentLength: Int64, cachedPrefix: Int64) {
        self.key = key
        self.contentLength = contentLength
        self.cachedPrefix = cachedPrefix
    }
}

/// A queued track as read-ahead needs it.
public struct AudioCachePrefetchItem: Sendable {
    /// The entry playback will open this track under. Must be the same key playback uses, or every
    /// byte lands in an entry nothing reads.
    public var key: AudioCacheKey
    /// Where its bytes come from, or nil when read-ahead must not write bytes for it (a
    /// substitution that isn't pinned yet: read-ahead resolving to YouTube on its own would write
    /// Opus into the entry a higher-ranked source is about to fill).
    public var source: (any AudioRangeDataSource)?
    /// The cheap half: resolve the stream URL into the resolver's own cache without fetching bytes.
    public var warmUp: (@Sendable () async throws -> Void)?

    public init(
        key: AudioCacheKey, source: (any AudioRangeDataSource)?, warmUp: (@Sendable () async throws -> Void)? = nil
    ) {
        self.key = key
        self.source = source
        self.warmUp = warmUp
    }
}
