import AudioCache
import AudioDSP
import BitChordCore
import Foundation
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue

extension PlayerController {

    /// Puts the playing row onto another copy of the same recording at the current position: a
    /// quality upgrade's `stream` under `tag`, or (nil tag) back onto its ordinary copy.
    func reopenCurrent(onRendition tag: String?, stream: ResolvedStream?) {
        guard let song = currentSong else { return }
        if let tag {
            sources.setRendition(tag, stream: stream, for: song)
        } else {
            sources.clearRendition(for: song)
        }
        reopenCurrent()
    }

    /// Keeps the current rendition until the engine commits the replacement.
    func tryUpgrade(
        _ song: Song, tag: String, stream: ResolvedStream, whenReady: @escaping @MainActor () -> Bool
    ) -> String {
        let (item, commit) = sources.prepareUpgrade(for: song, tag: tag, stream: stream)
        engine.replaceCurrent(with: item, whenReady: whenReady, didCommit: commit)
        return item.id
    }

    func updateTransitionSuspension() {
        engine.transitionsSuspended = isInParty || holdingTransitionsForSwap
    }

    /// Same row, same timeline, another copy: crossed over without a gap while it plays (see
    /// ``AudioPlayerEngine/replaceCurrent(with:)``), reopened in place while it's paused.
    func reopenCurrent() {
        guard let song = currentSong else { return }
        currentStream = nil
        engine.replaceCurrent(with: sources.item(for: song))
    }

    /// A copy above YouTube (a substitute, an upgrade) that died mid-play is not retried: the row
    /// carries on from YouTube's own upload at the same place, after the engine's usual stutter
    /// (Android's `fallbackFailedAlternativeToYouTube`). The track is refused substitutes and
    /// upgrades for a while, so neither the retry nor the second look lands on the dead copy again,
    /// and the switch is a new engine item, so it doesn't spend the retries YouTube's copy may need.
    /// False leaves the failure to the ordinary retry.
    func fellBackToYouTube(_ item: PlayableItem, reason: RecoveryReason) async -> Bool {
        guard case .retry = reason, let song = currentSong, sources.engineItemID(for: song) == item.id,
            sources.diedAboveYouTube(item)
        else { return false }
        let position = failedAt.flatMap { $0.itemID == item.id ? $0.position : nil } ?? engine.position
        DebugLog.w("Player", "'\(song.title)' failed on a higher-quality source; falling back to YouTube audio")
        qualityUpgrades?.forget(song)
        qualityUpgrades?.upgrade.refuseUpgrades(song.videoId)
        sources.fallBackToYouTube(song)
        // The same cache discard a retry makes, before the reopen.
        _ = await sources.recoveredSource(for: item, reason: reason)
        // A skip meanwhile took the engine elsewhere: the refusal stands, nothing is reopened.
        guard engine.currentItem?.id == item.id else { return true }
        currentStream = nil
        engine.load(sources.item(for: song), startingAt: position, playWhenReady: nil)
        return true
    }

    // MARK: - Lifecycle

    /// Puts last session's queue back, paused where it was (called once at launch).
    @discardableResult
    func restore() -> Bool {
        queue.restore()
    }

    /// Writes the restart snapshot now. Call when the app leaves the foreground: iOS can kill a
    /// suspended app with an asynchronous write still queued.
    func flushPersistence() {
        queue.flushPersistence(positionMs: Int64(engine.position * 1_000), isPlaying: engine.isPlaying)
    }

    func addObserver(_ observer: PlaybackEventObserver) {
        observers[ObjectIdentifier(observer)] = observer
    }

    func removeObserver(_ observer: PlaybackEventObserver) {
        observers[ObjectIdentifier(observer)] = nil
    }

    // MARK: - Identity

    /// The engine item id for a queue row: its slot plus the recording, so a version swap in the
    /// same slot is a different item (the engine reuses an opened asset by id) while repeat-one of
    /// the same row is the same item (which the engine loops gaplessly).
    nonisolated static func itemID(for song: Song) -> String {
        PlaybackSourceFactory.itemID(for: song)
    }

