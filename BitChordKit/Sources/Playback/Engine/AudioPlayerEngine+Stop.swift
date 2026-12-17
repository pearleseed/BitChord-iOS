import AVFoundation
import BitChordCore
import Observation

extension AudioPlayerEngine {

    /// Stops and forgets the current item, and the sleep timer with it.
    public func stop() {
        cancelSwap()
        crossfade.onSkipRequested()
        crossfade.release()
        loadGeneration += 1
        for task in [loadTask, preloadTask, armTask, statsTask] { task?.cancel() }
        active.pause()
        active.clear()
        standby.retire(rate: rate)
        resumeAfterInterruption = false
        setPlayWhenReady(false)
        currentItem = nil
        upcomingItem = nil
        isPlaying = false
        isBuffering = false
        isLoadingItem = false
        position = 0
        duration = 0
        stats = nil
        signalPath = nil
        lastError = nil
        transitionHandoff = nil
        if sleepTimer != nil { cancelSleepTimer() }
        publishNowPlaying()
    }

    /// Ask the delegate again what follows the current item — call after any queue edit (reorder,
    /// play next, shuffle, repeat mode, AutoPlay appending).
    public func upcomingItemDidChange() {
        refreshUpcoming()
    }

    /// Call when a DSP setting changes (EQ, widening, normalization, Automix): each loaded item is
    /// asked again whether it needs its tap, so a lossless track gains one the moment the EQ goes
    /// on and loses it again when the EQ goes off.
    public func audioProcessingDidChange() {
        for (entry, deck) in [(active.current, active), (active.queued, active), (standby.current, standby)] {
            guard let entry else { continue }
            applySignalPath(to: entry, on: deck)
        }
        if let entry = active.current, entry.item.id == currentItem?.id { signalPath = entry.signalPath }
    }

    /// Lights the lock screen's like/dislike for the current item.
    public func setFeedback(_ status: LikeStatus) {
        feedbackStatus = status
        remoteCommands?.updateFeedback(isLiked: status == .like, isDisliked: status == .dislike)
    }

    // MARK: - Sleep timer

    public func startSleepTimer(_ request: SleepTimerRequest, fadeOut: Bool = false) {
        sleepTask?.cancel()
        sleepTask = nil
        switch request {
        case .minutes(let minutes):
            sleepTimer = SleepTimerState(presetMinutes: minutes, deadline: clock.now + TimeInterval(minutes) * 60)
        case .duration(let seconds):
            sleepTimer = SleepTimerState(deadline: clock.now + max(seconds, 0))
        case .endOfTrack:
            sleepTimer = SleepTimerState(afterTrack: true)
        }
        setTimedFadeEnabled(fadeOut)
        updateAdvancePolicy()
    }

