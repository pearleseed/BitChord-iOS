import BitChordCore
import Foundation

extension CrossfadeController {
    enum Phase: Equatable {
        /// Nothing in flight; watching for the next transition.
        case idle
        /// The standby is loading the incoming track at its cue. Silent and uncommitted.
        case arming
        /// Incoming rising on one deck, outgoing falling on the other.
        case fading
        /// The old deck has retired. Ease the new track back to its native tempo.
        case releasingTempo
        /// The sleep timer is due at this track's end: fading it to silence with nothing to follow.
        case sleepFade
        /// Something interrupted the fade; the outgoing track is being ramped away.
        case bailing
    }

    /// Tick cadence per phase: arming only waits on a buffer; a fade steps its gains every 30 ms.
    static func step(for phase: Phase) -> TimeInterval {
        switch phase {
        case .idle: return 0.25
        case .arming: return 0.04
        case .fading, .releasingTempo, .sleepFade: return 0.03
        case .bailing: return 0.015
        }
    }

    var isTransitioning: Bool { phase != .idle }

    /// Defer inserting another item onto the active deck while an Automix fade or tempo release runs.
    var defersPreload: Bool { smart && handedOff }

    /// A parked fade follows media time, but cancellation follows wall time. Arming
    /// also needs its next tick so that a pause can retire the standby deck.
    func needsTicks(playWhenReady: Bool) -> Bool {
        switch phase {
        case .idle: false
        case .arming, .bailing: true
        case .fading, .releasingTempo: playWhenReady || fadeDisabled
        case .sleepFade: playWhenReady
        }
    }

    var fadeDisabled: Bool { smart ? !host.automixActive : host.crossfadeSeconds <= 0 }

    /// The item the standby is being loaded with, while arming.
    var armedIncomingID: String? { phase == .arming ? armedItemID : nil }

    /// How long since the last transition finished, or nil if none has. For callers (a mid-track
    /// quality swap) that must stay off the session deck for a moment *after* a blend as well.
    func timeSinceTransition() -> TimeInterval? {
        settledAt.map { host.now - $0 }
    }

    /// The spec in flight (tests and diagnostics).
    var currentSpec: TransitionSpec? { phase == .idle ? nil : spec }

    // MARK: - Entry points

    /// A skip the listener asked for: drop any blend in flight and get out of the way. Called
    /// before the skip is carried out, so the outgoing track is already on its way down.
    func onSkipRequested() {
        if phase != .idle {
            bail()
        } else {
            publishHandoff(nil)
        }
    }

    /// The listener moved the playhead. No half-finished crossfade survives that.
    func onSeek() {
        if phase != .idle { bail() }
    }

    /// The session deck failed.
    func onError() {
        if phase != .idle { bail() }
    }

    /// What follows the current item changed. A transition armed for the old next item is loading
    /// the wrong track now; once handed off, the queue beyond the incoming track is irrelevant.
    func onUpcomingChanged(to id: String?) {
        if phase == .arming, id != armedItemID { bail() }
    }

    /// The session deck moved on by itself while a transition was being armed: the standby never
    /// got ready in time and the queue went on plainly.
    func onActiveAdvanced() {
        if phase == .arming || phase == .releasingTempo { bail() }
    }

    /// Loading the incoming track failed; there is nothing to fade up.
    func onArmFailed(itemID: String) {
        if phase == .arming, armedItemID == itemID { bail() }
    }

    /// The sleep timer is gone — spent by the track ending before the fade-out did, or turned off.
    /// A fade-out in flight hands the deck back at full volume now rather than on the next tick, so
    /// the track the engine has just cued (paused) can't start turned down.
    func onSleepTimerCleared() {
        guard phase == .sleepFade else { return }
        outgoing?.volume = 1
        outgoing = nil
        phase = .idle
        host.transitionStateChanged(isTransitioning: false)
    }

    /// Mirrors the session's play/pause onto the other audible deck. Run every tick, and at once
    /// when the engine changes transport, so audio-session interruptions, the sleep timer and the
    /// pause button all take the other half of a blend with them.
    func syncTransport() {
        guard phase == .fading || phase == .bailing, let outgoing else { return }
        let want = incoming?.playWhenReady ?? true
        if outgoing.playWhenReady != want { outgoing.playWhenReady = want }
    }

