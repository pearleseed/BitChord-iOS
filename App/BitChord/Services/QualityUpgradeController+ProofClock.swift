import AVFoundation
import AudioCache
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import Sources

extension QualityUpgradeController {

    /// The proof's clock: ``proveTimeout``, ``proveCheck``, ``proveStall`` and ``proveCeiling``. A test
    /// runs the same rules on a shorter one rather than waiting out real minutes.
    struct ProofClock: Sendable {
        var timeout: Duration
        var check: Duration
        var stall: Duration
        var ceiling: Duration
    }

    /// Whether a crossfade is in flight, and how long ago the last one ended.
    struct CrossfadeReading: Equatable {
        var isRunning: Bool
        var sinceEnded: TimeInterval?
    }

    // MARK: Player hooks

    /// The playing row's stream resolved. A stream that came back below the request (a ranked
    /// source was still searching when YouTube answered) makes the track a candidate.
    func streamResolved(_ stream: ResolvedStream, for song: Song) {
        // A copy the row was forced onto (an upgrade landing) is not the row resolving afresh.
        guard player?.sources.forcedStream(for: song) == nil else { return }
        guard stream.belowRequest, song.privateUploadOwner == nil, !song.isVideo, !isPinned(song.videoId) else {
            // A fresh copy that already meets the request settles whatever an earlier visit left
            // open (``setAside(_:)`` keeps it), so no stale second look cuts into a track that
            // needs none.
            forget(song)
            return
        }
        let target = QualityUpgrade.Target(song: song)
        // The lookup that lost the race is waited on rather than repeated: its answer is the copy
        // that would have played had it been quicker. A press still searches afresh.
        let inFlight = search?.lookupStillRunning(for: song.videoId)
        guard
            upgrade.settledForLess(
                song.videoId, target: target, inFlight: inFlight, playing: stream.format,
                servedBy: stream.sourceConfigId)
        else { return }
        start(for: song, playing: stream.format, generation: 1)
    }

    /// A new track (or a repeat) started: the previous one's search is abandoned, and a fresh
    /// play of this one may be looked at again.
    func trackStarted(_ song: Song, previous: Song?) {
        if let previous { setAside(previous) }
        upgrade.onPlaybackStarted(song.videoId, rendition: player?.sources.renditionTag(for: song))
        status = nil
    }

    /// Offers the playing track a second look if it is eligible — Android's `lookForBetterCopy`.
    ///
    /// A track served straight from the disk cache never reaches the resolver, so nothing has marked
    /// it for a second look: it plays because the bytes were already on disk, and the second look
    /// would otherwise only ever happen for a track that was resolved. This is that path, run from
    /// the three moments Android ran it from — track start, playback start, and the progress sample
    /// (five seconds there; every engine checkpoint here) as the backstop for a row that was not
    /// eligible yet when its track became current.
    ///
    /// Cheap and idempotent on purpose: the pending test comes first, a job already hunting this
    /// track is left alone, and the cached-track decision does not touch the cache at all — only the
    /// job that follows, once the decoder has reported the item, does.
    func lookForBetterCopy() {
        guard let player, let song = player.currentSong else { return }
        if job != nil, jobVideoId == song.videoId { return }
        // Nothing found now could be swapped in: the question waits for a replay, rather than
        // being searched for, or a shelved copy proved and shelved again, at every checkpoint.
        guard roomToSwap(length: player.engine.duration) else { return }
        // Back on a row whose better copy was found on an earlier visit: the row plays its ordinary
        // copy again, and the shelved one is proved back in rather than searched for.
        let returning =
            player.sources.renditionTag(for: song) == nil && !isPinned(song.videoId)
            && upgrade.shelved(song.videoId) != nil
        let alreadyPending = returning || upgrade.isPending(song.videoId)
        if !alreadyPending {
            // Only a YouTube-origin stream row served from the cache is a candidate (Android: a
            // `watch` URI). A source's own catalogue row, a file on this device and a download all
            // have somewhere else to play from, and a download was excluded by hand on Android too.
            //
            // Only a YouTube-origin stream row served whole from the disk cache is a candidate
            // (Android: a `watch` URI). A row the resolver answered, a source's own catalogue row,
            // a file on this device and a download all have somewhere else to play from; a download
            // was excluded by hand on Android too.
            guard player.sources.playingFromCache(for: song.videoId),
                player.sources.playingCacheKey(for: song.videoId)?.rendition != "hifi-2",
                SourceRegistry.parseTrackKey(song.videoId) == nil,
                PlaybackSourceFactory.localFileURL(of: song) == nil,
                player.sources.savedFile(song) == nil,
                upgrade.couldStillUpgrade(song.videoId, uri: playbackURI(for: song))
            else { return }
        }
        start(
            for: song, playing: alreadyPending ? player.currentStream?.format : nil,
            generation: generation(for: song), adoptCached: !alreadyPending)
    }

