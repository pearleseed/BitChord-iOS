import BitChordCore
import Foundation

extension PartySyncCoordinator {

    // MARK: - Outbound publish

    func publish() async {
        let party = await client.state
        guard party.inParty else { return }
        // Coming back from having lost the audio: behind, possibly on a track the party left
        // minutes ago — everything it could say right now is stale, and every one of those
        // is a control that would move four other people backwards. Say nothing; reconcile,
        // no longer held off, brings it to the party.
        if rejoining {
            rejoining = false
            reconcileQuietUntilMs = 0
            return
        }
        guard let snap = await bridge.snapshot(),
            snap.songs.indices.contains(snap.currentIndex)
        else { return }
        let song = snap.songs[snap.currentIndex]
        guard !song.isPartyDeviceFile else { return }
        let track = PartyTrackMapping.toPartyTrack(song, playerDurationMs: snap.currentDurationMs ?? 0)
        let position = max(0, snap.positionMs)
        // What the user asked for, which during a deferred resume is not what the player is
        // doing yet — that is the whole point of the deferral.
        let wantsPlaying = (await client.awaitingStart) || snap.isPlaying
        let basePlayback = party.playback.seq
        let baseQueue = party.queue.seq
        var playbackControls = 0
        var queueControls = 0

        let rawLocal = snap.songs.filter { !$0.isPartyDeviceFile }
        let rawIds = rawLocal.map(\.videoId)
        let rawTrackIndex = rawIds.firstIndex(of: track.videoId)
        let local: [Song]
        if let trackPosition = rawTrackIndex {
            let pastAndCurrent = Array(rawLocal[...trackPosition])
            let upcoming = rawLocal[(trackPosition + 1)...].filter { $0.queueTier != .context }
            local = pastAndCurrent + upcoming
        } else {
            local = rawLocal.filter { $0.queueTier != .context }
        }
        let localIds = local.map(\.videoId)
        let trackIndex = localIds.firstIndex(of: track.videoId)
        let clampedIds: [String]
        if let trackPosition = trackIndex {
            clampedIds = Array(localIds.prefix(min(trackPosition + 1 + PartyLimits.maxUpcomingQueue, localIds.count)))
        } else {
            clampedIds = Array(localIds.prefix(1 + PartyLimits.maxUpcomingQueue))
        }

        let partyIds = party.queue.items.map(\.videoId)
        let partyIndex = party.queue.items.firstIndex(where: { $0.videoId == party.playback.track?.videoId })
        let upcomingPartyTracks: [PartyTrack] =
            partyIndex.map {
                Array(party.queue.items[($0 + 1)...])
            } ?? []

        if party.playback.track?.videoId != track.videoId, clampedIds.count == 1, !upcomingPartyTracks.isEmpty {
            let toPreserve = upcomingPartyTracks.filter { !$0.fromAutoplay }.prefix(PartyLimits.maxUpcomingQueue)
            await client.setQueue(Array([track] + toPreserve), index: 0)
            queueControls += 1
        } else if clampedIds != partyIds {
            let singleMove: PartyQueueMoveDelta? =
                if partyIds.count == clampedIds.count,
                    let trackPosition = trackIndex, trackPosition < partyIds.count,
                    partyIds[trackPosition] == clampedIds[trackPosition]
                {
                    partyDetectSingleMove(oldList: partyIds, newList: clampedIds)
                } else {
                    nil
                }
            if let move = singleMove, move.fromIndex > (trackIndex ?? -1), move.toIndex > (trackIndex ?? -1) {
                await client.queueMove(from: move.fromIndex, to: move.toIndex, videoId: move.videoId)
                queueControls += 1
            } else {
                let queue = clampedIds.compactMap { id in local.first(where: { $0.videoId == id }) }
                    .filter { !$0.isPartyDeviceFile }
                    .map { PartyTrackMapping.toPartyTrack($0, playerDurationMs: 0) }
                await client.setQueue(queue, index: trackIndex ?? 0)
                queueControls += 1
            }
        }

        if party.playback.track?.videoId != track.videoId {
            // After the queue, never before: a track change arriving pointing into a
            // running order nobody has yet is the bug that played the wrong song.
            await client.setTrack(track, positionMs: position, isPlaying: wantsPlaying)
            playbackControls += 1
        } else if party.playback.isPlaying != wantsPlaying {
            if wantsPlaying { await client.play(at: position) } else { await client.pause(at: position) }
            playbackControls += 1
        } else {
            // Same track, same playing state — so the user moved the playhead. Unless it did
            // not move far, in which case this is two devices being normally, slightly apart.
            // The case that matters is two devices reaching the end of a track together: both
            // report the advance, the second finds the party already on the new track and would
            // otherwise publish its own position as a seek — dragging the first, which
            // republishes, and so on. Nobody asked for any of it.
            let partyPosition = await client.partyPositionMs()
            if let partyPosition {
                if abs(position - partyPosition) > PartyLimits.seekReportFloorMs {
                    await client.seek(to: position)
                    playbackControls += 1
                }
            } else {
                await client.seek(to: position)
                playbackControls += 1
            }
        }

        // The party has caught up once every control sent has come back around. Nothing sent
        // means nothing to wait for, and the quiet window stops holding reconcile off now.
        awaitPlaybackSeq = basePlayback + Int64(playbackControls)
        awaitQueueSeq = baseQueue + Int64(queueControls)
        if playbackControls == 0, queueControls == 0 { reconcileQuietUntilMs = 0 }
    }

