import BitChordCore
import Foundation

// MARK: - Coordinator

/// Makes the player obey the party, and the party obey this player.
///
/// The hard part is not moving the playhead, it is knowing *who moved it*. A binder that
/// reacts to player events and republishes them echoes its own corrections around the party
/// forever. This one never guesses, because the two directions arrive through physically
/// different doors: outbound is `noteLocalIntent()`, called only for *user* actions (and
/// the queue moving on by itself at the end of a track); inbound is `reconcile()`, which
/// commands the bridge directly. So nothing this class does to the player can ever come
/// back to it as an intent.
///
/// One deliberate consequence: a pause this app did not ask for — audio focus lost to
/// another app, a call — is *not* published. One person taking a call does not stop the
/// music for everyone else. That device also stops *following* until its own user asks to
/// come back (`noteExternalPause()` / `noteLocalIntent()`), as a catch-up rather than a
/// control: the gap opened by being away belongs to the device that was away, and
/// publishing it as a seek would haul four other people back to where one of them took a
/// phone call. (Ports `PartySync` in `playback/PartySync.kt`.)
public actor PartySyncCoordinator {
    let client: PartyClient
    let bridge: any PartyPlayerBridge
    let stash: (any PartyQueueStashing)?
    let monotonicMs: () -> Int64

    private var tickTask: Task<Void, Never>?
    private var stateTask: Task<Void, Never>?
    private var publishTask: Task<Void, Never>?
    var startTask: Task<Void, Never>?
    /// Pauses the user has pressed, and how many there had been when the latest play was
    /// pressed. A play still suspended in `shouldDeferPlay` can then tell that a pause landed
    /// after it, whenever the actor happened to run each: that pause is the last word.
    private var pauseIntents = 0
    private var pausesAtLastPlayPress = 0

    /// Until when `reconcile` should keep its hands off: set on every local intent, so the
    /// party state — which still describes the world before the button was pressed until
    /// the server's echo lands — is not reconciled against in that window.
    var reconcileQuietUntilMs: Int64 = 0
    /// The party seqs at which this device's own controls will all have landed. Not "the
    /// seq before I published": choosing a track publishes *two* controls (queue, then
    /// track), and the party is torn between them — clearing on the first let reconcile
    /// haul the player back off the song the user just picked.
    var awaitPlaybackSeq = Int64.max
    var awaitQueueSeq = Int64.max
    /// The last party control this device put itself exactly on: a discontinuity everybody
    /// lands on precisely, matched without regard to the drift limit — including on the
    /// device that issued it, which otherwise keeps the head start issuing it gave it.
    var alignedSeq: Int64 = -1
    var lastAnchorMs: Int64 = 0
    var lastPositionMs: Int64 = 0
    var lastTrackId: String?
    var lastIsPlaying = false
    var loadingVideoId: String?
    var drift = PartyDriftPolicy()
    /// Another app has the audio: follow nothing until this device's own user asks back.
    var focusLost = false
    /// The user asked to come back after `focusLost`: behind by however long they were away,
    /// a gap this device closes by saying nothing and letting reconcile catch it up.
    var rejoining = false
    /// A listener in a locked party paused their own device. The party plays on without
    /// them; reconcile still follows in every respect that is not audible and simply does
    /// not start the player or chase the playhead.
    var locallyPaused = false
    private var queueDragActive = false
    private var queueDragDirty = false
    var lastPartyCode: String?

    private var lastReconcileKey: ReconcileKey?

    public init(
        client: PartyClient,
        bridge: any PartyPlayerBridge,
        stash: (any PartyQueueStashing)? = nil,
        monotonicMs: @escaping () -> Int64 = PartyServerClock.systemMonotonicMs
    ) {
        self.client = client
        self.bridge = bridge
        self.stash = stash
        self.monotonicMs = monotonicMs
    }

}

extension PartySyncCoordinator {

    /// What makes a party state worth reconciling at once: a control landing, joining or
    /// leaving, the first pong. Not the round-trip counter every pong moves.
    private struct ReconcileKey: Equatable {
        var seq: Int64
        var queueSeq: Int64
        var code: String?
        var clockSynced: Bool
    }

    public func start() {
        stop()
        lastReconcileKey = nil
        // Subscribe to client state transitions and only run the 700 ms clock/drift tick loop
        // while actively in a party (zero idle wakeups otherwise).
        stateTask = Task { [weak self] in
            guard let self else { return }
            for await state in await self.client.stateStream() {
                if Task.isCancelled { return }
                await self.updateTickLoop(inParty: state.inParty)
                await self.reconcileIfChanged(state)
            }
        }
    }

    public func stop() {
        tickTask?.cancel()
        tickTask = nil
        stateTask?.cancel()
        stateTask = nil
        publishTask?.cancel()
        startTask?.cancel()
    }

