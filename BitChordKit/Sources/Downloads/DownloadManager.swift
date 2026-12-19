import BitChordCore
import Foundation
import Observation

// Ports the queue half of download/Downloads.kt (enqueue, cancel, run, prepare, transfer, routeFor)
// and download/DownloadService.kt (the workers), onto background URLSession transfers.

/// How one download's bytes are fetched and filed.
struct DownloadRoute: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// googlevideo: bounded ranged requests (see ``Downloader``).
        case ranged
        /// Any other progressive file: one GET.
        case direct
        /// A manifest, flattened into one fragmented `.m4a` (see ``OfflineDash``).
        case hls
        case dash
    }

    var kind: Kind
    var fileExtension: String
    /// The badge shown in the Downloads list.
    var downloadFormat: String?
    /// For the log line, so a download's provenance is on the record.
    var describe: String
}

/// Everything decided about a job before its first byte, plus where its transfer has got to —
/// persisted so a relaunch carries on rather than starting over.
struct DownloadProgressRecord: Codable, Hashable, Sendable {
    /// Read once for the whole of this track: a setting changed mid-download applies to the next
    /// track, not to the second half of this one (a re-resolve must ask for the same rung).
    var quality: DownloadQuality
    var route: DownloadRoute
    var fileName: String
    /// Whole-file length for ranged fetches.
    var total: Int64?
    var transfer: TransferCheckpoint
}

/// One track in the queue.
struct DownloadJob: Codable, Hashable, Sendable {
    var id: UUID
    var song: Song
    var from: String?
    var progress: DownloadProgressRecord?

    /// Stable across launches; every transfer for this job is named from it.
    var key: String { "\(song.videoId)#\(id.uuidString)" }
    /// Distinguishes this job's part file from another job's for the same name.
    var token: String { String(id.uuidString.prefix(8)) }
}

/// A job a worker has taken, and the task doing it.
struct RunningJob {
    var job: DownloadJob
    let task: Task<Void, Never>
}

/// The download queue.
///
/// ### What happens to a tap
///
/// ``enqueue(_:from:)`` (or ``download(_:as:)`` for a whole album or playlist) puts the track in the
/// queue and returns. Up to ``Configuration/workers`` tracks run at once (four, as on Android:
/// working out where a lossless track's bytes come from is tens of seconds of *latency*, so the
/// answer is overlap). Each job:
///
/// 1. waits for a connection the Wi-Fi-only setting allows (``isWaitingForWiFi``);
/// 2. resolves a stream through the injected `StreamResolving` at
///    `StreamRequest.download(settings.downloadQuality)` — Standard is capped at 128 kbps, High is
///    the best lossy rung, Lossless asks sources for their bit-exact file;
/// 3. decides how to save it (``DownloadRoute``): googlevideo as ranged requests, a source's file in
///    one GET, an HLS or DASH manifest flattened into one fragmented `.m4a`;
/// 4. transfers through background `URLSession` download tasks while the lyrics lookup and the
///    cover fetch run alongside;
/// 5. tags the part file (``Mp4Tagger`` / ``FlacTagger``), renames it into place, and records it
///    in the ``library``.
///
/// ### iOS differences
///
/// - **No foreground service.** Transfers are background download tasks (PORTING.md §4), so they
///   continue while the app is suspended, and the queue itself is persisted (`queue.json`) with a
///   checkpoint after every range or segment. Constructing the manager at launch restores it: a job
///   picks up at its last whole range, joining a transfer still in flight or collecting one that
///   finished while the app wasn't running. Forward
///   `application(_:handleEventsForBackgroundURLSession:completionHandler:)` to
///   ``handleBackgroundEvents(identifier:completion:)``.
/// - **Wi-Fi only waits instead of refusing.** Android failed the row with "Downloads are set to
///   Wi-Fi only". PORTING.md's acceptance test is "with Wi-Fi only on, downloads wait while on
///   cellular": the queue holds (``isWaitingForWiFi``) and every request is sent with
///   `allowsExpensiveNetworkAccess`/`allowsConstrainedNetworkAccess` off, so even a transfer the
///   system runs while the app is suspended waits for Wi-Fi. Offline is let through, as on Android:
///   refusing there would blame a Wi-Fi setting for an outage.
/// - **No catalogue swap and no source fallback here.** The composed resolver the app injects
///   already walks the sources and falls back to YouTube.
/// - **No notification.** Progress is state on this object for the app to draw (PORTING.md §4).
@MainActor
@Observable
public final class DownloadManager {

