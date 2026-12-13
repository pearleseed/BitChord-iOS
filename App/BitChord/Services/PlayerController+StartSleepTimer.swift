import AudioCache
import AudioDSP
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue

extension PlayerController {

    // MARK: - Sleep timer

    func startSleepTimer(minutes: Int) {
        queue.sleepTimer?.cancel()
        engine.startSleepTimer(.minutes(minutes), fadeOut: settings.sleepTimerFadeOut)
    }

    /// "End of this track". The queue's timer is armed too, so a track that ends the queue isn't
    /// followed by an AutoPlay batch arriving late (PlaybackQueue's `trackDidFinish`).
    func startSleepTimerAfterTrack() {
        queue.sleepTimer?.startAfterTrack()
        engine.startSleepTimer(.endOfTrack)
    }

    func cancelSleepTimer() {
        queue.sleepTimer?.cancel()
        engine.cancelSleepTimer()
    }

    /// Seconds left on a minutes timer; nil for none or "end of this track". Read on a timeline.
    var sleepTimerRemaining: TimeInterval? { engine.sleepTimerRemaining }

    // MARK: - Likes

    /// The heart. Returns the new status.
    @discardableResult
    func toggleLike(_ song: Song? = nil) -> LikeStatus {
        guard let song = song ?? currentSong else { return .indifferent }
        let next: LikeStatus = likeStatus(of: song) == .like ? .indifferent : .like
        setLike(next, for: song)
        return next
    }

    /// Thumbs down. Disliking the song that is playing skips it (DislikeSkipPolicy).
    @discardableResult
    func toggleDislike(_ song: Song? = nil) -> LikeStatus {
        guard let song = song ?? currentSong else { return .indifferent }
        let previous = likeStatus(of: song)
        let next: LikeStatus = previous == .dislike ? .indifferent : .dislike
        setLike(next, for: song)
        queue.dislikeToggled(previousStatus: previous, videoId: song.videoId)
        return next
    }

    private func setLike(_ status: LikeStatus, for song: Song) {
        likeState.set(status, for: song.videoId)
        if song.videoId == currentSong?.videoId {
            engine.setFeedback(status)
            for observer in observers.values { observer.playback(didChangeLike: status, song: song) }
        }
        guard let rate else { return }
        let videoId = song.videoId
        Task {
            do {
                try await rate(videoId, status)
            } catch {
                DebugLog.w("Player", "rating \(videoId) failed", error: error)
            }
        }
    }

    // MARK: - Versions

    /// Reverts the playing track to YouTube's own upload (pinned until "Upgrade quality").
    func revertToOriginal() {
        guard let song = currentSong, OriginalVersion.shared.revert(song) != nil else { return }
        qualityUpgrades?.forget(song)
        // A new identity, so the engine opens YouTube's copy rather than reusing the asset it has.
        sources.setRendition("original", stream: nil, for: song)
        reopenCurrent()
    }

    /// "Upgrade quality": lifts a revert pin and looks again for a better copy while the track
    /// plays on (Android's `upgradeQualityNow`), throttled to one request per 30 s. Without the
    /// upgrade controller, or when nothing outranks YouTube, the track is reopened instead.
    func upgradeQuality() {
        guard let song = currentSong else { return }
        if let qualityUpgrades {
            switch qualityUpgrades.requestByHand(for: song, playing: currentStream) {
            case .searching, .alreadyRunning, .coolingDown:
                // Android ignores a press inside the cooldown silently (the log says why).
                return
            case .nothingToSearch:
                break
            }
        }
        OriginalVersion.shared.unpin(song.videoId)
        reopenCount += 1
        sources.setRendition("reopen-\(reopenCount)", stream: nil, for: song)
        reopenCurrent()
    }

    /// The music-only preference's automatic conversion (MainActivity's
    /// `LaunchedEffect(player.song?.videoId, preferMusicOnly)` → `switchToMusicOnly`): the video
    /// starts so the player fills at once, and its catalogue audio version is resolved behind the
    /// loading indicators as soon as the playing song or the preference changes.
    func bindMusicOnlyConversion() {
        trackers.append(
            ChangeTracker.track(
                { [weak self] in self?.musicOnlyKey ?? "" }, initial: false,
                apply: { [weak self] _ in
                    self?.maybeConvertToMusicOnly()
                }))
        // A video that arrives by crossfade or Automix becomes the playing song at the hand-over,
        // with the mix still running, and the swap is refused until it ends: nothing else would ask
        // again, so the mix ending does.
        trackers.append(
            ChangeTracker.track(
                { [weak self] in self?.engine.isTransitioning ?? false }, initial: false,
                apply: { [weak self] transitioning in
                    guard !transitioning, let self, self.musicOnlyWaitingForMix else { return }
                    self.musicOnlyWaitingForMix = false
                    self.maybeConvertToMusicOnly()
                }))
    }