    func queueIndex(ofItem item: PlayableItem) -> Int? {
        let songs = queue.state.songs
        let base = PlaybackSourceFactory.baseItemID(item.id)
        if songs.indices.contains(queue.state.currentIndex), Self.itemID(for: songs[queue.state.currentIndex]) == base {
            return queue.state.currentIndex
        }
        return songs.firstIndex { Self.itemID(for: $0) == base }
    }

    // MARK: - Queue → engine

    func queueDidChangeItem(_ change: QueueItemChange) {
        sources.queueChanges.notify()
        guard let song = change.song else {
            engine.stop()
            currentStream = nil
            heldStreams.removeAll()
            heldStreamOrder.removeAll()
            if let lastStartedSong { qualityUpgrades?.forget(lastStartedSong) }
            lastStartedSong = nil
            for observer in observers.values { observer.playbackDidStop() }
            return
        }
        let itemID = Self.itemID(for: song)
        let engineBase = engine.currentItem.map { PlaybackSourceFactory.baseItemID($0.id) }
        var playback = change.playback
        if let held = musicOnlyHold, held.queueEntryId != song.queueEntryId || held.videoId != song.videoId {
            // Off the row a music-only lookup is holding: "keep" means the listener's playing, not
            // the lookup's pause.
            musicOnlyHold = nil
            if playback == .keep { playback = .play }
        }
        let playWhenReady: Bool? =
            switch playback {
            case .play: true
            case .keep: nil
            case .pause: false
            }
        if followingEngine, engineBase == itemID {
            // The engine got here first (a gapless advance, a crossfade, repeat-one, a skip past an
            // unplayable track); only a pause the queue asks for is left to apply.
            if playWhenReady == false { engine.pause() }
            return
        }
        if change.reason == .restartCurrent, engineBase == itemID {
            engine.seek(to: 0)
            if playWhenReady == true { engine.play() }
            return
        }
        if engineBase != itemID { currentStream = nil }
        let start = TimeInterval(max(change.startPositionMs, 0)) / 1_000
        let play = change.reason == .restored ? false : playWhenReady
        engine.load(sources.item(for: song), startingAt: start, playWhenReady: play)
    }

    func bindQueue() {
        // Any edit can change what follows the current track: the engine asks again, and the
        // cache reads ahead for the new neighbours.
        trackers.append(
            ChangeTracker.track(
                { [weak self] in self?.upcomingKey ?? [] }, initial: false,
                apply: { [weak self] _ in
                    self?.engine.upcomingItemDidChange()
                }))
        // Read-ahead watches a deeper window than the engine's preload: a reorder that leaves the
        // immediate next track alone still moves the one after it, and the cache must chase
        // wherever the queue now leads. The play/pause flag is part of the key so a stopped or
        // paused player clears read-ahead (Android: `if (isPlaying) prefetchAround else
        // cancelPrefetch()`), rather than fetching for a paused restore or a queue appended while
        // stopped.
        trackers.append(
            ChangeTracker.track(
                { [weak self] in self?.prefetchKey ?? [] }, initial: false,
                apply: { [weak self] _ in
                    self?.prefetchUpcoming()
                }))
    }

    /// Identifies the read-ahead plan — whether playback is intended, the current track and the
    /// queue ahead, and the conditions that shape what is fetched — for noticing when the cache's target changes on
    /// an edit, a reorder, an
    /// advance or a play/pause.
    private var prefetchKey: [String] {
        let state = queue.state
        guard let current = state.currentSong else { return [] }
        // The connection and the Direct source stream setting decide what read-ahead fetches for the
        // same rows (Queue only's whole next-track copy needs an unmetered one), so a change in
        // either re-plans it.
        return [
            "scope:\(sources.readAheadScope())", "playing:\(engine.playWhenReady)",
            "unmetered:\(sources.isUnmetered())",
            "direct:\(settings.directSourceStream)", Self.itemID(for: current)
        ]
            + state.upcoming.prefix(AudioStreamCache.queueDepth).map(Self.itemID(for:))
    }

