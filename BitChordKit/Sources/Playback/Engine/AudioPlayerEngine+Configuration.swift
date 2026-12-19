import AVFoundation
import BitChordCore
import Observation

extension AudioPlayerEngine {

    public struct Configuration {
        /// Makes each deck's audio processor (the AudioDSP chain). Nil plays unprocessed.
        public var audioProcessorFactory: PlaybackAudioProcessorFactory?
        /// Publish Now Playing, take remote commands and (iOS) manage the audio session. Off for
        /// previews and tests; the two overrides below still apply when it is off.
        public var integratesWithSystem: Bool
        public var nowPlayingPublisher: NowPlayingPublishing?
        public var remoteCommandCenter: RemoteCommandRegistering?
        /// Fetches lock-screen artwork.
        public var artworkSession: URLSession
        public var skipSilencePolicy: SkipSilencePolicy
        /// Decode each track ahead with `AVAssetReader` to find silent spans before the playhead
        /// reaches them. Off leaves skip silence to the tap's live detector alone.
        public var scansAheadForSilence: Bool
        /// How often ``position`` updates while playing.
        public var positionUpdateInterval: TimeInterval
        /// How often checkpoints, stats and Now Playing's elapsed time refresh while playing
        /// (Android's `PROGRESS_SAMPLE_MS`).
        public var sampleInterval: TimeInterval
        var clock: PlaybackClock = ContinuousPlaybackClock()

        public init(
            audioProcessorFactory: PlaybackAudioProcessorFactory? = nil,
            integratesWithSystem: Bool = true,
            nowPlayingPublisher: NowPlayingPublishing? = nil,
            remoteCommandCenter: RemoteCommandRegistering? = nil,
            artworkSession: URLSession = BitChordHTTP.session,
            skipSilencePolicy: SkipSilencePolicy = .standard,
            scansAheadForSilence: Bool = true,
            positionUpdateInterval: TimeInterval = 0.25,
            sampleInterval: TimeInterval = 5
        ) {
            self.audioProcessorFactory = audioProcessorFactory
            self.integratesWithSystem = integratesWithSystem
            self.nowPlayingPublisher = nowPlayingPublisher
            self.remoteCommandCenter = remoteCommandCenter
            self.artworkSession = artworkSession
            self.skipSilencePolicy = skipSilencePolicy
            self.scansAheadForSilence = scansAheadForSilence
            self.positionUpdateInterval = positionUpdateInterval
            self.sampleInterval = sampleInterval
        }
    }

    // MARK: - Settings

    /// Playback speed, 0.5×–2×, pitch preserved. Not applied to a deck mid-transition — an Automix
    /// beatmatch stacks its stretch on top of it, and writing the raw value over that would drop the
    /// incoming track back to its own tempo halfway through a blend — but applied as it finishes.
    public var rate: Float {
        get { storedRate }
        set { applyRate(newValue) }
    }

    /// Crossfade length in seconds, 0 (off) to 12.
    public var crossfadeDuration: TimeInterval {
        get { storedCrossfade }
        set { storedCrossfade = min(max(newValue, Self.crossfadeRange.lowerBound), Self.crossfadeRange.upperBound) }
    }

    /// Skip silent intros, outros and gaps of a second or more.
    public var skipSilence: Bool {
        get { storedSkipSilence }
        set {
            guard newValue != storedSkipSilence else { return }
            storedSkipSilence = newValue
            skipSilenceChanged()
        }
    }

    /// No transitions while true: a Listen Together party (every member would start the next song
    /// at a different moment), or a version swap that owns the standby deck. Also true, whatever it
    /// was set to, while ``replaceCurrent(with:)`` holds the standby deck.
    public var transitionsSuspended: Bool {
        get { storedTransitionsSuspended || tasks.swap != nil }
        set { storedTransitionsSuspended = newValue }
    }

    /// Replaces the artist line on the lock screen, e.g. with the current synced lyric ("♪ …"), as
    /// the Android notification did. Nil shows the artist.
    public var nowPlayingSubtitle: String? {
        get { storedSubtitle }
        set {
            guard newValue != storedSubtitle else { return }
            storedSubtitle = newValue
            publishNowPlaying()
        }
    }

    /// The item's animated covers for the lock screen (``NowPlayingAnimatedArtwork``): the app
    /// resolves its clips (Canvas on Wi-Fi terms; a square and a 3:4 tall one when the provider
    /// has both) and hands them in; the builder places each under the system's animated-artwork
    /// key its shape selects on iOS 26+, and changes of item clear them. Nothing
    /// here on Android — the engine over there publishes no animated artwork, so this is a
    /// deliberate iOS improvement.
    public var nowPlayingAnimatedArtworks: [NowPlayingAnimatedArtwork] {
        get { storedAnimatedArtworks }
        set {
            guard newValue != storedAnimatedArtworks else { return }
            storedAnimatedArtworks = newValue
            publishNowPlaying()
        }
    }

    /// Stops playback and releases the players, the system registrations and every background task.
    /// The engine is unusable afterwards.
    public func shutdown() {
        isShutDown = true
        checkpoint()
        cancelSwap()
        crossfade.release()
        tasks.cancelAll()
        skipSilenceState.cancelScans()
        deckA.invalidate()
        deckB.invalidate()
        remoteCommands?.deactivate()
        nowPlaying?.publish(nil)
        nowPlaying?.publishPlaybackState(isPlaying: false, hasItem: false)
        artwork.cancel()
    }

    func wire(_ deck: PlaybackDeck) {
        deck.onEvent = { [weak self] deck, event in self?.handle(event, from: deck) }
        deck.observePeriodically(every: configuration.positionUpdateInterval) { [weak self] deck in
            self?.positionTick(deck)
        }
    }