    /// Hands a party with nothing in it the music this device is already playing. Only the
    /// host, and only while the party has no track of its own — with exactly one device
    /// allowed to seed there is no race for the last write to win. Retried on the next tick:
    /// being in a party and having a socket to say so on are two different moments.
    func seedEmptyParty(_ party: PartySessionState) async {
        guard party.connection == .live, party.you?.isHost == true else { return }
        guard let snap = await bridge.snapshot(),
            snap.songs.indices.contains(snap.currentIndex)
        else { return }
        let song = snap.songs[snap.currentIndex]
        guard !song.isPartyDeviceFile else { return }
        await publish()
    }

    // MARK: - Helpers

    func clientClockNow() async -> Int64? {
        await client.serverClockNow()
    }

    func currentTrackId(of snap: PartyPlayerSnapshot) -> String? {
        guard snap.songs.indices.contains(snap.currentIndex) else { return nil }
        return snap.songs[snap.currentIndex].videoId
    }

    func audioSuppressed(_ snap: PartyPlayerSnapshot) -> Bool {
        snap.audioSuppressed
    }
}

// MARK: - Party-local queue helpers

/// Whether `newList` is `oldList` with exactly one item moved: the move, or nil when the
/// lists cannot be explained by a single move. A party publishes a drag as one delta
/// rather than as a whole new queue.
///
/// Module-local on purpose: `PlaybackQueue` owns the canonical `detectSingleMove` for
/// local queues (this module cannot depend on it — see `Package.swift`), and party wire
/// indices need no queue-entry semantics, just ids.
struct PartyQueueMoveDelta {
    var fromIndex: Int
    var toIndex: Int
    var videoId: String
}

func partyDetectSingleMove(
    oldList: [String],
    newList: [String],
    baseOffset: Int = 0
) -> PartyQueueMoveDelta? {
    guard oldList.count == newList.count, oldList != newList, !oldList.isEmpty else { return nil }
    func counts(_ list: [String]) -> [String: Int] {
        list.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }
    guard counts(oldList) == counts(newList) else { return nil }
    for from in oldList.indices {
        let item = oldList[from]
        var without = oldList
        without.remove(at: from)
        for destination in oldList.indices where destination != from {
            var simulated = without
            simulated.insert(item, at: destination)
            if simulated == newList {
                return PartyQueueMoveDelta(
                    fromIndex: baseOffset + from, toIndex: baseOffset + destination, videoId: item)
            }
        }
    }
    return nil
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

extension Song {
    /// A file on this device rather than a catalogue track: handing one out would have
    /// every other member fail to resolve it, so local playback says nothing. Asked of the
    /// *id*, not of where the bytes come from — a downloaded catalogue track plays off
    /// disk but has a real id everybody else can stream. (Ports `Song.isDeviceFile` in
    /// `playback/PartySync.kt`; `ipod-library://` is the iOS media-library equivalent.)
    var isPartyDeviceFile: Bool {
        videoId.hasPrefix("content://") || videoId.hasPrefix("file://")
            || videoId.hasPrefix("ipod-library://")
    }
}
