import AVFoundation
import AudioCache
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import Sources

extension QualityUpgradeController {

    nonisolated static func log(_ message: String, _ song: Song) {
        TrackLog.d("PlaybackPolicy", "[\(song.queueEntryId ?? song.videoId)] \(message)", about: song.videoId)
    }

    /// The queue moved off the track (or it was pinned) with a good answer in hand: the answer is
    /// kept for a return visit and the badge goes out, rather than reading "Upgrading quality"
    /// the next time this track plays.
    func shelve(_ song: Song, stream: ResolvedStream) {
        upgrade.shelve(song.videoId, stream: stream)
        nerdStats.onLosslessRaceEnd(song.videoId)
        if status?.videoId == song.videoId, status?.isUpgrading == true { status = nil }
    }

    func finish(_ song: Song, phase: QualityUpgradeStatus.Phase) {
        // Nothing found, or a copy that didn't hold up: nothing to come back for.
        if phase == .unavailable {
            finishUnavailable(song.videoId)
            return
        }
        nerdStats.onLosslessRaceEnd(song.videoId)
        if status?.videoId == song.videoId { status = QualityUpgradeStatus(videoId: song.videoId, phase: phase) }
    }

    func finishUnavailable(_ videoId: String) {
        upgrade.settleUnavailable(videoId)
        if status?.videoId == videoId { status = QualityUpgradeStatus(videoId: videoId, phase: .unavailable) }
    }

    /// Whether enough of a track `length` seconds long is left to swap in: ``minRemaining``, and with a
    /// crossfade or Automix on, enough for the swap to be done before the transition starts. The
    /// engine holds transitions while its crossover has the standby deck (up to ``swapHold``), and
    /// one due meanwhile came late or as a hard cut. Unknown length is a yes.
    func roomToSwap(length: TimeInterval?) -> Bool {
        guard let player, let length, length > 0 else { return true }
        let transition =
            settings.smartFadeEnabled
            ? TimeInterval(AppSettings.crossfadeRange.upperBound) : TimeInterval(settings.crossfadeSeconds)
        let room = max(minRemaining, transition > 0 ? transition + Self.swapHold : 0)
        return length - player.engine.position >= room
    }

    func crossfadeReading() -> CrossfadeReading {
        if let crossfadeOverride { return crossfadeOverride() }
        guard let engine = player?.engine else { return CrossfadeReading(isRunning: false, sinceEnded: nil) }
        return CrossfadeReading(isRunning: engine.isTransitioning, sinceEnded: engine.timeSinceLastTransition)
    }

    /// Holds while a crossfade is in flight (bounded by ``crossfadeWait``), then until one that has
    /// just ended is ``afterCrossfade`` behind (Android's two waits before the swap). Returns early
    /// if the job is cancelled.
    func waitOutCrossfade(for song: Song) async {
        let deadline = ContinuousClock.now + Self.crossfadeWait
        while crossfadeReading().isRunning, ContinuousClock.now < deadline {
            guard (try? await Task.sleep(for: Self.crossfadePoll)) != nil else { return }
        }
        // Read again after each hold: a blend that began and ended during it starts the grace over.
        while let since = crossfadeReading().sinceEnded, since < Self.afterCrossfade {
            let hold = Self.afterCrossfade - since
            Self.log("upgrade holding \(Int(hold * 1_000))ms: a transition just ended", song)
            guard (try? await Task.sleep(for: .seconds(hold))) != nil else { return }
        }
    }

