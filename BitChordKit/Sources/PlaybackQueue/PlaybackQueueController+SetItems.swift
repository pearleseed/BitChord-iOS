import BitChordCore
import Foundation
import Observation

extension PlaybackQueueController {

    // MARK: - Programmatic edits

    /// Replaces the whole queue and loads `startIndex` (Media3's `setMediaItems`).
    public func setItems(
        _ songs: [Song], startIndex: Int, startPositionMs: Int64 = 0, playback: QueueItemChange.Playback = .keep
    ) {
        install(songs, startIndex: startIndex, positionMs: startPositionMs, reason: .newQueue, playback: playback)
    }

    /// Inserts `songs` at `index` (clamped). Inserting at or before the playing entry pushes it down;
    /// the playing entry itself never changes, except that an empty queue starts at the first new one.
    public func insertItems(_ songs: [Song], at index: Int) {
        guard !songs.isEmpty else { return }
        let queueIndex = min(max(index, 0), state.songs.count)
        var timeline = state.songs
        timeline.insert(contentsOf: songs.map(\.withEntryId), at: queueIndex)
        if state.isEmpty {
            commit(timeline, currentIndex: 0, change: .init(reason: .queueEdit, playback: .keep, force: true))
            return
        }
        var current = state.currentIndex
        if queueIndex <= current { current += songs.count }
        commit(timeline, currentIndex: current)
        resumeIfEnded()
    }

    /// Appends `songs` to the end of the queue.
    public func appendItems(_ songs: [Song]) {
        insertItems(songs, at: state.songs.count)
    }

    /// Removes the entries in `range` (clamped). Removing the playing entry moves on to the one that
    /// followed it; if none did, repeat-all wraps to the top and otherwise the queue stops at its first
    /// entry.
    public func removeItems(in range: Range<Int>) {
        let bounds = range.clamped(to: 0..<state.songs.count)
        guard !bounds.isEmpty else { return }
        var timeline = state.songs
        timeline.removeSubrange(bounds)
        let current = state.currentIndex
        if current < bounds.lowerBound {
            commit(timeline, currentIndex: current)
        } else if current >= bounds.upperBound {
            commit(timeline, currentIndex: current - bounds.count)
        } else {
            replacePlayingEntry(timeline, from: bounds.lowerBound)
        }
    }

    /// Moves the entry at `from` to `to` (Media3's `moveMediaItem`); the playing entry keeps playing.
    public func moveItem(from: Int, to destination: Int) {
        guard state.songs.indices.contains(from), state.songs.indices.contains(destination), from != destination else {
            return
        }
        var timeline = state.songs
        let moved = timeline.remove(at: from)
        timeline.insert(moved, at: destination)
        var current = state.currentIndex
        if from == current {
            current = destination
        } else if from < current, destination >= current {
            current -= 1
        } else if from > current, destination <= current {
            current += 1
        }
        commit(timeline, currentIndex: current)
    }

    /// Replaces the entries in `range` with `songs` (Media3's `replaceMediaItems`). The playing entry
    /// keeps playing if it is among `songs` (matched by ``Song/queueEntryId``); otherwise this acts
    /// as a removal of it. So a quality upgrade or version swap of the playing track keeps the
    /// entry's id, and no ``QueueItemChange`` is reported for it.
    public func replaceItems(in range: Range<Int>, with songs: [Song]) {
        let bounds = range.clamped(to: 0..<state.songs.count)
        let replacement = songs.map(\.withEntryId)
        var timeline = state.songs
        timeline.replaceSubrange(bounds, with: replacement)
        let current = state.currentIndex
        if current < bounds.lowerBound || state.isEmpty {
            commit(
                timeline, currentIndex: state.isEmpty ? 0 : current,
                change: state.isEmpty ? .init(reason: .queueEdit, playback: .keep, force: true) : nil)
        } else if current >= bounds.upperBound {
            commit(timeline, currentIndex: current + replacement.count - bounds.count)
        } else if let entry = state.currentSong?.queueEntryId,
            let found = replacement.firstIndex(where: { $0.queueEntryId == entry })
        {
            commit(timeline, currentIndex: bounds.lowerBound + found)
        } else {
            replacePlayingEntry(timeline, from: bounds.lowerBound)
        }
    }

