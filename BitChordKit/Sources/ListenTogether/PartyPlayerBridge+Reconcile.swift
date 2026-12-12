import BitChordCore
import Foundation

extension PartySyncCoordinator {

    // MARK: - Inbound

    /// Puts a player that is not where the party is back where the party is.
    public func reconcile() async {
        await reconcile(party: client.state)
    }

    public func reconcile(party: PartySessionState) async {
        let party = party
        guard party.inParty else {
            loadingVideoId = nil
            focusLost = false
            rejoining = false
            await client.setAwaitingStart(false)
            locallyPaused = false
            lastAnchorMs = 0
            lastPositionMs = 0
            lastTrackId = nil
            lastIsPlaying = false
            return
        }
        // Before every early return below, so a local pause cannot outlive the lock.
        if locallyPaused, !party.controlsLocked { locallyPaused = false }
        // Every control this device sent has come back around (or somebody has moved the
        // party on past ours): the party describes the world the user made.
        if party.playback.seq >= awaitPlaybackSeq, party.queue.seq >= awaitQueueSeq {
            reconcileQuietUntilMs = 0
        }
        if monotonicMs() < reconcileQuietUntilMs { return }
        if focusLost { return }
        guard let track = party.playback.track else {
            await seedEmptyParty(party)
            return
        }
        guard let snap = await bridge.snapshot() else { return }
        // Playing something off this device: the party cannot follow a local URI and this
        // device should not be yanked off the file somebody deliberately chose.
        if let current = snap.songs[safe: snap.currentIndex], current.isPartyDeviceFile { return }
        if audioSuppressed(snap) { return }

        if currentTrackId(of: snap) != track.videoId {
            await load(party: party, track: track)
            return
        }
        loadingVideoId = nil
        await reconcileQueue(party: party, snapshot: snap)

        // Muted by its own listener while the party plays on: everything above still applies
        // (track loads, queue keeps), everything below is sound.
        if locallyPaused {
            await client.setAwaitingStart(false)
            return
        }

        if !party.playback.isPlaying {
            await client.setAwaitingStart(false)
            if snap.isPlaying { await bridge.pause() }
            // Held where the party paused it, so everybody resumes from the same place.
            if abs(snap.positionMs - party.playback.positionMs) > PartyLimits.pausedToleranceMs {
                await bridge.seek(to: party.playback.positionMs)
            }
            return
        }

        // A playing party cannot be joined *in time* without a measured clock: `positionMs`
        // is the position at an anchor that may be minutes old. Loading needs no clock; only
        // the position does — and `load` prepares without starting for exactly that reason.
        guard party.clockSynced else { return }

        let serverNow = await clientClockNow()
        let want = party.positionMs(serverNowMs: serverNow)
        if !snap.isPlaying {
            let wait = party.msUntilStart(serverNowMs: serverNow)
            if wait > 0 {
                // The party's resume is scheduled, not immediate: wake up for it rather than
                // waiting for the next tick, which could be most of a tick late.
                startTask?.cancel()
                startTask = Task { [weak self] in
                    guard let self else { return }
                    // At most a minute, then reconcile and wait again: the start is the server's
                    // number, and a far one overflowed UInt64 nanoseconds, which traps.
                    try? await Task.sleep(nanoseconds: UInt64(min(wait, 60_000)) * 1_000_000)
                    if Task.isCancelled { return }
                    await self.reconcile()
                }
                return
            }
            if let want { await bridge.seek(to: want) }
            await client.setAwaitingStart(false)
            startTask?.cancel()
            await bridge.play()
            alignedSeq = party.playback.seq
            return
        }

        await client.setAwaitingStart(false)
        guard let want else { return }
        guard snap.isReady else {
            drift.strikes = 0
            return
        }

        let driftMs = snap.positionMs - want
        if party.playback.seq != alignedSeq {
            // Everyone lands on a control exactly — including the device that issued it.
            // But a seq bump with no anchor/position/track/playing change (a queue op or a
            // metadata update) must not force an audible seek flush.
            let anchorChanged =
                lastAnchorMs != party.playback.anchorMs
                || lastPositionMs != party.playback.positionMs
                || lastTrackId != track.videoId
                || lastIsPlaying != party.playback.isPlaying
            alignedSeq = party.playback.seq
            lastAnchorMs = party.playback.anchorMs
            lastPositionMs = party.playback.positionMs
            lastTrackId = track.videoId
            lastIsPlaying = party.playback.isPlaying
            if anchorChanged, abs(driftMs) > PartyLimits.alignToleranceMs {
                await bridge.seek(to: want)
                return
            }
        }
        if drift.evaluate(driftMs: driftMs, nowMs: monotonicMs()) {
            await bridge.seek(to: want)
        }
    }

