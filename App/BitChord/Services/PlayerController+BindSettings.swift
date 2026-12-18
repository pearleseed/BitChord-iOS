import AudioCache
import AudioDSP
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue

extension PlayerController {

    // MARK: - Settings → engine

    func bindSettings() {
        let settings = self.settings
        trackers.append(
            ChangeTracker.track(
                { settings.sleepTimerFadeOut },
                apply: { [weak self] enabled in
                    self?.engine.setTimedFadeEnabled(enabled)
                }))
        trackers.append(
            ChangeTracker.track(
                { settings.crossfadeSeconds },
                apply: { [weak self] seconds in
                    self?.engine.crossfadeDuration = TimeInterval(seconds)
                }))
        trackers.append(
            ChangeTracker.track(
                { settings.skipSilence },
                apply: { [weak self] enabled in
                    self?.engine.skipSilence = enabled
                }))
        trackers.append(
            ChangeTracker.track(
                { settings.playbackSpeed },
                apply: { [weak self] speed in
                    self?.engine.rate = speed
                }))
        trackers.append(
            ChangeTracker.track(
                { settings.smartFadeEnabled },
                apply: { [weak self] enabled in
                    self?.engine.automixEnabled = enabled
                }))
        trackers.append(
            ChangeTracker.track(
                { AudioDSPSettings.from(settings) },
                apply: { [weak self] dsp in
                    guard let self else { return }
                    for processor in self.processors { processor.apply(dsp, automix: settings.smartFadeEnabled) }
                    self.engine.audioProcessingDidChange()
                }))
    }

    // MARK: - Notices

    func announce(_ result: QueueEditResult, next: Bool? = nil) {
        switch result {
        case .added(let count):
            guard let next else { return }
            if next {
                notice = QueueNotice(
                    message: count == 1 ? tr(.songWillPlayNext) : tr(.songsWillPlayNext(count)),
                    symbol: AppSymbol.playNext)
            } else {
                notice = QueueNotice(
                    message: count == 1 ? tr(.songAddedToQueue) : tr(.songsAddedToQueue(count)),
                    symbol: AppSymbol.addToQueue)
            }
        case .refusedByHost:
            notice = QueueNotice(message: tr(.listenTogetherHostOnlyNotice), symbol: nil)
        case .partyQueueFull(let limit):
            notice = QueueNotice(message: tr(.partyQueueFull(limit)), symbol: nil)
        case .done, .ignored:
            break
        }
    }

    @discardableResult
    func refusalNotice(_ result: QueueEditResult) -> QueueEditResult {
        announce(result)
        return result
    }

    // MARK: - Engine → observers

    func trackStarted(_ song: Song, reason: ItemChangeReason) {
        let previous = lastStartedSong
        // The live position is exact when the engine advanced by itself with the next item preloaded,
        // but 0 once it had to open the item (a skip, or nothing preloaded): then the last checkpoint,
        // at most one sampler interval old, is the best there is. A track that ended played from the
        // start, so the larger of the two is never wrong.
        let live = Int64(engine.position * 1_000)
        let checkpointed = previous.flatMap { lastCheckpointMs[Self.itemID(for: $0)] } ?? 0
        let previousPosition = reason.previousEnded ? max(live, checkpointed) : (checkpointed > 0 ? checkpointed : live)
        lastStartedSong = song
        // Only the new track's entry (just checkpointed, or about to be) is worth keeping.
        // A repeat starts the row over: the last lap's end is not where this lap stands.
        lastCheckpointMs = reason == .repeated ? [:] : lastCheckpointMs.filter { $0.key == Self.itemID(for: song) }
        awaitingFirstCheckpoint = Self.itemID(for: song)
        // Before the renditions are dropped: an upgraded copy the queue moves off is shelved from them.
        qualityUpgrades?.trackStarted(song, previous: previous)
        // Another row's reopened copy (an upgrade, a revert) is forgotten once it stops playing:
        // a forced stream's URL doesn't outlive it, and a fresh play resolves afresh.
        sources.retainRenditions(for: [Self.itemID(for: song)])
        // After the upgrade controller's reset, or the fresh start it just denied would be wiped:
        // a stream the engine resolved while this row was only preloaded starts the second look now.
        applyHeldStream(for: song)
        engine.setFeedback(likeStatus(of: song))
        convertUpcomingToMusicOnly()
        let durationMs = Int64(song.durationMillis)
        let playing = engine.playWhenReady
        lastReportedPlaying = playing
        for observer in observers.values {
            observer.playback(
                didStart: song, durationMs: durationMs, isPlaying: playing, previous: previous,
                previousListened: reason.previousEnded, previousPositionMs: previousPosition)
        }
        // After the controller's reset and the held stream's application, so a row served from disk
        // (which never went through the resolver) is offered its second look from the moment it
        // starts — Android called this from `onTrackBecameCurrent`.
        qualityUpgrades?.lookForBetterCopy()
        scheduleAddonCachePurge()
    }