    /// Makes `index` the playing entry at `positionMs`, keeping the play state (Media3's
    /// `seekTo(index, position)` on the player itself). The engine's own moves go through here —
    /// skipping past an unplayable track to ``PlaybackQueueState/nextIndex`` (Android's
    /// `skipPastUnplayable`), or replaying a queue that ran out — since they are neither refused in
    /// a locked party nor reported as the user's.
    public func seek(toItem index: Int, positionMs: Int64 = 0) {
        guard state.songs.indices.contains(index) else { return }
        commit(
            state.songs, currentIndex: index,
            change: .init(reason: .jump, playback: .keep, force: true, positionMs: positionMs))
    }

    // MARK: - Core

    struct ChangeRequest {
        var reason: QueueItemChange.Reason
        var playback: QueueItemChange.Playback
        /// Report the change even when the same entry stays current (a replay, a seek to it).
        var force: Bool
        var positionMs: Int64 = 0
    }

    func install(
        _ songs: [Song],
        startIndex: Int,
        positionMs: Int64,
        reason: QueueItemChange.Reason,
        playback: QueueItemChange.Playback,
        continuation: QueueContinuation.Source? = nil,
        contextSource: QueueSource? = nil,
        contextSongs: [Song] = []
    ) {
        invalidateUndo(bumpRevision: true)
        cancelContinuationLoad()
        let timeline = songs.map(\.withEntryId)
        if let continuation, !party.inParty {
            installContinuation(
                continuation,
                contextSource: contextSource,
                initialContextSongs: contextSongs,
                timeline: timeline
            )
        }
        let start = timeline.isEmpty ? 0 : min(max(startIndex, 0), timeline.count - 1)
        commit(
            timeline, currentIndex: start,
            change: .init(reason: reason, playback: playback, force: true, positionMs: positionMs))
    }

    /// The playing entry was removed; `timeline` no longer has it. What took its place plays on, as
    /// Media3 resolves the "subsequent period".
    func replacePlayingEntry(_ timeline: [Song], from lowerBound: Int) {
        if timeline.isEmpty {
            cancelContinuationLoad()
            commit([], currentIndex: 0, change: .init(reason: .queueEdit, playback: .pause, force: true))
        } else if lowerBound < timeline.count {
            commit(timeline, currentIndex: lowerBound, change: .init(reason: .queueEdit, playback: .keep, force: true))
        } else if state.repeatMode == .all {
            commit(timeline, currentIndex: 0, change: .init(reason: .queueEdit, playback: .keep, force: true))
        } else {
            commit(timeline, currentIndex: 0, change: .init(reason: .queueEdit, playback: .pause, force: true))
            queueEnded = true
        }
    }

    /// Publishes a new timeline. When the playing entry changes (or `change.force`), runs the
    /// transition bookkeeping and tells the engine; then persists and re-checks AutoPlay.
    func commit(_ songs: [Song], currentIndex: Int, change: ChangeRequest? = nil) {
        let previousEntry = state.currentSong?.queueEntryId
        let clampedIndex = songs.isEmpty ? 0 : min(max(currentIndex, 0), songs.count - 1)
        var next = state
        next.songs = songs
        next.currentIndex = clampedIndex
        let newEntry = next.currentSong?.queueEntryId
        let entryChanged = previousEntry != newEntry || (next.isEmpty != state.isEmpty)

        guard entryChanged || change?.force == true else {
            state = next
            timelineDidChange()
            return
        }

        queueEnded = false
        if !next.isEmpty { applyTransitionBookkeeping(&next) }
        state = next
        let request = change ?? ChangeRequest(reason: .queueEdit, playback: .keep, force: false)
        playheadMs = request.positionMs
        onCurrentItemChange?(
            QueueItemChange(
                song: state.currentSong,
                index: state.currentIndex,
                startPositionMs: request.positionMs,
                reason: request.reason,
                playback: next.isEmpty ? .pause : request.playback
            ))
        // A different track is a fresh start for AutoPlay: it tops the queue back up to its ten
        // suggestions on every transition, so a freshly played suggestion is replaced by a new one
        // appended after those still waiting, instead of everything arriving at once at the end.
        cancelAutoplayLoad()
        loadContinuationIfNeeded(allowRetry: true)
        loadAutoplayForCurrentTrack()
        timelineDidChange()
        savePlaybackState()
    }