    /// Puts the party's running order on this player and starts at its position. The queue
    /// comes across as well as the track so that next/previous work locally and the next
    /// track prefetches. Not started here even when the party is playing: the resume may be
    /// scheduled a moment out, and reconcile owns that wait.
    func load(party: PartySessionState, track: PartyTrack) async {
        guard loadingVideoId != track.videoId else { return }
        loadingVideoId = track.videoId
        // The queue is only usable if the track is actually in it: queue and track are two
        // controls, and between them the party holds a new running order with the old song
        // still current. Falling back to the track alone is always right; falling back to
        // position zero never is.
        let partyQueue = party.queue.items
        let index = partyQueue.firstIndex(where: { $0.videoId == track.videoId })
        let queue = index.map { _ in partyQueue } ?? [track]
        let startIndex = index ?? 0
        // Read after the (potentially slow) queue assembly: the party's playhead has moved
        // on by exactly that much, and taking it beforehand would start every track change
        // a little behind, then haul it forward with a correcting seek.
        let startAt = await client.partyPositionMs() ?? party.playback.positionMs
        let wait = await client.msUntilStart()
        let startPlaying = party.playback.isPlaying && party.clockSynced && wait <= 0 && !locallyPaused
        let applied = await bridge.load(
            tracks: queue, index: startIndex, positionMs: startAt, startPlaying: startPlaying)
        // Nothing was applied, so the next tick has to be free to try again rather than believing
        // this track is already on its way. (Ports the null-player branch of `PartySync.load`.)
        guard applied else {
            loadingVideoId = nil
            return
        }
        await reconcile()
    }

    private func reconcileQueue(party: PartySessionState, snapshot: PartyPlayerSnapshot) async {
        let partyQueue = party.queue.items
        guard !partyQueue.isEmpty else { return }
        guard snapshot.songs.indices.contains(snapshot.currentIndex) else { return }
        let currentId = snapshot.songs[snapshot.currentIndex].videoId
        guard let partyIndex = partyQueue.firstIndex(where: { $0.videoId == currentId }) else { return }

        let desired = Array(partyQueue[(partyIndex + 1)...].prefix(PartyLimits.maxUpcomingQueue))
        let desiredIds = desired.map(\.videoId)
        let upcoming = Array(snapshot.songs[(snapshot.currentIndex + 1)...])
        let upcomingIds = upcoming.map(\.videoId)
        guard upcomingIds != desiredIds else { return }

        // The normal case (a listener appending a song) must never rewrite the timeline:
        // adding after the active item keeps its decoder untouched on every device.
        if desiredIds.starts(with: upcomingIds) {
            await bridge.appendUpcoming(Array(desired[upcomingIds.count...]))
            return
        }
        // Likewise, trimming only the tail leaves the active source alone.
        if upcomingIds.starts(with: desiredIds) {
            await bridge.trimUpcoming(toCount: desiredIds.count)
            return
        }
        if upcomingIds.count == desiredIds.count,
            let move = partyDetectSingleMove(oldList: upcomingIds, newList: desiredIds)
        {
            await bridge.moveUpcoming(from: move.fromIndex, to: move.toIndex)
        } else {
            // One atomic timeline edit; the active item stays outside the replacement.
            await bridge.setUpcoming(desired)
        }
    }

    // MARK: - Party entry / exit

    /// Call when the membership code changes (the app observes `PartyClient.stateStream`
    /// and forwards the code): stashes the personal queue on entry, restores it on exit.
    public func notePartyCodeChanged(previous: String?, current: String?) async {
        if previous == nil, let current, current != previous {
            await onEnteredParty()
        } else if previous != nil, current == nil {
            await onLeftParty()
        }
        lastPartyCode = current
    }

    private func onEnteredParty() async {
        guard let snap = await bridge.snapshot() else { return }
        let kept = snap.songs.filter { !$0.isPartyDeviceFile }
        guard !kept.isEmpty else { return }
        // The index is into `kept`, so count only the kept songs ahead of the current one: a
        // device file before it would otherwise push the stash onto the wrong track.
        let keptBefore = snap.songs.prefix(max(0, snap.currentIndex)).filter { !$0.isPartyDeviceFile }.count
        let safeIndex = min(keptBefore, kept.count - 1)
        await stash?.stash(
            songs: kept, index: safeIndex,
            positionMs: max(0, snap.positionMs), isPlaying: snap.isPlaying)
    }

    private func onLeftParty() async {
        loadingVideoId = nil
        focusLost = false
        rejoining = false
        // The coordinator stops with the party, so reconcile's own reset may never run.
        locallyPaused = false
        guard let stashed = await stash?.loadStash() else { return }
        let tracks = stashed.songs.map { PartyTrackMapping.toPartyTrack($0, playerDurationMs: 0) }
        _ = await bridge.load(
            tracks: tracks, index: stashed.index,
            positionMs: stashed.positionMs, startPlaying: stashed.wasPlaying)
        if !stashed.wasPlaying { await bridge.pause() }
        await stash?.clearStash()
    }
}
