import BitChordCore
import Foundation
import Observation

extension PlaybackQueueController {

    // MARK: - Editing (user intents)

    /// A tap on queue row `index`. A later row plays now: rows it jumped over within the manual
    /// queue are consumed, a row from the album or AutoPlay starts from there (see
    /// ``QueueCoordinator/buildJumpQueue(currentTimeline:currentIndex:targetIndex:)``), and history
    /// is kept. An earlier row, or the playing one, is a seek within the queue as it stands.
    @discardableResult
    public func jump(to index: Int) -> QueueEditResult {
        guard !controlsLocked else { return .refusedByHost }
        guard
            let plan = QueueCoordinator.jumpPlan(
                timeline: state.songs, currentIndex: state.currentIndex, targetIndex: index)
        else {
            return .ignored
        }
        if index > state.currentIndex, state.songs.indices.contains(index),
            state.songs[index].queueTier == .autoplay
        {
            cancelContinuationLoad()
        }
        onLocalIntent?()
        commit(plan.timeline, currentIndex: plan.startIndex, change: .init(reason: .jump, playback: .play, force: true))
        return .done
    }

    /// A queue row chosen from a system surface (CarPlay's Up Next). See
    /// ``QueueCoordinator/systemSeekPlan(timeline:currentIndex:targetIndex:)``.
    @discardableResult
    public func seekToItemFromSystem(_ index: Int) -> QueueEditResult {
        guard !controlsLocked else { return .refusedByHost }
        guard
            let plan = QueueCoordinator.systemSeekPlan(
                timeline: state.songs, currentIndex: state.currentIndex, targetIndex: index)
        else {
            return .ignored
        }
        if index > state.currentIndex, state.songs.indices.contains(index),
            state.songs[index].queueTier == .autoplay
        {
            cancelContinuationLoad()
        }
        onLocalIntent?()
        commit(plan.timeline, currentIndex: plan.startIndex, change: .init(reason: .jump, playback: .keep, force: true))
        return .done
    }

    /// Removes queue row `index`. Removing the playing row moves on to the next one.
    @discardableResult
    public func removeFromQueue(at index: Int) -> QueueEditResult {
        removeFromQueue(at: IndexSet(integer: index))
    }

    /// Removes the queue rows at `indices` in one undoable edit. Removing the playing row moves on to
    /// the next surviving entry.
    @discardableResult
    public func removeFromQueue(at indices: IndexSet) -> QueueEditResult {
        removeEntries(at: Array(indices), action: .remove)
    }

    /// Drags queue row `from` to where row `to` is. Only within its own section: the user queue,
    /// the album or AutoPlay; the playing row doesn't move. Call once per neighbour crossed, as the
    /// row crosses it.
    @discardableResult
    public func moveInQueue(from: Int, to destination: Int) -> QueueEditResult {
        guard !controlsLocked else { return .refusedByHost }
        guard state.sections.canMove(from: from, to: destination) else { return .ignored }
        invalidateUndo(bumpRevision: true)
        onLocalIntent?()
        moveItem(from: from, to: destination)
        return .done
    }

    /// "Clear": drops the tracks the user queued by hand. What's playing, the album and AutoPlay stay.
    @discardableResult
    public func clearUserQueue() -> QueueEditResult {
        let indices = QueueCoordinator.userQueueIndicesToClear(timeline: state.songs, currentIndex: state.currentIndex)
        return removeEntries(at: indices, action: .clearUserQueue)
    }

    /// Drops played entries while preserving the current entry and its upcoming queue.
    @discardableResult
    public func clearPlayedHistory() -> QueueEditResult {
        guard !controlsLocked else { return .refusedByHost }
        guard state.currentIndex > 0, state.songs.indices.contains(state.currentIndex) else { return .ignored }
        return removeEntries(at: Array(0..<state.currentIndex), action: .clearHistory)
    }

    /// Restores the entries removed by the latest personal-queue remove or clear action without
    /// restarting the playing track when it is unchanged.
    @discardableResult
    public func undoQueueEdit() -> QueueEditResult {
        undoQueueEdit(using: undoToken)
    }

