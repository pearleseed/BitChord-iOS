import BitChordCore
import CryptoKit
import Foundation

/// The on-disk half of the audio cache: one sparse file per entry plus a JSON range index, the
/// eviction bookkeeping, and the fetches that fill the holes.
///
/// ## Layout
///
/// `<directory>/<hash>.audio` holds an entry's bytes at their real offsets (a sparse file: holes
/// cost nothing), `<hash>.json` its key, length, type and the spans on disk. The index is rewritten
/// after the bytes it describes are written (with a barrier fsync between), so a crash can lose the
/// last span but never describe bytes that aren't there. Opening reconciles the two: spans past the
/// end of their file are dropped, and entries whose file vanished (lost when the cache lived in
/// `Caches`, which iOS purges) are forgotten, as Media3's cache dropped spans whose files disappeared.
///
/// ## Fetches
///
/// A hole is filled by exactly one fetch at a time. Everyone who needs bytes from it — the player,
/// read-ahead, the analysis head — subscribes to that fetch and is handed each piece as it arrives,
/// so a range is never downloaded twice and nobody waits for a whole range to land before playing
/// its first bytes. This replaces Media3's one-writer-per-entry lock, whose contention the Android
/// comments spend pages on: a read-ahead that lost the lock to the player downloaded nine megabytes
/// into nowhere. Here the loser simply joins.
///
/// A fetch keeps going after its last subscriber finished normally, to the next whole
/// ``lingerBytes`` from where it started (so the player's two-byte probe turns into a useful first
/// range, and a fetch never stops partway through one of the source's own bounded requests), and
/// stops as soon as its last subscriber is cancelled (a skip or a seek).
///
/// The opening of an entry is held back until its MP4 init segment is complete, so the duration
/// fix in ``FragmentedMP4Durations`` is written to disk with it. Bytes are written to disk as they arrive; a
/// write that fails (full disk) turns the rest of that fetch into a pass-through rather than a
/// playback error, as `FLAG_IGNORE_CACHE_ON_ERROR` did on Android.
actor AudioCacheStore {
    /// Longest span one write produces: Media3's cache-file fragment size. Bounds how much one
    /// eviction drops and how much a crash can lose.
    static let fragmentBytes: Int64 = 5 * 1_024 * 1_024
    /// The unit a fetch's planned end is rounded up to, counted from where it started: how far it
    /// reads on once its subscribers have what they wanted. A megabyte is a whole number of
    /// googlevideo ranges for every client (512 KB or 1 MB).
    static let lingerBytes: Int64 = 1_024 * 1_024
    /// A subscriber this close ahead of a fetch's progress waits for it rather than opening a
    /// second request.
    static let joinSlackBytes: Int64 = 256 * 1_024
    /// Largest piece handed out of one disk read.
    static let readPieceBytes: Int64 = 256 * 1_024
    /// How long a free-space reading is trusted.
    static let capacityTTL: TimeInterval = 10
    /// How long touched-span timestamps wait before being written back.
    static let flushDelay: Duration = .seconds(2)
    static let maxOpenFiles = 24
    static let recordVersion = 1

    nonisolated let directory: URL
    private let executorQueue: DispatchSerialQueue
    let configuration: Configuration
    var entries: [AudioCacheKey: Entry] = [:]
    var evictor: AudioCacheEvictor
    private var limitBytes: Int64
    var fetches: [Int: Fetch] = [:]
    var nextID = 0
    var infoTasks: [AudioCacheKey: Task<AudioContentInfo, Error>] = [:]
    private var capacityReading: (at: Date, available: Int64, cacheSize: Int64)?
    var openFiles: [AudioCacheKey] = []
    var flushTask: Task<Void, Never>?
    private var indexLoaded = false

    init(configuration: Configuration) throws {
        self.configuration = configuration
        self.directory = configuration.directory
        self.executorQueue = DispatchSerialQueue(label: "com.music.bitchord.AudioCache", qos: .utility)
        self.limitBytes = configuration.limitBytes
        self.evictor = AudioCacheEvictor(
            maxBytes: configuration.limitBytes,
            headBytes: configuration.headBytes,
            headBudgetBytes: configuration.headBudgetBytes
        )
        try FileManager.default.createDirectory(at: configuration.directory, withIntermediateDirectories: true)
        // Reconcile the index off the caller's thread. Every public method calls ``ensureLoaded``
        // before touching cache state, so nobody sees a half-loaded index, and a read, write or
        // eviction issued right after ``init`` waits for the load rather than racing it.
        Task { await ensureLoaded() }
    }

    /// How far into a rendition ``cachedPrefixBytes(_:)`` looks when its real length isn't known.
    /// Only an upper bound on the answer, so it costs nothing to set well past the half-minute of
    /// audio any caller wants; eight megabytes covers that even for lossless.
    static let headProbeBytes: Int64 = 8 * 1_024 * 1_024

    static let category = "AudioCache"

}

extension AudioCacheStore {

    struct Configuration: Sendable {
        var directory: URL
        var limitBytes: Int64
        var minimumFreeBytes: Int64
        var headBytes: Int64
        var headBudgetBytes: Int64
        var availableCapacity: @Sendable (URL) -> Int64?
        var clock: @Sendable () -> Date
    }