    /// The decoder's length for the playing row, once it has one (a few seconds at most).
    ///
    /// The stream resolves while the engine is still opening the item, when `engine.duration` is
    /// only the catalogue's figure (PlayableItem's placeholder); the decoder's own length lands when
    /// the item has opened, so the wait is for that (Android read `player.duration`).
    func playingDuration(of song: Song, within wait: Duration) async -> TimeInterval? {
        let deadline = ContinuousClock.now + wait
        while ContinuousClock.now < deadline, !Task.isCancelled, isStillPlaying(song) {
            if let player, player.engine.currentItem?.id == player.sources.engineItemID(for: song),
                !player.engine.isBuffering, player.engine.duration > 0
            {
                return player.engine.duration
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    func isStillPlaying(_ song: Song) -> Bool {
        guard let current = player?.currentSong else { return false }
        return current.queueEntryId == song.queueEntryId && current.videoId == song.videoId
    }

    /// What the copy's warm-up left to go on: the layout of its file, when its container could be read.
    struct WarmedHead: Sendable {
        var layout: UpgradeWarm.Layout?
    }

    // MARK: The cached-track half (Android `adoptCachedTrack`)

    enum CachedAdoption {
        /// Not a candidate (no decoder verdict yet, already lossless, or a blank target).
        case refused
        /// Now pending. The floor is how good the bytes already on disk measured — nil when
        /// nothing could say.
        case adopted(StreamFormat?)
    }

    /// Decides whether a track nothing resolved is worth a second look, now that the decoder has
    /// settled enough to say what it is playing (Android `adoptCachedTrack`).
    ///
    /// Two questions need the player rather than the queue entry. **What codec is actually coming
    /// out**: a cache entry can already hold the FLAC a previous session upgraded to, and hunting a
    /// lossless copy of a lossless track buys a break in the audio for nothing — and a codec the
    /// renderer is reporting for some *other* track has to be treated the same as no answer at all,
    /// because the two are indistinguishable (Android's `audioFormatFor`). **Whether the listener
    /// owns the file**: a download plays from its own copy on disk, and the second look would spend
    /// data replacing a file the user deliberately saved.
    func adoptCachedTrack(_ song: Song) async -> CachedAdoption {
        guard let player else { return .refused }
        let itemID = player.sources.engineItemID(for: song)
        // The decoder must be reporting THIS item: after a queue advance the renderer still names
        // the outgoing track's codec for a moment, and reading it here cost Android a track its
        // upgrade for the rest of the session.
        guard player.engine.currentItem?.id == itemID,
            let stats = player.engine.stats, stats.itemID == itemID,
            let mime = PlayerNerdStatsText.mimeType(forCodec: stats.codec)
        else { return .refused }
        guard player.sources.savedFile(song) == nil else { return .refused }
        // Dolby Atmos is final: a kept Atmos copy playing from disk is not "less than lossless" to
        // be searched past and swapped for the same mix as a stream.
        guard !mime.contains("eac3") else { return .refused }
        let target = QualityUpgrade.Target(song: song)
        let durationSec = player.engine.duration > 0 ? Int(player.engine.duration.rounded()) : nil
        if QualityUpgrade.isSevereMismatch(expectedSec: target.durationSec, actualSec: durationSec) {
            TrackLog.w(
                "PlaybackPolicy",
                """
                cached rendition duration mismatch: playing \(durationSec ?? 0)s vs catalogue\
                 \(target.durationSec ?? 0)s\u{20}
                """
                    + "for \(song.videoId); discarding cache rendition",
                about: song.videoId
            )
            if let cache = player.sources.cache, let key = player.sources.playingCacheKey(for: song.videoId) {
                await cache.discardRendition(key)
            }
        }
        let floor = await cachedFloor(for: song, stats: stats, durationSec: durationSec)
        guard !Task.isCancelled, isStillPlaying(song) else { return .refused }
        guard
            upgrade.adoptUnresolved(
                song.videoId, uri: playbackURI(for: song), target: target,
                playingMime: mime, playing: floor)
        else { return .refused }
        return .adopted(floor)
    }

    /// How good the bytes already on disk are (Android `cachedFloor`), in the only terms a track
    /// nothing resolved can be measured in: the decoder's bitrate where it states one (MP4/AAC
    /// usually does), otherwise the cache entry's full size over the decoder's runtime — which is
    /// what a YouTube entry needs, since WebM/Opus states no bitrate at all.
    ///
    /// The codec is deliberately not filled in: ``StreamFormat/isLossless`` reads it, and a name
    /// carried over from the decoder's MIME type would have to be translated to be recognised —
    /// where being wrong means claiming a cached stream is already lossless. Only the bitrate is
    /// wanted; ``QualityUpgrade/adoptUnresolved(_:uri:target:playingMime:playing:)`` settles the
    /// lossless question separately, from the MIME type itself.
    private func cachedFloor(for song: Song, stats: PlaybackStats, durationSec: Int?) async -> StreamFormat? {
        if let kbps = stats.bitrateKbps, kbps > 0 { return StreamFormat(kbps: kbps) }
        guard let durationSec, durationSec > 0, let player else { return nil }
        let bytes = await player.sources.playingContentLength(for: song.videoId)
        guard bytes > 0 else { return nil }
        return StreamFormat(kbps: Int(bytes * 8 / Int64(durationSec) / 1_000))
    }

    /// Whether the replacement's length is within the listener's slack of the one playing.
    /// Unknown on the playing side is a yes: there is nothing to disagree with.
    func lengthsAgree(_ candidate: TimeInterval, _ playing: TimeInterval?) -> Bool {
        guard let playing, playing > 0 else { return true }
        return abs(candidate - playing) <= TimeInterval(settings.upgradeLengthSlackSeconds) + 0.5
    }

    /// Opens the found copy without playing it and reads its length: a dead URL, a refused
    /// range or a container that won't parse is found out here rather than in the listener's ears.
    ///
    /// An add-on's segmented copy (a fragmented MP4 through the cache) answers only once all of it
    /// has arrived: AVFoundation reads every fragment before it reports the file's length, tracks
    /// or readiness, and the swap waits on the same read, so the proof can't skip it. How
    /// long that takes grows with the copy, so past ``proveTimeout`` the proof goes on while the
    /// copy arrives faster than it plays, which is what Android's audition asks of a copy too.
    ///
    /// Bounded however the copy behaves: only bytes that arrive during the proof count, it
    /// ends once nothing has arrived for ``proveStall`` and at ``proveCeiling`` regardless, and each
    /// look at the cache is under the check's own deadline.
    func proof(
        of song: Song, stream: ResolvedStream, tag: String, against reference: TimeInterval?
    ) async
        -> TimeInterval?
    {
        if !usesDefaultProof {
            let prove = self.prove
            return await withDeadline(proofClock.ceiling) { await prove(song, stream, tag) }
        }
        let clock = proofClock
        guard let player else { return nil }
        let cache = player.sources.cache
        let key = AudioCacheKey(trackID: song.videoId, rendition: tag)
        let look = { @Sendable () async -> Arrival? in await QualityUpgradeController.arrival(of: key, in: cache) }
        // Only what arrives from here on counts. The slot can already hold most of the copy (a press
        // after an attempt at the same URL keeps its bytes), and counted, that head start passed a
        // copy nothing more was arriving for as one arriving faster than it plays.
        var arrived = await withDeadline(clock.check, look)
        // A start read that didn't answer in time is taken from the first one that does, not as an
        // empty slot: a head start counted from zero is the very thing being ruled out.
        var before = arrived?.bytes
        // Silent: the row still plays its old copy, and this one may yet be refused.
        let factory = player.sources.forcedAssetFactory(for: song, stream: stream, tag: tag, silent: true)
        let promised = stream.format
        let videoId = song.videoId
        let opening = Task.detached { () -> TimeInterval? in
            guard let asset = try? await factory() else { return nil }
            guard let duration = try? await asset.load(.duration), duration.isNumeric else { return nil }
            // What the decoder is handed, against what the source promised (Android's audition
            // verdict): a copy that promised lossless and decodes lossy buys a break in the
            // audio for nothing, under a "Lossless" badge. A codec nothing states is let through, as
            // on Android: only a stated one can contradict the promise.
            if promised.isLossless == true,
                let mime = try? await AudioFormatMeasurement.measure(asset: asset)?.mimeType,
                !NerdStats.isLosslessMime(mime)
            {
                TrackLog.w(
                    "PlaybackPolicy",
                    "upgrade refused: it promised \(promised.summary), the decoder was handed \(mime)", about: videoId)
                return nil
            }
            return duration.seconds
        }
        defer { opening.cancel() }
        let started = ContinuousClock.now
        var lastArrival = started
        while true {
            if let answer = await withDeadline(
                clock.check, { () async -> TimeInterval?? in .some(await opening.value) })
            {
                return answer
            }
            guard !Task.isCancelled else { return nil }
            // A look that doesn't answer in time (the entry held by a fetch that never ends) is
            // nothing new arriving.
            if let now = await withDeadline(clock.check, look) {
                // The stall clock starts when the slot could first be read, not before it.
                if before == nil {
                    before = now.bytes
                    lastArrival = .now
                }
                if now.bytes > (arrived?.bytes ?? now.bytes) { lastArrival = .now }
                arrived = now
            }
            let elapsed = ContinuousClock.now - started
            guard elapsed >= clock.timeout else { continue }
            guard let progress = arrived, let baseline = before, progress.length > 0, let reference else { return nil }
            let arrivedSeconds = Double(progress.bytes - baseline) / Double(progress.length) * reference
            let summary =
                "\(String(format: "%.1f", arrivedSeconds)) s of audio arrived in \(TrackLog.ms(since: started))ms"
            // A copy already whole on disk (a shelved one proved again) has nothing left to arrive:
            // only the decoder's report is outstanding, and only the ceiling bounds that.
            let complete = progress.bytes >= progress.length
            if elapsed >= clock.ceiling {
                TrackLog.w(
                    "PlaybackPolicy", "upgrade proof given up at its \(clock.ceiling) ceiling: \(summary)",
                    about: song.videoId)
                return nil
            }
            if !complete, ContinuousClock.now - lastArrival >= clock.stall {
                TrackLog.w(
                    "PlaybackPolicy",
                    "upgrade proof given up: nothing arrived for \(TrackLog.ms(since: lastArrival))ms, "
                        + "\(progress.bytes) of \(progress.length) bytes in (\(summary))", about: song.videoId)
                return nil
            }
            guard complete || arrivedSeconds > elapsed / .seconds(1) else {
                TrackLog.w(
                    "PlaybackPolicy", "upgrade proof given up: the copy arrives slower than it plays (\(summary))",
                    about: song.videoId)
                return nil
            }
        }
    }

    /// How much of an upgrade slot's copy is on disk, against its whole length.
    private struct Arrival: Sendable {
        var length: Int64
        var bytes: Int64
    }

    nonisolated private static func arrival(of key: AudioCacheKey, in cache: AudioStreamCache?) async -> Arrival? {
        guard let cache else { return nil }
        let length = await cache.contentLength(of: key)
        let bytes = await cache.cachedRanges(of: key).reduce(Int64(0)) { $0 + ($1.upperBound - $1.lowerBound) }
        return Arrival(length: length, bytes: bytes)
    }
}

extension QualityUpgradeController {

    /// After the swap: true once the new copy reports a length within the slack; false if it
    /// disagrees, fails, or never says (Android `watchUpgrade`).
    func watch(_ song: Song, itemID: String, previousSeconds: TimeInterval?) async -> Bool {
        // The copy becomes current when the engine's crossover lands, seconds after the request
        // (``AudioPlayerEngine/replaceCurrent(with:)``): its ``watchTimeout`` starts then.
        var deadline = ContinuousClock.now + Self.swapTimeout + Self.watchTimeout
        var landed = false
        while ContinuousClock.now < deadline {
            guard let player, isStillPlaying(song) else { return true }
            if player.engine.lastError?.itemID == player.engine.currentItem?.id,
                player.engine.lastError?.isPermanent == true
            {
                return false
            }
            let current = player.engine.currentItem?.id == itemID
            if !current, !player.engine.isSwappingRendition { return false }
            if current, !landed {
                landed = true
                deadline = ContinuousClock.now + Self.watchTimeout
            }
            if current, !player.engine.isBuffering, player.engine.duration > 0 {
                return lengthsAgree(player.engine.duration, previousSeconds)
            }
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return true }
        }
        return false
    }
}