    /// Hands the cache the queue ahead of the one playing (Android `prefetchAround`), or clears it
    /// when nothing follows or playback is stopped. The read-ahead policy itself lives in the
    /// cache; this only says which rows to consider, in play order. Updates are chained through
    /// ``readAheadJob`` so an older plan's cancellation can never land after a newer plan's
    /// prefetch.
    private func prefetchUpcoming() {
        guard let cache = sources.cache else { return }
        let songs =
            queue.state.currentSong != nil && engine.playWhenReady
            ? Array(queue.state.upcoming.prefix(AudioStreamCache.queueDepth))
            : []
        let scope = sources.readAheadScope()
        let items = songs.isEmpty ? [] : sources.prefetchItems(for: songs)
        let previous = readAheadJob
        readAheadJob = Task {
            _ = await previous?.value
            await cache.prefetch(items, scope: scope)
        }
    }

    /// Identifies what plays after the current track, for noticing when it changes.
    private var upcomingKey: [String] {
        let state = queue.state
        guard let target = state.finishTargetIndex, state.songs.indices.contains(target) else {
            return [state.currentSong.map(Self.itemID(for:)) ?? ""]
        }
        return [state.currentSong.map(Self.itemID(for:)) ?? "", Self.itemID(for: state.songs[target])]
    }

    func streamResolved(itemID: String, stream: ResolvedStream) {
        // The queued row this answer is for. Nil means the copy the row is on now isn't the one
        // that resolved: a late answer for the copy an upgrade replaced is not it.
        guard let song = song(forEngineItemID: itemID) else { return }
        guard let current = currentSong, sources.engineItemID(for: current) == itemID else {
            // The engine preloaded this row: its stream resolves while the previous song still
            // plays. Hold it until the row is reached — see ``trackStarted(_:reason:)``.
            holdStream(stream, forItemID: itemID)
            return
        }
        currentStream = stream
        qualityUpgrades?.streamResolved(stream, for: song)
    }

    /// The item's open played a copy whole off the disk, so no stream describes it. The one read
    /// when it became current, before the open ran, was an earlier resolve's (the add-on's, before
    /// YouTube's copy was whole): it must not name the source or claim the format.
    func openedFromDisk(itemID: String) {
        if heldStreams.removeValue(forKey: itemID) != nil { heldStreamOrder.removeAll { $0 == itemID } }
        guard let current = currentSong, sources.engineItemID(for: current) == itemID else { return }
        currentStream = nil
    }

    /// The queued row whose engine item id is `itemID` — the current track first, then any row
    /// still in the queue. Nil for an engine id no row is on now (a rendition an upgrade replaced).
    func song(forEngineItemID itemID: String) -> Song? {
        if let current = currentSong, sources.engineItemID(for: current) == itemID { return current }
        return queue.state.songs.first { sources.engineItemID(for: $0) == itemID }
    }

    /// Remembers a stream resolved for a row the engine has preloaded but not reached, dropping the
    /// oldest once a handful are held.
    private func holdStream(_ stream: ResolvedStream, forItemID itemID: String) {
        if heldStreams[itemID] == nil { heldStreamOrder.append(itemID) }
        heldStreams[itemID] = stream
        while heldStreamOrder.count > Self.heldStreamLimit {
            let oldest = heldStreamOrder.removeFirst()
            heldStreams[oldest] = nil
        }
        pruneHeldStreams()
    }

    /// Applies the stream held for the row that just became current, exactly as a live resolution
    /// would, or clears the previous track's when nothing is known for the new one yet. Called after
    /// ``QualityUpgradeController/trackStarted(_:previous:)``, whose reset must not wipe it.
    func applyHeldStream(for song: Song) {
        let itemID = sources.engineItemID(for: song)
        if let stream = heldStreams.removeValue(forKey: itemID) {
            heldStreamOrder.removeAll { $0 == itemID }
            currentStream = stream
            qualityUpgrades?.streamResolved(stream, for: song)
        } else {
            // Nothing resolved for this row yet: never keep describing the track before it.
            currentStream = nil
        }
        pruneHeldStreams()
    }

    /// Drops held streams for rows no longer in the queue.
    private func pruneHeldStreams() {
        guard !heldStreams.isEmpty else { return }
        let queued = Set(queue.state.songs.map { sources.engineItemID(for: $0) })
        heldStreams = heldStreams.filter { queued.contains($0.key) }
        heldStreamOrder = heldStreamOrder.filter { heldStreams[$0] != nil }
    }
}
