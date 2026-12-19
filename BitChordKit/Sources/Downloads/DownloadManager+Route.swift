import BitChordCore
import Foundation
import Observation

extension DownloadManager {

    /// Where this download's bytes come from and what to call the file.
    nonisolated static func checkDownload(_ stream: ResolvedStream, resolver: any StreamResolving) throws {
        guard resolver.permitsDownload(stream) else {
            throw DownloadError("Source unavailable for downloads. Check Sources and retry.")
        }
    }

    func route(for stream: ResolvedStream) async throws -> DownloadRoute {
        try Self.checkDownload(stream, resolver: resolver)
        let mime = stream.mimeType?.lowercased() ?? ""
        let badge = stream.format.downloadBadge
        if OfflineDash.handles(stream.url) || mime.contains("dash+xml") {
            return DownloadRoute(
                kind: .dash, fileExtension: "m4a", downloadFormat: badge, describe: stream.format.summary)
        }
        if stream.isHLS {
            return DownloadRoute(
                kind: .hls, fileExtension: "m4a", downloadFormat: badge, describe: stream.format.summary)
        }
        if stream.origin == .youtube || Downloader.isGoogleVideo(stream.url) {
            // What googlevideo sends is what lands on disk — nothing here remuxes — so the extension
            // follows the container. YouTube's Opus is WebM, which AVPlayer can't play; the resolver
            // must hand downloads the AAC rendition.
            let isMP4 =
                mime.contains("mp4") || mime.contains("m4a")
                || (mime.isEmpty && stream.url.query()?.contains("mime=audio%2Fmp4") == true)
            guard isMP4 else {
                throw DownloadError(
                    mime.contains("webm")
                        ? "Can't save WebM audio on this device — try again" : "Can't save \(mime) — try again")
            }
            let kbps = stream.format.kbps ?? 0
            return DownloadRoute(
                kind: Downloader.isGoogleVideo(stream.url) ? .ranged : .direct, fileExtension: "m4a",
                downloadFormat: youtubeDownloadBadge(extension: "m4a", kbps: kbps),
                describe: "\(kbps)kbps \(mime)")
        }
        // A configured source: look at the bytes before trusting the label.
        let probed = try await downloader.probe(stream)
        let sniffed: String?
        switch probed {
        case .hlsPlaylist:
            return DownloadRoute(
                kind: .hls, fileExtension: "m4a", downloadFormat: badge, describe: stream.format.summary)
        case .dashManifest:
            return DownloadRoute(
                kind: .dash, fileExtension: "m4a", downloadFormat: badge, describe: stream.format.summary)
        case .refused(let status):
            throw DownloadError("Download failed (HTTP \(status))")
        case .flac: sniffed = "flac"
        case .mp4: sniffed = "m4a"
        case .mp3: sniffed = "mp3"
        case .wav: sniffed = "wav"
        case .unknown: sniffed = nil
        }
        guard
            let ext = sniffed ?? DownloadStore.storable(stream.format.codec)?.fileExtension
                ?? Self.fileExtension(forMime: mime)
        else {
            throw DownloadError("This track's format can't be saved on this device")
        }
        return DownloadRoute(kind: .direct, fileExtension: ext, downloadFormat: badge, describe: stream.format.summary)
    }

