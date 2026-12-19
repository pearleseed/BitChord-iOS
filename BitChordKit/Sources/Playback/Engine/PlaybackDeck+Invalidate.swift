import AVFoundation
import AudioCache
import BitChordCore

extension PlaybackDeck {

    func invalidate() {
        for observation in playerObservations { observation.invalidate() }
        playerObservations.removeAll()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        clear()
    }

    /// Calls `handler` every `interval` seconds of playback (and on start/stop/seek).
    func observePeriodically(every interval: TimeInterval, handler: @escaping @MainActor (PlaybackDeck) -> Void) {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: interval, preferredTimescale: 1_000),
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.holdIfRunningOut()
                handler(self)
            }
        }
    }

    // MARK: - Items

    /// Replaces everything on the deck with `entry`, positioned at `time`.
    func setCurrent(_ entry: DeckEntry, at time: TimeInterval) {
        detachAll()
        current = entry
        hasEnded = false
        failure = nil
        pendingSeek = nil
        forgetBuffering()
        watch(entry)
        if time > 0 {
            pendingSeek = time
            entry.playerItem.seek(
                to: CMTime(seconds: time, preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero
            ) { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.seekFinished(entry) } }
            }
        }
        player.insert(entry.playerItem, after: nil)
        applyVolume()
        updateActionAtItemEnd()
        if wantsToPlay { startPlayer() }
    }

    /// Starts the player on what it has: a track sounds as soon as its first samples decode, not
    /// once AVPlayer judges the buffer "likely to keep up", which on a fresh stream costs a second
    /// or more of silence after the bytes are already in. Waiting to minimise stalls stays on, so a
    /// stall (or a start with nothing buffered yet) waits and shows as buffering; what ends that
    /// wait is ``startIfBuffered()``, not AVPlayer's guess at the link.
    func startPlayer() {
        player.automaticallyWaitsToMinimizeStalling = true
        player.playImmediately(atRate: player.defaultRate > 0 ? player.defaultRate : 1)
    }

    /// Starts a deck that wants to play and is waiting for AVPlayer to judge its stream fast enough,
    /// once ``startBuffer`` (``resumeBuffer`` after a stall) is buffered at the playhead.
    ///
    /// Every byte the player reads comes through the cache's resource loader, and for such an asset
    /// AVPlayer's waiting to minimise stalls holds playback until it predicts the stream will play
    /// to its end without stalling — a prediction Apple's header says does not work through a
    /// resource loader. On a link slower than the stream's bitrate (a 192 kHz FLAC at 5.5 Mbps over
    /// 2.5 Mbps) that never comes, and the track sat silent with half a minute of it on disk.
    /// `playImmediately` plays what is there, and when that runs out the player stalls and waits
    /// again, showing as buffering, and this starts it once more: ExoPlayer's behaviour. A playlist
    /// (HLS) is left to AVPlayer, whose prediction holds for the segments it fetches itself.
    func startIfBuffered() {
        guard wantsToPlay, let entry = current, pendingSeek == nil, failure == nil, !entry.asset.isStreamingPlaylist,
            player.currentItem === entry.playerItem, entry.playerItem.status == .readyToPlay,
            player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
            player.reasonForWaitingToPlay == .toMinimizeStalls
                || player.reasonForWaitingToPlay == .evaluatingBufferingRate
        else { return }
        let now = entry.playerItem.currentTime()
        guard let end = Self.bufferedEnd(in: entry.playerItem.loadedTimeRanges.map(\.timeRangeValue), at: now) else {
            if !reportedNothingBuffered {
                reportedNothingBuffered = true
                PlaybackLog.debug(
                    bufferReport(entry) + " (waiting with nothing buffered at the playhead)", about: entry.item.trackID)
            }
            return
        }
        let ahead = end - (now.isNumeric ? now.seconds : 0)
        guard ahead >= (rebuffering ? Self.resumeBuffer : Self.startBuffer), end > (startedOnBufferEnd ?? -1) else {
            return
        }
        startedOnBufferEnd = end
        PlaybackLog.debug(
            "\(entry.item.id): starting on \(String(format: "%.1f", ahead))s buffered rather than waiting "
                + "for the stream to look fast enough" + (rebuffering ? " (after a stall)" : ""),
            about: entry.item.trackID)
        player.playImmediately(
            atRate: player.rate > 0 ? player.rate : (player.defaultRate > 0 ? player.defaultRate : 1))
    }

    /// A new entry, or a seek: nothing about the last one's stalls and starts carries over.
    func forgetBuffering() {
        rebuffering = false
        startedOnBufferEnd = nil
        reportedNothingBuffered = false
    }

    /// What the player makes of `entry`'s buffer, as one log line: what tells a start that waited
    /// on an empty buffer from one waiting on readiness or on a copy that won't render.
    func bufferReport(_ entry: DeckEntry) -> String {
        let item = entry.playerItem
        let status =
            switch item.status {
            case .readyToPlay: "ready"
            case .failed: "failed"
            default: "unknown"
            }
        let control =
            switch player.timeControlStatus {
            case .playing: "playing"
            case .paused: "paused"
            default: "waiting"
            }
        let loaded = item.loadedTimeRanges.map(\.timeRangeValue)
            .map { String(format: "%.1f-%.1fs", $0.start.seconds, $0.end.seconds) }.joined(separator: ", ")
        let timestamp = item.currentTime().isNumeric ? item.currentTime().seconds : 0
        var line =
            "\(entry.item.id) buffer: status=\(status) bufferEmpty=\(item.isPlaybackBufferEmpty) "
                + """
                likelyToKeepUp=\(item.isPlaybackLikelyToKeepUp) loaded=[\(loaded)]\
                 at=\(String(format: "%.1f", timestamp))s\u{20}
                """
            + "timeControl=\(control) onPlayer=\(player.currentItem === item)"
        if let reason = player.reasonForWaitingToPlay { line += " reason=\(reason.rawValue)" }
        if let error = item.error { line += " error=\(error)" }
        return line
    }

    /// Where the loaded range holding `time` ends, in seconds; nil when nothing is loaded there. A
    /// range starting a hair after `time` counts, for a playhead a seek left just short of it.
    static func bufferedEnd(in ranges: [CMTimeRange], at time: CMTime) -> TimeInterval? {
        let now = time.isNumeric ? time.seconds : 0
        return ranges.compactMap { range -> Double? in
            let start = range.start.seconds
            let end = range.end.seconds
            guard start.isFinite, end.isFinite, start <= now + 0.1, end > now else { return nil }
            return end
        }.max()
    }

    /// Queues `entry` to follow the current one gaplessly, replacing whatever was queued.
    func enqueue(_ entry: DeckEntry) {
        removeQueued()
        guard let current, player.canInsert(entry.playerItem, after: current.playerItem) else { return }
        queued = entry
        watch(entry)
        player.insert(entry.playerItem, after: current.playerItem)
        updateActionAtItemEnd()
    }

    func removeQueued() {
        guard let queued else { return }
        self.queued = nil
        unwatch(queued)
        player.remove(queued.playerItem)
        updateActionAtItemEnd()
    }

    /// Stops this deck going on to its queued entry, leaving the item on the player. Within seconds of
    /// its current item's end the queue player has started on the next, and taking it off then cuts
    /// the sound for 100 to 200 ms (measured on macOS, on FLAC and AAC). A crossfade's handoff comes
    /// just there, with the outgoing track still at full volume. The item goes when the deck retires.
    func stopAdvancingToQueued() {
        guard let queued else { return }
        self.queued = nil
        unwatch(queued)
        updateActionAtItemEnd()
    }

    /// Moves onto the queued entry now (a skip to the preloaded next track, or the sleep timer's
    /// paused advance). Returns the new current entry.
    @discardableResult
    func advanceToQueued() -> DeckEntry? {
        guard let next = queued, let previous = current else { return nil }
        queued = nil
        current = next
        hasEnded = false
        pendingSeek = nil
        forgetBuffering()
        unwatch(previous)
        player.advanceToNextItem()
        if player.currentItem !== next.playerItem {
            // The queue player refused (the item failed while waiting): put it in by hand.
            player.removeAllItems()
            player.insert(next.playerItem, after: nil)
            applyVolume()
        }
        updateActionAtItemEnd()
        if wantsToPlay { startPlayer() }
        return next
    }

    /// Empties the deck.
    func clear() {
        fadingThroughTap = false
        detachAll()
        current = nil
        hasEnded = false
        failure = nil
        pendingSeek = nil
        resetPreroll()
    }
}