    /// What is happening now — queued, running, just failed — by videoId. Empty for a track that is
    /// either not downloaded or already saved (ask ``library`` which).
    public internal(set) var active: [String: DownloadState] = [:]
    /// Everything asked for in this sitting, and whether the user has seen how it went.
    public let session: DownloadSession
    /// What is on the device.
    public let library: DownloadLibrary
    /// The connection as the Wi-Fi-only gate last saw it.
    public internal(set) var networkStatus: NetworkStatus
    /// Supplies lyrics to embed; the Lyrics module is wired in by the app. Nil embeds none.
    @ObservationIgnored public var lyricsProvider: DownloadLyricsProvider?
    /// Told about a googlevideo refusal before the track is resolved again; see
    /// ``DownloadStreamRefusalHandler``.
    @ObservationIgnored public var refusalHandler: DownloadStreamRefusalHandler?
    /// Told when the listener explicitly requests tracks (single-song or release download), so
    /// list sync preserves manually saved files.
    @ObservationIgnored public var onManualDownload: (@MainActor ([String]) -> Void)?

    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored let resolver: any StreamResolving
    @ObservationIgnored private let network: any NetworkStatusProviding
    @ObservationIgnored let transport: any DownloadTransport
    @ObservationIgnored var downloader: Downloader
    /// Answers a playlist kept on this device (a source's converted DASH manifest); see
    /// ``Downloader/localPlaylist``. The app wires the Sources module's manifest files here.
    @ObservationIgnored public var localPlaylist: (@Sendable (URL) -> String?)? {
        didSet { downloader.localPlaylist = localPlaylist }
    }
    @ObservationIgnored let tagger: MediaTagger
    @ObservationIgnored let configuration: Configuration
    @ObservationIgnored var pending: [DownloadJob] = []
    @ObservationIgnored var running: [String: RunningJob] = [:]
    /// Which job picked each file name, so a same-name job running beside it picks another before
    /// either has a progress record.
    @ObservationIgnored var chosenNames: [String: String] = [:]
    @ObservationIgnored var networkWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored var idleWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var lastProgress: [String: Double] = [:]
    @ObservationIgnored var monitorTask: Task<Void, Never>?
    @ObservationIgnored var terminated = false

    #if DEBUG
        @ObservationIgnored var onQueueSnapshot: ((Int) -> Void)?
    #endif

    static let queueFile = "queue.json"
    /// The extensions a saved file can carry that say, on their own, that a lossless request has
    /// already been answered. `m4a` is deliberately absent: it may be ALAC or the AAC a High
    /// download wrote, and adopting the wrong one would answer a request for lossless with a
    /// transcode.
    static let losslessExtensions = ["flac", "wav"]

    public init(
        settings: AppSettings,
        resolver: any StreamResolving,
        network: any NetworkStatusProviding,
        transport: any DownloadTransport,
        library: DownloadLibrary,
        http: URLSession = BitChordHTTP.session,
        session: DownloadSession? = nil,
        lyricsProvider: DownloadLyricsProvider? = nil,
        refusalHandler: DownloadStreamRefusalHandler? = nil,
        configuration: Configuration = Configuration()
    ) {
        self.settings = settings
        self.resolver = resolver
        self.network = network
        self.transport = transport
        self.library = library
        self.session = session ?? DownloadSession()
        self.lyricsProvider = lyricsProvider
        self.refusalHandler = refusalHandler
        self.configuration = configuration
        self.networkStatus = network.status
        self.downloader = Downloader(
            transport: transport, http: http, chunkBytes: configuration.chunkBytes,
            retryDelays: configuration.retryDelays)
        self.tagger = MediaTagger(store: library.store, http: http)
        try? library.store.prepare()

        monitorTask = Task { [weak self, network] in
            for await status in network.statusUpdates() {
                guard let self else { return }
                self.networkChanged(status)
            }
        }
        observeSettings()
        restoreQueue()
    }

}

