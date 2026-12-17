import AudioCache
import AudioDSP
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Replay

extension PlayerController {

    // MARK: - What the UI reads

    var queueState: PlaybackQueueState { queue.state }
    var currentSong: Song? { queue.currentSong }
    var currentIndex: Int { queue.state.currentIndex }
    var songs: [Song] { queue.state.songs }
    var hasNext: Bool { queue.state.hasNext }
    var hasPrevious: Bool { queue.state.hasPrevious }
    var isPlaying: Bool { engine.isPlaying }
    /// What the play/pause button shows: true while buffering towards play.
    var playWhenReady: Bool { engine.playWhenReady }
    var isBuffering: Bool { engine.isBuffering }
    /// Seconds into the current track. Read it only where a scrubber is drawn: it changes four
    /// times a second.
    var position: TimeInterval { engine.position }
    /// The decoder's length once known, else the catalogue's; 0 when unknown.
    var duration: TimeInterval {
        if engine.duration > 0 { return engine.duration }
        return TimeInterval(currentSong?.durationMillis ?? 0) / 1_000
    }
    var shuffleEnabled: Bool { queue.state.shuffleEnabled }
    var repeatMode: RepeatMode { queue.state.repeatMode }
    var isAutoplayEnabled: Bool { queue.isAutoplayEnabled }
    /// A Listen Together host holds the controls.
    var controlsLocked: Bool { queue.controlsLocked }
    var queueUndo: QueueUndoToken? { queue.undoToken }
    var sections: QueueSections {
        QueueSections(
            queue: queue.state.songs, currentIndex: queue.state.currentIndex, showHistory: settings.showQueueHistory)
    }

    /// The caption above the artwork: "Played by …", "Playing … Radio", "Playing from …".
    var playingFrom: PlaybackOrigin? {
        guard let song = currentSong else { return nil }
        return PlaybackOrigin.of(song, playedBy: playedBy?(song), queueLabel: queue.queueLabel)
    }

    /// Where tapping "Playing from" goes back to.
    var playingFromSource: QueueSource? { queue.playingFrom }

    /// The source's own claim about the stream (codec, bitrate, sample rate).
    var streamFormat: StreamFormat? { currentStream?.format }
    /// Who supplied the copy playing when nothing resolved for it: YouTube, for its own copy whole
    /// off the disk. A source's copy on disk doesn't record which source it came from.
    var sourceOnDisk: String? {
        guard let song = currentSong, sources.playingFromCache(for: song.videoId),
            sources.playingCacheKey(for: song.videoId) == .youtube(videoId: song.videoId)
        else { return nil }
        return "YouTube"
    }
    /// What the decoder and access log measured (stats for nerds).
    var stats: PlaybackStats? { engine.stats }
    /// How the audio reaches the output: through the DSP tap, bit-transparent, or passed through
    /// for spatial rendering.
    var signalPath: PlaybackSignalPath? { engine.signalPath }
    var sleepTimer: SleepTimerState? { engine.sleepTimer }
    var speed: Float { engine.rate }
    var isTransitioning: Bool { engine.isTransitioning }
    /// Where Automix's analysis of the playing pair stands (analysing / analysed / failed…) and
    /// what the planner decided, for stats for nerds. Nil until Automix is first asked.
    var automixPair: AutomixPairStatus? {
        guard let pair = automix?.pairStatus, pair.currentId == currentSong?.videoId else { return nil }
        return pair
    }
    /// The Automix window on the scrubber (fractions of the track), once both sides are measured.
    var transitionWindow: TransitionWindow? { engine.transitionWindow }
    /// The playing track's quality upgrade, for the Now Playing badge ("Upgrading quality"). Nil
    /// when nothing is being or was upgraded for it.
    var qualityUpgrade: QualityUpgradeStatus? {
        guard let status = qualityUpgrades?.status, status.videoId == currentSong?.videoId else { return nil }
        return status
    }
    var isSmartMixInProgress: Bool { engine.isSmartMixInProgress }
    /// Live snapshot of the current or just-settled deck handoff.
    var transitionHandoff: TransitionHandoff? { engine.transitionHandoff }
    /// Preview waveform for the active or upcoming Automix pair, scoped so stale tracks never leak
    /// without subscribing callers to 33 Hz `transitionHandoff` progress ticks.
    var automixPreview: AutomixMixPreview? {
        guard settings.smartFadeEnabled, let preview = automix?.mixPreview, let currentID = currentSong?.videoId
        else { return nil }
        if preview.outgoingTrackID == currentID { return preview }
        if engine.isTransitioning, preview.incomingTrackID == currentID { return preview }
        return nil
    }