    /// Android's `scheduleForeignCachePurge`: once the queue has settled on this track, the partial
    /// add-on and upgrade copies of tracks it has moved past are dropped (see
    /// ``AudioStreamCache/dropPartialAddonEntries(keepingTracks:)``). Kept: the track before (a
    /// crossfade may still read it), this one, the ones read-ahead looks ahead for, and whatever the
    /// engine has preloaded.
    private func scheduleAddonCachePurge() {
        guard let cache = sources.cache else { return }
        addonCachePurge?.cancel()
        let delay = addonCachePurgeDelay
        addonCachePurge = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil, let self else { return }
            let state = queue.state
            let window = (state.currentIndex - 1)...(state.currentIndex + AudioStreamCache.queueDepth)
            var keep = Set(window.filter { state.songs.indices.contains($0) }.map { state.songs[$0].videoId })
            if let current = currentSong { keep.insert(current.videoId) }
            if let preloaded = engine.upcomingItem?.song { keep.insert(preloaded.videoId) }
            await cache.dropPartialAddonEntries(keepingTracks: keep)
        }
    }

    private func reportPlayingIfChanged() {
        guard let song = currentSong else { return }
        let playing = engine.isPlaying
        guard playing != lastReportedPlaying else { return }
        lastReportedPlaying = playing
        let positionMs = Int64(engine.position * 1_000)
        let durationMs = Int64(duration * 1_000)
        for observer in observers.values {
            observer.playback(didChangePlaying: playing, song: song, positionMs: positionMs, durationMs: durationMs)
        }
        // Sound is out of the speaker (Android called `lookForBetterCopy` from
        // `onIsPlayingChanged` when it turned true), so a cached row that was not eligible when it
        // became current gets its look now.
        if playing { qualityUpgrades?.lookForBetterCopy() }
    }
}

// MARK: - AudioPlayerEngineDelegate

extension PlayerController: AudioPlayerEngineDelegate {
    func audioPlayerEngine(_ engine: AudioPlayerEngine, itemAfter item: PlayableItem) -> PlayableItem? {
        let state = queue.state
        guard let index = queueIndex(ofItem: item) else { return nil }
        let target: Int?
        if index == state.currentIndex {
            target = state.finishTargetIndex
        } else if state.repeatMode == .one {
            target = index
        } else if index + 1 < state.songs.count {
            target = index + 1
        } else {
            target = state.repeatMode == .all ? 0 : nil
        }
        guard let target, state.songs.indices.contains(target) else { return nil }
        return sources.item(for: state.songs[target])
    }

    func audioPlayerEngine(_ engine: AudioPlayerEngine, didChangeItemTo item: PlayableItem, reason: ItemChangeReason) {
        switch reason {
        case .requested:
            break
        case .ended, .crossfade, .repeated:
            // The engine moved on by itself: the queue follows (transition bookkeeping, AutoPlay
            // top-up, the restart snapshot) and reports a change the handler recognises.
            followingEngine = true
            queue.trackDidFinish()
            followingEngine = false
            if let current = currentSong, Self.itemID(for: current) != PlaybackSourceFactory.baseItemID(item.id) {
                // The queue changed under the preload; what the queue says wins. The load reports
                // the queue's row as started on its own, so the stale item is never reported.
                engine.load(sources.item(for: current), startingAt: 0, playWhenReady: nil)
                return
            }
        case .skippedUnplayable(let why):
            if let index = queueIndex(ofItem: item) {
                followingEngine = true
                queue.seek(toItem: index)
                followingEngine = false
            }
            DebugLog.w("Player", "skipped an unplayable track: \(why)")
        }
        // Before the start is reported: a row played again from the audio the engine still holds
        // opens nothing, and the upgrade's slot choice and fallback read the key it plays from.
        if let videoId = item.song?.videoId { sources.playingKeys.becameCurrent(item.id, videoId: videoId) }
        // Every new track, and every repeat of one, is a start for scrobbling and history; a
        // reopen of the same recording in the same slot (a revert, a retry) is not.
        if let song = item.song ?? currentSong,
            reason == .repeated || lastStartedSong?.id != song.id || lastStartedSong?.videoId != song.videoId
        {
            trackStarted(song, reason: reason)
        }
        sources.facts.retain(only: Set([item.id] + (engine.upcomingItem.map { [$0.id] } ?? [])))
        if let stream = sources.facts.stream(for: item.id) { currentStream = stream }
    }

