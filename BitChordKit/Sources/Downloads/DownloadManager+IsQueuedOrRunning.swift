import BitChordCore
import Foundation
import Observation

extension DownloadManager {

    // MARK: Workers

    func isQueuedOrRunning(_ videoId: String) -> Bool {
        running[videoId] != nil || pending.contains { $0.song.videoId == videoId }
    }

    func startWorkers() {
        guard !terminated else { return }
        while running.count < configuration.workers, downloadsAllowed, !pending.isEmpty {
            let job = pending.removeFirst()
            let task = Task { [weak self] in
                guard let self else { return }
                await self.run(job)
            }
            running[job.song.videoId] = RunningJob(job: job, task: task)
        }
    }

    func isCurrent(_ job: DownloadJob) -> Bool {
        running[job.song.videoId]?.job.id == job.id
    }

    func run(_ job: DownloadJob) async {
        let id = job.song.videoId
        guard isCurrent(job) else { return }
        // Set before the lookup, not after it: resolving is the long part of a lossless download,
        // and leaving the row on "Queued" for all of it reads as a queue that has stopped.
        if case .running = active[id] {} else { setProgress(job, 0) }
        do {
            // The whole track's work is filed against it in the shareable TrackLog (the in-app
            // "Copy log"): what was resolved, what was fetched and why something failed, so a
            // pasted log carries the download's part of the story.
            try await TrackLog.about(id) { try await perform(job) }
        } catch {
            if terminated { return }
            if isCurrent(job) {
                if Task.isCancelled || error is CancellationError {
                    active.removeValue(forKey: id)
                    session.forget(id)
                } else {
                    // Full fidelity stays in the unified log; the shareable line carries the
                    // user-language reason only: a reflected URLSession error can name the
                    // stream URL (and its session token), and a paste must not copy that.
                    DebugLog.w("Downloads", "download failed for \(id)", error: error)
                    let reason = Self.friendly(error)
                    TrackLog.w("Downloads", "download failed for \(id) — \(reason)", about: id)
                    active[id] = .failed(reason: reason)
                    session.failed(id, reason: reason)
                }
            }
        }
        guard !terminated else { return }
        if isCurrent(job) {
            running.removeValue(forKey: id)
            lastProgress.removeValue(forKey: id)
        }
        persistQueue()
        startWorkers()
        notifyIfIdle()
    }