    /// What Android's LaunchedEffect is keyed on: the playing song's videoId and the setting.
    private var musicOnlyKey: String { "\(currentSong?.videoId ?? "")|\(settings.preferMusicOnly)" }

    private func otherVersion(of song: Song) async -> Song? {
        guard song.privateUploadOwner == nil, let versionFinder else { return nil }
        if let running = versionLookups[song.videoId] { return await running.value }
        let task = Task { await versionFinder(song) }
        versionLookups[song.videoId] = task
        versionLookupOrder.append(song.videoId)
        if versionLookupOrder.count > 32 { versionLookups[versionLookupOrder.removeFirst()] = nil }
        let found = await task.value
        // A miss may be a network blip: asked again next time, not remembered.
        if found == nil { versionLookups[song.videoId] = nil }
        return found
    }

    /// Music-only, ahead of time: the next queued videos are swapped for their audio versions while
    /// this track plays, so the engine preloads the songs themselves and an advance (or a quick
    /// skip) starts as fast as any other track — not the video, a pause, a search and a switch.
    func convertUpcomingToMusicOnly() {
        guard settings.preferMusicOnly, !isInParty else { return }
        let state = queue.state
        guard state.currentIndex + 1 < state.songs.count else { return }
        let ahead = (state.currentIndex + 1)..<min(state.currentIndex + 1 + Self.musicOnlyLookahead, state.songs.count)
        for index in ahead {
            let video = state.songs[index]
            guard video.isVideo else { continue }
            Task { [weak self] in
                guard let self, let audio = await self.otherVersion(of: video), audio.videoId != video.videoId,
                    !audio.isVideo
                else { return }
                let now = self.queue.state
                guard self.settings.preferMusicOnly, !self.isInParty, now.songs.indices.contains(index),
                    index != now.currentIndex,
                    now.songs[index].queueEntryId == video.queueEntryId, now.songs[index].videoId == video.videoId
                else { return }
                self.queue.replaceItems(in: index..<(index + 1), with: [Self.inQueueSlot(of: video, audio)])
            }
        }
    }

    /// `replacement` dressed in `row`'s queue identity: same entry, tier and play source.
    private static func inQueueSlot(of row: Song, _ replacement: Song) -> Song {
        var swapped = replacement
        swapped.queueEntryId = row.queueEntryId
        swapped.queueTier = row.queueTier
        swapped.playbackSource = row.playbackSource
        swapped.playbackSourceType = row.playbackSourceType
        swapped.playbackSourceId = row.playbackSourceId
        swapped.radioName = row.radioName
        return swapped
    }

    private func maybeConvertToMusicOnly() {
        convertUpcomingToMusicOnly()
        // A video the listener switched back to stays theirs until the song changes
        // (MainActivity's `if (keepVideoId != player.song?.videoId) keepVideoId = null`).
        if let kept = keepVideoId, kept != currentSong?.videoId { keepVideoId = nil }
        guard settings.preferMusicOnly, let song = currentSong, song.isVideo, song.videoId != keepVideoId else {
            return
        }
        Task { await switchVersion(automatic: true) }
    }

