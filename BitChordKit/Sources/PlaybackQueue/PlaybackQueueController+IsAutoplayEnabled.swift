import BitChordCore
import Foundation
import Observation

extension PlaybackQueueController {

    // MARK: - Derived

    /// Whether AutoPlay is on for what this device plays: the party's switch in a party, the
    /// user's own otherwise. What the toggle should draw.
    public var isAutoplayEnabled: Bool {
        AutoplayPolicy.isEnabled(party: party, localPreference: settings.autoplay)
    }

    /// Whether queue edits are refused because the party's host holds control.
    public var controlsLocked: Bool { party.controlsLocked }

    /// Where "Playing from" goes back to for the playing entry.
    public var playingFrom: QueueSource? {
        state.currentSong.map { QueueSource.playingFrom($0, queueLabel: queueLabel) }
    }

    // MARK: - Launch

    /// Switch both snapshots together. Never write the outgoing timeline to the new directory.
    /// A shared party keeps playing until exit, when the new listener gets their personal queue.
    public func selectListener(store: JSONFileStore?) {
        flushPersistence()
        invalidateUndo(bumpRevision: true)
        lastPlayed = store.map(LastPlayedStore.init(store:))
        partyStash = store.map(PartyPersonalQueueStash.init(store:))
        playRequestGeneration += 1
        sessionSongHistory = []
        repeatAllStash = []
        repeatAllStashSeed = nil
        shuffleOriginal = []
        cancelAutoplayLoad()
        cancelContinuationLoad()
        if party.inParty {
            listenerChangedInParty = true
            return
        }
        restoreListenerQueue()
    }

    func restoreListenerQueue() {
        if !restore(), !state.isEmpty {
            setItems([], startIndex: 0, playback: .pause)
        }
    }

    /// Installs the queue from the last run, paused at its saved position: a personal queue stashed
    /// for a party that never ended (the app was killed mid-party) wins over the ordinary restart
    /// snapshot. Returns whether anything was restored. No stream is resolved here; the engine
    /// receives a ``QueueItemChange`` with reason ``QueueItemChange/Reason/restored``.
    @discardableResult
    public func restore() -> Bool {
        if let partyStash, partyStash.hasStash() {
            let stashed = partyStash.load()
            partyStash.clear()
            if let stashed, !stashed.songs.isEmpty {
                persistedQueueStart = 0
                install(
                    stashed.songs, startIndex: stashed.index, positionMs: stashed.positionMs, reason: .restored,
                    playback: .pause)
                return true
            }
        }
        guard let snapshot = lastPlayed?.load() else { return false }
        persistedQueueStart = 0
        install(
            snapshot.songs, startIndex: snapshot.index, positionMs: snapshot.positionMs, reason: .restored,
            playback: .pause)
        return true
    }

    // MARK: - Starting queues (user intents)

    /// Plays `songs` (an album, playlist, artist's songs, history…) from `index`.
    ///
    /// Outside a party: the list becomes the context — the tapped track plays, the tracks before it
    /// sit in history, the tracks after it follow — and whatever the user queued by hand is kept
    /// right after the tapped track. In a party: only the tapped track, followed by the party's own
    /// manual queue; the list around it is not pushed on everyone else.
    @discardableResult
    public func playFrom(
        _ songs: [Song],
        index: Int,
        source: QueueSource,
        continuation: QueueContinuation.Source? = nil
    ) -> QueueEditResult {
        playRequestGeneration += 1
        guard !controlsLocked else { return .refusedByHost }
        let fresh = songs.map(\.freshEntry)
        if party.inParty {
            guard fresh.indices.contains(index) else { return .ignored }
            let timeline = QueueCoordinator.buildPartyPlaybackQueue(
                tappedSong: fresh[index],
                source: source,
                upcomingPartyTracks: party.upcomingTracks
            )
            return playSongs(timeline, startIndex: 0)
        }
        let result = QueueCoordinator.buildContextQueue(
            currentTimeline: state.songs,
            currentIndex: state.currentIndex,
            newContextSongs: fresh,
            selectedIndex: index,
            contextSource: source
        )
        return playSongs(
            result.timeline,
            startIndex: result.startIndex,
            continuation: continuation,
            contextSource: source,
            contextSongs: fresh
        )
    }

    /// ``playFrom(_:index:source:continuation:)`` for entry points whose rows already carry their
    /// origin: the tapped row's source, else its album, else ``queueLabel``.
    @discardableResult
    public func play(
        _ songs: [Song],
        index: Int,
        continuation: QueueContinuation.Source? = nil
    ) -> QueueEditResult {
        let tapped = songs.indices.contains(index) ? songs[index] : nil
        return playFrom(
            songs, index: index, source: .inferred(from: tapped, queueLabel: queueLabel),
            continuation: continuation)
    }