    var pipelineStatus: PipelineStatus {
        guard currentSong != nil, engine.currentItem != nil else { return .idle }
        if let error = engine.lastError, !engine.isPlaying, engine.lastError?.itemID == engine.currentItem?.id {
            return .failed(error.message)
        }
        if engine.hasEnded { return .ended }
        if engine.isPlaying { return .playing }
        if engine.isBuffering { return currentStream == nil && !isLocalItem ? .resolving : .buffering }
        return .paused
    }

    private var isLocalItem: Bool {
        guard let song = currentSong else { return false }
        return PlaybackSourceFactory.localFileURL(of: song) != nil || sources.savedFile(song) != nil
    }

    /// The like status of `song` (the current track by default), as this device last knew it.
    func likeStatus(of song: Song? = nil) -> LikeStatus {
        guard let song = song ?? currentSong else { return .indifferent }
        return likeState.status(for: song.videoId) ?? .indifferent
    }

    // MARK: - Starting playback

    /// Drops unsupported or truncated local files before they can enter the playback queue.
    private func filterQueueable(
        _ songs: [Song], startAt index: Int? = nil
    ) -> (songs: [Song], startAt: Int, rejected: Bool) {
        var eligible: [Song] = []
        eligible.reserveCapacity(songs.count)
        var mappedIndex = index ?? 0
        var firstRejectionMessage: String?
        var tappedRejected = false

        for (offset, song) in songs.enumerated() {
            if let rejection = sources.localPlaybackRejection(for: song) {
                if firstRejectionMessage == nil { firstRejectionMessage = rejection.userMessage }
                if offset == index { tappedRejected = true }
                TrackLog.w(
                    PlaybackSourceFactory.logCategory,
                    "rejected local track '\(song.title)' before queueing: \(rejection)",
                    about: song.videoId)
                continue
            }
            if offset == index { mappedIndex = eligible.count }
            eligible.append(song)
        }

        guard let message = firstRejectionMessage else {
            return (songs, index ?? 0, false)
        }
        notice = QueueNotice(message: message, symbol: AppSymbol.error)
        if tappedRejected || eligible.isEmpty {
            return ([], 0, true)
        }
        return (eligible, mappedIndex, false)
    }

    private func commitPlay(
        _ songs: [Song],
        startAt index: Int,
        source: QueueSource?,
        continuation: QueueContinuation.Source?
    ) -> QueueEditResult {
        let result: QueueEditResult
        if let source {
            result = queue.playFrom(songs, index: index, source: source, continuation: continuation)
        } else {
            result = queue.play(songs, index: index, continuation: continuation)
        }
        announce(result)
        return result
    }

    /// Plays `songs` (an album, playlist, artist's songs, history…) from `startAt`, with the rest of
    /// the list around it as context. `source` names where it was started, for "Playing from".
    @discardableResult
    func play(
        _ songs: [Song],
        startAt index: Int = 0,
        source: QueueSource? = nil,
        continuation: QueueContinuation.Source? = nil
    ) -> QueueEditResult {
        noteUserPlaybackCommand()
        let filtered = filterQueueable(songs, startAt: index)
        if filtered.rejected { return .ignored }
        return commitPlay(filtered.songs, startAt: filtered.startAt, source: source, continuation: continuation)
    }

    /// A song picked on its own (a search hit, a home card, a shared link): it plays, the user's
    /// queue follows, and AutoPlay carries on from it.
    @discardableResult
    func playSong(_ song: Song, source: QueueSource) -> QueueEditResult {
        noteUserPlaybackCommand()
        if let rejection = sources.localPlaybackRejection(for: song) {
            TrackLog.w(
                PlaybackSourceFactory.logCategory,
                "rejected local track '\(song.title)' before queueing: \(rejection)",
                about: song.videoId)
            notice = QueueNotice(message: rejection.userMessage, symbol: AppSymbol.error)
            return .ignored
        }
        let result = queue.playSong(song, source: source)
        announce(result)
        return result
    }

    /// The Shuffle button on an album or playlist page: the list plays shuffled, from a random track.
    @discardableResult
    func shufflePlay(
        _ songs: [Song],
        source: QueueSource? = nil,
        continuation: QueueContinuation.Source? = nil
    ) -> QueueEditResult {
        guard !songs.isEmpty else { return .ignored }
        noteUserPlaybackCommand()
        let filtered = filterQueueable(songs)
        guard !filtered.rejected, !filtered.songs.isEmpty else { return .ignored }
        queue.enableShuffleForNextQueue()
        return commitPlay(
            filtered.songs, startAt: Int.random(in: filtered.songs.indices), source: source, continuation: continuation)
    }