    func audioPlayerEngine(_ engine: AudioPlayerEngine, didFinishQueueAfter item: PlayableItem) {
        followingEngine = true
        let outcome = queue.trackDidFinish()
        followingEngine = false
        if case .ended = outcome, let song = item.song ?? currentSong {
            let position = max(Int64(engine.position * 1_000), lastCheckpointMs[Self.itemID(for: song)] ?? 0)
            for observer in observers.values { observer.playbackQueueEnded(song, positionMs: position) }
        }
        reportPlayingIfChanged()
    }

    func audioPlayerEngine(_ engine: AudioPlayerEngine, didFail error: PlaybackError, willRetry: Bool) {
        // Filed under the track, so its pasted log says why it stopped.
        TrackLog.w(
            "Player", "playback failed (\(willRetry ? "retrying" : "giving up")): \(error.message)",
            about: song(forEngineItemID: error.itemID)?.videoId ?? TrackLog.currentTrack)
        // Read now: the engine's own retry captured the same playhead a moment ago.
        failedAt = (error.itemID, engine.position)
    }

    func audioPlayerEngine(_ engine: AudioPlayerEngine, handle command: RemoteCommand) -> RemoteCommandResult {
        handleRemoteCommand(command)
    }

    func audioPlayerEngine(_ engine: AudioPlayerEngine, checkpoint: PlaybackCheckpoint) {
        let positionMs = Int64(checkpoint.position * 1_000)
        let checkpointed = PlaybackSourceFactory.baseItemID(checkpoint.itemID)
        if awaitingFirstCheckpoint == checkpointed {
            awaitingFirstCheckpoint = nil
        } else if positionMs > 0 {
            // A zero is only ever a reopen's transition checkpoint; it must not wipe a real position.
            lastCheckpointMs[checkpointed] = positionMs
        }
        queue.recordPlayhead(positionMs: positionMs, isPlaying: checkpoint.isPlaying)
        reportPlayingIfChanged()
        // The progress sample's backstop (Android's five-second `reportProgress`): a track skipped
        // to directly may not be resolved yet when its transition comes and goes, and this is what
        // picks it up once the decoder has reported it.
        if checkpoint.isPlaying { qualityUpgrades?.lookForBetterCopy() }
        guard let song = currentSong, Self.itemID(for: song) == PlaybackSourceFactory.baseItemID(checkpoint.itemID)
        else { return }
        let durationMs = Int64(duration * 1_000)
        for observer in observers.values {
            observer.playback(
                progress: song, positionMs: positionMs, durationMs: durationMs, isPlaying: checkpoint.isPlaying)
        }
    }

    /// Lock screen, Control Center, AirPods, CarPlay. Next/previous go through the queue; the heart
    /// rates the track; transport is held while a Listen Together host has control.
    func handleRemoteCommand(_ command: RemoteCommand) -> RemoteCommandResult {
        guard currentSong != nil else { return .noActionableNowPlayingItem }
        switch command {
        case .nextTrack:
            return next() ? .success : (controlsLocked ? .commandFailed : .noSuchContent)
        case .previousTrack:
            return previous() ? .success : (controlsLocked ? .commandFailed : .noSuchContent)
        case .like:
            toggleLike()
            return .success
        case .dislike:
            toggleDislike()
            return .success
        case .play:
            play()
            return .success
        case .pause:
            pause()
            return .success
        case .togglePlayPause:
            togglePlayPause()
            return .success
        case .changePlaybackPosition(let seconds):
            guard !controlsLocked else { return .commandFailed }
            seek(to: seconds)
            return .success
        case .skipForward(let seconds):
            guard !controlsLocked else { return .commandFailed }
            seek(to: engine.position + seconds)
            return .success
        case .skipBackward(let seconds):
            guard !controlsLocked else { return .commandFailed }
            seek(to: max(engine.position - seconds, 0))
            return .success
        case .changePlaybackRate(let rate):
            setSpeed(rate)
            return .success
        case .stop:
            pause()
            return .success
        }
    }
}