    /// Plays a song picked on its own — a home card, a search hit, a shared link — as a one-off:
    /// it plays, the user's own queue follows, and AutoPlay carries on from it. Searching "Perfect"
    /// and tapping the top hit would otherwise queue twenty covers of the same song.
    @discardableResult
    public func playSong(_ song: Song, source: QueueSource) -> QueueEditResult {
        playRequestGeneration += 1
        guard !controlsLocked else { return .refusedByHost }
        let queue = QueueCoordinator.buildOneOffQueue(
            currentTimeline: state.songs,
            currentIndex: state.currentIndex,
            tappedSong: song.freshEntry,
            source: source
        )
        return playSongs(queue, startIndex: 0)
    }

    /// Replaces the queue with `songs` and starts playing (PlayerConnection's `playSongs`).
    ///
    /// A queue started while shuffle is on goes in shuffled rather than being played out of order:
    /// the track at `startIndex` still leads, so it ends up at the top.
    @discardableResult
    public func playSongs(_ songs: [Song], startIndex: Int) -> QueueEditResult {
        playSongs(songs, startIndex: startIndex, continuation: nil, contextSource: nil, contextSongs: [])
    }

    @discardableResult
    func playSongs(
        _ songs: [Song],
        startIndex: Int,
        continuation: QueueContinuation.Source?,
        contextSource: QueueSource?,
        contextSongs: [Song]
    ) -> QueueEditResult {
        guard !songs.isEmpty else { return .ignored }
        guard !controlsLocked else { return .refusedByHost }
        // A queue started directly (not through playFrom) still outranks a station still loading.
        playRequestGeneration += 1
        let shuffled = state.shuffleEnabled
        // Entry ids first: the pre-shuffle order is remembered by them, so ids handed out later (by
        // install) would match nothing in it and turning shuffle off would restore nothing.
        var queue = songs.map(\.withEntryId)
        if shuffled {
            let ordered = QueueShuffle.startingOrder(queue, startIndex: startIndex, shuffler: shuffler)
            queue = ordered.queue
            shuffleOriginal = ordered.original
        }
        onLocalIntent?()
        let start = QueueShuffle.queueStartIndex(requestedIndex: startIndex, itemCount: queue.count, shuffled: shuffled)
        install(
            queue,
            startIndex: start,
            positionMs: 0,
            reason: .newQueue,
            playback: .play,
            continuation: continuation,
            contextSource: contextSource,
            contextSongs: contextSongs
        )
        return .done
    }

    /// Turns shuffle on without touching the current queue — the Shuffle button on an album or
    /// playlist page, where the queue it applies to is the one about to replace this one. Call
    /// ``playFrom(_:index:source:)`` (with a random index) right after; that queue is built shuffled.
    public func enableShuffleForNextQueue() {
        shuffleOriginal = []
        state.shuffleEnabled = true
        settings.shuffleEnabled = true
    }

    // MARK: - Stations

    /// "Start radio" from a song's menu: replaces the queue with YouTube Music's radio for `song`.
    ///
    /// The station loads before the queue is touched, so a failed request can't destroy the queue
    /// already playing; and a play request or a hand-made queue change that lands meanwhile wins
    /// (``RadioStartResult/superseded``). AutoPlay's own growth meanwhile doesn't count as a change.
    /// If `song` is the one playing, it carries on uninterrupted and the station is built around it.
    /// The new queue is written to disk before this returns, so a relaunch never brings back the
    /// queue from before the station.
    public func startRadio(from song: Song) async -> RadioStartResult {
        guard let autoplayLoader, song.canStartStation else { return .unavailable }
        guard !controlsLocked else { return .refusedByHost }
        playRequestGeneration += 1
        let request = playRequestGeneration
        let originalManualQueue = manualQueueIds()

        var seed = song.freshEntry
        seed.radioName = song.title
        seed.playbackSource = song.title
        seed.playbackSourceType = .sharedLink
        seed.playbackSourceId = song.videoId

        let related: [Song]
        do {
            related = try await autoplayLoader.loadTracks(
                existing: [seed], seedSong: seed, limit: AutoplayLoader.initialStationTracks)
        } catch {
            DebugLog.w("PlaybackQueue", "radio for \(song.videoId) failed", error: error)
            return request == playRequestGeneration ? .failed : .superseded
        }
        guard !related.isEmpty else { return request == playRequestGeneration ? .failed : .superseded }
        guard request == playRequestGeneration, manualQueueIds() == originalManualQueue else { return .superseded }
        guard !controlsLocked else { return .refusedByHost }

        beginRadioQueue()
        if let current = state.currentSong, current.videoId == song.videoId {
            onLocalIntent?()
            // The playing entry itself stays, so the track carries on where it is. Android can't
            // relabel a live MediaItem without restarting it and draws the station name from a
            // UI-side overlay instead; this model can, so the entry is relabelled in place.
            var kept = current
            kept.radioName = seed.radioName
            kept.playbackSource = seed.playbackSource
            kept.playbackSourceType = seed.playbackSourceType
            kept.playbackSourceId = seed.playbackSourceId
            commit([kept] + related, currentIndex: 0)
        } else {
            playSongs([seed.asQueueEntry(.context)] + related, startIndex: 0)
        }
        commitRadioQueue()
        return .started(name: song.title)
    }

