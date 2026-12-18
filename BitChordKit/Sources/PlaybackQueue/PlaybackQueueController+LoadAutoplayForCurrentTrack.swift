import BitChordCore
import Foundation
import Observation

extension PlaybackQueueController {

    // MARK: - AutoPlay

    /// Tops the queue back up to ``AutoplayLoader/maxQueuedAutoplay`` suggestions ahead of the
    /// playing track.
    func loadAutoplayForCurrentTrack() {
        guard autoplayLoader != nil, autoplayWanted() else { return }
        guard let current = state.currentSong else { return }
        if let continuation {
            let hasManual = state.upcoming.contains { $0.queueTier == .userQueue }
            guard
                QueueContinuation.mayStartRadio(
                    hasManual: hasManual,
                    pendingPage: continuation.pendingPage,
                    exhausted: continuation.isExhausted
                )
            else { return }
        }
        if settings.dontRepeatSuggestions { appendSessionHistory([current]) }
        let queued = state.upcoming.filter(\.fromAutoplay).count
        let needed = AutoplayLoader.maxQueuedAutoplay - queued
        guard needed > 0, autoplaySeed != current.videoId else { return }
        autoplaySeed = current.videoId
        autoplayGeneration += 1
        let generation = autoplayGeneration
        autoplayLoading = true
        autoplayTask = Task { [weak self] in
            await self?.runAutoplayLoad(for: current, needed: needed, generation: generation)
        }
    }

    private func runAutoplayLoad(for current: Song, needed: Int, generation: Int) async {
        defer {
            if autoplayGeneration == generation { autoplayLoading = false }
        }
        guard let autoplayLoader else { return }
        var remaining = needed
        var emptyRefreshesRemaining = AutoplayPolicy.maxEmptyRefreshes
        while !Task.isCancelled {
            guard autoplayWanted(), state.currentSong?.videoId == current.videoId else { return }
            let existing = settings.dontRepeatSuggestions ? state.songs + sessionSongHistory : state.songs
            var resolved: [Song] = []
            do {
                resolved = try await autoplayLoader.loadTracks(existing: existing, seedSong: current, limit: remaining)
            } catch {
                TrackLog.w("PlaybackQueue", "autoplay failed", error: error, about: current.videoId)
            }
            guard !Task.isCancelled, autoplayWanted(), state.currentSong?.videoId == current.videoId else { return }

            if !resolved.isEmpty {
                if party.inParty {
                    // Not into this queue directly: the party's broadcast reconciles every device,
                    // this one included. A party control is a request, not a write, and the server
                    // refuses some (a full queue, a party locked to another host); the party's own
                    // queue is the only confirmation, and a refusal must release the seed or AutoPlay
                    // sits visibly on and silently idle until the queue moves on.
                    let landed = await partyAutoplaySupplier?(resolved) ?? false
                    guard landed else {
                        TrackLog.w(
                            "PlaybackQueue", "party did not take AutoPlay's tracks; releasing the seed to retry",
                            about: current.videoId)
                        if autoplayGeneration == generation { autoplaySeed = nil }
                        return
                    }
                } else {
                    appendItems(resolved)
                }
                if settings.dontRepeatSuggestions { appendSessionHistory(resolved) }
                return
            }

            // An empty or failed response used to leave the seed latched to this track, with
            // AutoPlay visibly on and no queue. While the current track is genuinely the end of the
            // queue, make one delayed fresh request — bounded, so a radio with no usable songs
            // doesn't become permanent polling.
            let queueIndex = state.currentIndex
            guard queueIndex == state.songs.count - 1, emptyRefreshesRemaining > 0 else { return }
            emptyRefreshesRemaining -= 1
            do {
                try await Task.sleep(for: autoplayEmptyRefreshDelay)
            } catch {
                return
            }
            remaining = AutoplayLoader.maxQueuedAutoplay
        }
    }

    private func appendSessionHistory(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        sessionSongHistory.append(contentsOf: songs)
        let cap = 1_000
        if sessionSongHistory.count > cap {
            sessionSongHistory.removeFirst(sessionSongHistory.count - cap)
        }
    }