    /// Restores `token` when it matches the active latest-action token and current queue revision.
    @discardableResult
    public func undoQueueEdit(using token: QueueUndoToken?) -> QueueEditResult {
        guard !controlsLocked else { return .refusedByHost }
        guard !party.inParty else {
            invalidateUndo(bumpRevision: false)
            return .ignored
        }
        guard let token, let active = undoToken, active.id == token.id, token.revision == queueRevision else {
            return .ignored
        }
        undoToken = nil
        onLocalIntent?()
        let wasEmpty = state.isEmpty
        let restored = QueueUndo.restore(current: state.songs, currentIndex: state.currentIndex, token: token)
        if wasEmpty && !restored.songs.isEmpty {
            commit(
                restored.songs, currentIndex: restored.currentIndex,
                change: .init(reason: .queueEdit, playback: .keep, force: true))
        } else {
            commit(restored.songs, currentIndex: restored.currentIndex)
        }
        return .done
    }

    /// Dismisses the pending undo notice without restoring entries.
    public func dismissUndo() {
        undoToken = nil
    }

    func invalidateUndo(bumpRevision: Bool) {
        undoToken = nil
        if bumpRevision { queueRevision &+= 1 }
    }

    private func removeEntries(at sortedIndices: [Int], action: QueueUndo.Action) -> QueueEditResult {
        guard !controlsLocked else { return .refusedByHost }
        let valid = sortedIndices.filter { state.songs.indices.contains($0) }
        guard !valid.isEmpty else { return .ignored }

        let current = state.currentIndex
        if !party.inParty {
            let entries = valid.map { QueueUndo.Entry(index: $0, song: state.songs[$0].withEntryId) }
            undoToken = QueueUndoToken(
                action: action,
                entries: entries,
                previousCurrentIndex: current,
                previousCurrentEntryId: state.currentSong?.queueEntryId,
                revision: queueRevision
            )
        } else {
            undoToken = nil
        }

        onLocalIntent?()
        var timeline = state.songs
        var removedPlaying = false
        var removedBeforeCurrent = 0
        for index in valid.reversed() {
            if index == current {
                removedPlaying = true
            } else if index < current {
                removedBeforeCurrent += 1
            }
            timeline.remove(at: index)
        }
        if removedPlaying {
            replacePlayingEntry(timeline, from: current - removedBeforeCurrent)
        } else {
            commit(timeline, currentIndex: current - removedBeforeCurrent)
        }
        return .done
    }

    /// "Next" (the button, the lock screen, a headset, CarPlay). Repeat-all wraps to the top.
    @discardableResult
    public func skipToNext() -> QueueEditResult {
        guard !controlsLocked else { return .refusedByHost }
        guard let next = state.nextIndex else { return .ignored }
        onLocalIntent?()
        commit(state.songs, currentIndex: next, change: .init(reason: .skipNext, playback: .keep, force: true))
        return .done
    }

    /// "Previous": back to the previous track within the first ``restartThresholdMs`` of a track,
    /// otherwise back to the start of this one.
    ///
    /// - Parameter positionMs: the engine's playhead right now. Pass it: the decision is only as
    ///   good as the playhead it is made on, and without it the controller falls back to the last
    ///   ``recordPlayhead(positionMs:isPlaying:)``, which a 5 s progress loop can leave seconds
    ///   behind (Android's `seekToPrevious` reads the player's own position).
    @discardableResult
    public func skipToPrevious(positionMs: Int64? = nil) -> QueueEditResult {
        guard !controlsLocked else { return .refusedByHost }
        guard let current = state.currentSong else { return .ignored }
        onLocalIntent?()
        if let positionMs { playheadMs = max(positionMs, 0) }
        if let previous = state.previousIndex, playheadMs <= Self.restartThresholdMs {
            commit(
                state.songs, currentIndex: previous, change: .init(reason: .skipPrevious, playback: .keep, force: true))
        } else {
            playheadMs = 0
            // Playing again, so no longer a queue that ran out: AutoPlay tracks arriving now queue up
            // behind this track instead of cutting it off (a player that restarts its last track
            // leaves the ended state the same way).
            queueEnded = false
            onCurrentItemChange?(
                QueueItemChange(
                    song: current, index: state.currentIndex, startPositionMs: 0, reason: .restartCurrent,
                    playback: .keep))
            savePlaybackState()
        }
        return .done
    }