    /// Starts a station from the playing track, keeping it playing (CarPlay's and Android Auto's
    /// "Start radio" for the current track). Like ``startRadio(from:)`` but seeded on what is
    /// playing, and a system action rather than a party-visible edit.
    public func startStationFromCurrentTrack() async -> RadioStartResult {
        guard let autoplayLoader, let current = state.currentSong, current.canStartStation else { return .unavailable }
        guard !controlsLocked else { return .refusedByHost }
        let originalManualQueue = manualQueueIds()
        var seed = current
        seed.radioName = current.title

        let related: [Song]
        do {
            related = try await autoplayLoader.loadTracks(
                existing: [seed], seedSong: seed, limit: AutoplayLoader.initialStationTracks)
        } catch {
            TrackLog.w("PlaybackQueue", "station failed", error: error, about: current.videoId)
            return .failed
        }
        guard !related.isEmpty else { return .failed }
        guard let active = state.currentSong, active.queueEntryId == current.queueEntryId,
            manualQueueIds() == originalManualQueue
        else { return .superseded }
        guard !controlsLocked else { return .refusedByHost }

        beginRadioQueue()
        var kept = active
        kept.radioName = seed.radioName
        commit([kept] + related, currentIndex: 0)
        commitRadioQueue()
        return .started(name: current.title)
    }

    // MARK: - Adding (user intents)

    /// "Play next": straight after the playing track, ahead of anything else queued.
    @discardableResult
    public func playNext(_ song: Song) -> QueueEditResult {
        queue([song], next: true, startIfEmpty: false)
    }

    /// "Add to queue": after everything else the user queued, but ahead of the album and AutoPlay.
    @discardableResult
    public func addToQueue(_ song: Song) -> QueueEditResult {
        queue([song], next: false, startIfEmpty: false)
    }

    /// A whole album, playlist or library list onto the queue in one go, at "play next" or
    /// "add to queue". The list keeps its own running order: this adds a release, it doesn't start
    /// one, so shuffle has no say. On an empty queue it starts playing the list instead — adding
    /// without playing would leave the list sitting in a player that never gets round to it.
    @discardableResult
    public func queueSongs(_ songs: [Song], next: Bool) -> QueueEditResult {
        queue(songs, next: next, startIfEmpty: true)
    }

    /// A swipe on a song row: "play next" or "add to queue", per the user's setting.
    @discardableResult
    public func queueFromSwipe(_ song: Song) -> QueueEditResult {
        settings.swipeToPlayNext ? playNext(song) : addToQueue(song)
    }

    func queue(_ songs: [Song], next: Bool, startIfEmpty: Bool) -> QueueEditResult {
        guard !songs.isEmpty else { return .ignored }
        guard !controlsLocked else { return .refusedByHost }
        if startIfEmpty, state.isEmpty {
            return play(songs, index: 0)
        }
        var toAdd = songs
        if party.inParty {
            let slots = AutoplayPolicy.maxPartyUpcoming - state.upcomingCount
            guard slots > 0 else { return .partyQueueFull(limit: AutoplayPolicy.maxPartyUpcoming) }
            // A single song is refused outright rather than trimmed; a list takes what fits.
            toAdd = Array(songs.prefix(slots))
        }
        let current = state.currentSong
        let queueIndex = QueueCoordinator.findUserQueueInsertionIndex(
            timeline: state.songs, currentIndex: state.currentIndex, isNext: next)
        let entries = toAdd.map { song -> Song in
            // Queued under the playing entry's station and source, so "Playing from" keeps naming
            // what the listener is in the middle of.
            var queued = song.freshEntry
            queued.radioName = current?.radioName
            queued.playbackSource = current?.playbackSource ?? queueLabel
            queued.playbackSourceType = current?.playbackSourceType ?? .queue
            queued.playbackSourceId = current?.playbackSourceId
            return queued.asQueueEntry(.userQueue)
        }
        invalidateUndo(bumpRevision: true)
        onLocalIntent?()
        insertItems(entries, at: queueIndex)
        return .added(count: entries.count)
    }
}
