import BitChordCore
import Foundation

extension CrossfadeController {

    // MARK: - Transition lifecycle

    /// Loads the standby with the incoming track at the cue, silent. Nothing is committed: a skip,
    /// a queue edit or a pause during arming costs only the standby's decoder.
    func begin(_ spec: TransitionSpec, smart: Bool, incoming item: PlayableItem) {
        let out = host.activeTransitionDeck
        let into = host.standbyTransitionDeck
        guard out !== into else { return }
        let outgoingItem = host.transitionCurrentItem
        self.spec = spec
        self.smart = smart
        armedItemID = item.id
        armDeadline = host.now + Self.armTimeout
        handedOff = false
        outgoing = out
        incoming = into
        nextTransitionID += 1
        activeHandoff = TransitionHandoff(
            id: nextTransitionID,
            outgoingItemID: outgoingItem?.id ?? "",
            incomingItemID: item.id,
            outgoingTrackID: outgoingItem?.trackID ?? "",
            incomingTrackID: item.trackID,
            outgoingArtworkURL: outgoingItem?.song?.thumbnailUrl ?? outgoingItem?.artworkURL?.absoluteString,
            incomingArtworkURL: item.song?.thumbnailUrl ?? item.artworkURL?.absoluteString,
            isSmartMix: smart,
            phase: .armed,
            elapsedMs: 0,
            lengthMs: max(Int((spec.overlap * 1_000).rounded()), 0)
        )
        PlaybackLog.debug(
            """
            arm \(smart ? "smart" : "standard") fade=\(spec.overlap)s start=\(spec.startTime)s\
             cue=\(spec.incomingCueTime)s rate=\(spec.incomingRate) at=\(out.position)s
            """,
            about: item.trackID
        )
        phase = .arming
        host.transitionStateChanged(isTransitioning: true)
        publishHandoff(activeHandoff)
        // Stacks the beatmatch stretch on the listener's speed rather than replacing it.
        host.armIncoming(item, cue: spec.incomingCueTime, rate: host.playbackSpeed * Float(spec.incomingRate))
    }

    /// Waits for the standby to be ready at its cue and for the outgoing track to reach the fade.
    func driveArming() {
        guard let out = outgoing, let into = incoming else { return bail() }
        guard stillWorthFading() else { return bail() }
        // Paused while armed: the transition is no longer imminent, and holding a prepared decoder
        // open against a stopped player is worse than arming again on resume.
        guard out.playWhenReady else { return bail() }
        let ready = into.isReadyToPlay
        if host.now > armDeadline, !ready { return bail() }
        // Early by the start latency, converted to the outgoing track's own time.
        let lead = startLatency * Double(max(host.playbackSpeed, 0))
        let atFadePoint = spec.endTime <= 0 || spec.endTime - out.position <= spec.overlap + lead
        guard atFadePoint, ready else { return }
        startFade()
    }

    /// Starts the incoming track and moves the session onto it, as its first note sounds.
    private func startFade() {
        guard let into = incoming else { return bail() }
        into.volume = spec.incomingGain.gain(at: 0)
        fadeCue = into.position
        into.playWhenReady = true
        fadeStartedAt = host.now
        latencyMeasured = false
        handedOff = true
        // Fading before the host hears of it: the handoff asks the queue what follows the incoming
        // track, and that answer arriving while this still read as arming would bail the very
        // transition it completes — snapping the incoming track to full volume for a tick.
        // Publish `.fading` and `mixInProgress` before the handoff too so synchronous observers
        // see the fading state and a re-entrant bail is never overwritten on return.
        phase = .fading
        if var handoff = activeHandoff {
            handoff.phase = .fading
            handoff.elapsedMs = 0
            handoff.lengthMs = max(Int((spec.overlap * 1_000).rounded()), 0)
            activeHandoff = handoff
            publishHandoff(handoff)
        }
        host.mixInProgressChanged(smart && spec.isRealMix)
        host.handOffToStandby()
        // The queue has moved on, so a window drawn on the old track's scrubber is stale.
        host.transitionWindowChanged(nil)
    }

    /// The crossfade proper, driven off the incoming track's position so a pause parks it.
    func driveFade() {
        guard let out = outgoing, let into = incoming else { return bail() }
        // Measured from the cue, not from zero: a track cued at 0:45 is not 45 s into its fade.
        let remainingIncoming = into.knownDuration.map { max($0 - fadeCue, 0) }
        let cap = remainingIncoming.map { $0 / 3 } ?? .infinity
        let span = max(min(spec.overlap, cap), 0.001)
        let elapsed = max(into.position - fadeCue, 0)
        let progress = min(max(elapsed / span, 0), 1)
        if !latencyMeasured, elapsed > 0 { measureStartLatency(contentElapsed: elapsed) }

        into.volume = spec.incomingGain.gain(at: progress)
        out.volume = spec.outgoingGain.gain(at: progress)
        rideFilters(progress)

        let switchedOff = smart ? !host.automixActive : host.crossfadeSeconds <= 0
        if switchedOff {
            finish(cancelled: true)
            return
        }
        let lengthMs = max(Int((span * 1_000).rounded()), 1)
        let elapsedMs = min(max(Int((elapsed * 1_000).rounded()), 0), lengthMs)
        if progress >= 1 || out.hasEnded || out.isIdle {
            if var handoff = activeHandoff {
                handoff.lengthMs = lengthMs
                activeHandoff = handoff
            }
            finish(cancelled: false)
            return
        }
        if var handoff = activeHandoff {
            handoff.phase = .fading
            handoff.lengthMs = lengthMs
            handoff.elapsedMs = elapsedMs
            activeHandoff = handoff
            publishHandoff(handoff)
        }
    }