    private func updateTickLoop(inParty: Bool) {
        if inParty {
            guard tickTask == nil else { return }
            tickTask = Task { [weak self] in
                guard let self else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(PartyLimits.tickMs) * 1_000_000)
                    if Task.isCancelled { return }
                    await self.tick()
                }
            }
        } else {
            tickTask?.cancel()
            tickTask = nil
        }
    }

    private func reconcileIfChanged(_ state: PartySessionState) async {
        let key = ReconcileKey(
            seq: state.playback.seq, queueSeq: state.queue.seq,
            code: state.code, clockSynced: state.clockSynced)
        guard key != lastReconcileKey else { return }
        lastReconcileKey = key
        await reconcile(party: state)
    }

    func tick() async {
        let party = await client.state
        if party.inParty { await client.ensureConnected() }
        await reconcile(party: party)
    }

    // MARK: - Outbound

    /// The user did something to playback on this device — or the queue moved on by itself.
    /// Debounced, because one gesture is several calls (load, prepare, play); publishing each
    /// would put three controls on the wire for one tap.
    ///
    /// - Parameter paused: the user asked for silence. A play still waiting on the party's start
    ///   dies with it, or the fallback would start the player under the pause.
    public func noteLocalIntent(paused: Bool = false) async {
        // Before the first suspension, so the order the actor sees presses in is the order they
        // were made: a later `notePlayPress` can never be counted before this pause.
        if paused {
            pauseIntents += 1
            startTask?.cancel()
            await client.setAwaitingStart(false)
        }
        let party = await client.state
        guard party.inParty, !party.controlsLocked else { return }
        if focusLost {
            focusLost = false
            rejoining = true
        }
        reconcileQuietUntilMs = monotonicMs() + PartyLimits.intentQuietMs
        awaitPlaybackSeq = .max
        awaitQueueSeq = .max
        // A row dragged through the queue calls this once per neighbour it crosses: parked
        // here and published once, when the row lands.
        if queueDragActive {
            queueDragDirty = true
            publishTask?.cancel()
            return
        }
        publishTask?.cancel()
        publishTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(PartyLimits.publishDebounceMs) * 1_000_000)
            if Task.isCancelled { return }
            await self.publish()
        }
    }

    public func beginQueueDrag() { queueDragActive = true }

    /// The row was dropped (or the drag cancelled): flushes anything parked by intents.
    public func endQueueDrag() async {
        queueDragActive = false
        if queueDragDirty {
            queueDragDirty = false
            await noteLocalIntent()
        }
    }

    /// The player's audibility moved for a reason only visible as it happens: another app
    /// took the audio permanently. While set, nothing follows and nothing is published.
    public func noteExternalPause() async {
        guard (await client.state).inParty else { return }
        focusLost = true
        await client.setAwaitingStart(false)
        startTask?.cancel()
    }

    /// Audible again by some route — a rejoin, a headset button. Following is right again.
    public func noteAudibleAgain() {
        focusLost = false
    }

    /// Play or pause for a listener whose party is locked to its host. Returns true when it
    /// handled it: the press moves this device and nothing else, publishes nothing, and is
    /// never deferred. Resuming rejoins wherever the party has *got to* — the radio model.
    public func onLockedTransport(playing: Bool) async -> Bool {
        let party = await client.state
        guard party.controlsLocked else { return false }
        guard await bridge.snapshot() != nil else { return false }
        if playing {
            locallyPaused = false
            // Pressing play is asking to come back, whatever took the audio away.
            focusLost = false
            // Nothing to join while the party itself is paused: starting here would play
            // alone for the tick it takes reconcile to notice and pause again.
            guard party.playback.isPlaying else { return true }
            if party.clockSynced, let want = party.positionMs(serverNowMs: await clientClockNow()) {
                await bridge.seek(to: want)
            }
            await bridge.play()
        } else {
            locallyPaused = true
            // A play deferred before the lock is still waiting; its fallback would start the
            // player under this pause, so the wait dies with it.
            startTask?.cancel()
            await client.setAwaitingStart(false)
            await bridge.pause()
        }
        return true
    }

    /// The user pressed play. Called first, with nothing awaited before it, so the pause count
    /// it takes is the one at the press: `shouldDeferPlay` then knows whether a pause came later.
    public func notePlayPress() {
        pausesAtLastPlayPress = pauseIntents
    }

    /// Whether a `play()` from this device should be held back for the party. True means the
    /// caller must *not* start the player: this class will, at the instant the server
    /// schedules for everyone — a few hundred milliseconds out, and the difference between
    /// honouring it and not is the difference between a party and a device permanently ahead
    /// of one. False whenever the party could not schedule anything, so play behaves exactly
    /// as it does outside this feature; the press is never swallowed.
    public func shouldDeferPlay() async -> Bool {
        let party = await client.state
        guard party.inParty, party.connection == .live, party.clockSynced else { return false }
        // Already going: `play()` on a player that never stopped does nothing anywhere, and
        // swallowing it here would arm a wait that nothing can end.
        if await bridge.snapshot()?.isPlaying == true { return false }
        // A pause pressed after this play is the last word: the press is swallowed, and no
        // wait is armed for the fallback to start the player under it.
        if pauseIntents != pausesAtLastPlayPress { return true }
        await client.setAwaitingStart(true)
        if pauseIntents != pausesAtLastPlayPress {
            await client.setAwaitingStart(false)
            return true
        }
        deferredPlayFallback()
        return true
    }

    /// The press must do something even if the party cannot answer: a control can be lost,
    /// and a socket can be up in name only. Left to the echo alone, that case is a play
    /// button that does nothing — far worse than being briefly out of step.
    private func deferredPlayFallback() {
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: UInt64(PartyLimits.deferredPlayTimeoutMs) * 1_000_000)
            if Task.isCancelled { return }
            await self.endDeferredWait()
        }
    }

    private func endDeferredWait() async {
        guard await client.awaitingStart else { return }
        await client.setAwaitingStart(false)
        // Every pause route cancels this task before it awaits anything.
        if await bridge.snapshot()?.isPlaying == false, !Task.isCancelled {
            await bridge.play()
        }
    }
}