    /// What the service did on every transition: bounded history, then consumed user-queue entries.
    private func applyTransitionBookkeeping(_ next: inout PlaybackQueueState) {
        if let currentEntryId = next.currentSong?.queueEntryId {
            repeatCycleTailIds.remove(currentEntryId)
        }
        // A real, bounded history rather than old rows merely hidden: see QueueHistory.maxEntries.
        let expired = QueueHistory.trimCount(currentIndex: next.currentIndex)
        if expired > 0 {
            let head = next.songs[..<expired]
            next.songs.removeFirst(expired)
            if next.repeatMode == .all {
                // Repeat-all still means the whole queue: history that has fallen out of the window
                // rotates to the end instead of being deleted, so it becomes upcoming again in the
                // same order and the loop can go on indefinitely.
                let rotated = head.map(\.withEntryId)
                next.songs.append(contentsOf: rotated)
                for song in rotated {
                    if let entryId = song.queueEntryId { repeatCycleTailIds.insert(entryId) }
                }
            }
            next.currentIndex -= expired
        }
        // Once playback is in the album, the user-queue entries played on the way are gone, so
        // repeat-all only ever loops the album.
        let played = QueueCoordinator.playedUserQueueIndices(timeline: next.songs, currentIndex: next.currentIndex)
        for index in played.reversed() { next.songs.remove(at: index) }
        next.currentIndex -= played.count
    }

    /// Every timeline change: the restart snapshot, and AutoPlay's empty-tail check.
    private func timelineDidChange() {
        saveQueueSnapshot()
        let noUnrotatedContextAhead = !state.upcoming.contains { $0.queueTier == .context && !isRotatedCycleEntry($0) }
        loadContinuationIfNeeded(allowRetry: noUnrotatedContextAhead)
        // Queue edits can remove AutoPlay's whole tail while leaving its old seed memoized; detect
        // that state at its source and make the current track eligible for a fresh load.
        refreshAutoplayIfQueueEmpty()
    }

    /// The queue ran out and something was added after it: play on, as the player would.
    private func resumeIfEnded() {
        guard queueEnded, state.currentIndex + 1 < state.songs.count else { return }
        commit(
            state.songs, currentIndex: state.currentIndex + 1,
            change: .init(reason: .autoAdvance, playback: .play, force: true))
    }

    func manualQueueIds() -> [String] {
        state.songs.filter { !$0.fromAutoplay }.map(\.videoId)
    }

    // MARK: - Shuffle

    /// Rearranges everything after the playing track. That track keeps playing, and whatever sits
    /// above it stays there — those have had their turn.
    func shuffleUpcoming() {
        shuffleOriginal = state.songs.map(\.shuffleIdentity)
        let from = state.currentIndex + 1
        let upcoming = Array(state.upcoming)
        state.shuffleEnabled = true
        guard !upcoming.isEmpty else { return }
        applyOrder(from: from, order: QueueShuffle.shuffledOrder(upcoming: upcoming, shuffler: shuffler))
    }

    /// Puts the tracks still to come back into the order they were queued in.
    func restoreUnshuffledOrder() {
        let from = state.currentIndex + 1
        let upcoming = Array(state.upcoming)
        let original = shuffleOriginal
        shuffleOriginal = []
        state.shuffleEnabled = false
        guard !upcoming.isEmpty else { return }
        let restored = QueueShuffle.restoreOrder(upcoming: upcoming.map(\.shuffleIdentity), original: original)
        applyOrder(from: from, order: QueueShuffle.sectioned(restored, upcoming: upcoming))
    }

    /// Rearranges the queue from `from` onwards in one edit, `order` naming where each slot's new
    /// occupant stands now. Refused outright when the queue no longer has room for it, rather than
    /// applied as far as it goes, which would drop the tail from the queue.
    private func applyOrder(from: Int, order: [Int]) {
        guard !order.isEmpty, from >= 0, from + order.count <= state.songs.count else { return }
        var timeline = state.songs
        for (slot, source) in order.enumerated() {
            timeline[from + slot] = state.songs[from + source]
        }
        commit(timeline, currentIndex: state.currentIndex)
    }
}