    func generation(for song: Song) -> Int {
        // A shelved copy goes back into the slot it already fills: read from there, it costs
        // no download, where "the slot not playing" fetched all of it again into the other one.
        if let shelved = upgrade.shelved(song.videoId),
            let slot = player?.sources.upgradeSlot(holding: shelved, for: song)
        {
            return slot.rendition == "hifi-2" ? 2 : 1
        }
        return Self.generation(
            playing: player?.sources.renditionTag(for: song)
                ?? player?.sources.playingCacheKey(for: song.videoId)?.rendition)
    }

    /// The upgrade slot the row is not playing from, so a copy is never written into the entry being
    /// played: `hifi-2` (2) while it plays `hifi` — swapped in, or picked whole off the disk at its
    /// start — and `hifi` (1) otherwise, `hifi-2` included.
    nonisolated static func generation(playing tag: String?) -> Int {
        tag == "hifi" ? 2 : 1
    }

    /// The `bitchord://` URI the playing row stands for, in the terms ``QualityUpgrade`` reads:
    /// Android's media-item URI minus its resolver. The video id and the music-video flag come from
    /// ``PlaybackURI/forStreaming(_:pinnedToOriginal:)``; the upgrade marker is added for a row that
    /// is already on an upgraded rendition, which is what makes `couldStillUpgrade` refuse it.
    func playbackURI(for song: Song) -> String {
        var uri = PlaybackURI.forStreaming(song, pinnedToOriginal: isPinned(song.videoId))
        if PlaybackURI.queryValue(PlaybackURI.renditionParameter, in: uri) == nil,
            let tag = player?.sources.renditionTag(for: song), tag.hasPrefix("hifi")
        {
            uri += "&\(PlaybackURI.renditionParameter)=\(tag)"
        }
        return uri
    }

    /// The queue moved off `song`: its search stops, but what it learned is kept for a return
    /// visit (``QualityUpgrade/setAside(_:)``) — the question still open, or the better copy it
    /// swapped in, shelved. A return to a row whose opened audio the engine still holds resolves
    /// nothing, so without this the row came back on its old copy for good.
    func setAside(_ song: Song) {
        cancelJob(for: song.videoId)
        if let sources = player?.sources, sources.renditionTag(for: song)?.hasPrefix("hifi") == true,
            let upgraded = sources.forcedStream(for: song)
        {
            upgrade.shelve(song.videoId, stream: upgraded)
        }
        upgrade.setAside(song.videoId)
        if status?.videoId == song.videoId, status?.isUpgrading == true { status = nil }
    }

    /// Stops anything running for `song` (it stopped playing, or the listener pinned it).
    func forget(_ song: Song) {
        cancelJob(for: song.videoId)
        upgrade.forget(song.videoId)
        if status?.videoId == song.videoId, status?.isUpgrading == true { status = nil }
    }

    func cancelJob(for videoId: String) {
        guard jobVideoId == videoId else { return }
        job?.cancel()
        job = nil
        jobVideoId = nil
        jobID = nil
        awaitingSwap = false
        candidate = nil
        upgrade.endAudition(videoId)
        nerdStats.onLosslessRaceEnd(videoId)
    }