    /// AutoPlay's preconditions: on, not under repeat-all, and — in a party — this device is the
    /// elected supplier.
    private func autoplayWanted() -> Bool {
        guard isAutoplayEnabled, state.repeatMode != .all else { return false }
        if party.inParty { return isElectedSupplier(party) }
        return true
    }

    /// Whether this device is the party's elected AutoPlay supplier. Both ids must be known:
    /// Android compares them as nullables, so a device that doesn't know its own member id yet
    /// (before the party's welcome frame) in a party that elected nobody counted itself elected —
    /// the opposite of "nil lets AutoPlay wait".
    private func isElectedSupplier(_ party: AutoplayPartyContext) -> Bool {
        guard let supplier = AutoplayPolicy.supplierId(party: party), let you = party.yourMemberId else { return false }
        return supplier == you
    }

    /// Re-arms AutoPlay when an edit exposes an empty tail.
    func refreshAutoplayIfQueueEmpty() {
        guard
            AutoplayPolicy.queueNeedsRefresh(
                enabled: isAutoplayEnabled,
                repeatAll: state.repeatMode == .all,
                currentIndex: state.isEmpty ? -1 : state.currentIndex,
                itemCount: state.songs.count,
                loadInProgress: autoplayLoading
            )
        else { return }
        autoplayTask = nil
        autoplaySeed = nil
        loadAutoplayForCurrentTrack()
    }

    func cancelAutoplayLoad() {
        autoplayTask?.cancel()
        autoplayTask = nil
        autoplaySeed = nil
        autoplayLoading = false
        autoplayGeneration += 1
    }

    /// Takes back what AutoPlay queued and hasn't played yet, returned in queue order.
    func dropAutoplayTracks() -> [Song] {
        let from = state.currentIndex + 1
        guard from < state.songs.count else { return [] }
        let dropped = state.songs[from...].filter(\.fromAutoplay)
        guard !dropped.isEmpty else { return [] }
        let kept = Array(state.songs[..<from]) + state.songs[from...].filter { !$0.fromAutoplay }
        commit(kept, currentIndex: state.currentIndex)
        return dropped
    }

    /// Clears the AutoPlay tail for the duration of repeat-all, keeping it to put back.
    func stashAutoplayTracks() {
        // Taken once per stretch of repeat-all: cycling off → all → one → off sets the mode three
        // times, and the later ones must not overwrite a full stash with the empty tail the first left.
        guard repeatAllStash.isEmpty else { return }
        let dropped = dropAutoplayTracks()
        guard !dropped.isEmpty else { return }
        repeatAllStash = dropped
        repeatAllStashSeed = state.currentSong?.videoId
    }

    /// Puts the stashed AutoPlay tracks back when repeat-all ends — unless the stash no longer
    /// describes the queue (AutoPlay was switched off, or the loop played on past the track it was
    /// taken behind), in which case AutoPlay fills the queue the ordinary way.
    func restoreAutoplayTracks() {
        let stashed = repeatAllStash
        let seed = repeatAllStashSeed
        repeatAllStash = []
        repeatAllStashSeed = nil
        // The seed is stale either way, so the queue can be topped up again for this track —
        // without this a refused stash left the queue with nothing after it at all.
        cancelAutoplayLoad()
        guard !stashed.isEmpty, isAutoplayEnabled, state.currentSong?.videoId == seed else { return }
        // A track queued by hand during the loop isn't queued twice for having been in the mix.
        let present = Set(state.songs.map(\.videoId))
        let restored = stashed.filter { !present.contains($0.videoId) }
        guard !restored.isEmpty else { return }
        appendItems(restored)
    }

    func partyDidChange(from old: AutoplayPartyContext) {
        if party.inParty || party.controlsLocked || old.code != party.code {
            invalidateUndo(bumpRevision: true)
        }
        let before = (old.code, old.partyAutoplayEnabled, AutoplayPolicy.supplierId(party: old))
        let after = (party.code, party.partyAutoplayEnabled, AutoplayPolicy.supplierId(party: party))
        guard before != after else { return }
        if !old.inParty, party.inParty {
            cancelContinuationLoad()
        }
        if old.inParty, !party.inParty {
            if listenerChangedInParty {
                listenerChangedInParty = false
                restoreListenerQueue()
                return
            }
            // Out of the party, the queue held here is this user's own again, and the snapshot has to
            // describe it before the next playhead sample writes an index into it: nothing was
            // saved while in the party, so the file still holds the queue from before it.
            saveQueueSnapshot()
        }
        // This device just became the one that tops the party's queue up.
        if party.inParty, party.partyAutoplayEnabled, isElectedSupplier(party) {
            cancelAutoplayLoad()
            loadAutoplayForCurrentTrack()
        }
    }

