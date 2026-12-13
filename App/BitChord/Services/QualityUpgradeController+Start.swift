import AVFoundation
import AudioCache
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import Sources

extension QualityUpgradeController {

    // MARK: The second look

    func start(
        for song: Song, playing: StreamFormat?, generation: Int, adoptCached: Bool = false, afresh: Bool = false
    ) {
        if let jobVideoId { cancelJob(for: jobVideoId) }
        guard song.privateUploadOwner == nil else { return }
        let id = UUID()
        jobID = id
        jobVideoId = song.videoId
        // The cached path only earns the badge once adoption has actually made the track a
        // candidate: a track that turns out already to be lossless must not flash "Upgrading".
        if !adoptCached { status = QualityUpgradeStatus(videoId: song.videoId, phase: .searching) }
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            // A press asks the sources as they are now (Android `upgradeQualityNow`): an answer
            // cached a minute ago, an add-on's "nothing" while its upstream was down, is dropped.
            if afresh {
                let upgrade = self.upgrade
                _ = await withDeadline(.seconds(2)) {
                    await upgrade.clearCompletedAnswers()
                    return true
                }
            }
            if self.jobID == id, self.isStillPlaying(song) {
                await self.lookForBetterCopy(song, playing: playing, generation: generation, adoptCached: adoptCached)
            }
            self.settle(song, jobID: id)
        }
    }

    /// Every way out of a look ends the badge, as Android's `finally` around `swapIn` does:
    /// a path that returned with the status still on searching or proving is closed as
    /// unavailable, and the race the badge reads is ended. A cancelled look's status belongs to
    /// whoever cancelled it: ``setAside(_:)`` and ``forget(_:)`` clear it, and
    /// ``start(for:playing:generation:adoptCached:)``
    /// hands it to the look it starts, whose race must not be ended here.
    private func settle(_ song: Song, jobID: UUID) {
        guard self.jobID == jobID, !Task.isCancelled else {
            Self.log("upgrade look for '\(song.title)' stopped: the queue moved on or a new look replaced it", song)
            return
        }
        self.jobID = nil
        jobVideoId = nil
        job = nil
        awaitingSwap = false
        candidate = nil
        upgrade.endAudition(song.videoId)
        nerdStats.onLosslessRaceEnd(song.videoId)
        guard status?.videoId == song.videoId, status?.isUpgrading == true else { return }
        TrackLog.w(
            "PlaybackPolicy", "upgrade look for '\(song.title)' ended without a verdict; unavailable",
            about: song.videoId)
        finish(song, phase: .unavailable)
    }
}

extension QualityUpgradeController {