    public func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimer = nil
        applySleepGain(1)
        updateAdvancePolicy()
        crossfade.onSleepTimerCleared()
    }

    /// How long until the sleep timer pauses playback; nil when none is set or it waits for the
    /// end of the track. Read it on a timeline (it is not observable, it changes continuously).
    public var sleepTimerRemaining: TimeInterval? {
        sleepTimer?.remaining(at: clock.now)
    }

    private func applySleepGain(_ gain: Float) {
        active.sleepGain = gain
        standby.sleepGain = gain
    }

    /// Enabling or disabling the fade never moves the original deadline.
    public func setTimedFadeEnabled(_ enabled: Bool) {
        sleepTask?.cancel()
        guard let deadline = sleepTimer?.deadline else {
            applySleepGain(1)
            return
        }
        let remaining = deadline - clock.now
        applySleepGain(Float(TimedFade.gain(remainingMs: remaining * 1_000, enabled: enabled)))
        let clock = self.clock
        sleepTask = Task { [weak self] in
            while !Task.isCancelled {
                let left = deadline - clock.now
                guard left > 0 else { break }
                let wait = enabled ? (left > 30 ? left - 30 : min(0.05, left)) : left
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                guard !Task.isCancelled, self?.sleepTimer?.deadline == deadline else { return }
                if enabled {
                    let gain = TimedFade.gain(remainingMs: (deadline - clock.now) * 1_000, enabled: true)
                    self?.applySleepGain(Float(gain))
                }
            }
            guard !Task.isCancelled, let self, self.sleepTimer?.deadline == deadline else { return }
            PlaybackLog.info("sleep timer ran out; pausing", about: self.currentItem?.trackID)
            self.pause()
            self.cancelSleepTimer()
        }
    }

    // MARK: - Settings application

    func applyRate(_ value: Float) {
        let clamped = min(max(value, Self.speedRange.lowerBound), Self.speedRange.upperBound)
        endLiveSkip()
        storedRate = clamped
        if !crossfade.isTransitioning {
            active.rate = clamped
            standby.rate = clamped
        }
        publishNowPlaying()
    }

    /// "Sleep after this track" must stop the queue player moving on by itself, so the next track
    /// is never heard.
    func updateAdvancePolicy() {
        let advances = sleepTimer?.afterTrack != true
        active.advancesAutomatically = advances
        standby.advancesAutomatically = advances
    }

    func setPlayWhenReady(_ value: Bool) {
        playWhenReady = value
        #if os(iOS)
            if value { audioSession?.activate() }
        #endif
    }

    func pausePlayback() {
        endLiveSkip()
        setPlayWhenReady(false)
        active.pause()
        crossfade.syncTransport()
        updatePlayingState()
        publishNowPlaying()
        checkpoint()
    }

    func updatePlayingState() {
        let playing = active.isPlaying && active.current?.item.id == currentItem?.id
        // Not only on a change: a skip onto a preloaded item can go from playing to playing. And
        // only on a ready item: just after the skip the player still says it is playing, about an
        // item with nothing to play yet.
        if playing, let item = currentItem, let opened = awaitingFirstAudio, opened.itemID == item.id,
            active.current?.playerItem.status == .readyToPlay
        {
            PlaybackLog.info(
                "first audio for \(item.id) \(TrackLog.ms(since: opened.since))ms after it was asked for",
                about: item.trackID)
            awaitingFirstAudio = nil
            logClock("first audio", on: active)
        }
        if playing != isPlaying {
            isPlaying = playing
            if playing, let item = currentItem {
                recovery.itemBecameAudible(item.id)
                // A retry that worked, or the track after one that was skipped, is playing: the
                // error has been dealt with and comes off the screen.
                lastError = nil
            }
            publishNowPlaying()
            checkpoint()
        }
        isBuffering = currentItem != nil && (isLoadingItem || (playWhenReady && !hasEnded && active.isWaiting))
    }

    func checkpoint() {
        guard let item = currentItem else { return }
        delegate?.audioPlayerEngine(
            self, checkpoint: PlaybackCheckpoint(itemID: item.id, position: position, isPlaying: isPlaying))
    }

    func sampleStats() {
        guard let entry = active.current, entry.item.id == currentItem?.id else { return }
        publishPipelineFacts(for: entry)
        statsTask?.cancel()
        statsTask = Task { [weak self] in
            let sampled = await PlaybackStatsSampler.sample(
                itemID: entry.item.id,
                playerItem: entry.playerItem,
                declared: entry.declaredFormat
            )
            guard !Task.isCancelled, let self, self.active.current === entry else { return }
            self.stats = sampled
        }
    }

    // MARK: - Test and diagnostics access

    func deck(_ id: PlaybackDeckID) -> PlaybackDeck { id == .deckA ? deckA : deckB }
    var activeDeckID: PlaybackDeckID { active.id }
    /// How long since the last transition finished (for a caller about to cut into the session
    /// deck, such as a mid-track quality swap, which should wait a few seconds after a blend).
    public var timeSinceLastTransition: TimeInterval? { crossfade.timeSinceTransition() }
}