    // MARK: - Stations and persistence

    /// Drops everything that could resurrect the former queue before a station replaces it.
    func beginRadioQueue() {
        invalidateUndo(bumpRevision: true)
        cancelAutoplayLoad()
        cancelContinuationLoad()
        repeatAllStash = []
        repeatAllStashSeed = nil
        sessionSongHistory = []
        persistedQueueStart = 0
        // In a party the snapshot on disk is the personal queue, which this station doesn't
        // replace (commitRadioQueue won't write the party's): Android cleared it here regardless.
        if !party.inParty { lastPlayed?.clearImmediately() }
    }

    /// Makes the station the durable restart boundary, synchronously.
    func commitRadioQueue() {
        guard !party.inParty, let lastPlayed else { return }
        guard !state.isEmpty else {
            persistedQueueStart = 0
            lastPlayed.clearImmediately()
            return
        }
        persistedQueueStart = LastPlayedStore.window(size: state.songs.count, index: state.currentIndex).lowerBound
        lastPlayed.saveQueueImmediately(state.songs, index: state.currentIndex, positionMs: playheadMs)
    }

    /// Serializes only the bounded window needed for a restart. Skipped in a party: the party's
    /// queue isn't this user's to come back to.
    func saveQueueSnapshot() {
        guard !party.inParty, let lastPlayed else { return }
        guard !state.isEmpty else {
            persistedQueueStart = 0
            lastPlayed.clear()
            return
        }
        let range = LastPlayedStore.window(size: state.songs.count, index: state.currentIndex)
        persistedQueueStart = range.lowerBound
        lastPlayed.saveQueue(Array(state.songs[range]), index: state.currentIndex - range.lowerBound)
        savePlaybackState()
    }

    /// The index and playhead of the saved window. Skipped in a party like the queue itself: Android
    /// wrote the party's index over the personal snapshot here, which left a restart after a party
    /// whose stash was lost on the wrong track of the personal queue.
    func savePlaybackState() {
        guard !state.isEmpty, !party.inParty else { return }
        lastPlayed?.savePlaybackState(
            index: state.currentIndex - persistedQueueStart,
            positionMs: playheadMs,
            currentEntryId: state.currentSong?.queueEntryId
        )
    }

    // MARK: - Playlist continuations

    /// Retries a failed playlist continuation load if one is still pending.
    public func retryContinuation() {
        loadContinuationIfNeeded(allowRetry: true)
    }

    func installContinuation(
        _ source: QueueContinuation.Source,
        contextSource: QueueSource?,
        initialContextSongs: [Song],
        timeline: [Song]
    ) {
        let browseId = QueueContinuation.normalized(source.browseId) ?? QueueContinuation.normalized(contextSource?.id)
        continuation = QueueContinuation(
            generation: continuationGeneration,
            browseId: browseId,
            nextToken: source.nextToken,
            seenTokens: source.seenTokens,
            isLoading: false,
            isExhausted: false
        )
        let seedSongs = initialContextSongs.isEmpty ? timeline.filter { $0.queueTier == .context } : initialContextSongs
        continuationContextEntries = QueueContinuation.SeenContextEntries()
        continuationContextEntries.seed(seedSongs)
        continuationSource = contextSource
        continuationPageLoader = source.loadPage
    }

    func loadContinuationIfNeeded(allowRetry: Bool = false) {
        guard !party.inParty, !state.isEmpty else { return }
        guard var current = continuation else { return }
        guard let loader = continuationPageLoader ?? continuationLoader else { return }

        let upcomingContextCount = state.upcoming.filter {
            $0.queueTier == .context && !isRotatedCycleEntry($0)
        }.count
        guard upcomingContextCount < QueueWindowPlan.refillThreshold else { return }
        guard let token = current.beginLoad(allowRetry: allowRetry) else {
            continuation = current
            if current.isExhausted { loadAutoplayForCurrentTrack() }
            return
        }
        continuation = current

        let expectedGeneration = current.generation
        let expectedBrowseId = current.browseId
        continuationTask = Task { [weak self] in
            await self?.runContinuationLoad(
                token: token,
                generation: expectedGeneration,
                browseId: expectedBrowseId,
                loader: loader
            )
        }
    }