    /// The first tick the incoming track is heard: how much of the wall time since `play()` its
    /// position does not account for is the latency.
    private func measureStartLatency(contentElapsed: TimeInterval) {
        latencyMeasured = true
        let rate = Double(host.playbackSpeed) * spec.incomingRate
        guard rate > 0 else { return }
        let measured = (host.now - fadeStartedAt) - contentElapsed / rate
        guard measured.isFinite else { return }
        let clamped = min(max(measured, 0), Self.maxStartLatency)
        startLatency = startLatency > 0 ? (startLatency + clamped) / 2 : clamped
    }

    private func rideFilters(_ progress: Double) {
        let cutoffs = spec.filters.cutoffs(at: progress)
        incoming?.setTransitionFilter(cutoffs.incoming)
        outgoing?.setTransitionFilter(cutoffs.outgoing)
    }

    /// Fades the track playing now to silence over `fade` and pauses — the span a real transition
    /// would have spent on this side of the blend. Deliberately not ``begin`` with no incoming
    /// track: preparing a second decoder only to throw it away is the work this exists to skip.
    func beginSleepFadeOut(_ fade: TimeInterval) {
        let out = host.activeTransitionDeck
        sleepFadeLength = max(fade, 0.001)
        sleepFadeStartPosition = out.position
        sleepFadeStartGain = out.volume
        outgoing = out
        incoming = nil
        handedOff = false
        PlaybackLog.debug("sleep timer due: fading out over \(fade)s instead of transitioning")
        phase = .sleepFade
        host.transitionStateChanged(isTransitioning: true)
    }

    func driveSleepFade() {
        guard let out = outgoing else { return finishSleepFade() }
        // The timer was turned off mid-fade: hand the track back at full volume.
        guard host.sleepsAfterCurrentTrack else {
            out.volume = 1
            outgoing = nil
            phase = .idle
            host.transitionStateChanged(isTransitioning: false)
            return
        }
        let elapsed = max(out.position - sleepFadeStartPosition, 0)
        let progress = min(max(elapsed / sleepFadeLength, 0), 1)
        out.volume = sleepFadeStartGain * TransitionGainCurve.equalPowerFall.gain(at: progress)
        if progress >= 1 || out.hasEnded || out.isIdle {
            finishSleepFade()
        }
    }

    func finishSleepFade() {
        let out = outgoing
        outgoing = nil
        phase = .idle
        if let out { host.finishSleepFade(on: out) }
        host.transitionStateChanged(isTransitioning: false)
    }

    func driveBail() {
        guard let out = outgoing else { return finish() }
        let progress = (host.now - bailStartedAt) / Self.bailDuration
        if progress < 1 {
            out.volume = bailFromGain * TransitionGainCurve.equalPowerFall.gain(at: progress)
            return
        }
        finish()
    }

    /// Abandons whatever is in flight. Before the handoff the session deck is untouched and the
    /// standby is a silent scratch deck: just retire it. After it, the session has moved and can't
    /// move back, so the outgoing track is taken away gracefully.
    func bail() {
        guard phase != .idle, phase != .bailing else { return }
        PlaybackLog.debug("bail from \(phase)")
        host.mixInProgressChanged(false)
        emitHandoffCancelled()
        guard handedOff else { return finish(cancelled: true) }
        // Glided open rather than snapped (the processor glides): a bail can catch a bass swap
        // mid-handover with the incoming track's low end lifted out.
        incoming?.setTransitionFilter(.open)
        outgoing?.setTransitionFilter(.open)
        incoming?.volume = 1
        bailFromGain = outgoing?.volume ?? 0
        bailStartedAt = host.now
        phase = .bailing
    }

    func finish(cancelled: Bool = false) {
        if phase != .idle { settledAt = host.now }
        host.mixInProgressChanged(false)
        if var handoff = activeHandoff {
            handoff.phase = cancelled ? .cancelled : .completed
            handoff.elapsedMs = cancelled ? 0 : handoff.lengthMs
            activeHandoff = nil
            publishHandoff(handoff)
        }
        incoming?.setTransitionFilter(.open)
        outgoing?.setTransitionFilter(.open)
        if handedOff {
            if let incoming {
                incoming.volume = 1
                // Undoes the beatmatch stretch; idempotent when there was none.
                host.setRate(host.playbackSpeed, on: incoming)
            }
            if let outgoing { host.retire(outgoing) }
        } else {
            outgoing?.volume = 1
            if let incoming { host.retire(incoming) }
        }
        outgoing = nil
        incoming = nil
        handedOff = false
        armedItemID = nil
        phase = .idle
        host.transitionStateChanged(isTransitioning: false)
    }

    func emitHandoffCancelled() {
        guard var handoff = activeHandoff else { return }
        handoff.phase = .cancelled
        handoff.elapsedMs = 0
        activeHandoff = nil
        publishHandoff(handoff)
    }

    func publishHandoff(_ handoff: TransitionHandoff?) {
        guard lastPublishedHandoff != handoff else { return }
        lastPublishedHandoff = handoff
        host.transitionHandoffChanged(handoff)
    }

    /// Still a next track, and still switched on by whichever setting armed this one.
    private func stillWorthFading() -> Bool {
        let stillOn = smart ? host.automixActive : host.crossfadeSeconds > 0
        return stillOn && host.transitionUpcomingItem?.id == armedItemID
    }
}
