import BitChordCore
import Foundation
import InnerTube
import Lyrics
import Replay

// Ports Android's ui/replay/year/BestParts.kt: fetches and caches YouTube's "Most replayed"
// heatmaps on disk, adapts synced lyrics into Replay's lightweight cue type, and resolves a song's
// highlight start for both Now Playing (reliable only) and annual Replay clips (with fallback).

actor ReplayHighlights {
    static let fileName = "replay_heatmaps.json"
    static let maxKept = 500
    static let defaultHeatmapTimeout: Duration = .seconds(8)
    static let defaultLyricsTimeout: Duration = .seconds(6)
    static let monthMs: Int64 = 30 * 24 * 3_600 * 1_000
    static let weekMs: Int64 = 7 * 24 * 3_600 * 1_000

    private static let log = "BestPart"

    typealias WebNextFetcher = @Sendable (String) async throws -> Data
    typealias SyncedCuesFetcher = @Sendable (Song, Int64) async -> [HighlightLyricCue]

    private let fileURL: URL?
    private let clock: @Sendable () -> Date
    private let heatmapTimeout: Duration
    private let lyricsTimeout: Duration
    private let fetchWebNext: WebNextFetcher
    private let fetchSyncedCues: SyncedCuesFetcher

    private var loaded = false
    private var stored: [String: StoredHeat] = [:]
    /// Reliable starts already resolved this run, so reopening Now Playing or Replay doesn't re-ask.
    private var starts: [String: HighlightStart] = [:]

    init(
        directory: URL?,
        clock: @escaping @Sendable () -> Date = { Date() },
        heatmapTimeout: Duration = ReplayHighlights.defaultHeatmapTimeout,
        lyricsTimeout: Duration = ReplayHighlights.defaultLyricsTimeout,
        fetchWebNext: @escaping WebNextFetcher,
        fetchSyncedCues: @escaping SyncedCuesFetcher
    ) {
        self.fileURL = directory?.appending(path: Self.fileName)
        self.clock = clock
        self.heatmapTimeout = heatmapTimeout
        self.lyricsTimeout = lyricsTimeout
        self.fetchWebNext = fetchWebNext
        self.fetchSyncedCues = fetchSyncedCues
    }

    static func live(
        innerTube: InnerTubeClient,
        lyrics: LyricsRepository,
        settings: AppSettings,
        persistsToDisk: Bool,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) -> ReplayHighlights {
        let directory: URL? =
            persistsToDisk
            ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appending(path: "BitChord/Replay", directoryHint: .isDirectory)
            : nil
        return ReplayHighlights(
            directory: directory,
            clock: clock,
            fetchWebNext: { videoId in try await innerTube.webNext(videoId: videoId) },
            fetchSyncedCues: { song, durationMs in
                let (syncedEnabled, preferences, localURL) = await MainActor.run {
                    (
                        settings.syncedLyrics,
                        LyricsPreferences(settings: settings),
                        PlaybackSourceFactory.localFileURL(of: song)
                    )
                }
                guard syncedEnabled else { return [] }
                if let localURL,
                    let embedded = await EmbeddedLyrics.lyrics(forFileAt: localURL),
                    Self.isSynced(embedded)
                {
                    return Self.cues(from: embedded)
                }
                guard durationMs > 0 else { return [] }
                let track = LyricsTrack(
                    videoId: song.videoId,
                    title: song.title,
                    artist: song.artist,
                    album: song.albumName,
                    durationMs: Int(min(durationMs, Int64(Int.max)))
                )
                guard let result = await lyrics.lyrics(for: track, preferences: preferences), result.isTimed else {
                    return []
                }
                return Self.cues(from: result.lines)
            }
        )
    }

    /// What is already known in memory about `videoId`, without touching disk or network.
    func known(videoId: String) -> HighlightStart? {
        starts[videoId]
    }

    /// Where `song`'s highlight starts, returning at worst `.fallback` (for annual Replay clips).
    func start(for song: Song, durationMs: Int64? = nil) async -> HighlightStart {
        if let cached = starts[song.videoId] {
            return cached
        }
        let explicitDuration = durationMs.flatMap { $0 > 0 ? $0 : nil }
        let songDuration = song.durationMillis > 0 ? Int64(song.durationMillis) : nil
        let initialDurationMs = explicitDuration ?? songDuration ?? 0
        if Task.isCancelled {
            return HighlightStart(
                startMs: HighlightLocator.fallbackMs(durationMs: initialDurationMs), source: .fallback)
        }
        ensureLoaded()

        // Replay songs from listening history can lack a stored duration; the heatmap covers the
        // whole video so its length stands in before lyrics are queried.
        let heat = await heatmap(for: song)
        let resolvedDurationMs = explicitDuration ?? songDuration ?? heat?.durationMs ?? 0
        if Task.isCancelled {
            return HighlightStart(
                startMs: HighlightLocator.fallbackMs(durationMs: resolvedDurationMs), source: .fallback)
        }

        let cues = await syncedCues(for: song, durationMs: resolvedDurationMs)
        if Task.isCancelled {
            return HighlightStart(
                startMs: HighlightLocator.fallbackMs(durationMs: resolvedDurationMs), source: .fallback)
        }
        let result = HighlightLocator.pick(heat: heat, cues: cues, durationMs: resolvedDurationMs)
        // A fallback is never remembered: the network or lyrics may be available next time.
        if result.isReliable {
            starts[song.videoId] = result
        }
        return result
    }

    /// Reliable highlight timestamp in ms for Now Playing (`nil` when only a fallback exists).
    func reliableStartMs(for song: Song, durationMs: Int64? = nil) async -> Int64? {
        guard !Task.isCancelled else { return nil }
        let result = await start(for: song, durationMs: durationMs)
        guard !Task.isCancelled, result.isReliable else { return nil }
        return result.startMs
    }

    /// Whether `id` is an 11-character YouTube video id rather than a local file or addon key.
    nonisolated static func isYouTubeId(_ id: String) -> Bool {
        guard id.count == 11 else { return false }
        return id.utf8.allSatisfy { byte in
            (byte >= 65 && byte <= 90) // A-Z
                || (byte >= 97 && byte <= 122) // a-z
                || (byte >= 48 && byte <= 57) // 0-9
                || byte == 95 // _
                || byte == 45 // -
        }
    }

    nonisolated static func isSynced(_ lines: [LyricLine]) -> Bool {
        lines.contains { $0.timeMs > 0 }
    }

    nonisolated static func cues(from lines: [LyricLine]) -> [HighlightLyricCue] {
        lines.map { HighlightLyricCue(timeMs: Int64($0.timeMs), text: $0.text, isGap: $0.isGap) }
    }

    // MARK: - Curve lookup

    private func heatmap(for song: Song) async -> HighlightHeatmap? {
        guard !Task.isCancelled else { return nil }
        let id = song.videoId
        guard Self.isYouTubeId(id) else { return nil }
        guard await PlaybackSourceFactory.localFileURL(of: song) == nil, !Task.isCancelled else { return nil }

        let nowMs = Int64(clock().timeIntervalSince1970 * 1_000)
        if let kept = stored[id] {
            let heat = kept.heatmap
            let ttl = heat != nil ? Self.monthMs : Self.weekMs
            if nowMs - kept.fetchedAt < ttl {
                return heat
            }
        }

        let fetcher = fetchWebNext
        let answer: Data? = await withDeadline(heatmapTimeout) {
            do {
                return try await fetcher(id)
            } catch is CancellationError {
                return nil
            } catch {
                DebugLog.d(Self.log, "no heatmap answer for \(id): \(error.localizedDescription)")
                return nil
            }
        }
        guard !Task.isCancelled else { return nil }
        guard let answer else {
            // Failed/timed-out request is never stored; stale beats nothing when offline.
            return stored[id]?.heatmap
        }

        let heat = HighlightLocator.parseHeatmap(data: answer)
        stored[id] = StoredHeat(
            segmentMs: heat?.segmentMs ?? 0,
            intensity: heat?.intensity ?? [],
            fetchedAt: nowMs
        )
        save()
        return heat
    }

    // MARK: - Synced lyrics lookup

    private func syncedCues(for song: Song, durationMs: Int64) async -> [HighlightLyricCue] {
        guard !Task.isCancelled else { return [] }
        let fetcher = fetchSyncedCues
        let found: [HighlightLyricCue]? = await withDeadline(lyricsTimeout) {
            await fetcher(song, durationMs)
        }
        guard !Task.isCancelled else { return [] }
        return found ?? []
    }

    // MARK: - Disk cache

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try JSONDecoder().decode(StoredCache.self, from: data)
            stored = decoded.heats
        } catch {
            DebugLog.w(Self.log, "discarding unreadable heatmap cache: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func save() {
        guard let fileURL else { return }
        let kept = Dictionary(
            uniqueKeysWithValues:
                stored
                .sorted { $0.value.fetchedAt > $1.value.fetchedAt }
                .prefix(Self.maxKept)
                .map { ($0.key, $0.value) }
        )
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(StoredCache(version: 1, heats: kept))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            DebugLog.w(Self.log, "could not write heatmap cache: \(error.localizedDescription)")
        }
    }

    private struct StoredCache: Codable {
        var version: Int = 1
        var heats: [String: StoredHeat] = [:]
    }

    private struct StoredHeat: Codable {
        let segmentMs: Int64
        let intensity: [Double]
        let fetchedAt: Int64

        var heatmap: HighlightHeatmap? {
            guard segmentMs > 0, !intensity.isEmpty else { return nil }
            return HighlightHeatmap(segmentMs: segmentMs, intensity: intensity)
        }
    }
}
