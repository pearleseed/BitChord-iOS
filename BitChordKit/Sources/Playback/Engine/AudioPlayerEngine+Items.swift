import AVFoundation
import AudioCache
import AudioDSP
import BitChordCore
import PlaybackPolicy

extension AudioPlayerEngine {
    // MARK: - Opening items

    /// Opens `item` on the session deck at `start`. `reason` nil is a retry of the same item
    /// (no announcement, and the retry budget carries over).
    func openItem(
        _ item: PlayableItem, at start: TimeInterval, reason: ItemChangeReason?, source: PlayableItem.Source? = nil
    ) {
        loadGeneration += 1
        let generation = loadGeneration
        // The item's own preload, still opening it (a skip or a track end that came first): the load
        // joins that open before the preload lets go of it. Cancelled first, the preload was its only
        // waiter, so the resolve under way was thrown away and started again from nothing.
        let joined = source == nil ? openingAudio[item.id].flatMap { $0.join() ? $0 : nil } : nil
        loadTask?.cancel()
        preloadTask?.cancel()
        active.clear()
        position = start
        isLoadingItem = true
        // Timed only when it is meant to play (a paused restore would time the listener), and a
        // retry (nil reason) keeps the original clock: first audio is measured from the tap.
        if !playWhenReady {
            awaitingFirstAudio = nil
        } else if reason != nil || awaitingFirstAudio?.itemID != item.id {
            awaitingFirstAudio = (item.id, .now)
        }
        if let reason {
            itemBecameCurrent(item, reason: reason)
        } else {
            currentItem = item
            recovery.itemBecameCurrent(item.id)
            publishNowPlaying()
        }
        updatePlayingState()
        let deck = active
        loadTask = Task { [weak self] in
            guard let self else {
                joined?.leave()
                return
            }
            do {
                let opening = ContinuousClock.now
                let entry = try await self.makeEntry(
                    for: item, on: deck, source: source, joined: joined, preciselyTimed: start > 0)
                guard generation == self.loadGeneration, deck === self.active else { return }
                let opened = TrackLog.ms(since: opening)
                var timestamp = start
                if self.skipSilence, start <= 0.05, let lead = await self.leadingSkipTarget(for: item.id) {
                    timestamp = lead
                }
                PlaybackLog.debug(
                    "\(item.id) opened in \(opened)ms (source and tracks); starting at \(timestamp)s",
                    about: item.trackID)
                guard generation == self.loadGeneration, deck === self.active else { return }
                deck.rate = self.rate
                deck.volume = 1
                #if os(iOS)
                    // Rate first, then play: on a USB DAC the session's rate is the DAC's, and asking
                    // once the deck plays would re-clock it under the track's opening.
                    self.audioSession?.trackSampleRate = entry.trackFormat.sampleRate
                #endif
                if self.playWhenReady { deck.play() } else { deck.pause() }
                deck.setCurrent(entry, at: timestamp)
                self.position = timestamp
                self.isLoadingItem = false
                self.entryBecameCurrent(entry)
            } catch is CancellationError {
                return
            } catch {
                guard generation == self.loadGeneration else { return }
                self.isLoadingItem = false
                self.updatePlayingState()
                self.handleFailure(itemID: item.id, error: error)
            }
        }
    }

    /// Builds the `AVPlayerItem` for `item` on `deck`, with its tap when the item's content and
    /// the DSP chain call for one (see ``desiredSignalPath(for:on:)``).
    /// `preciselyTimed` for an entry that will be sought mid-song straight away.
    func makeEntry(
        for item: PlayableItem, on deck: PlaybackDeck, source: PlayableItem.Source? = nil,
        joined: AudioOpenFlight? = nil, preciselyTimed: Bool = false
    ) async throws -> DeckEntry {
        let opened = try await openAudio(for: item, source: source, joined: joined)
        try Task.checkCancellation()
        // An HLS asset has no asset-level tracks (they live on the player item's variants), so an
        // empty list only means "no audio" for a non-playlist asset.
        var asset = opened.asset
        var track = try await asset.loadTracks(withMediaType: .audio).first
        guard track != nil || asset.isStreamingPlaylist else { throw PlaybackSourceError.noAudioTrack }
        var isPrecise = asset.isStreamingPlaylist
        if !isPrecise { isPrecise = (try? await asset.load(.providesPreciseDurationAndTiming)) == true }
        if preciselyTimed, !isPrecise {
            asset = AudioStreamCache.preciselyTimed(asset)
            track = try await asset.loadTracks(withMediaType: .audio).first
            isPrecise = true
        }
        let format = if let track { await AudioTrackFormat.load(track) } else { AudioTrackFormat() }
        try Task.checkCancellation()
        let playerItem = AVPlayerItem(asset: asset)
        // Speed changes keep the pitch; spectral is the algorithm meant for music.
        playerItem.audioTimePitchAlgorithm = .spectral
        let entry = DeckEntry(
            item: item,
            playerItem: playerItem,
            asset: asset,
            audioTrack: track,
            trackFormat: format,
            loudnessDb: opened.loudnessDb ?? item.loudnessDb,
            declaredFormat: opened.settlesFormat ? opened.declaredFormat : opened.declaredFormat ?? item.declaredFormat
        )
        entry.isPreciselyTimed = isPrecise
        if entry.content == .dolbyAtmos {
            // Let the system render the object mix spatially (multichannel out over HDMI/AirPlay,
            // head-tracked on AirPods) rather than folding it to stereo first.
            playerItem.allowedAudioSpatializationFormats = .monoStereoAndMultichannel
        }
        applySignalPath(to: entry, on: deck)
        if skipSilence {
            startSilenceScan(for: item, asset: opened.asset)
            applySilenceMap(to: entry)
        }
        return entry
    }