    static func fileExtension(forMime mime: String) -> String? {
        if mime.contains("flac") { return "flac" }
        if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return "m4a" }
        if mime.contains("mpeg") || mime.contains("mp3") { return "mp3" }
        if mime.contains("wav") { return "wav" }
        return nil
    }

    func hooks(for job: DownloadJob, quality: DownloadQuality) -> TransferHooks {
        let song = job.song
        let resolver = self.resolver
        let refusalHandler = self.refusalHandler
        return TransferHooks(
            checkStream: { try Self.checkDownload($0, resolver: resolver) },
            waitForNetwork: { [weak self] in try await self?.waitForAllowedNetwork() },
            allowsMeteredNetwork: { [weak self] in await self?.allowsMeteredRequests ?? false },
            progress: { [weak self] done, total in
                guard total > 0 else { return }
                let fraction = min(max(Double(done) / Double(total), 0), 1)
                Task { @MainActor [weak self] in self?.setProgress(job, fraction) }
            },
            checkpoint: { [weak self] checkpoint in await self?.saveCheckpoint(job, checkpoint) },
            reresolve: {
                let stream = try await resolver.resolveStream(for: song, request: .download(quality))
                try Self.checkDownload(stream, resolver: resolver)
                return stream
            },
            refused: { url, status in await refusalHandler?(url, status) }
        )
    }

    private var allowsMeteredRequests: Bool { !settings.wifiOnlyDownloads }

    func setProgress(_ job: DownloadJob, _ fraction: Double) {
        let id = job.song.videoId
        guard isCurrent(job) else { return }
        // Several tracks post progress a few times a second each; a row only needs to move when
        // the change is visible.
        if let last = lastProgress[id], fraction < 1, fraction - last < 0.005, fraction >= last { return }
        lastProgress[id] = fraction
        active[id] = .running(fraction: fraction)
        session.running(id, fraction: fraction)
    }

    private func saveCheckpoint(_ job: DownloadJob, _ checkpoint: TransferCheckpoint) {
        guard !terminated, var entry = running[job.song.videoId], entry.job.id == job.id else { return }
        entry.job.progress?.transfer = checkpoint
        if let expectedLength = checkpoint.expectedLength {
            entry.job.progress?.total = expectedLength
        }
        running[job.song.videoId] = entry
        persistQueue()
    }

    // MARK: Wi-Fi only

    func networkChanged(_ status: NetworkStatus) {
        guard status != networkStatus else { return }
        networkStatus = status
        reevaluateGate()
    }

    func observeSettings() {
        withObservationTracking {
            _ = settings.wifiOnlyDownloads
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.reevaluateGate()
                self?.observeSettings()
            }
        }
    }

    private func reevaluateGate() {
        guard downloadsAllowed else { return }
        let waiters = networkWaiters.values
        networkWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        startWorkers()
    }

    /// Holds until the Wi-Fi-only setting allows the connection in hand.
    func waitForAllowedNetwork() async throws {
        while !downloadsAllowed {
            try Task.checkCancellation()
            let token = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if Task.isCancelled {
                        continuation.resume()
                    } else {
                        networkWaiters[token] = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.networkWaiters.removeValue(forKey: token)?.resume() }
            }
        }
        try Task.checkCancellation()
    }

    // MARK: Persistence and relaunch

    func persistQueue() {
        guard !terminated else { return }
        let jobs = running.values.map(\.job).sorted { $0.id.uuidString < $1.id.uuidString } + pending
        #if DEBUG
            onQueueSnapshot?(jobs.count)
        #endif
        let records = library.store.records
        if jobs.isEmpty {
            DownloadsPersistenceActor.shared.scheduleRemove(from: records, fileName: Self.queueFile)
        } else {
            DownloadsPersistenceActor.shared.scheduleSave(
                jobs,
                to: records,
                fileName: Self.queueFile,
                label: "download queue"
            )
        }
    }

    /// Awaits completion of any queued background queue persistence writes.
    public func flushPersistence() async {
        await DownloadsPersistenceActor.shared.flush()
    }

    /// Picks the queue back up after a relaunch: every job that was queued or running is queued
    /// again, and the running ones resume from their checkpoint.
    func restoreQueue() {
        let jobs: [DownloadJob]
        do {
            jobs = try library.store.records.load([DownloadJob].self, from: Self.queueFile) ?? []
        } catch {
            DebugLog.e("Downloads", "download queue unavailable, skipping cleanup", error: error)
            return
        }
        transport.discardResults(keepingPrefixes: Set(jobs.map { $0.key + "@" }))
        reclaimOrphans(keeping: jobs)
        guard !jobs.isEmpty else { return }
        // Resumable ones first: they have bytes on disk already.
        let ordered = jobs.filter { $0.progress != nil } + jobs.filter { $0.progress == nil }
        var known = Set(pending.map { $0.song.videoId }).union(running.keys)
        let restored = ordered.filter { known.insert($0.song.videoId).inserted }
        for job in restored {
            pending.append(job)
            active[job.song.videoId] = .queued
        }
        session.queuedBatch(restored)
        DebugLog.i("Downloads", "resuming \(pending.count) downloads")
        startWorkers()
    }

    /// Reclaims unreferenced files in `Tracks/` left behind by crashes or abandoned transfers,
    /// preserving every file referenced by the library (downloads & imports) and active/queued jobs.
    private func reclaimOrphans(keeping jobs: [DownloadJob]) {
        guard library.recoverIndex() else { return }
        let referenced = Set(library.saved.values).union(library.records.values.map(\.path))
        var activeParts = Set<String>()
        for job in jobs {
            guard let progress = job.progress else { continue }
            let part = DownloadStore.partName(for: progress.fileName, token: job.token)
            activeParts.insert(part)
            activeParts.insert(".\(part).tagging")
        }
        library.store.reclaimOrphans(keepingRelativePaths: referenced, keepingTrackFileNames: activeParts)
    }

    /// Stops every job the way the process dying would: nothing is cleaned up, the persisted queue
    /// and part files stay, transfers keep running for the next launch. For tests.
    func simulateTermination() {
        terminated = true
        transport.detachAll()
        monitorTask?.cancel()
        for entry in running.values { entry.task.cancel() }
        let waiters = networkWaiters.values
        networkWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        running.removeAll()
        pending.removeAll()
        notifyIfIdle()
    }

    func notifyIfIdle() {
        guard pending.isEmpty, running.isEmpty else { return }
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
}