    /// One track, start to finish.
    private func perform(_ original: DownloadJob) async throws {
        guard library.recoverIndex() else { throw DownloadError("Download library unavailable. Try again later.") }
        var job = original
        let song = job.song
        let store = library.store

        let record: DownloadProgressRecord
        if let saved = job.progress, resolver.permitsDownload(saved.transfer.stream) {
            record = saved
        } else {
            try await waitForAllowedNetwork()
            let quality = settings.downloadQuality
            // A file already saved under a lossless-only extension is the answer to the whole
            // question; spending a module search to arrive at a name we could have guessed is the
            // difference between re-running a 300-track queue in seconds and in hours.
            if quality.keepsLossless {
                for ext in Self.losslessExtensions {
                    if let existing = store.existing(name: fileName(for: song, extension: ext)) {
                        adopt(job, file: existing)
                        return
                    }
                }
            }
            let stream = try await resolver.resolveStream(for: song, request: .download(quality))
            try Task.checkCancellation()
            let route = try await route(for: stream)
            let name = fileName(for: song, extension: route.fileExtension)
            TrackLog.d(
                "Downloads",
                "downloading \(song.videoId) as .\(route.fileExtension) (\(route.describe), \(quality.label))")
            // Already there from a run the record lost track of: adopt it rather than writing a
            // second copy beside it. Not for a lossless or Atmos stream: the name carries no
            // quality, so the file there may be the AAC an earlier download wrote.
            if stream.format.isLossless != true, !stream.format.isDolbyAtmos, let existing = store.existing(name: name)
            {
                adopt(
                    job,
                    file: existing,
                    isSegmented: route.kind == .hls || route.kind == .dash,
                    sourceOrigin: stream.origin,
                    sourceConfigId: stream.sourceConfigId
                )
                return
            }
            var transfer = TransferCheckpoint(written: 0, stream: stream, reresolved: false)
            var total: Int64?
            try Self.checkDownload(stream, resolver: resolver)
            switch route.kind {
            case .ranged:
                guard let length = try await downloader.contentLength(of: stream) else {
                    throw DownloadError("Track unavailable: no length to fetch")
                }
                total = length
            case .hls, .dash:
                let info = try await downloader.packageInfo(stream, dash: route.kind == .dash) { [resolver] in
                    try Self.checkDownload(stream, resolver: resolver)
                }
                transfer.segments = info.segments
                transfer.etag = info.etag
                transfer.lastModified = info.lastModified
            case .direct:
                break
            }
            record = DownloadProgressRecord(
                quality: quality, route: route, fileName: name, total: total, transfer: transfer)
            job.progress = record
            guard isCurrent(original) else { throw CancellationError() }
            running[song.videoId]?.job = job
            persistQueue()
        }

        let route = record.route
        // A resumed job skipped the wait above, and the lyric services don't honour Wi-Fi only.
        try await waitForAllowedNetwork()
        try Self.checkDownload(record.transfer.stream, resolver: resolver)
        // Started before the transfer, so the lyric services are raced while the bytes move. Done
        // after it instead, every download would pay the slowest of them in dead time.
        let wantsLyrics =
            MediaTagger.carriesTags(route.fileExtension)
            && settings.syncedLyrics && !settings.lyricsSources.isEmpty
        let provider = wantsLyrics ? lyricsProvider : nil
        let timeout = configuration.lyricsTimeout
        let lyricsTask = Task { await LyricsEmbedding.fetch(provider, track: song, timeout: timeout) }
        let allowsMetered = !settings.wifiOnlyDownloads
        let artworkTask = Task { [tagger] in await tagger.artwork(for: song, allowsMeteredNetwork: allowsMetered) }
        defer {
            lyricsTask.cancel()
            artworkTask.cancel()
        }

        let pendingFile = try store.begin(name: record.fileName, token: job.token, resumeAt: record.transfer.written)
        // A part file that lost its bytes (purged, or not restored from a backup) starts over;
        // carrying on from the checkpoint would leave a hole of zeros at the front of the song.
        var transfer = record.transfer
        if pendingFile.partSize != transfer.written {
            transfer.written = 0
            transfer.nextSegment = 0
            transfer.etag = nil
            transfer.lastModified = nil
            transfer.expectedLength = nil
            transfer.attempt += 1
        }
        do {
            let hooks = hooks(for: job, quality: record.quality)
            switch route.kind {
            case .ranged:
                _ = try await downloader.fetchRanged(
                    jobKey: job.key, part: pendingFile.partURL, total: transfer.expectedLength ?? record.total ?? 0,
                    from: transfer, hooks: hooks)
            case .direct:
                _ = try await downloader.fetchDirect(
                    jobKey: job.key, stream: transfer.stream,
                    part: pendingFile.partURL, hooks: hooks)
            case .hls, .dash:
                try await downloader.fetchPackage(
                    jobKey: job.key, part: pendingFile.partURL, dash: route.kind == .dash,
                    from: transfer, hooks: hooks)
            }
            try Task.checkCancellation()
            // YouTube's AAC (and every flattened package) is fragmented MP4, whose header declares
            // a duration AVFoundation then adds the fragments to: patched before anything reads it.
            if route.fileExtension == "m4a" {
                do {
                    let patched = try FragmentedMP4Durations.patchFile(at: pendingFile.partURL)
                    if patched > 0 {
                        DebugLog.d("Downloads", "zeroed \(patched) declared durations in \(record.fileName)")
                    }
                } catch {
                    DebugLog.w("Downloads", "could not check \(record.fileName)'s declared duration", error: error)
                }
            }
            let lyrics = await lyricsTask.value
            let artwork = await artworkTask.value
            // Publish only after the metadata is part of the file, so concurrent album workers
            // never expose an untagged track.
            await tagger.embed(
                file: pendingFile.partURL, track: song, extension: route.fileExtension,
                lyrics: lyrics, artwork: artwork)
            let artworkPath = tagger.persistArtwork(sourceUrl: song.thumbnailUrl, artwork: artwork)
            try Task.checkCancellation()
            guard isCurrent(original) else { throw CancellationError() }
            let file = try pendingFile.commit()
            let isSegmented = route.kind == .hls || route.kind == .dash
            library.remember(
                asked: song,
                fetched: song,
                file: file,
                downloadFormat: route.downloadFormat,
                artworkPath: artworkPath,
                isSegmented: isSegmented,
                isProtected: song.privateUploadOwner != nil,
                sourceOrigin: transfer.stream.origin,
                sourceConfigId: transfer.stream.sourceConfigId
            )
            session.done(song.videoId)
            active.removeValue(forKey: song.videoId)
            TrackLog.d("Downloads", "saved \(record.fileName)")
        } catch {
            // A terminated process keeps its part file: the next launch resumes into it.
            if !terminated { pendingFile.abort() }
            throw error
        }
    }

    /// `Artist - Title.ext`, with the video id added when another track already holds that name,
    /// saved or still downloading: two albums' "Intro" by one artist must neither share one file
    /// nor overwrite it.
    func fileName(for song: Song, extension ext: String) -> String {
        let name = DownloadStore.fileName(for: song, extension: ext)
        let store = library.store
        let path = store.relativePath(of: store.tracksDirectory.appending(path: name, directoryHint: .notDirectory))
        let saved = library.saved.contains { $0.key != song.videoId && $0.value == path }
        let downloading =
            running.values.contains { $0.job.song.videoId != song.videoId && $0.job.progress?.fileName == name }
            || chosenNames[name].map { $0 != song.videoId && running[$0] != nil } == true
        guard saved || downloading else {
            chosenNames[name] = song.videoId
            return name
        }
        return "\(name.dropLast(ext.count + 1)) [\(DownloadStore.sanitise(song.videoId))].\(ext)"
    }

    private func adopt(
        _ job: DownloadJob,
        file: URL,
        isSegmented: Bool? = nil,
        sourceOrigin: StreamOrigin? = nil,
        sourceConfigId: String? = nil
    ) {
        DebugLog.d("Downloads", "\(file.lastPathComponent) is already saved; adopting it")
        library.remember(
            asked: job.song,
            fetched: job.song,
            file: file,
            isSegmented: isSegmented,
            sourceOrigin: sourceOrigin,
            sourceConfigId: sourceConfigId
        )
        session.done(job.song.videoId)
        active.removeValue(forKey: job.song.videoId)
    }
}