    /// Call after toggling dislike on `videoId` (with the status before the toggle): disliking the
    /// song that's playing skips it. See ``DislikeSkipPolicy``.
    @discardableResult
    public func dislikeToggled(previousStatus: LikeStatus, videoId: String) -> Bool {
        guard
            DislikeSkipPolicy.shouldSkip(
                previousStatus: previousStatus, targetVideoId: videoId, currentVideoId: state.currentSong?.videoId)
        else {
            return false
        }
        return skipToNext() == .done
    }

    // MARK: - Modes

    /// The shuffle button. On: everything after the playing track is rearranged (the user queue
    /// stays put at the front; the album and AutoPlay shuffle within themselves). Off: the tracks
    /// still to come go back to the order they were queued in, and tracks queued since trail
    /// behind. The state persists in settings.
    public func toggleShuffle() {
        invalidateUndo(bumpRevision: true)
        if state.shuffleEnabled { restoreUnshuffledOrder() } else { shuffleUpcoming() }
        settings.shuffleEnabled = state.shuffleEnabled
    }

    /// Off → all → one → off, persisted.
    public func cycleRepeatMode() {
        switch state.repeatMode {
        case .off: setRepeatMode(.all)
        case .all: setRepeatMode(.one)
        case .one: setRepeatMode(.off)
        }
    }

    /// Sets the repeat mode and persists it.
    ///
    /// Repeat-all loops the queue as it stands; AutoPlay's tracks are the opposite of that — an
    /// endless supply of new ones — so they come out while it is on, and go back in when it ends,
    /// or a listener who cycles repeat on and straight back off would be left with a queue that
    /// simply stops after the playing track.
    public func setRepeatMode(_ mode: RepeatMode) {
        let previous = state.repeatMode
        settings.repeatMode = mode
        guard mode != previous else { return }
        state.repeatMode = mode
        if mode == .all {
            stashAutoplayTracks()
        } else if previous == .all {
            repeatCycleTailIds.removeAll()
            restoreAutoplayTracks()
        }
        loadContinuationIfNeeded(allowRetry: false)
        // Leaving repeat-all can leave the playing track at the end of the queue.
        loadAutoplayForCurrentTrack()
    }

    /// The AutoPlay button. In a party it flips the party's switch; otherwise the user's own, and
    /// switching it off takes back what AutoPlay queued and hasn't played yet.
    public func toggleAutoplay() {
        let enabled = party.inParty ? !party.partyAutoplayEnabled : !settings.autoplay
        settings.autoplay = enabled
        if party.inParty {
            // The party owns the setting while connected; its state frame wakes whichever member
            // won the supplier election.
            partyAutoplayToggle?(enabled)
            return
        }
        cancelAutoplayLoad()
        if enabled {
            loadAutoplayForCurrentTrack()
        } else {
            _ = dropAutoplayTracks()
            // Switching AutoPlay off is the listener saying they don't want those tracks; a stash
            // left behind would put them back the next time repeat-all ended.
            repeatAllStash = []
            repeatAllStashSeed = nil
        }
    }

    // MARK: - Engine hooks

