import AVFoundation
import AudioCache
import BitChordCore

extension PlaybackDeck {

    // MARK: - Preroll

    /// Primes the paused deck's render pipeline at its position once the item is ready, so that
    /// ``play()`` makes sound at once. Without it, starting a player that has never rendered takes
    /// about half a second on the first buffers — at the head of a crossfade that is half a second of
    /// the incoming track arriving late, measured off its own position, and a fade that reaches the
    /// outgoing track's end before it has reached full volume.
    func preroll() {
        wantsPreroll = true
        attemptPreroll()
    }

    func attemptPreroll() {
        guard wantsPreroll, !prerolling, !prerolled, !wantsToPlay, pendingSeek == nil,
            let entry = current, entry.playerItem.status == .readyToPlay, player.status == .readyToPlay
        else { return }
        prerolling = true
        let rate = player.defaultRate > 0 ? player.defaultRate : 1
        player.preroll(atRate: rate) { [weak self] finished in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.prerolling, self.current === entry else { return }
                    self.prerolling = false
                    self.prerolled = finished
                    if !finished, self.wantsPreroll, !self.retriedPreroll {
                        self.retriedPreroll = true
                        self.attemptPreroll()
                    }
                }
            }
        }
    }

    func resetPreroll() {
        if prerolling { player.cancelPendingPrerolls() }
        wantsPreroll = false
        prerolling = false
        prerolled = false
        retriedPreroll = false
    }

    func detachAll() {
        if let current { unwatch(current) }
        if let queued { unwatch(queued) }
        queued = nil
        player.removeAllItems()
    }

    /// Puts the deck back in the drawer: emptied, at full volume, on the listener's rate, filter
    /// open. The volume matters as much as the emptying — a deck left at the gain it faded out on is
    /// the next transition's *incoming* deck, and would arrive already turned down.
    func retire(rate: Float) {
        wantsToPlay = false
        player.pause()
        player.automaticallyWaitsToMinimizeStalling = true
        clear()
        volume = 1
        self.rate = rate
        setTransitionFilter(.open)
    }

    var volume: Float {
        get { storedVolume }
        set {
            storedVolume = newValue
            applyVolume()
        }
    }

    var rate: Float {
        get { player.defaultRate }
        set {
            guard player.defaultRate != newValue || (player.rate != 0 && player.rate != newValue) else { return }
            player.defaultRate = newValue
            if player.rate != 0 { player.rate = newValue }
        }
    }

    var playWhenReady: Bool {
        get { wantsToPlay }
        set { newValue ? play() : pause() }
    }

    func play() {
        wantsToPlay = true
        prerolling = false
        guard current != nil, !isHeldForBytes else { return }
        if hasEnded {
            hasEnded = false
            seek(to: 0)
        }
        startPlayer()
    }

    func scheduleMix(with outgoing: TransitionDeck, at position: TimeInterval) -> Bool {
        guard let other = outgoing as? PlaybackDeck else { return false }
        return start(inStepWith: other, at: position, margin: AudioPlayerEngine.swapSyncMargin)
    }

    /// Starts this paused, prerolled deck from where it stands so that it is heard at the moment
    /// `other`'s item is heard at `otherTime`. The start is scheduled on the host clock both players
    /// run against (AVPlayer's synchronized start), not timed off a guess at how long a player takes
    /// to sound, which differs with the DSP tap and the route. False, with nothing started, for a
    /// playlist (which can't be started that way), before `other` has a timebase, or with under
    /// `margin` seconds to schedule in.
    func start(inStepWith other: PlaybackDeck, at otherTime: TimeInterval, margin: TimeInterval) -> Bool {
        // Both items need a timebase: the other's to say when it gets there, this one's for the
        // scheduled start itself.
        guard let entry = current, !entry.asset.isStreamingPlaylist, entry.playerItem.timebase != nil,
            let timebase = other.current?.playerItem.timebase
        else { return false }
        // The timebase's rate is the other deck's real speed, so `wait` is in wall seconds.
        let rate = CMTimebaseGetRate(timebase)
        let hostNow = CMClockGetTime(CMClockGetHostTimeClock())
        let wait = (otherTime - CMTimebaseGetTime(timebase).seconds) / rate
        guard rate > 0, player.defaultRate > 0, wait >= margin else { return false }
        wantsToPlay = true
        prerolling = false
        // Required for a synchronized start (AVPlayer raises otherwise); back on with the next play().
        player.automaticallyWaitsToMinimizeStalling = false
        player.setRate(
            player.defaultRate, time: .invalid,
            atHostTime: CMTimeAdd(hostNow, CMTime(seconds: wait, preferredTimescale: 1_000_000_000)))
        return true
    }

    func pause() {
        wantsToPlay = false
        stopHolding()
        player.pause()
    }

    func seek(to time: TimeInterval, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard let entry = current else { return }
        hasEnded = false
        pendingSeek = time
        forgetBuffering()
        if isHeldForBytes {
            stopHolding()
            startPlayer()
        }
        player.seek(
            to: CMTime(seconds: max(time, 0), preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero
        ) { [weak self] finished in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.seekFinished(entry)
                    completion?(finished)
                }
            }
        }
    }

    func seekFinished(_ entry: DeckEntry) {
        guard current === entry else { return }
        pendingSeek = nil
        attemptPreroll()
        startIfBuffered()
        resumeIfBytesArrived()
    }

    /// Stops the player at the end of what it has until more arrives.
    ///
    /// AVFoundation knows a fragmented file only as far as the fragments it has read. Played
    /// up to the last of them with the next not in yet, an item has been seen to report it played to
    /// its end rather than stall, and to know no more of the file even once all of it was on disk (a
    /// new asset does), so the track was gone at the first segment a slow link took longer than the
    /// music to deliver. Android's player has the playlist's length and just buffers.
    ///
    /// So nothing here relies on what a stopped player reports, or on it reading on. The bytes are
    /// fetched into the cache regardless, and then either the player has seen them, or the engine
    /// opens the item afresh over them (``DeckEvent/bytesArrivedWhileHeld(_:)``). A link that fails
    /// or brings nothing fails the item into the usual recovery. A hold always ends in one of those.
    func holdForBytes() {
        guard wantsToPlay, !isHeldForBytes, let entry = current else { return }
        let timestamp = position
        let length = entry.duration ?? 0
        isHeldForBytes = true
        player.pause()
        PlaybackLog.info(
            "\(entry.item.id): stopped at \(String(format: "%.1f", timestamp))s of \(String(format: "%.1f", length))s, "
                + "the end of what has arrived [\(entry.loadedDescription)]; fetching more", about: entry.item.trackID)
        holdTask = Task { [weak self] in
            do {
                try await AudioStreamCache.fetchAhead(
                    of: entry.asset, at: timestamp, of: length, ahead: Self.fetchAhead, stallLimit: Self.stallLimit)
                // A player that did read on says so now (`resumeIfBytesArrived`), with no reopen.
                try await Task.sleep(for: .milliseconds(500))
            } catch {
                guard !Task.isCancelled, let self, self.current === entry, self.isHeldForBytes else { return }
                PlaybackLog.warning(
                    "\(entry.item.id): stopped at \(String(format: "%.1f", timestamp))s and the rest isn't coming",
                    about: entry.item.trackID, error: error)
                self.stopHolding()
                self.failed(entry, error)
                return
            }
            guard let self, self.current === entry, self.isHeldForBytes else { return }
            self.onEvent?(self, .bytesArrivedWhileHeld(entry))
        }
    }

    /// Lets go of a hold that opening the item afresh can't help: it plays what it has to whatever
    /// end AVFoundation sees, and isn't held again.
    func letGo(of entry: DeckEntry) {
        entry.holdsForBytes = false
        guard entry === current, isHeldForBytes else { return }
        stopHolding()
        startPlayer()
    }

    func holdIfRunningOut() {
        guard !isHeldForBytes, pendingSeek == nil, let entry = current, entry.holdsForBytes, entry.isStillArriving,
            entry.playerItem.status == .readyToPlay, player.timeControlStatus == .playing,
            loadedAhead(of: entry) < Self.holdMargin
        else { return }
        holdForBytes()
    }

    func resumeIfBytesArrived() {
        guard isHeldForBytes, pendingSeek == nil, let entry = current, loadedAhead(of: entry) >= Self.resumeAhead else {
            return
        }
        PlaybackLog.info(
            """
            \(entry.item.id): more has arrived [\(entry.loadedDescription)]; playing on from\
             \(String(format: "%.1f", position))s
            """,
            about: entry.item.trackID)
        stopHolding()
        startPlayer()
    }

    func stopHolding() {
        holdTask?.cancel()
        holdTask = nil
        isHeldForBytes = false
    }

    /// Seconds loaded past the playhead; 0 when nothing is loaded there.
    private func loadedAhead(of entry: DeckEntry) -> TimeInterval {
        let now = entry.playerItem.currentTime().seconds
        return entry.playerItem.loadedTimeRanges.map(\.timeRangeValue).compactMap { range -> TimeInterval? in
            let end = range.end.seconds
            return range.start.seconds <= now + 0.1 && end > now ? end - now : nil
        }.max() ?? 0
    }

    var position: TimeInterval {
        if let pendingSeek { return pendingSeek }
        guard current != nil else { return 0 }
        let time = player.currentTime()
        return time.isNumeric && time.seconds.isFinite ? max(time.seconds, 0) : 0
    }

    var knownDuration: TimeInterval? { current?.duration }

    var isPlaying: Bool { player.timeControlStatus == .playing }

    var isWaiting: Bool { isHeldForBytes || player.timeControlStatus == .waitingToPlayAtSpecifiedRate }

    /// Loaded and buffered enough at its position to start at once — what arming waits for.
    var isReadyToPlay: Bool {
        guard let entry = current, pendingSeek == nil, failure == nil else { return false }
        let item = entry.playerItem
        guard item.status == .readyToPlay, item.isPlaybackLikelyToKeepUp || item.isPlaybackBufferFull else {
            return false
        }
        return !wantsPreroll || prerolled
    }

    /// Nothing loaded, or what was loaded failed (Media3's `STATE_IDLE`).
    var isIdle: Bool { current == nil || failure != nil }

    func setTransitionFilter(_ cutoffs: TransitionFilterCutoffs) {
        guard cutoffs != filter else { return }
        filter = cutoffs
        binding.processor?.setTransitionFilter(cutoffs)
    }

    var transitionFilter: TransitionFilterCutoffs { filter }

    func updateActionAtItemEnd() {
        player.actionAtItemEnd = advancesAutomatically && queued != nil ? .advance : .pause
    }
}
