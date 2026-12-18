import Foundation

// Ports playback/DynamicLruCacheEvictor.kt.

/// One cached region of one entry, as eviction sees it: the unit that is written, touched and
/// dropped. At most ``AudioCacheStore/fragmentBytes`` long, as Media3's cache files were.
struct AudioCacheSpan: Hashable, Sendable {
    let key: AudioCacheKey
    let start: Int64
    let length: Int64
    /// Last read or written, in milliseconds since 1970.
    let touched: Int64

    var end: Int64 { start + length }

    func touched(at time: Int64) -> AudioCacheSpan {
        AudioCacheSpan(key: key, start: start, length: length, touched: time)
    }
}

/// Least-recently-used eviction whose ceiling can move, with the opening of each track held back.
///
/// The ceiling is a `var` so a settings change takes effect on the cache already open (and in use
/// by the player) rather than needing a new one; ``applyNow()`` reclaims space the moment the limit
/// drops, rather than whenever the listener next happens to play something.
///
/// ## Why the opening of a track is treated differently
///
/// Plain LRU has a pathology here. A track's first bytes are read once, when playback starts, and
/// never touched again; its tail is read continuously as the listener keeps listening. So the head
/// is always the oldest span a track owns, and plain LRU always evicts it first. Measured on the
/// Android reference device with a full cache: 48 of 170 spans still began at byte 0 — most tracks
/// were sitting on disk almost complete, with their openings gone.
///
/// That is invisible for playback, which re-fetches whatever it needs. It is fatal for Automix,
/// whose analyzer can only decode from the start of a container: a track holding 95% of itself but
/// nothing at byte 0 reads as entirely uncached. Worse, with the cache at its ceiling a track
/// downloading its own tail could evict its own head while still playing.
///
/// So head spans are held back from eviction, up to `headBudgetBytes` in total. The budget
/// matters: heads are never re-read, so nothing would ever age them out, and an unbounded exemption
/// would fill the cache with openings. Past the budget the oldest protected head is released back
/// to ordinary LRU, which is both a bound and roughly the right policy — the tracks played longest
/// ago are the ones least likely to come round again.
///
/// Pure bookkeeping: it decides which spans go, and the store deletes them.
struct AudioCacheEvictor {
    /// Twelve seconds of lossless, comfortably: what the head-only analysis pass reads.
    static let defaultHeadBytes: Int64 = 4 * 1_024 * 1_024
    /// Roughly a hundred compressed openings, or a couple of dozen lossless ones — enough that a
    /// session's worth of tracks stay analysable without meaningfully denting the cache.
    static let defaultHeadBudgetBytes: Int64 = 96 * 1_024 * 1_024

    var maxBytes: Int64
    /// How far into a track counts as its head: the region the analyzer needs contiguously from
    /// zero. Sized for lossless; a compressed rendition's head fits many times over.
    let headBytes: Int64
    /// Ceiling on the total held back.
    let headBudgetBytes: Int64

    private var leastRecentlyUsed = SpanOrder()
    /// Head spans exempt from eviction, oldest first. Ordered by the same clock as
    /// `leastRecentlyUsed`, so releasing one back to ordinary LRU picks the least useful.
    private var protectedHeads = SpanOrder()
    private(set) var protectedSize: Int64 = 0
    private(set) var currentSize: Int64 = 0

    init(
        maxBytes: Int64,
        headBytes: Int64 = AudioCacheEvictor.defaultHeadBytes,
        headBudgetBytes: Int64 = AudioCacheEvictor.defaultHeadBudgetBytes
    ) {
        self.maxBytes = maxBytes
        self.headBytes = headBytes
        self.headBudgetBytes = headBudgetBytes
    }

    /// A span is a head if it starts at the very beginning, or within `headBytes` of it.
    func isHead(_ span: AudioCacheSpan) -> Bool { span.start < headBytes }

    func isProtected(_ span: AudioCacheSpan) -> Bool { protectedHeads.contains(span) }

    var spanCount: Int { leastRecentlyUsed.count + protectedHeads.count }

    /// Called before `length` bytes are written, so there is room for them.
    mutating func startFile(length: Int64) -> [AudioCacheSpan] {
        evict(requiredSpace: max(0, length))
    }

    /// Tracks a newly written span and returns whatever has to go to stay under the ceiling.
    mutating func spanAdded(_ span: AudioCacheSpan) -> [AudioCacheSpan] {
        track(span)
        return evict(requiredSpace: 0)
    }