    /// The playing track finished by itself. Moves the queue on per the repeat mode and reports the
    /// new entry through ``onCurrentItemChange``. If the sleep timer was set to "end of this track",
    /// the next entry is loaded paused and the timer is spent.
    @discardableResult
    public func trackDidFinish() -> TrackFinishOutcome {
        guard let current = state.currentSong else { return .ended }
        guard let target = state.finishTargetIndex else {
            // Nothing follows, so there is no transition to pause on: the queue simply runs out and
            // the timer is spent. A missed AutoPlay response can let the last track finish before
            // anything was appended; with no transition to run the ordinary refill, try again here.
            //
            // Tracks that arrive now play on by themselves — unless the listener asked to stop after
            // this very track. Android spends the timer here and then plays on regardless when
            // AutoPlay's late batch lands; the batch still queues, it just waits for them.
            let sleepAfterThisTrack = sleepTimer?.consumeAfterTrack() ?? false
            queueEnded = !sleepAfterThisTrack
            sleepTimer?.cancel()
            loadContinuationIfNeeded(allowRetry: true)
            refreshAutoplayIfQueueEmpty()
            return .ended
        }
        // REPEAT counts too, or "end of this track" would never fire with repeat-one on.
        let pause = sleepTimer?.consumeAfterTrack() ?? false
        let repeats = state.songs[target].queueEntryId == current.queueEntryId
        commit(
            state.songs, currentIndex: target,
            change: .init(
                reason: repeats ? .repeatCurrent : .autoAdvance,
                playback: pause ? .pause : .keep,
                force: true
            ))
        return repeats ? .repeated : .advanced(index: state.currentIndex)
    }

    /// The engine's playhead and play state. Persisted as the restart position (a cheap write that
    /// never touches the song list, but still a file write): call it from a slow progress loop —
    /// Android samples every 5 s — and on pause and seek, not from the scrubber's own ticker.
    public func recordPlayhead(positionMs: Int64, isPlaying: Bool) {
        playheadMs = max(positionMs, 0)
        self.isPlaying = isPlaying
        savePlaybackState()
    }

    /// Records the playhead and waits until the restart snapshot is on disk.
    ///
    /// Ordinary saves are asynchronous, like SharedPreferences' `apply()`. Android flushes those when
    /// its service stops; iOS gives no such guarantee — a suspended app can be killed with the write
    /// still queued — so the app calls this when it moves to the background and before it
    /// terminates.
    public func flushPersistence(positionMs: Int64? = nil, isPlaying: Bool? = nil) {
        if let positionMs { playheadMs = max(positionMs, 0) }
        if let isPlaying { self.isPlaying = isPlaying }
        savePlaybackState()
        lastPlayed?.flush()
    }

    /// Non-blocking async variant for app-backgrounding hooks wrapped in `beginBackgroundTask`.
    public func flushPersistenceAsync(positionMs: Int64? = nil, isPlaying: Bool? = nil) async {
        if let positionMs { playheadMs = max(positionMs, 0) }
        if let isPlaying { self.isPlaying = isPlaying }
        savePlaybackState()
        await lastPlayed?.flushAsync()
    }

    // MARK: - Listen Together

    /// Puts the personal queue aside on joining a party. Returns whether anything was stashed.
    ///
    /// Call it before the party's queue is installed (it stashes ``state`` as it stands), and before
    /// or after setting ``party`` — the stash doesn't depend on it. Pass the engine's playhead and
    /// play state as they are now; without them the last ``recordPlayhead(positionMs:isPlaying:)``
    /// is stashed.
    @discardableResult
    public func stashPersonalQueueForParty(positionMs: Int64? = nil, isPlaying: Bool? = nil) -> Bool {
        invalidateUndo(bumpRevision: true)
        guard let partyStash else { return false }
        if let positionMs { playheadMs = max(positionMs, 0) }
        if let isPlaying { self.isPlaying = isPlaying }
        return partyStash.stash(
            queue: state.songs,
            currentIndex: state.currentIndex,
            positionMs: playheadMs,
            wasPlaying: self.isPlaying,
            lastPlayed: lastPlayed
        )
    }

    /// Gives the personal queue back on leaving a party, playing or paused as it was when stashed.
    /// Returns whether there was one.
    ///
    /// Set ``party`` back to ``AutoplayPartyContext/solo`` first: the restart snapshot is not written
    /// while in a party, and the returning personal queue should become it again.
    @discardableResult
    public func restorePersonalQueueAfterParty() -> Bool {
        guard let partyStash, let stashed = partyStash.load() else { return false }
        install(
            stashed.songs, startIndex: stashed.index, positionMs: stashed.positionMs, reason: .newQueue,
            playback: stashed.wasPlaying ? .play : .pause)
        partyStash.clear()
        return true
    }
}
