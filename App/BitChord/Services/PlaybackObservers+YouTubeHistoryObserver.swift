import BitChordCore
import Foundation
import Integrations
import Playback
import Replay
import StreamResolution
import UIKit
import WidgetKit

/// Registers plays with YouTube Music so they show up in the account's history (Android's
/// PlaybackTracker). The tracker does nothing while signed out.
@MainActor
final class YouTubeHistoryObserver: PlaybackEventObserver {
    let tracker: PlaybackHistoryTracker
    var current: String?
    private var lastPositionSeconds = 0

    init(tracker: PlaybackHistoryTracker) {
        self.tracker = tracker
    }

    private static func isCatalogue(_ song: Song) -> Bool {
        YouTubeVideoIdShape.isValid(song.videoId) && song.localUri == nil
    }

    func playback(
        didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool,
        previousPositionMs: Int64
    ) {
        let tracker = self.tracker
        let seconds = Int(previousPositionMs / 1_000)
        let hadPrevious = current != nil
        current = Self.isCatalogue(song) ? song.videoId : nil
        lastPositionSeconds = 0
        let videoId = current
        Task {
            if hadPrevious {
                if previousListened {
                    await tracker.onPlaybackFinished(positionSeconds: seconds)
                } else {
                    await tracker.onTrackChanged(positionSeconds: seconds)
                }
            }
            if isPlaying, let videoId { await tracker.onPlaying(videoId) }
        }
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        guard isPlaying, let videoId = current, videoId == song.videoId else { return }
        let tracker = self.tracker
        Task { await tracker.onPlaying(videoId) }
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        guard let videoId = current, videoId == song.videoId else { return }
        lastPositionSeconds = Int(positionMs / 1_000)
        guard isPlaying else { return }
        let tracker = self.tracker
        let seconds = lastPositionSeconds
        Task { await tracker.onProgress(videoId: videoId, positionSeconds: seconds) }
    }

    /// The queue was cleared: no transition will close the last play out (Android's `onDestroy`).
    func playbackDidStop() {
        guard current != nil else { return }
        current = nil
        let tracker = self.tracker
        let seconds = lastPositionSeconds
        Task { await tracker.onPlaybackFinished(positionSeconds: seconds) }
    }
}

/// YouTube's 11-character video id shape, so device files and source tracks are never pinged.
enum YouTubeVideoIdShape {
    static func isValid(_ id: String) -> Bool {
        id.count == 11 && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}

/// Writes ``NowPlayingSnapshot`` for the widget and asks WidgetKit to redraw.
@MainActor
final class WidgetSnapshotObserver: PlaybackEventObserver {
    private weak var player: PlayerController?
    private let defaults: UserDefaults?
    private let reloadsWidgets: Bool
    private let containerURL: URL?
    private let loadImage: @Sendable (URL) async -> UIImage?
    private var lastArtworkURL: String?
    private var artworkTask: Task<Void, Never>?
    private var artworkGeneration: UInt64 = 0
    private var artworkVideoId: String?
    private(set) var lastWritten: NowPlayingSnapshot?
    private var queueShapeTracker: ChangeTracker?

    init(
        player: PlayerController, defaults: UserDefaults? = NowPlayingSnapshot.sharedDefaults,
        reloadsWidgets: Bool = true,
        containerURL: URL? = NowPlayingSnapshot.containerURL,
        loadImage: @escaping @Sendable (URL) async -> UIImage? = { await ArtworkImageCache.shared.image(for: $0) }
    ) {
        self.player = player
        self.defaults = defaults
        self.reloadsWidgets = reloadsWidgets
        self.containerURL = containerURL
        self.loadImage = loadImage
        // Shuffle, repeat and the ends of the queue change the widget's face (the 4x1's Shuffle,
        // which buttons are dimmed) but aren't playback events, so they are watched here.
        queueShapeTracker = ChangeTracker.track(
            { [weak player] in QueueShape(player) }, initial: false,
            apply: { [weak self] _ in
                guard let self, self.player?.currentSong != nil else { return }
                self.write()
            })
    }

    /// The parts of the queue the widget draws besides the song.
    private struct QueueShape: Equatable {
        var shuffle = false
        var repeatMode = ""
        var hasNext = false
        var hasPrevious = false

        @MainActor
        init(_ player: PlayerController?) {
            guard let player else { return }
            shuffle = player.shuffleEnabled
            repeatMode = "\(player.repeatMode)"
            hasNext = player.hasNext
            hasPrevious = player.hasPrevious
        }
    }