extension DownloadManager {

    // MARK: Errors

    private static func transportFailure(_ error: URLError, storage: String) -> String {
        let code = error.code.rawValue
        switch error.code {
        case .unknown: return "The system couldn’t complete the download — try again (\(code))"
        case .cancelled: return "The system cancelled the download — try again (\(code))"
        case .userAuthenticationRequired: return "The audio source requires sign-in (\(code))"
        case .cannotCreateFile, .cannotOpenFile, .cannotCloseFile, .cannotWriteToFile, .cannotRemoveFile,
            .cannotMoveFile:
            return storage
        default: return "Download failed — \(error.localizedDescription) (\(code))"
        }
    }

    /// A user-facing reason for the failed track.
    static func friendly(_ error: Error) -> String {
        if let error = error as? DownloadError { return error.message }
        if let error = error as? OfflinePackageError { return error.message }
        let storage = "Couldn't save the download to this device's storage"
        if let error = error as? URLError {
            return transportFailure(error, storage: storage)
        }
        if isStorageError(error) { return storage }
        if let described = (error as? LocalizedError)?.errorDescription, !described.isBlank { return described }
        return "Download failed — check your connection"
    }

    private static func isStorageError(_ error: Error) -> Bool {
        if let error = error as? CocoaError {
            switch error.code {
            case .fileNoSuchFile, .fileReadUnknown, .fileReadNoPermission, .fileReadNoSuchFile,
                .fileWriteUnknown, .fileWriteNoPermission, .fileWriteOutOfSpace, .fileWriteVolumeReadOnly,
                .fileWriteFileExists:
                return true
            default: break
            }
        }
        if let error = error as? POSIXError {
            switch error.code {
            case .ENOSPC, .EDQUOT, .EROFS, .EACCES, .EPERM, .EIO:
                return true
            default: break
            }
        }
        let nsError = error as NSError
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isStorageError(underlying)
        }
        return false
    }
}
