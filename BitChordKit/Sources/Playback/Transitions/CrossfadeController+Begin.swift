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
        startRequested = false
        scheduledStart = false
        armedSpeed = host.playbackSpeed
        fadeSpan = spec.overlap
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
        host.armIncoming(item, cue: spec.incomingCueTime, rate: armedSpeed * Float(stretch))
    }

    /// Waits for the standby to be ready at its cue and for the outgoing track to reach the fade.
    func driveArming() {
        guard let out = outgoing, let into = incoming else { return bail() }
        guard stillWorthFading() else { return bail() }
        // Paused while armed: the transition is no longer imminent, and holding a prepared decoder
        // open against a stopped player is worse than arming again on resume.
        guard out.playWhenReady else { return bail() }
        if !startRequested, !requestIncomingStart(out: out, into: into) { return }
        if smart, !confirmIncomingStart(out: out, into: into) { return }
        startFade()
        if smart, phase == .fading { driveFade() }
    }

    private func requestIncomingStart(out: TransitionDeck, into: TransitionDeck) -> Bool {
        if host.now > armDeadline, !into.isReadyToPlay {
            bail()
            return false
        }
        guard into.isReadyToPlay, out.isPlaying else { return false }
        let remaining = spec.startTime - out.position
        let speed = Double(armedSpeed)
        let lead = smart ? max(startLatency, 0.35) : startLatency
        guard remaining <= lead * speed else { return false }

        fadeCue = into.position
        let initialGain = spec.incomingGain.gain(at: 0)
        if into.volume != initialGain { into.volume = initialGain }
        scheduledStart = smart && into.scheduleMix(with: out, at: spec.startTime)
        if !scheduledStart {
            guard remaining <= startLatency * speed else { return false }
            into.playWhenReady = true
        }
        startRequested = true
        fadeStartedAt = host.now
        // Scheduling lead is intentional, not a measurement of decoder latency.
        latencyMeasured = scheduledStart
        return true
    }

    private func confirmIncomingStart(out: TransitionDeck, into: TransitionDeck) -> Bool {
        // Leave the old player and its gapless queue intact until media actually advances.
        guard into.isPlaying, into.position > fadeCue else {
            if into.isIdle || into.hasEnded || host.now - fadeStartedAt > 1.5 { bail() }
            return false
        }
        let skew = out.position - spec.startTime - (into.position - fadeCue) / stretch
        // A late decoder must not leave the new track half-muted at the old track's end.
        // Keep the planned grid for normal clock jitter.
        if skew > Self.step(for: .arming) {
            fadeSpan = max(0.001, spec.overlap - skew)
        }
        PlaybackLog.debug("automix scheduled=\(scheduledStart) start skew=\(skew)s")
        return true
    }

    private var stretch: Double {
        spec.incomingRate.isFinite && spec.incomingRate > 0 ? spec.incomingRate : 1
    }

    private func startFade() {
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
        let cap = remainingIncoming.map { $0 / (3 * stretch) } ?? .infinity
        let span = max(min(fadeSpan, cap), 0.001)
        let contentElapsed = max(into.position - fadeCue, 0)
        // Both players share the listener's speed. Only the incoming one has the extra stretch.
        let elapsed = contentElapsed / stretch
        let progress = min(max(elapsed / span, 0), 1)
        if !latencyMeasured, elapsed > 0 { measureStartLatency(contentElapsed: contentElapsed) }

        into.volume = spec.incomingGain.gain(at: progress)
        out.volume = spec.outgoingGain.gain(at: progress)
        rideFilters(progress)

        if fadeDisabled {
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
        let rate = Double(armedSpeed) * stretch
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

    func driveTempoRelease() {
        guard let into = incoming, !fadeDisabled, !into.hasEnded, !into.isIdle,
            host.playbackSpeed == armedSpeed
        else { return finish() }
        let progress = max(0, into.position - releasePosition) / Self.releaseDuration
        guard progress < 1 else { return finish() }
        // A rate write can re-prime the time-pitch stage. Let it render before another change.
        guard into.isPlaying, host.now - lastTempoUpdate >= 0.35 else { return }
        lastTempoUpdate = host.now
        let smooth = progress * progress * (3 - 2 * progress)
        host.setRate(armedSpeed * Float(1 + (stretch - 1) * (1 - smooth)), on: into)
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
        if phase == .releasingTempo { return finish() }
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
        // A seek can cancel a parked fade whose clock is asleep.
        host.transitionStateChanged(isTransitioning: true)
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
        if phase == .fading, smart, !cancelled, stretch != 1, let incoming,
            host.playbackSpeed == armedSpeed, !incoming.hasEnded, !incoming.isIdle
        {
            incoming.volume = 1
            lastTempoUpdate = host.now
            releasePosition = incoming.position
            phase = .releasingTempo
            if let outgoing { host.retire(outgoing) }
            outgoing = nil
            return
        }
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