    /// Forgets a span the store removed itself (a discard or a clear).
    mutating func spanRemoved(_ span: AudioCacheSpan) {
        if protectedHeads.remove(span) {
            protectedSize -= span.length
        } else if leastRecentlyUsed.remove(span) {
            // Tracked in plain LRU.
        } else {
            return
        }
        currentSize -= span.length
    }

    /// A span was read: it moves to the young end of whichever set it lands in.
    mutating func spanTouched(_ old: AudioCacheSpan, _ new: AudioCacheSpan) -> [AudioCacheSpan] {
        spanRemoved(old)
        return spanAdded(new)
    }

    /// Reclaims space right away, for a lowered limit.
    mutating func applyNow() -> [AudioCacheSpan] {
        evict(requiredSpace: 0)
    }

    private mutating func track(_ span: AudioCacheSpan) {
        if isHead(span), protectedSize + span.length <= headBudgetBytes {
            protectedHeads.insert(span)
            protectedSize += span.length
        } else {
            leastRecentlyUsed.insert(span)
        }
        currentSize += span.length
    }

    private mutating func evict(requiredSpace: Int64) -> [AudioCacheSpan] {
        var evicted: [AudioCacheSpan] = []
        while currentSize + requiredSpace > maxBytes {
            if let oldest = leastRecentlyUsed.popFirst() {
                currentSize -= oldest.length
                evicted.append(oldest)
                continue
            }
            // Nothing left but protected heads. Releasing the oldest back to ordinary LRU is what
            // stops the exemption from becoming a way to wedge the cache above its own ceiling: the
            // loop then evicts it on the next pass like any other span.
            guard let oldest = protectedHeads.popFirst() else { break }
            protectedSize -= oldest.length
            leastRecentlyUsed.insert(oldest)
        }
        return evicted
    }
}

/// Spans ordered oldest first using an indexed binary min-heap (`O(log n)` insert/remove/pop).
/// Ties are broken by key then position, matching Media3's `CacheSpan` comparator.
struct SpanOrder {
    private var heap: [AudioCacheSpan] = []
    private var positions: [AudioCacheSpan: Int] = [:]

    var count: Int { heap.count }
    var isEmpty: Bool { heap.isEmpty }
    var first: AudioCacheSpan? { heap.first }

    /// Snapshot sorted in eviction order (used in tests and debugging).
    var items: [AudioCacheSpan] { heap.sorted(by: Self.precedes) }

    static func precedes(_ lhs: AudioCacheSpan, _ rhs: AudioCacheSpan) -> Bool {
        if lhs.touched != rhs.touched { return lhs.touched < rhs.touched }
        if lhs.key != rhs.key { return lhs.key < rhs.key }
        return lhs.start < rhs.start
    }

    func contains(_ span: AudioCacheSpan) -> Bool {
        positions[span] != nil
    }

    mutating func insert(_ span: AudioCacheSpan) {
        if let existingIndex = positions[span] {
            heap[existingIndex] = span
            siftUp(existingIndex)
            siftDown(existingIndex)
            return
        }
        let index = heap.count
        heap.append(span)
        positions[span] = index
        siftUp(index)
    }

    @discardableResult
    mutating func remove(_ span: AudioCacheSpan) -> Bool {
        guard let index = positions.removeValue(forKey: span) else { return false }
        let lastIndex = heap.count - 1
        if index == lastIndex {
            heap.removeLast()
        } else {
            let moved = heap.removeLast()
            heap[index] = moved
            positions[moved] = index
            siftUp(index)
            siftDown(index)
        }
        return true
    }

    mutating func popFirst() -> AudioCacheSpan? {
        guard let root = heap.first else { return nil }
        positions.removeValue(forKey: root)
        if heap.count == 1 {
            heap.removeLast()
        } else {
            let moved = heap.removeLast()
            heap[0] = moved
            positions[moved] = 0
            siftDown(0)
        }
        return root
    }

    private mutating func siftUp(_ startIndex: Int) {
        var child = startIndex
        while child > 0 {
            let parent = (child - 1) / 2
            guard Self.precedes(heap[child], heap[parent]) else { break }
            swapAt(child, parent)
            child = parent
        }
    }

    private mutating func siftDown(_ startIndex: Int) {
        var parent = startIndex
        let count = heap.count
        while true {
            let left = parent * 2 + 1
            if left >= count { break }
            var smallest = left
            let right = left + 1
            if right < count, Self.precedes(heap[right], heap[left]) {
                smallest = right
            }
            guard Self.precedes(heap[smallest], heap[parent]) else { break }
            swapAt(parent, smallest)
            parent = smallest
        }
    }

    private mutating func swapAt(_ i: Int, _ j: Int) {
        heap.swapAt(i, j)
        positions[heap[i]] = i
        positions[heap[j]] = j
    }
}