    /// Switches the playing track between its song and its music video, keeping the listener's
    /// place (the aligner's offset between the two when smart alignment is on).
    ///
    /// Ignored in a Listen Together party (every member plays the same cut; Android hides the
    /// toggle there and refuses the command from anything that still sends it) and while a
    /// transition is under way (the swap would tear the standby deck away from the mix).
    ///
    /// `automatic` is the music-only preference's own conversion (Android's
    /// `switchToMusicOnly(song, pauseWhileResolving = true)`): playback is held while the other
    /// cut is resolved and lined up and resumed for whatever the lookup leaves playing, and a
    /// failed or identical match keeps this cut silently — on Android a miss just leaves the
    /// video playing rather than reporting it.
    func switchVersion(automatic: Bool = false) async {
        guard let song = currentSong, versionFinder != nil else { return }
        guard !isSwappingVersion else {
            // A skip onto a second video while the first one's lookup runs: converted once that
            // lookup ends, or nothing would ever ask again.
            if automatic { musicOnlyWaitingForSwap = true }
            return
        }
        guard !isInParty else {
            DebugLog.d("Player", "version swap ignored: in a Listen Together party")
            return
        }
        guard !engine.isTransitioning else {
            DebugLog.d("Player", "version swap deferred: a transition is under way")
            if automatic { musicOnlyWaitingForMix = true }
            return
        }
        // Android's pauseWhileResolving: the automatic preference holds playback through the
        // lookup; a manual switch lets the current cut keep playing meanwhile.
        if automatic {
            if engine.playWhenReady { musicOnlyHold = song }
            engine.pause()
        }
        let fromTheTop = automatic && engine.position < Self.musicOnlyFromTheTopSeconds
        isSwappingVersion = true
        defer {
            isSwappingVersion = false
            musicOnlyHold = nil
            if musicOnlyWaitingForSwap {
                musicOnlyWaitingForSwap = false
                // Whatever is playing now, if it is still a video the preference converts.
                maybeConvertToMusicOnly()
            }
        }
        let found = await otherVersion(of: song)
        // The queue moved on while the other cut was looked up: nothing to switch, and nothing
        // failed either, so no "Couldn't find" for a track that is no longer playing.
        guard currentSong?.queueEntryId == song.queueEntryId, currentSong?.videoId == song.videoId else { return }
        guard let other = found, other.videoId != song.videoId else {
            if automatic {
                DebugLog.w("Player", "music-only switch found no distinct song")
                if musicOnlyHold != nil { play() }
            } else {
                notice = QueueNotice(message: L10n.couldntFind(song.title), symbol: AppSymbol.error)
            }
            return
        }
        var offsetMs: Int64 = 0
        if !fromTheTop, settings.smartVersionAlignment, let versionAligner {
            // No transition may start while the two cuts are being measured: the swap owns the
            // standby deck from here (Android's `versionSwapActive`).
            holdingTransitionsForSwap = true
            updateTransitionSuspension()
            // Nil is "could not be measured": the switch still happens, with no shift, rather
            // than refusing to move (Android's prepareVersionAlignment).
            offsetMs = await versionAligner(song, other) ?? 0
            holdingTransitionsForSwap = false
            updateTransitionSuspension()
        }
        let stillCurrent = currentSong?.queueEntryId == song.queueEntryId && currentSong?.videoId == song.videoId
        guard stillCurrent, !isInParty, !engine.isTransitioning else {
            if automatic, stillCurrent, engine.isTransitioning { musicOnlyWaitingForMix = true }
            // A listener who moved on took playback with them; the same track left held resumes.
            if stillCurrent, musicOnlyHold != nil { play() }
            return
        }
        // A manual switch back onto a video: the music-only preference leaves it alone until the
        // song changes (Android's `keepVideoId = original.videoId`).
        if !song.isVideo, other.isVideo { keepVideoId = other.videoId }
        // The playhead as it is now, not as it was before the measurement: the track played on.
        let positionMs =
            fromTheTop
            ? 0
            : Self.alignedPosition(
                sourceMs: Int64(engine.position * 1_000), offsetMs: offsetMs,
                targetDurationMs: Int64(other.durationMillis))
        swapCurrent(to: other, atMs: positionMs)
        if musicOnlyHold != nil { play() }
    }

    /// Where the other version picks up: the aligner's offset applied, never before the start
    /// and, when the other cut's length is known, not past its last second.
    nonisolated static func alignedPosition(sourceMs: Int64, offsetMs: Int64, targetDurationMs: Int64 = 0) -> Int64 {
        let aligned = VersionAlignmentStatus.targetPositionMs(sourcePositionMs: sourceMs, offsetMs: offsetMs)
        guard targetDurationMs > 1_000 else { return aligned }
        return min(aligned, targetDurationMs - 1_000)
    }

    /// Replaces the playing entry with `replacement` (same queue slot) and continues from `atMs`.
    func swapCurrent(to replacement: Song, atMs positionMs: Int64) {
        guard let current = currentSong else { return }
        let swapped = Self.inQueueSlot(of: current, replacement)
        let index = queue.state.currentIndex
        qualityUpgrades?.forget(current)
        sources.clearRendition(for: current)
        // Same entry id: the queue keeps it playing and reports no change, so the engine is loaded
        // here, at the aligned position.
        queue.replaceItems(in: index..<(index + 1), with: [swapped])
        currentStream = nil
        engine.load(sources.item(for: swapped), startingAt: TimeInterval(positionMs) / 1_000, playWhenReady: nil)
    }
}