    /// The snapshot for what `player` is doing now; nil with nothing current.
    static func snapshot(of player: PlayerController, playing: Bool? = nil, now: Date = Date()) -> NowPlayingSnapshot? {
        guard let song = player.currentSong else { return nil }
        let repeatMode: String =
            switch player.repeatMode {
            case .off: "OFF"
            case .all: "ALL"
            case .one: "ONE"
            }
        return NowPlayingSnapshot(
            videoId: song.videoId,
            title: song.title,
            artist: song.artist,
            albumName: song.albumName,
            artworkURL: song.artworkAt(ArtworkSize.card),
            artworkFileName: nil,
            isPlaying: playing ?? player.playWhenReady,
            isLiked: player.likeStatus(of: song) == .like,
            shuffleEnabled: player.shuffleEnabled,
            repeatMode: repeatMode,
            hasNext: player.hasNext,
            hasPrevious: player.hasPrevious,
            positionMs: Int64(player.position * 1_000),
            durationMs: Int64(player.duration * 1_000),
            updatedAt: now
        )
    }

    func write(playing: Bool? = nil) {
        guard let player else { return }
        guard var snapshot = Self.snapshot(of: player, playing: playing) else {
            let hadSnapshot = lastWritten != nil || NowPlayingSnapshot.load(from: defaults) != nil
            artworkTask?.cancel()
            artworkTask = nil
            artworkGeneration &+= 1
            artworkVideoId = nil
            lastArtworkURL = nil
            NowPlayingSnapshot.clear(from: defaults)
            lastWritten = nil
            if hadSnapshot { reload() }
            return
        }
        if snapshot.videoId == artworkVideoId && snapshot.artworkURL == lastArtworkURL {
            snapshot.artworkFileName = lastWritten?.artworkFileName
        } else {
            saveArtwork(for: snapshot)
        }
        snapshot.save(to: defaults)
        let changedVisibly = lastWritten.map { !$0.sameFace(as: snapshot) } ?? true
        lastWritten = snapshot
        if changedVisibly { reload() }
    }

    private func reload() {
        guard reloadsWidgets else { return }
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Copies the cover into the App Group, then writes the snapshot again pointing at it.
    private func saveArtwork(for snapshot: NowPlayingSnapshot) {
        artworkTask?.cancel()
        artworkTask = nil
        artworkGeneration &+= 1
        artworkVideoId = snapshot.videoId
        lastArtworkURL = snapshot.artworkURL
        guard let raw = snapshot.artworkURL, let url = URL(string: raw), let container = containerURL else { return }
        let generation = artworkGeneration
        let videoId = snapshot.videoId
        let loadImage = self.loadImage
        artworkTask = Task { [weak self] in
            guard let image = await loadImage(url), !Task.isCancelled else { return }
            let encoded = await Task.detached(priority: .utility) {
                WidgetArt.makeEncoded(from: image)
            }.value
            guard let encoded, !Task.isCancelled else { return }
            let coverFile = container.appending(path: NowPlayingSnapshot.artworkFileName)
            let softFile = container.appending(path: NowPlayingSnapshot.softenedArtworkFileName)
            let bodyFile = container.appending(path: NowPlayingSnapshot.bodyArtworkFileName)
            let wrote = await Task.detached(priority: .utility) {
                do {
                    try encoded.cover.write(to: coverFile, options: .atomic)
                    try encoded.softened.write(to: softFile, options: .atomic)
                    try encoded.body.write(to: bodyFile, options: .atomic)
                    return true
                } catch {
                    return false
                }
            }.value
            // Checked before publishing: after a quick skip an older cover can arrive
            // after the newer one, and must not publish stale artwork metadata.
            guard wrote,
                !Task.isCancelled,
                let self,
                self.artworkGeneration == generation,
                var snapshot = self.lastWritten,
                snapshot.videoId == videoId,
                snapshot.artworkURL == raw
            else { return }
            snapshot.artworkFileName = NowPlayingSnapshot.artworkFileName
            snapshot.save(to: self.defaults)
            self.lastWritten = snapshot
            self.artworkTask = nil
            self.reload()
        }
    }

    func playback(
        didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool,
        previousPositionMs: Int64
    ) {
        write(playing: isPlaying)
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        write(playing: isPlaying)
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        // Position only: saved for extrapolation, but not worth a widget reload.
        guard let player, var snapshot = Self.snapshot(of: player, playing: isPlaying) else { return }
        if snapshot.videoId == lastWritten?.videoId && snapshot.artworkURL == lastWritten?.artworkURL {
            snapshot.artworkFileName = lastWritten?.artworkFileName
        }
        snapshot.save(to: defaults)
        lastWritten = snapshot
    }

    func playback(didChangeLike status: LikeStatus, song: Song) {
        write()
    }

    func playbackDidStop() {
        write()
    }
}

extension NowPlayingSnapshot {
    /// Whether two snapshots draw the same widget (position aside).
    fileprivate func sameFace(as other: NowPlayingSnapshot) -> Bool {
        videoId == other.videoId && isPlaying == other.isPlaying && isLiked == other.isLiked
            && artworkFileName == other.artworkFileName && shuffleEnabled == other.shuffleEnabled
            && repeatMode == other.repeatMode && hasNext == other.hasNext && hasPrevious == other.hasPrevious
    }
}