    /// Where `entry`'s audio should go as things stand. Atmos never gets a tap; lossless gets one
    /// only while the DSP chain would change it; everything else is processed (the tap also feeds
    /// the live silence detector).
    func desiredSignalPath(for entry: DeckEntry, on deck: PlaybackDeck) -> PlaybackSignalPath {
        switch entry.content {
        case .dolbyAtmos:
            return .spatialPassthrough
        case .lossless:
            let alters = deck.binding.processor?.altersSignal(for: entry.item, loudnessDb: entry.loudnessDb) ?? false
            return alters ? .processed : .bitTransparent
        case .lossy:
            return .processed
        }
    }

    func applySignalPath(to entry: DeckEntry, on deck: PlaybackDeck) {
        let wanted = desiredSignalPath(for: entry, on: deck)
        let policy = configuration.skipSilencePolicy
        let path = entry.apply(
            wanted,
            context: TapContext(
                item: entry.item,
                loudnessDb: entry.loudnessDb,
                binding: deck.binding,
                silence: LiveSilenceDetector(threshold: policy.thresholdLevel)
            ))
        if path == .unprocessed {
            PlaybackLog.warning(
                "no processing tap for \(entry.item.id); playing unprocessed", about: entry.item.trackID)
        } else if path != .processed {
            PlaybackLog.debug("\(entry.item.id) plays with no tap (\(path))", about: entry.item.trackID)
        }
    }

    /// Opens (or reuses) the asset behind `item`. The same asset backs the preloaded gapless copy
    /// and the crossfade's standby copy, so the source is resolved once — also when the second
    /// caller arrives while the first is still opening: it waits on that open (see
    /// ``AudioOpenFlight``). An explicit `source` (a recovery's) is always opened on its own.
    /// `joined` is a flight the caller already joined, its place as a waiter taken over here.
    func openAudio(
        for item: PlayableItem, source: PlayableItem.Source?, joined: AudioOpenFlight? = nil
    ) async throws
        -> OpenedAudio
    {
        if source == nil, let cached = openedAudio[item.id] {
            joined?.leave()
            return cached
        }
        let flight: AudioOpenFlight
        if let joined {
            flight = joined
        } else if source == nil, let running = openingAudio[item.id], running.join() {
            flight = running
        } else {
            let opening = source ?? item.source
            flight = AudioOpenFlight { try await opening.open() }
            if source == nil { openingAudio[item.id] = flight }
        }
        // A failed or abandoned open must not be joined by the next caller, which would be handed
        // the same error without ever trying.
        defer { if openingAudio[item.id] === flight { openingAudio[item.id] = nil } }
        let opened = try await withTaskCancellationHandler {
            try await flight.task.value
        } onCancel: {
            flight.leave()
        }
        openedAudio[item.id] = opened
        pruneCaches()
        return opened
    }

    /// Keeps assets and silence maps only for items still in play.
    func pruneCaches() {
        var keep: Set<String> = []
        if let id = currentItem?.id { keep.insert(id) }
        if let id = upcomingItem?.id { keep.insert(id) }
        if let id = crossfade.armedIncomingID { keep.insert(id) }
        for entry in [active.current, active.queued, standby.current].compactMap({ $0 }) { keep.insert(entry.item.id) }
        if openedAudio.count > 4 {
            for key in openedAudio.keys where !keep.contains(key) { openedAudio[key] = nil }
        }
        if silenceMaps.count > 16 {
            for key in silenceMaps.keys where !keep.contains(key) { silenceMaps[key] = nil }
        }
        for (key, task) in silenceScans where !keep.contains(key) {
            task.cancel()
            silenceScans[key] = nil
        }
    }
}