    private func runContinuationLoad(
        token: String,
        generation: Int,
        browseId: String?,
        loader: @escaping @Sendable (String) async throws -> QueueContinuation.Page
    ) async {
        let page: QueueContinuation.Page
        do {
            page = try await loader(token)
        } catch is CancellationError {
            if continuation?.generation == generation, continuation?.browseId == browseId {
                continuation?.isLoading = false
            }
            return
        } catch {
            TrackLog.w("PlaybackQueue", "playlist continuation failed", error: error, about: browseId ?? "")
            guard var current = continuation,
                current.applyFailure(expectedGeneration: generation, expectedBrowseId: browseId)
            else { return }
            continuation = current
            return
        }

        guard !Task.isCancelled else { return }
        guard var current = continuation,
            current.applySuccess(
                token: token,
                nextContinuation: page.continuation,
                expectedGeneration: generation,
                expectedBrowseId: browseId
            )
        else {
            return
        }
        continuation = current

        let source = continuationSource ?? QueueSource(title: queueLabel, type: .browse, id: browseId)
        var newEntries: [Song] = []
        newEntries.reserveCapacity(page.songs.count)
        for song in page.songs where continuationContextEntries.accept(song) {
            newEntries.append(song.freshEntry.stamped(with: source).asQueueEntry(.context))
        }

        if !newEntries.isEmpty {
            insertContinuationEntries(newEntries)
        }

        if current.isExhausted {
            loadAutoplayForCurrentTrack()
        } else {
            loadContinuationIfNeeded(allowRetry: false)
        }
    }

    private func insertContinuationEntries(_ entries: [Song]) {
        guard !entries.isEmpty else { return }
        let ordered: [Song]
        if state.shuffleEnabled {
            shuffleOriginal.append(contentsOf: entries.map(\.shuffleIdentity))
            ordered = QueueShuffle.shuffledOrder(upcoming: entries, shuffler: shuffler).map { entries[$0] }
        } else {
            ordered = entries
        }
        insertItems(ordered, at: continuationInsertionIndex())
    }

    private func continuationInsertionIndex() -> Int {
        let start = min(max(state.currentIndex + 1, 0), state.songs.count)
        for index in start..<state.songs.count {
            let song = state.songs[index]
            if song.queueTier == .autoplay || isRotatedCycleEntry(song) { return index }
        }
        return state.songs.count
    }

    func isRotatedCycleEntry(_ song: Song) -> Bool {
        guard let entryId = song.queueEntryId else { return false }
        return repeatCycleTailIds.contains(entryId)
    }

    func cancelContinuationLoad() {
        continuationTask?.cancel()
        continuationTask = nil
        continuationGeneration += 1
        continuation = nil
        continuationContextEntries = QueueContinuation.SeenContextEntries()
        continuationSource = nil
        continuationPageLoader = nil
        repeatCycleTailIds.removeAll()
    }

    // MARK: - Test seams

    /// Waits for the in-flight AutoPlay load, if any.
    func waitForAutoplay() async {
        while let task = autoplayTask {
            await task.value
            if autoplayTask == task { break }
        }
    }

    /// Waits for the in-flight playlist continuation load, if any.
    func waitForContinuation() async {
        while let task = continuationTask {
            await task.value
            if continuationTask == task { break }
        }
    }
}

extension Song {
    /// A new entry: songs entering the queue from a page, a menu or a search get their own entry
    /// id, even when the row they came from was itself a queue entry (the same track queued twice
    /// is two entries, and the queue panel and shuffle tell them apart by id).
    var freshEntry: Song {
        var song = self
        song.queueEntryId = nil
        return song
    }

    /// Every entry in the live queue has an id; songs arriving from a sync layer or an old snapshot
    /// without one get it here, once.
    var withEntryId: Song {
        queueEntryId == nil ? asQueueEntry(queueTier) : self
    }
}
