import BitChordCore
import CryptoKit
import Foundation
import os

/// Disk cache for canvas clips — the looping video some releases publish alongside a track,
/// played over the cover art in a looping `AVPlayerLayer` (Android: `CanvasCache` in
/// `data/canvas/CanvasCache.kt`).
///
/// Why a cache at all: a five-second clip behind a four-minute track loops around fifty
/// times, and without a cache every loop re-downloads the same few seconds of video — the
/// "40MB for one song" reports trace to exactly this repeat, not to audio bitrate. Serving
/// the clip from disk after the first loop ends that.
///
/// iOS difference: Android wraps ExoPlayer's data source so the player itself reads through
/// the cache. `AVPlayer` has no such hook, so this cache sits one level up: `localFile(for:)`
/// answers the on-disk copy when there is one, and `fetchClip(from:)` downloads through
/// `URLSession` (a plain progressive MP4) before handing the local file to the player.
///
/// For the player, only progressive clips are cached. Apple serves HLS playlists, which are a
/// directory of segments rather than one file — `fetchClip` hands those straight to `AVPlayer`
/// and lets its own segment handling do the work. `fetchLocalClip` is the exception: the lock
/// screen takes only a file, so it joins the HLS clip into one.
public final class CanvasClipCache: Sendable {
    /// Small on purpose — a clip is a few seconds of video, not a song, and this only needs
    /// to outlive one player screen's worth of looping, not a library.
    public static let defaultLimitBytes: Int64 = 150 * 1024 * 1024

    private let downloads = ClipDownloads()
    private let directory: URL
    private let limitBytes: Int64
    private let lock = OSAllocatedUnfairLock<Void>()