extension DownloadManager {
    public struct Configuration: Sendable {
        /// Tracks fetched at once.
        public var workers: Int
        /// The largest googlevideo range asked for at once.
        public var chunkBytes: Int64
        /// Waits between attempts after a transient network failure, per request.
        public var retryDelays: [Double]
        /// How long a finished transfer may wait for its lyrics (Android's `LyricsTag.LOOKUP_MS`).
        public var lyricsTimeout: Double

        public init(
            workers: Int = 4, chunkBytes: Int64 = 2 * 1024 * 1024, retryDelays: [Double] = [1, 2, 4],
            lyricsTimeout: Double = 30
        ) {
            self.workers = max(1, workers)
            self.chunkBytes = max(1, chunkBytes)
            self.retryDelays = retryDelays
            self.lyricsTimeout = lyricsTimeout
        }
    }

    /// Whether the queue is holding because Wi-Fi only is on and the connection is metered.
    public var isWaitingForWiFi: Bool {
        !downloadsAllowed && active.values.contains { $0.isInFlight }
    }

    /// Whether the Wi-Fi-only setting lets downloads use the current connection.
    public var downloadsAllowed: Bool { settings.downloadsAllowed(on: networkStatus) }

    /// Video ids currently queued or actively transferring.
    public var pendingOrRunningVideoIds: Set<String> {
        var ids = Set(running.keys)
        ids.formUnion(pending.map(\.song.videoId))
        for (id, state) in active where state.isInFlight { ids.insert(id) }
        return ids
    }

    /// The app's queue: a background `URLSession` and the library in Application Support. Create
    /// one at launch, before the app delegate is asked about background session events.
    public static func live(
        settings: AppSettings? = nil,
        resolver: any StreamResolving,
        network: any NetworkStatusProviding,
        library: DownloadLibrary? = nil,
        lyricsProvider: DownloadLyricsProvider? = nil,
        refusalHandler: DownloadStreamRefusalHandler? = nil
    ) -> DownloadManager {
        let settings = settings ?? .shared
        let library = library ?? .live()
        let transport = URLSessionDownloadTransport.background(stagingDirectory: library.store.stagingDirectory)
        return DownloadManager(
            settings: settings, resolver: resolver, network: network, transport: transport,
            library: library, lyricsProvider: lyricsProvider, refusalHandler: refusalHandler)
    }

    // MARK: Asking

    /// Queue `song`. A track already queued or running is left alone rather than doubled — a second
    /// tap before the row updates is a no-op. (A saved track isn't checked here; see
    /// ``download(_:as:)``.)
    ///
    /// - Parameter from: what release this track was asked for as part of, when it was one of many.
    ///   Carried no further than ``session``, which is the only thing that has to say *why* forty
    ///   tracks are in the queue.
    public func enqueue(_ song: Song, from: String? = nil) {
        onManualDownload?([song.videoId])
        guard !isQueuedOrRunning(song.videoId) else { return }
        enqueueBatch([song], from: from)
    }

    /// The caller has already removed duplicates. Publish one ordered snapshot per request.
    private func enqueueBatch(_ songs: [Song], from: String?) {
        guard !songs.isEmpty else { return }
        let jobs = songs.map { DownloadJob(id: UUID(), song: $0, from: from, progress: nil) }
        pending.append(contentsOf: jobs)
        for song in songs { active[song.videoId] = .queued }
        session.queuedBatch(jobs)
        persistQueue()
        startWorkers()
    }

    /// Download a track, or a whole album or playlist ("Download all").
    ///
    /// Tracks already on the device and ones already in the queue are skipped. The release's cover
    /// is stamped onto any row that hasn't one — an album page's rows carry no artwork of their own,
    /// and a row saved without a cover stays without one. When `target` is given, the batch is
    /// recorded as that release (``DownloadLibrary/rememberCollection(_:songs:)``) — for every track
    /// asked for, including ones already saved, since the point of the record is to group them — and
    /// its cover is cached for offline display.
    @discardableResult
    public func download(_ requested: [Song], as target: DownloadTarget? = nil) -> DownloadRequestOutcome {
        performDownload(requested, as: target, from: target?.title, recordManual: true)
    }