    /// "Start radio": replaces the queue with YouTube Music's radio for `song`.
    @discardableResult
    func startRadio(from song: Song) async -> RadioStartResult {
        noteUserPlaybackCommand()
        let result = await queue.startRadio(from: song)
        switch result {
        case .started(let name): notice = QueueNotice(message: L10n.radioStarted(name), symbol: AppSymbol.radio)
        case .failed: notice = QueueNotice(message: L10n.couldntLoadTracks, symbol: AppSymbol.error)
        case .refusedByHost: notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
        case .superseded, .unavailable: break
        }
        return result
    }

    // MARK: - Queue edits

    @discardableResult
    func playNext(_ songs: [Song]) -> QueueEditResult {
        noteUserPlaybackCommand()
        let filtered = filterQueueable(songs)
        if filtered.rejected { return .ignored }
        let eligible = filtered.songs
        let result = eligible.count == 1 ? queue.playNext(eligible[0]) : queue.queueSongs(eligible, next: true)
        announce(result, next: true)
        return result
    }

    @discardableResult
    func addToQueue(_ songs: [Song]) -> QueueEditResult {
        noteUserPlaybackCommand()
        let filtered = filterQueueable(songs)
        if filtered.rejected { return .ignored }
        let eligible = filtered.songs
        let result = eligible.count == 1 ? queue.addToQueue(eligible[0]) : queue.queueSongs(eligible, next: false)
        announce(result, next: false)
        return result
    }

    /// A swipe on a song row: play next or add to queue, per the swipe setting.
    @discardableResult
    func queueFromSwipe(_ song: Song) -> QueueEditResult {
        noteUserPlaybackCommand()
        if let rejection = sources.localPlaybackRejection(for: song) {
            TrackLog.w(
                PlaybackSourceFactory.logCategory,
                "rejected local track '\(song.title)' before queueing: \(rejection)",
                about: song.videoId)
            notice = QueueNotice(message: rejection.userMessage, symbol: AppSymbol.error)
            return .ignored
        }
        let result = queue.queueFromSwipe(song)
        announce(result, next: settings.swipeToPlayNext)
        return result
    }

    @discardableResult
    func jump(to index: Int) -> QueueEditResult {
        noteUserPlaybackCommand()
        return refusalNotice(queue.jump(to: index))
    }

    @discardableResult
    func move(from: Int, to destination: Int) -> QueueEditResult {
        noteUserPlaybackCommand()
        return refusalNotice(queue.moveInQueue(from: from, to: destination))
    }

    @discardableResult
    func remove(at index: Int) -> QueueEditResult {
        noteUserPlaybackCommand()
        return refusalNotice(queue.removeFromQueue(at: index))
    }

    @discardableResult
    func remove(at indices: IndexSet) -> QueueEditResult {
        noteUserPlaybackCommand()
        return refusalNotice(queue.removeFromQueue(at: indices))
    }

    @discardableResult
    func clearQueue() -> QueueEditResult {
        noteUserPlaybackCommand()
        return refusalNotice(queue.clearUserQueue())
    }

    @discardableResult
    func clearPlayedHistory() -> QueueEditResult {
        noteUserPlaybackCommand()
        return refusalNotice(queue.clearPlayedHistory())
    }

    @discardableResult
    func undoQueueEdit() -> QueueEditResult {
        noteUserPlaybackCommand()
        return refusalNotice(queue.undoQueueEdit())
    }

    func dismissQueueUndo() { queue.dismissUndo() }

    // MARK: - Transport

    func togglePlayPause() {
        if engine.playWhenReady { pause() } else { play() }
    }

    func play() {
        guard currentSong != nil else { return }
        noteUserPlaybackCommand()
        if let partyTransport, isInParty {
            Task { @MainActor [weak self] in
                guard await partyTransport(true) == false else { return }
                self?.playNow()
            }
            return
        }
        playNow()
    }

    private func playNow() {
        guard currentSong != nil else { return }
        if engine.currentItem == nil, let song = currentSong {
            // Restored or failed before it ever opened: load it now.
            engine.load(sources.item(for: song), startingAt: 0, playWhenReady: true)
            return
        }
        if engine.hasEnded {
            // Replaying a queue that ran out goes through the queue, or a late AutoPlay batch
            // would start over the replay (PlaybackQueue report, known gaps).
            followingEngine = true
            queue.seek(toItem: queue.state.currentIndex)
            followingEngine = false
            engine.seek(to: 0)
        }
        engine.play()
    }