    func lookForBetterCopy(_ song: Song, playing: StreamFormat?, generation: Int, adoptCached: Bool) async {
        guard let player else { return }
        let waited = ContinuousClock.now
        // A cached row is adopted from what the decoder reports, so it waits for it; a resolved row
        // searches after a short grace with the catalogue's length if the start is slow. A
        // row with no catalogue length waits as long as a cached one: with neither length the
        // search refuses to run, and its "nothing better" would stand for the rest of the play.
        let catalogued = QualityUpgrade.Target(song: song).durationSec != nil
        let playingSeconds = await playingDuration(
            of: song, within: adoptCached || !catalogued ? Self.decoderWait : Self.decoderGrace)
        guard !Task.isCancelled else { return }
        Self.log(
            "second look for '\(song.title)' starts: the decoder's length "
                + (playingSeconds.map { "(\(Int($0.rounded())) s)" } ?? "never came")
                + " after \(TrackLog.ms(since: waited))ms", song)
        var floor = playing
        // A row nothing resolved has to be adopted now the decoder has reported it (Android
        // `adoptCachedTrack`); one already marked by the resolver is left as it is.
        if adoptCached, !upgrade.isPending(song.videoId) {
            // By now the item has opened, so if the row did resolve after all (a re-minted stream
            // under the same entry), its own verdict stands. Only a row that never resolved is
            // adopted.
            guard player.sources.facts.stream(for: player.sources.engineItemID(for: song)) == nil else { return }
            let adoption = await adoptCachedTrack(song)
            guard !Task.isCancelled, isStillPlaying(song) else { return }
            switch adoption {
            case .refused:
                if status?.videoId == song.videoId, status?.isUpgrading == true { status = nil }
                return
            case .adopted(let adoptedFloor):
                floor = adoptedFloor
                status = QualityUpgradeStatus(videoId: song.videoId, phase: .searching)
            }
        }
        // Back on a row that opened its shelved copy whole off the disk (`cachedCopy` picks a whole
        // `#hifi`): it already plays the upgrade, and proving it again would only cross it over to
        // itself. Asked once the item has opened, when the key it opened under is known.
        if let shelved = upgrade.shelved(song.videoId),
            let slot = player.sources.upgradeSlot(holding: shelved, for: song),
            player.sources.playingFromCache(for: song.videoId),
            player.sources.playingCacheKey(for: song.videoId) == slot
        {
            Self.log(
                """
                second look for '\(song.title)' not needed: it opened its shelved\
                 \(shelved.format.summary) off the disk
                """,
                song)
            upgrade.unshelve(song.videoId)
            finish(song, phase: .upgraded(from: nil, format: shelved.format))
            return
        }
        let searched = ContinuousClock.now
        // A copy shelved on an earlier visit is proved again (mostly from disk) instead of searched for.
        var found = upgrade.shelved(song.videoId)
        if found == nil {
            found = await upgrade.lookAgain(song.videoId, playingDurationSec: playingSeconds.map { Int($0.rounded()) })
        }
        guard !Task.isCancelled else { return }
        Self.log(
            "second look for '\(song.title)' answered in \(TrackLog.ms(since: searched))ms: "
                + (found.map {
                    """
                    \($0.format.summary) from \($0.sourceConfigId ?? "\($0.origin)")
                    """
                } ?? "nothing better"),
            song)
        guard let found else {
            finish(song, phase: .unavailable)
            return
        }
        // Found or shelved under a higher ceiling (on Wi-Fi, before the listener left it): asked again
        // here, before it costs data, and again before the cut (Android `swapIn`).
        guard upgrade.permitsForPlayback(found) else {
            Self.log(
                """
                upgrade dropped: the quality ceiling no longer allows\
                 \(found.sourceConfigId ?? found.origin.rawValue)
                """,
                song)
            finish(song, phase: .unavailable)
            return
        }
        candidate = found
        // About to cut into the track: its length is the decoder's, waited for now if the search
        // started without it (before the audition opens, so the wait isn't charged to it).
        var decoded = playingSeconds
        if decoded == nil { decoded = await playingDuration(of: song, within: Self.decoderWait) }
        guard !Task.isCancelled else { return }
        // Everything that must still be true before the audio is cut (Android `swapPointFor`).
        guard isStillPlaying(song), !isPinned(song.videoId) else {
            // Proved nothing yet, but the answer is good: kept for a return visit.
            shelve(song, stream: found)
            return
        }
        // Too little track left to be worth the fetch, or to swap before a transition: kept for a
        // replay rather than spent on the last seconds (Android `UPGRADE_MIN_REMAINING_MS`).
        guard roomToSwap(length: decoded ?? player.engine.duration) else {
            Self.log("upgrade shelved: too near the end of the track to swap", song)
            shelve(song, stream: found)
            return
        }
        let tag = generation <= 1 ? "hifi" : "hifi-\(generation)"
        status = QualityUpgradeStatus(videoId: song.videoId, phase: .proving(found.format))
        upgrade.beginAudition(song.videoId)
        let reference = decoded ?? (player.engine.duration > 0 ? player.engine.duration : nil)
        // A clean slot first, as Android's audition does: `hifi` names a slot, and whatever an
        // earlier attempt (or session) left in it belongs to another candidate.
        let sources = player.sources
        let slotReady = await withDeadline(Self.proveTimeout) {
            await sources.emptyUpgradeSlot(for: song, stream: found, tag: tag)
            return true
        }
        guard !Task.isCancelled, isStillPlaying(song), slotReady == true else { return }
        // The copy's header and the bytes at the swap point, ahead of the proof and the swap
        // (Android warms a fixed megabyte from byte zero ahead of `auditionUpgrade`; see
        // `UpgradeWarm`). The copy is read from the playhead onward, so these are the swap's first
        // reads after the cut, and nothing else would fetch them before it. Under the proof's
        // deadline: a server trickling bytes just fast enough to dodge the idle timeout must not
        // hold the upgrade open for good.
        let engine = player.engine
        let warming = ContinuousClock.now
        let warmed = await withDeadline(Self.proveTimeout) { @Sendable () async -> WarmedHead? in
            let layout = await sources.warmUpgradeHead(for: song, stream: found, tag: tag)
            QualityUpgradeController.log(
                "upgrade warm: header "
                    + (layout.map { "of \($0.headerRange.upperBound) bytes" } ?? "unread (fixed opening)")
                    + " in \(TrackLog.ms(since: warming))ms", song)
            guard let layout, let reference else { return WarmedHead(layout: nil) }
            // Where the playhead is once the header is in, not before it: the window has to hold
            // the swap, and the swap lands wherever the playhead has got to.
            let position = await engine.position
            let window = await sources.warmUpgradeSwapPoint(
                for: song, stream: found, tag: tag, layout: layout, position: position, duration: reference)
            QualityUpgradeController.log(
                "upgrade warm: swap window " + (window.map { "[\($0.lowerBound), \($0.upperBound))" } ?? "none")
                    + " for \(String(format: "%.1f", position)) s, done at \(TrackLog.ms(since: warming))ms", song)
            return WarmedHead(layout: layout)
        }
        guard !Task.isCancelled, isStillPlaying(song) else { return }
        // Not even the header and a few seconds of audio in twenty seconds: a server that slow
        // can't keep the copy playing, so it's dropped now rather than stalling after the cut
        // (Android's audition drops a copy that doesn't buffer in time, for the same reason).
        guard let warmed else {
            upgrade.endAudition(song.videoId)
            TrackLog.w(
                "PlaybackPolicy",
                "upgrade dropped before it was heard: its opening didn't arrive in \(Self.proveTimeout)",
                about: song.videoId)
            finish(song, phase: .unavailable)
            return
        }
        let proving = ContinuousClock.now
        Self.log("upgrade audition: proving \(found.format.summary)", song)
        let proved = await proof(of: song, stream: found, tag: tag, against: reference)
        guard !Task.isCancelled, isStillPlaying(song) else { return }
        upgrade.endAudition(song.videoId)
        Self.log(
            "upgrade proof: " + (proved.map { "\(String(format: "%.1f", $0)) s long" } ?? "never opened")
                + """
                 against \(reference.map { String(format: "%.1f", $0) } ?? "?") s, in\
                 \(TrackLog.ms(since: proving))ms
                """,
            song)
        guard let proved, lengthsAgree(proved, reference) else {
            TrackLog.w(
                "PlaybackPolicy",
                """
                upgrade dropped before it was heard:\
                 \(proved.map { "\($0)s against \(reference ?? 0)s" } ?? "it didn't open as promised")
                """,
                about: song.videoId)
            finish(song, phase: .unavailable)
            return
        }
        // Never cut into a crossfade (the engine would bail the blend to a cut), nor the instant one
        // ends (Android waits before `swapPointFor`; here it is after the proof, so the proof's own
        // seconds count towards the grace).
        await waitOutCrossfade(for: song)
        guard !Task.isCancelled else { return }
        // The window was twelve seconds past the playhead when it was fetched; a slow fetch, a long
        // proof or a crossfade waited out moves the playhead into it or beyond. Warm again from
        // wherever it is now (bytes already on disk aren't fetched twice), and swap only once all of
        // it is on disk, as Android's audition buffers `UPGRADE_PREBUFFER_MS` past the moving
        // playhead before its verdict. The crossover then reads from disk, and a copy that
        // can't get there in time is let go unheard, not cut over to mid-song and stalled on.
        if let layout = warmed.layout, let reference, isStillPlaying(song) {
            let cache = player.sources.cache
            let key = AudioCacheKey(trackID: song.videoId, rendition: tag)
            let ready = await withDeadline(Self.proveTimeout) { @Sendable () async -> Bool? in
                let position = await engine.position
                guard
                    let window = await sources.warmUpgradeSwapPoint(
                        for: song, stream: found, tag: tag, layout: layout,
                        position: position, duration: reference),
                    let cache
                else { return true }
                let ranges = await cache.cachedRanges(of: key)
                return UpgradeWarm.covers(ranges, window)
            }
            guard !Task.isCancelled else { return }
            guard ready == true else {
                TrackLog.w(
                    "PlaybackPolicy",
                    """
                    upgrade dropped before it was heard: \(Int(UpgradeWarm.windowAfter)) s past the playhead\
                     weren't on disk\u{20}
                    """
                        + (ready == nil ? "within \(Self.proveTimeout)" : "after the warm"), about: song.videoId)
                finish(song, phase: .unavailable)
                return
            }
        }
        guard isStillPlaying(song), !isPinned(song.videoId) else {
            shelve(song, stream: found)
            return
        }
        // A blend that began during the hold: the proof is kept for next time rather than thrown away.
        guard !crossfadeReading().isRunning else {
            Self.log("upgrade shelved: a crossfade was still running", song)
            shelve(song, stream: found)
            return
        }
        // The proof and the warm take seconds: long enough for the ceiling to drop under them, or the
        // track to near its end (Android asks both again right before `replaceMediaItem`).
        guard upgrade.permitsForPlayback(found) else {
            Self.log(
                """
                upgrade dropped: the quality ceiling no longer allows\
                 \(found.sourceConfigId ?? found.origin.rawValue)
                """,
                song)
            finish(song, phase: .unavailable)
            return
        }
        guard roomToSwap(length: reference) else {
            Self.log("upgrade shelved: too near the end of the track to swap", song)
            shelve(song, stream: found)
            return
        }

        let previousTag = player.sources.renditionTag(for: song)
        let previousStream = player.sources.forcedStream(for: song)
        let sourceID = found.sourceConfigId
        let sourceURL = sourceID.flatMap { search?.sourceURL(for: $0) }
        let currentJob = jobID
        // The engine says how it landed: crossed over with no gap, or cut over (and its first audio).
        Self.log(
            "upgrade swap at \(String(format: "%.1f", player.engine.position)) s, "
                + "\(TrackLog.ms(since: warming))ms after the warm began", song)
        awaitingSwap = true
        let upgradeItemID = player.tryUpgrade(song, tag: tag, stream: found) { [weak self] in
            guard let self, self.jobID == currentJob, self.isStillPlaying(song), !self.isPinned(song.videoId),
                self.upgrade.permitsForPlayback(found)
            else { return false }
            return sourceID.flatMap { self.search?.sourceURL(for: $0) } == sourceURL
        }
        let verified = await watch(song, itemID: upgradeItemID, previousSeconds: reference)
        guard !Task.isCancelled, isStillPlaying(song) else { return }
        awaitingSwap = false
        candidate = nil
        guard verified, upgrade.permitsForPlayback(found), sourceID.flatMap({ search?.sourceURL(for: $0) }) == sourceURL
        else {
            TrackLog.w(
                "PlaybackPolicy", "upgrade reverted: the replacement didn't become ready at the expected length",
                about: song.videoId)
            if player.engine.currentItem?.id == upgradeItemID {
                upgrade.refuseUpgrades(song.videoId)
                player.reopenCurrent(onRendition: previousTag, stream: previousStream)
            }
            finish(song, phase: .unavailable)
            return
        }
        upgrade.force(song.videoId, stream: found)
        upgrade.unshelve(song.videoId)
        finish(song, phase: .upgraded(from: floor, format: found.format))
        TrackLog.d("PlaybackPolicy", "upgraded '\(song.title)' to \(found.format.summary)", about: song.videoId)
        // A lossy win while lossless was asked for: one more look, with this stream as the floor.
        if generation < 2, upgrade.continueAfterLossySwap(song.videoId) {
            await lookForBetterCopy(song, playing: found.format, generation: generation + 1, adoptCached: false)
        }
    }
}