    func observeSources() {
        guard let search else { return }
        let current = withObservationTracking {
            search.availableSourceURLs
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSources() }
        }
        let removed = Set(availableSourceURLs.keys.filter { current[$0] != availableSourceURLs[$0] })
        availableSourceURLs = current
        guard !removed.isEmpty else { return }
        // Drops inherited lookups and shelved copies for the invalidated source list.
        // The engine checks eligibility again if the swap has already been handed to it.
        let permitted: (ResolvedStream) -> Bool = { stream in
            self.upgrade.permitsForPlayback(stream) && (stream.sourceConfigId.map { !removed.contains($0) } ?? true)
        }
        if !awaitingSwap, let id = jobVideoId, candidate.map(permitted) != true {
            let hadCandidate = candidate != nil
            cancelJob(for: id)
            if hadCandidate || !search.canSubstituteForYouTube {
                finishUnavailable(id)
            } else if status?.videoId == id {
                status = nil
            }
        }
        upgrade.onCeilingLowered(keep: Set([player?.currentSong?.videoId].compactMap { $0 }), permitted: permitted)
        lookForBetterCopy()
    }

    /// "Upgrade quality" pressed (Android `upgradeQualityNow`).
    func requestByHand(for song: Song, playing: ResolvedStream?) -> ManualUpgradeResult {
        switch upgrade.requestByHand(song.videoId, nowMs: nowMs(), upgradeRunning: jobVideoId == song.videoId) {
        case .alreadyRunning: return .alreadyRunning
        case .coolingDown(let remaining): return .coolingDown(remainingMs: remaining)
        case .accepted: break
        }
        // A row played whole off the disk resolved nothing to measure it by: it is adopted as the
        // automatic look adopts it, its floor measured off the decoder and the entry (Android's press
        // runs `lookForBetterCopy`, and so `adoptCachedTrack`). With no floor only lossless passed.
        if playing == nil, song.privateUploadOwner == nil, !song.isVideo,
            player?.sources.playingFromCache(for: song.videoId) == true,
            upgrade.couldStillUpgrade(song.videoId, uri: playbackURI(for: song))
        {
            start(for: song, playing: nil, generation: generation(for: song), adoptCached: true, afresh: true)
            return .searching
        }
        let target = QualityUpgrade.Target(song: song)
        guard song.privateUploadOwner == nil, !song.isVideo,
            upgrade.settledForLess(
                song.videoId, target: target, playing: playing?.format, servedBy: playing?.sourceConfigId)
        else {
            return .nothingToSearch
        }
        start(for: song, playing: playing?.format, generation: generation(for: song), afresh: true)
        return .searching
    }

    // MARK: The ceiling

    /// Follows the ceiling in force (Settings, or the connection it is read on) and lets go of what a
    /// lowered one no longer pays for (Android's settings observer calling `onCeilingLowered`).
    func follow(_ ceiling: PlaybackQualityCeiling) {
        // The connection through its provider's own updates: observing `effectiveQuality` sees a
        // change of network only when the provider is itself observable.
        connectionWatch?.cancel()
        connectionWatch = Task { @MainActor [weak self] in
            for await _ in ceiling.networkUpdates() {
                guard let self else { return }
                self.ceilingRead(ceiling.effectiveQuality)
            }
        }
        observe(ceiling)
    }

    /// The two settings, through observation.
    private func observe(_ ceiling: PlaybackQualityCeiling) {
        let quality = withObservationTracking {
            ceiling.effectiveQuality
        } onChange: { [weak self, weak ceiling] in
            // onChange fires before the new value lands; it is read once it has.
            Task { @MainActor in
                guard let self, let ceiling else { return }
                self.observe(ceiling)
            }
        }
        ceilingRead(quality)
    }

    /// Acts on a reading of the ceiling that lost a source kind the last one paid for. Both
    /// watches can report the same change; the second finds nothing lost.
    private func ceilingRead(_ quality: AudioQuality) {
        defer { ceilingInForce = quality }
        guard let previous = ceilingInForce,
            SourceKind.allCases.contains(where: { previous.permits($0) && !quality.permits($0) })
        else { return }
        ceilingLowered(to: quality)
    }

    /// Android `onCeilingLowered`, for the upgrade's part. Android leaves an audition running and
    /// drops it after; here a look holding a copy the ceiling now skips stops at once, so the copy
    /// isn't warmed and proved on the connection the listener just limited. A copy the ceiling still
    /// allows carries on, as does a swap that has landed, whose watch may yet put the old copy back.
    private func ceilingLowered(to quality: AudioQuality) {
        guard let player else { return }
        let playing = player.currentSong?.videoId
        TrackLog.d(
            "PlaybackPolicy", "quality ceiling now \(quality); letting go of upgrades it no longer pays for",
            about: playing)
        var swapped = false
        if case .upgraded? = status?.phase, status?.videoId == jobVideoId { swapped = true }
        if !awaitingSwap, let id = jobVideoId, !(candidate.map(upgrade.permitsForPlayback) ?? swapped) {
            // Still searching, it asked sources the ceiling may no longer pay for: it is asked again
            // below, under the new one. Holding a copy, the copy is let go and its race ended.
            let hadCandidate = candidate != nil
            cancelJob(for: id)
            if hadCandidate || search?.canSubstituteForYouTube == false {
                finishUnavailable(id)
            } else if status?.videoId == id {
                status = nil
            }
        }
        upgrade.onCeilingLowered(keep: Set([playing].compactMap { $0 }), permitted: upgrade.permitsForPlayback)
        lookForBetterCopy()
    }
}