    /// - Parameters:
    ///   - directory: where clips live; created on init. The app passes a
    ///     `caches/com.music.bitchord/canvas` folder (excluded from backup and purged by the
    ///     system under pressure, which is exactly the semantics wanted here).
    ///   - limitBytes: eviction target; the oldest clips go once the total passes it.
    public init(directory: URL, limitBytes: Int64 = defaultLimitBytes) {
        self.directory = directory
        self.limitBytes = limitBytes
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The on-disk copy of `remoteURL`'s clip, or nil when it isn't cached yet.
    public func localFile(for remoteURL: URL) -> URL? {
        let file = fileURL(for: remoteURL)
        return lock.withLock {
            guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return nil }
            // A hit is a use: keep the clip being looped out of the next eviction.
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()],
                ofItemAtPath: file.path(percentEncoded: false))
            return file
        }
    }

    /// Whether `remoteURL`'s clip is already on disk.
    public func contains(_ remoteURL: URL) -> Bool {
        localFile(for: remoteURL) != nil
    }

    /// Stores `data` as `remoteURL`'s clip. A write that fails (full disk, evicted mid-write)
    /// is swallowed: callers fall back to streaming the remote URL rather than surfacing a
    /// playback error.
    @discardableResult
    public func store(_ data: Data, for remoteURL: URL) -> URL? {
        let file = fileURL(for: remoteURL)
        return lock.withLock {
            do {
                try data.write(to: file, options: .atomic)
                evictIfNeededLocked()
                return file
            } catch {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
        }
    }

    /// The clip for `artwork`, ready to mount: the on-disk copy for progressive MP4 (fetching
    /// it first when missing), or the remote URL itself for HLS. Never throws — on any
    /// failure the remote URL comes back and the player streams it.
    public func fetchClip(
        for artwork: CanvasArtwork, session: URLSession = BitChordHTTP.session
    ) async -> URL {
        let candidates = artwork.playbackURLs
        guard let primary = candidates.first else {
            return URL(string: "about:blank") ?? URL(fileURLWithPath: "/dev/null")
        }
        if primary.isCanvasHLS { return primary }
        return await download(primary, session: session) ?? primary
    }

    private func download(_ url: URL, session: URLSession) async -> URL? {
        let key = url.isCanvasHLS ? url.appendingPathExtension("mp4") : url
        if let cached = localFile(for: key) { return cached }
        guard !Task.isCancelled else { return nil }
        return await downloads.file(for: url) { [self] in
            // A previous transfer can finish between the fast disk check and registration.
            if let cached = localFile(for: key) { return cached }
            if url.isCanvasHLS {
                let staging = directory.appending(path: ".\(UUID().uuidString).mp4")
                defer { try? FileManager.default.removeItem(at: staging) }
                guard await HLSClipAssembler.assembleToFile(from: url, destination: staging, session: session),
                    !Task.isCancelled
                else { return nil }
                return storeFile(at: staging, for: key)
            }
            guard let (file, response) = try? await session.download(from: url) else { return nil }
            defer { try? FileManager.default.removeItem(at: file) }
            guard !Task.isCancelled, let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
                (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 > 0
            else { return nil }
            return storeFile(at: file, for: key)
        }
    }

    /// The clip for `artwork` as a local file, for a caller that can't take a stream (the lock
    /// screen's animated artwork), or nil when it can't be had. Progressive MP4 goes
    /// through ``fetchClip(for:session:)``; HLS is joined into one fragmented MP4 by
    /// ``HLSClipAssembler`` and kept under the playlist URL plus `.mp4`, so it loops from disk
    /// like the rest and never collides with the stream the player screen mounts.
    public func fetchLocalClip(
        for artwork: CanvasArtwork, session: URLSession = BitChordHTTP.session
    ) async -> URL? {
        // The fallback rendition gets its turn when the primary can't be had, as on the player.
        for url in artwork.playbackURLs where !Task.isCancelled {
            if let file = await download(url, session: session) { return file }
        }
        return nil
    }

    /// What ``fetchLocalClip(for:session:)`` would answer without asking the network: nil until the
    /// clip is on disk.
    public func cachedLocalClip(for artwork: CanvasArtwork) -> URL? {
        for url in artwork.playbackURLs {
            if let cached = localFile(for: url.isCanvasHLS ? url.appendingPathExtension("mp4") : url) { return cached }
        }
        return nil
    }

    /// Where a clip derived from `remoteURL` (tagged so it never collides with the original)
    /// would live on disk, whether or not it exists yet — for a caller that writes the cache
    /// itself (an exported crop) instead of downloading through ``store(_:for:)``. The derived
    /// file shares this cache's eviction and `localFile(for:)` lookup like anything else here.
    public func derivedFileURL(for remoteURL: URL) -> URL {
        fileURL(for: remoteURL)
    }

    /// Drops every cached clip.
    public func clear() {
        lock.withLock {
            for name in fileNames() {
                try? FileManager.default.removeItem(at: directory.appending(path: name))
            }
        }
    }

    /// Bytes currently on disk.
    public var currentBytes: Int64 {
        lock.withLock { totalBytes() }
    }

    // MARK: - Internals

    func fileURL(for remoteURL: URL) -> URL {
        let digest = SHA256.hash(data: Data(remoteURL.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        let suffix = remoteURL.pathExtension.lowercased() == "mp4" ? "mp4" : "clip"
        return directory.appending(path: "\(name).\(suffix)")
    }

    private func storeFile(at sourceURL: URL, for remoteURL: URL) -> URL? {
        let file = fileURL(for: remoteURL)
        return lock.withLock {
            do {
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: sourceURL, to: file)
                evictIfNeededLocked()
                return file
            } catch {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
        }
    }

    private func fileNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
    }

    private func fileSize(_ url: URL) -> Int64 {
        guard
            let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
            let size = values.fileSize
        else { return 0 }
        return Int64(size)
    }

    private func totalBytes() -> Int64 {
        enumeratedEntriesLocked().reduce(0) { $0 + $1.size }
    }

    private func evictIfNeededLocked() {
        var entries = enumeratedEntriesLocked()
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > limitBytes else { return }
        entries.sort { $0.modified < $1.modified }
        for entry in entries {
            if total <= limitBytes { break }
            if (try? FileManager.default.removeItem(at: entry.url)) != nil { total -= entry.size }
        }
    }

    private func enumeratedEntriesLocked() -> [(url: URL, size: Int64, modified: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let urls =
            (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )) ?? []
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return (
                url: url,
                size: Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate ?? .distantPast
            )
        }
    }
}

extension URL {
    fileprivate var isCanvasHLS: Bool {
        absoluteString.lowercased().contains(".m3u8")
    }
}

/// Each screen owns one interest. A skip cancels the transfer only when the last interest leaves.
private actor ClipDownloads {
    private struct Flight {
        let task: Task<Void, Never>
        var consumers: [UUID: CheckedContinuation<URL?, Never>]
    }

    private var pending: [URL: Flight] = [:]

    func file(for url: URL, start: @escaping @Sendable () async -> URL?) async -> URL? {
        guard !Task.isCancelled else { return nil }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiter in
                if pending[url] != nil {
                    pending[url]?.consumers[id] = waiter
                } else {
                    let task = Task {
                        let file = await start()
                        // The last consumer may have cancelled and a new flight taken its place.
                        guard !Task.isCancelled, let finished = pending.removeValue(forKey: url) else { return }
                        for consumer in finished.consumers.values { consumer.resume(returning: file) }
                    }
                    pending[url] = Flight(task: task, consumers: [id: waiter])
                }
            }
        } onCancel: {
            Task { await self.release(id, for: url) }
        }
    }

    private func release(_ id: UUID, for url: URL) {
        guard let waiter = pending[url]?.consumers.removeValue(forKey: id) else { return }
        if pending[url]?.consumers.isEmpty == true { pending.removeValue(forKey: url)?.task.cancel() }
        waiter.resume(returning: nil)
    }
}