    /// Subscription handle returned by ``subscribe(_:at:wantEnd:source:)``.
    struct Subscription: Sendable {
        let fetchID: Int
        let subscriberID: Int
        let stream: AsyncThrowingStream<Data, Error>
    }

    final class Entry {
        let key: AudioCacheKey
        let base: String
        let generation: Int
        var contentLength: Int64?
        var mimeType: String?
        var contentType: String?
        /// Sorted by start, never overlapping.
        var spans: [AudioCacheSpan] = []
        var descriptor: Int32 = -1
        var dirty = false

        init(key: AudioCacheKey, base: String, generation: Int) {
            self.key = key
            self.base = base
            self.generation = generation
        }

        var cachedBytes: Int64 { spans.reduce(0) { $0 + $1.length } }
    }

    struct Subscriber {
        var position: Int64
        let wantEnd: Int64
        let continuation: AsyncThrowingStream<Data, Error>.Continuation
    }

    final class Fetch {
        let id: Int
        let key: AudioCacheKey
        let generation: Int
        let start: Int64
        let requestEnd: Int64
        var stopAt: Int64
        var position: Int64
        var fragmentStart: Int64
        var persist: Bool
        var subscribers: [Int: Subscriber] = [:]
        var task: Task<Void, Never>?
        var finished = false
        /// Stopped because its last subscriber was cancelled: never joined again.
        var cancelled = false
        var receivedAny = false
        /// Started by a background fill, not a player's read. Its source finding another file only
        /// stops it: a player may hold the header of the file on disk, and removing that file
        /// put another's bytes under it, which it decoded to silence.
        var keepsEntryWhenFileDiffers = false

        init(
            id: Int, key: AudioCacheKey, generation: Int, start: Int64, requestEnd: Int64, stopAt: Int64, persist: Bool
        ) {
            self.id = id
            self.key = key
            self.generation = generation
            self.start = start
            self.requestEnd = requestEnd
            self.stopAt = stopAt
            self.position = start
            self.fragmentStart = start
            self.persist = persist
        }
    }

    struct EntryRecord: Codable {
        var version: Int
        var key: AudioCacheKey
        var contentLength: Int64?
        var mimeType: String?
        var contentType: String?
        var spans: [SpanRecord]
    }

    struct SpanRecord: Codable {
        var start: Int64
        var length: Int64
        var touched: Int64
    }

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        executorQueue.asUnownedSerialExecutor()
    }

    /// The rest of what ``init`` used to do synchronously: walk the directory, decode each index
    /// file, drop what no longer matches the bytes, and seed the evictor. Runs on this actor's
    /// serial queue, never on the thread that constructed the cache.
    func ensureLoaded() {
        guard !indexLoaded else { return }
        var loaded: [AudioCacheKey: Entry] = [:]
        var tracked = evictor
        var generation = 0
        for entry in Self.loadEntries(in: configuration.directory) {
            generation += 1
            let fresh = Entry(key: entry.key, base: entry.base, generation: generation)
            fresh.contentLength = entry.contentLength
            fresh.mimeType = entry.mimeType
            fresh.contentType = entry.contentType
            fresh.spans = entry.spans
            fresh.dirty = entry.dirty
            loaded[entry.key] = fresh
            for span in entry.spans { Self.trackWithoutEviction(&tracked, span) }
        }
        entries = loaded
        evictor = tracked
        nextID = generation
        indexLoaded = true
    }

    /// Adds a loaded span to the evictor without evicting: the limit is applied once everything is
    /// in, so the oldest spans go rather than whichever happened to load last.
    private static func trackWithoutEviction(_ evictor: inout AudioCacheEvictor, _ span: AudioCacheSpan) {
        let ceiling = evictor.maxBytes
        evictor.maxBytes = .max
        _ = evictor.spanAdded(span)
        evictor.maxBytes = ceiling
    }

    // MARK: Limits

    /// Applies the configured limit (and free space) to what was loaded from disk.
    func applyLimitNow() async {
        ensureLoaded()
        refreshCeiling(force: true)
        remove(evicted: evictor.applyNow())
    }

    func setLimit(_ bytes: Int64) async {
        limitBytes = max(0, bytes)
        await applyLimitNow()
    }

    var limit: Int64 { limitBytes }

    /// The ceiling eviction works to: the user's limit, lowered so the cache never eats into the
    /// last ``Configuration/minimumFreeBytes`` of the volume. Reading free space costs a system
    /// call, so a reading is reused for ``capacityTTL`` together with the cache size at the time,
    /// which keeps the ceiling steady while the cache itself grows into that space.
    func refreshCeiling(force: Bool = false) {
        let now = configuration.clock()
        if force || capacityReading.map({ now.timeIntervalSince($0.at) > Self.capacityTTL || now < $0.at }) ?? true {
            if let available = configuration.availableCapacity(directory) {
                capacityReading = (now, available, evictor.currentSize)
            } else {
                capacityReading = nil
            }
        }
        var ceiling = limitBytes
        if let reading = capacityReading {
            let room = max(0, reading.available - configuration.minimumFreeBytes)
            ceiling = min(ceiling, reading.cacheSize + room)
        }
        evictor.maxBytes = max(0, ceiling)
    }

    func effectiveCeiling() async -> Int64 {
        ensureLoaded()
        refreshCeiling()
        return evictor.maxBytes
    }
}