    /// Advances the state machine. Returns how long to wait before the next tick.
    @discardableResult
    func tick() -> TimeInterval {
        syncTransport()
        switch phase {
        case .idle: considerAutoTransition()
        case .arming: driveArming()
        case .fading: driveFade()
        case .releasingTempo: driveTempoRelease()
        case .sleepFade: driveSleepFade()
        case .bailing: driveBail()
        }
        return Self.step(for: phase)
    }

    /// Stops everything and hands the session deck back at full volume.
    func release() {
        if phase != .idle { finish(cancelled: true) }
        publishHandoff(nil)
        host.activeTransitionDeck.volume = 1
        host.activeTransitionDeck.setTransitionFilter(.open)
    }

    // MARK: - Planning

    private func considerAutoTransition() {
        let active = host.activeTransitionDeck
        // Only Automix marks a window; one it drew before being switched off would otherwise stay,
        // and a paused deck is exactly when it is switched off with no tick getting past the next line.
        if !host.automixActive { host.transitionWindowChanged(nil) }
        guard active.isPlaying else { return }
        if host.transitionsSuspended {
            host.transitionWindowChanged(nil)
            host.mixInProgressChanged(false)
            return
        }
        guard let current = host.transitionCurrentItem, let upcoming = host.transitionUpcomingItem else {
            host.transitionWindowChanged(nil)
            return
        }
        guard let end = host.transitionCurrentEnd, end > 0 else { return }
        // Repeat-one would crossfade the track into itself.
        if upcoming.id == current.id {
            host.transitionWindowChanged(nil)
            return
        }
        if host.automixActive {
            considerSmartTransition(current: current, upcoming: upcoming, end: end)
            return
        }
        let configured = host.crossfadeSeconds
        guard configured > 0 else { return }
        let fade = Self.fadeLength(configured: configured, duration: end)
        guard fade > 0 else { return }
        let remaining = end - active.position
        if host.sleepsAfterCurrentTrack {
            // No next track to fade into: run the same fade against silence. No arm lead, since
            // nothing is buffering.
            guard remaining <= fade else { return }
            beginSleepFadeOut(fade)
            return
        }
        // Arm early: the standby has to open the incoming track and buffer to its cue before the
        // fade is due, not start then.
        guard remaining <= fade + Self.armLead else { return }
        begin(.crossfade(endingAt: end, overlap: fade), smart: false, incoming: upcoming)
    }

    private func considerSmartTransition(current: PlayableItem, upcoming: PlayableItem, end: TimeInterval) {
        // Automix's analysis and cueing never apply to either side of a video row.
        if current.isVideoOrigin || upcoming.isVideoOrigin {
            host.transitionWindowChanged(nil)
            host.mixInProgressChanged(false)
            return
        }
        let active = host.activeTransitionDeck
        let fallback = host.crossfadeSeconds > 0 ? host.crossfadeSeconds : Self.defaultSmartFallback
        let planned: TransitionSpec?
        if let planner = host.transitionPlanner {
            planned = planner.transitionSpec(
                for: TransitionContext(
                    outgoing: current,
                    incoming: upcoming,
                    position: active.position,
                    duration: end,
                    incomingDuration: host.transitionUpcomingDuration,
                    fallbackOverlap: fallback
                ))
        } else {
            // No planner wired: what the planner answers for a pair with no analysis — a plain fade
            // of the fallback length.
            let fade = Self.fadeLength(configured: fallback, duration: end)
            planned = fade > 0 ? .crossfade(endingAt: end, overlap: fade) : nil
        }
        guard let spec = planned else {
            host.transitionWindowChanged(nil)
            return
        }
        host.transitionWindowChanged(
            spec.markerVisible
                ? TransitionWindow(
                    start: min(max(spec.startTime / end, 0), 1),
                    end: min(max(spec.endTime / end, 0), 1)
                ) : nil)
        guard spec.overlap > 0 else { return }
        let remaining = spec.startTime - active.position
        if host.sleepsAfterCurrentTrack {
            guard remaining <= 0 else { return }
            beginSleepFadeOut(spec.overlap)
            return
        }
        // Same arm-ahead margin, measured against the plan's own start: an analysed mix-out point
        // can sit well before the file ends.
        guard remaining <= Self.armLead else { return }
        begin(spec, smart: true, incoming: upcoming)
    }

    /// The configured length, kept off tracks too short to spend it on: a fade that swallows a
    /// third of a song stops being a transition and starts being the arrangement.
    static func fadeLength(configured: TimeInterval, duration: TimeInterval?) -> TimeInterval {
        guard let duration, duration > 0 else { return configured }
        return max(min(configured, duration / 3), 0)
    }
}