    /// Enqueues tracks discovered by automatic/manual list sync without marking them as manually saved.
    @discardableResult
    package func enqueueSynced(
        _ requested: [Song],
        from: String? = nil,
        target: DownloadTarget? = nil
    ) -> DownloadRequestOutcome {
        performDownload(requested, as: target, from: from ?? target?.title, recordManual: false)
    }

    private func performDownload(
        _ requested: [Song],
        as target: DownloadTarget?,
        from: String?,
        recordManual: Bool
    ) -> DownloadRequestOutcome {
        if recordManual, !requested.isEmpty {
            onManualDownload?(requested.map(\.videoId))
        }
        var outcome = DownloadRequestOutcome()
        var toQueue: [Song] = []
        let queued = Set(pending.map { $0.song.videoId }).union(running.keys)
        var seen = Set<String>()
        for var song in requested where seen.insert(song.videoId).inserted {
            if library.savedFileURL(for: song.videoId) != nil {
                outcome.alreadyDownloaded += 1
                continue
            }
            if queued.contains(song.videoId) {
                outcome.alreadyQueued += 1
                continue
            }
            if song.thumbnailUrl?.isBlank ?? true, let cover = target?.thumbnailUrl, !cover.isBlank {
                song.thumbnailUrl = cover
            }
            toQueue.append(song)
        }
        enqueueBatch(toQueue, from: from)
        outcome.queued = toQueue.count

        if let target {
            library.markRequested(target.id, videoIds: toQueue.map(\.videoId))
            library.rememberCollection(target, songs: requested)
            if let cover = target.thumbnailUrl, !cover.isBlank {
                let allowsMetered = !settings.wifiOnlyDownloads || downloadsAllowed
                Task { [tagger, library] in
                    if let path = await tagger.cacheArtwork(sourceUrl: cover, allowsMeteredNetwork: allowsMetered) {
                        library.rememberCollectionArtwork(id: target.id, artworkPath: path)
                    }
                }
            }
        }
        outcome.waitingForWiFi = outcome.queued > 0 && !downloadsAllowed
        return outcome
    }

    /// Drop `videoId` from the queue, or stop it if it is running (deleting its partial file). A
    /// download the user called off leaves the session list too, rather than sitting in it as a
    /// permanent "cancelled" row.
    public func cancel(_ videoId: String) {
        pending.removeAll { $0.song.videoId == videoId }
        if let entry = running.removeValue(forKey: videoId) {
            entry.task.cancel()
        }
        active.removeValue(forKey: videoId)
        lastProgress.removeValue(forKey: videoId)
        session.forget(videoId)
        persistQueue()
        startWorkers()
        notifyIfIdle()
    }

    /// Cancel everything queued or running.
    public func cancelAll() {
        let ids = active.filter { $0.value.isInFlight }.map(\.key)
        ids.forEach(cancel)
    }

    /// Ask again for a failed track, as it was asked the first time.
    public func retry(_ videoId: String) {
        guard let item = session.item(videoId) else { return }
        enqueue(item.song, from: item.from)
    }

    /// Clear a failure off its row; a failure is worth showing once.
    public func dismissFailure(_ videoId: String) {
        if case .failed = active[videoId] { active.removeValue(forKey: videoId) }
    }

    /// Hand over the completion handler iOS passes to
    /// `application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    public func handleBackgroundEvents(identifier: String, completion: @escaping @Sendable () -> Void) {
        guard identifier == URLSessionDownloadTransport.defaultBackgroundIdentifier else {
            completion()
            return
        }
        transport.handleBackgroundEvents(completion: completion)
    }

    /// Returns once nothing is queued or running.
    public func waitUntilIdle() async {
        while !pending.isEmpty || !running.isEmpty {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }
}