    /// Keep driving an in-flight fade (including its cancellation ramp) even if playback stalls.
    /// A normal gapless queue needs only the player's position observer.
    func updatePeriodicTasks() {
        guard !isShutDown else { return }
        if !isPlaying {
            tasks.sampler?.cancel()
            tasks.sampler = nil
        } else if tasks.sampler == nil {
            startSampler()
        }

        let hasSuccessor = upcomingItem != nil && upcomingItem?.id != currentItem?.id
        let canPlan = isPlaying && hasSuccessor && !transitionsSuspended && (automixEnabled || storedCrossfade > 0)
        if !automixEnabled || !hasSuccessor || transitionsSuspended { transitionWindowChanged(nil) }
        let needsTicker = crossfade.isTransitioning ? crossfade.needsTicks(playWhenReady: playWhenReady) : canPlan
        if needsTicker {
            if tasks.ticker == nil { startTicker() }
        } else {
            tasks.ticker?.cancel()
            tasks.ticker = nil
        }
    }

    /// The crossfade controller's clock: its phase decides how soon it wants to be asked again.
    private func startTicker() {
        tasks.ticker = Task { [weak self] in
            while !Task.isCancelled {
                let step: TimeInterval
                do {
                    guard let engine = self else { return }
                    step = engine.crossfade.tick()
                }
                try? await Task.sleep(for: .seconds(step))
            }
        }
    }

    /// The five-second sampler: checkpoints, stats, and a Now Playing refresh so the lock screen's
    /// extrapolated clock can't drift.
    private func startSampler() {
        let interval = configuration.sampleInterval
        tasks.sampler = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                guard !Task.isCancelled, let engine = self, engine.isPlaying else { return }
                engine.checkpoint()
                engine.sampleStats()
                engine.publishNowPlaying()
            }
        }
    }

    // MARK: - Transport

    /// Makes `item` current, at `start` seconds. `playWhenReady` nil keeps the current intent; pass
    /// false to restore a queue on launch without starting it. If `item` is the preloaded next
    /// item, it starts at once from the preloaded copy.
    public func load(_ item: PlayableItem, startingAt start: TimeInterval = 0, playWhenReady play: Bool? = nil) {
        cancelSwap()
        crossfade.onSkipRequested()
        if let play { setPlayWhenReady(play) }
        hasEnded = false
        if start <= 0, active.current?.item.id == currentItem?.id, let queued = active.queued,
            queued.item.id == item.id,
            let entry = active.advanceToQueued()
        {
            if playWhenReady {
                // Opened ahead isn't buffered: a playlist's item can still have nothing to play.
                awaitingFirstAudio = (item.id, .now)
                active.play()
                // What the player made of the preloaded copy a second in: an empty buffer, an item
                // not ready, or one that won't render look the same from here otherwise.
                let deck = active
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    guard deck.current === entry else { return }
                    PlaybackLog.debug(
                        deck.bufferReport(entry) + " (a second after a preloaded start)", about: entry.item.trackID)
                }
            } else {
                awaitingFirstAudio = nil
                active.pause()
            }
            itemBecameCurrent(entry.item, reason: .requested)
            entryBecameCurrent(entry)
            return
        }
        openItem(item, at: start, reason: .requested)
    }

    public func play() {
        guard let item = currentItem else { return }
        setPlayWhenReady(true)
        hasEnded = false
        // Parked after its retries ran out (offline, say): the last attempt emptied the deck, so
        // there is nothing to resume. Play opens it again where it stopped, with a fresh budget.
        if active.current == nil, !isLoadingItem {
            cancelSwap()
            openItem(item, at: position, reason: nil)
            return
        }
        active.play()
        crossfade.syncTransport()
        updatePlayingState()
        publishNowPlaying()
    }

    public func pause() {
        resumeAfterInterruption = false
        pausePlayback()
    }

    public func togglePlayPause() {
        if playWhenReady { pause() } else { play() }
    }

    /// Moves the playhead. Drops any crossfade in flight.
    public func seek(to time: TimeInterval) {
        guard currentItem != nil else { return }
        crossfade.onSeek()
        endLiveSkip()
        shortEnd = nil
        let upper = duration > 0 ? duration : max(time, 0)
        let target = min(max(time, 0), upper)
        position = target
        hasEnded = false
        // Sought mid-song as it was opened, this entry's clock would be off from the sound for the
        // rest of the track. Opened afresh it walks its frames first: a silent wait, once per item.
        if target > 0, let item = currentItem, let entry = active.current, entry.item.id == item.id,
            !entry.isPreciselyTimed
        {
            PlaybackLog.info(
                "\(item.id): reopening it precisely timed for a seek to \(String(format: "%.3f", target))s",
                about: item.trackID)
            cancelSwap()
            openItem(item, at: target, reason: nil)
            publishNowPlaying()
            checkpoint()
            return
        }
        let seeking = ContinuousClock.now
        active.seek(to: target) { [weak self] _ in
            guard let self else { return }
            self.position = self.active.position
            self.publishNowPlaying()
            self.logClock(
                "a seek to \(String(format: "%.3f", target))s, \(TrackLog.ms(since: seeking))ms after it was asked for",
                on: self.active)
        }
        publishNowPlaying()
        checkpoint()
    }

    /// Seeks by `delta` seconds from the current position.
    public func skip(by delta: TimeInterval) {
        seek(to: position + delta)
    }

    /// Goes to ``upcomingItem`` now, cutting any blend. Returns false when nothing follows.
    @discardableResult
    public func skipToNext() -> Bool {
        guard let next = upcomingItem else { return false }
        load(next)
        return true
    }

    /// Whether "previous" should restart the current track rather than go back one.
    public var restartsOnPrevious: Bool { position > Self.backRestartsAfter }
}