    func pause() {
        noteUserPlaybackCommand()
        musicOnlyHold = nil
        if let partyTransport, isInParty {
            // A listener in a locked party pauses their own device only; anyone else's pause is
            // published to the party.
            Task { @MainActor [weak self] in
                guard await partyTransport(false) == false else { return }
                self?.engine.pause()
            }
            return
        }
        engine.pause()
    }

    /// Next. Returns false when there is nowhere to go or a party host holds the controls.
    @discardableResult
    func next() -> Bool {
        noteUserPlaybackCommand()
        return refusalNotice(queue.skipToNext()) == .done
    }

    /// Previous: back a track within the first 10 s, otherwise to the start of this one.
    @discardableResult
    func previous() -> Bool {
        noteUserPlaybackCommand()
        return refusalNotice(queue.skipToPrevious(positionMs: Int64(engine.position * 1_000))) == .done
    }

    func seek(to seconds: TimeInterval) {
        guard !controlsLocked else {
            notice = QueueNotice(message: L10n.listenTogetherHostOnlyNotice, symbol: nil)
            return
        }
        noteUserPlaybackCommand()
        engine.seek(to: seconds)
        // Here rather than in the checkpoint handler, which drops zeros: a seek to the start is real. The engine's
        // position is the clamped target.
        if let song = currentSong { lastCheckpointMs[Self.itemID(for: song)] = Int64(engine.position * 1_000) }
        queue.recordPlayhead(positionMs: Int64(seconds * 1_000), isPlaying: engine.isPlaying)
        if isInParty { partySeekIntent?() }
    }

    func toggleShuffle() { queue.toggleShuffle() }
    func cycleRepeatMode() { queue.cycleRepeatMode() }
    func setRepeatMode(_ mode: RepeatMode) { queue.setRepeatMode(mode) }
    func toggleAutoplay() { queue.toggleAutoplay() }

    /// Playback speed, 0.5×–2×, pitch kept. Persisted.
    func setSpeed(_ speed: Float) {
        settings.playbackSpeed = min(
            max(speed, AudioPlayerEngine.speedRange.lowerBound), AudioPlayerEngine.speedRange.upperBound)
    }

    // MARK: - Annual Replay playback handoff

    func addUserPlaybackCommandObserver(_ handler: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        userPlaybackCommandHandlers[id] = handler
        return id
    }

    func removeUserPlaybackCommandObserver(_ id: UUID) {
        userPlaybackCommandHandlers.removeValue(forKey: id)
    }

    func noteUserPlaybackCommand() {
        userPlaybackCommandEpoch &+= 1
        let handlers = Array(userPlaybackCommandHandlers.values)
        for handler in handlers { handler() }
    }

    /// Captures the current queue, track, playhead and play state without mutating the queue.
    func captureAnnualStorySnapshot() -> YearPlaybackSnapshot? {
        guard !songs.isEmpty, currentIndex >= 0, currentIndex < songs.count else { return nil }
        return YearPlaybackSnapshot(
            songs: songs,
            currentIndex: currentIndex,
            positionMs: Int64(max(0, position) * 1_000),
            wasPlaying: playWhenReady)
    }

    /// Pauses main playback for an annual story without counting as a user playback takeover.
    func pauseForAnnualStory() {
        musicOnlyHold = nil
        engine.pause()
    }

    /// Restores a snapshot captured before opening the annual Replay story.
    func restoreAnnualStorySnapshot(_ snapshot: YearPlaybackSnapshot) {
        guard !snapshot.songs.isEmpty, snapshot.currentIndex >= 0, snapshot.currentIndex < snapshot.songs.count else {
            return
        }
        let targetSeconds = TimeInterval(snapshot.positionMs) / 1_000
        if songs == snapshot.songs && currentIndex == snapshot.currentIndex {
            if abs(engine.position - targetSeconds) > 0.5 {
                engine.seek(to: targetSeconds)
            }
            if snapshot.wasPlaying { playNow() }
        } else {
            queue.setItems(
                snapshot.songs,
                startIndex: snapshot.currentIndex,
                startPositionMs: snapshot.positionMs,
                playback: snapshot.wasPlaying ? .play : .pause)
        }
    }
}
