import BitChordCore
import Foundation

extension QualityUpgrade {

    // MARK: Becoming a candidate

    /// Records that `mediaId` is playing on less than was asked for — a lossy stream a source
    /// handed over, or YouTube's own because nothing answered in time. Called from the resolver, the
    /// only place that knows both what was requested and what came back.
    ///
    /// The track stays in ``NerdStats/racingLossless`` from here until the second look finishes, so
    /// the player keeps saying "Upgrading quality" rather than going blank and then possibly
    /// changing its mind.
    ///
    /// Not gated on the request being lossless: a source ranked above YouTube can be worth swapping
    /// to on bitrate alone, and requiring lossless meant a lookup still running got cancelled the
    /// moment YouTube won, so a 320 kbps source never finished and never played.
    ///
    /// - Returns: true if the track is now pending. When false, `inFlight` has been cancelled.
    @discardableResult
    public func settledForLess(
        _ mediaId: String,
        target: Target,
        inFlight: Task<ResolvedStream?, Never>? = nil,
        playing: StreamFormat? = nil,
        servedBy: String? = nil
    ) -> Bool {
        let refused = lock.withLock { state.refused.contains(mediaId) }
        let invalid = target.title.trimmingCharacters(in: .whitespaces).isEmpty || target.isVideo
        if invalid || refused || !search.hasUpgradeSource(excluding: servedBy) {
            inFlight?.cancel()
            return false
        }
        let displaced = lock.withLock {
            state.pending.updateValue(
                Pending(target: target, inFlight: inFlight, playing: playing, servedBy: servedBy), forKey: mediaId)
        }
        if let previousLookup = displaced?.inFlight, previousLookup != inFlight { previousLookup.cancel() }
        nerdStats.onLosslessRaceStart(mediaId)
        TrackLog.d(
            Self.logCategory,
            inFlight != nil
                ? "'\(target.title)' started on the fallback; its lookup is still running"
                : "below request for '\(target.title)'; will look again during playback",
            about: mediaId
        )
        return true
    }

    /// Whether `mediaId` is worth a second look — and hasn't already had one.
    public func isPending(_ mediaId: String?) -> Bool {
        guard let mediaId else { return false }
        return lock.withLock { state.pending[mediaId] != nil }
    }

    /// Stops offering `mediaId` any further upgrades this session — its last one is what broke it.
    /// The search that produced it is deterministic: asked again, the same catalogue returns the
    /// same dead URL. Called from the recovery path.
    public func refuseUpgrades(_ mediaId: String) {
        _ = lock.withLock { state.refused.insert(mediaId) }
        TrackLog.d(Self.logCategory, "\(mediaId) broke on its upgrade; no more swaps for it", about: mediaId)
    }

    /// Whether `mediaId`, playing from `uri` without ever having been resolved, is worth
    /// *evaluating* for a second look. The cheap half of ``adoptUnresolved(_:uri:target:playingMime:playing:)``:
    /// asked on the main thread every progress sample, touches nothing but the queue entry and the
    /// settings.
    public func couldStillUpgrade(_ mediaId: String, uri: String?) -> Bool {
        guard let uri, PlaybackURI.queryValue(PlaybackURI.videoIdParameter, in: uri) != nil,
            PlaybackURI.queryValue(PlaybackURI.musicVideoParameter, in: uri) != "1"
        else { return false }
        let blocked: Bool = lock.withLock {
            // Already upgraded: this *is* the better copy. Except when the listener asked by hand,
            // where the marker is on a *reverted* item and "this is the copy that was chosen" is the
            // very thing being overruled.
            if !state.handAsked.contains(mediaId),
                PlaybackURI.queryValue(Self.marker, in: uri) != nil
            {
                return true
            }
            return state.asked.contains(mediaId) || state.refused.contains(mediaId) || state.pending[mediaId] != nil
        }
        if blocked { return false }
        // Same widening as settledForLess: a track playing off the cache is worth a second look
        // whenever anything outranks YouTube, not only when lossless was asked for.
        return search.canSubstituteForYouTube
    }

    /// Marks a track that is playing without ever having been resolved.
    ///
    /// ``settledForLess(_:target:inFlight:playing:servedBy:)`` is reached from the resolver, which a
    /// track playing off the disk cache never reaches: the cache serves bytes already on disk
    /// without a resolve. The tracks hit hardest are the ones restored into the queue at launch —
    /// their bytes were written by a previous process, so they would play at last session's bitrate
    /// for ever while a freshly queued copy of the same song upgraded within seconds.
    ///
    /// - Parameters:
    ///   - playingMime: what the *decoder* says about this track's bytes
    ///     (``MeasuredAudioFormat/mimeType``). The one thing worth not doing here is hunting a
    ///     lossless copy of a track already playing one — which is exactly what a cache entry
    ///     written by a previous session's successful upgrade holds.
    ///   - playing: how good those bytes are, measured off the decoder or the cache entry's size.
    ///     This used to be hardcoded nil ("an unknown floor is conservative"). It is not
    ///     conservative: it is a floor nothing lossy clears, and it quietly narrowed the path to
    ///     lossless-only — a 320 kbps AAC found three times over and refused each time on
    ///     `playing?.kbps ?? return false`.
    /// - Returns: true if the track is now pending, i.e. worth calling ``lookAgain(_:playingDurationSec:)`` for.
    @discardableResult
    public func adoptUnresolved(
        _ mediaId: String,
        uri: String,
        target: Target,
        playingMime: String?,
        playing: StreamFormat?
    ) -> Bool {
        guard couldStillUpgrade(mediaId, uri: uri) else { return false }
        // `asked` is set only on the two *verdicts* below, not on adoption: pending keeps
        // couldStillUpgrade off an adopted track for exactly as long as the question is open, and
        // marking it answered before it was asked is what made a skip permanent.
        if NerdStats.isLosslessMime(playingMime) {
            _ = lock.withLock { state.asked.insert(mediaId) }
            // The codec is named because this line is a dead end, and without it a correct verdict
            // can't be told from one reached on the previous track's format.
            TrackLog.d(
                Self.logCategory,
                "'\(target.title)' is already playing \(playingMime ?? "") from cache; no second look needed",
                about: mediaId
            )
            return false
        }
        if target.title.trimmingCharacters(in: .whitespaces).isEmpty {
            _ = lock.withLock { state.asked.insert(mediaId) }
            return false
        }
        lock.withLock {
            state.pending[mediaId] = Pending(target: target, inFlight: nil, playing: playing, servedBy: nil)
        }
        nerdStats.onLosslessRaceStart(mediaId)
        TrackLog.d(
            Self.logCategory,
            "'\(target.title)' is playing \(playing?.summary ?? "an unmeasured stream") from cache "
                + "and was never resolved; looking for a better copy",
            about: mediaId
        )
        return true
    }

    // MARK: The second look

    /// Looks for a stream that actually satisfies the request, for a track already playing.
    ///
    /// The track stays in ``NerdStats/racingLossless`` when this returns a stream — the caller ends
    /// it (``NerdStats/onLosslessRaceEnd(_:)``) once the swap has landed or been given up on. The
    /// badge describes the *upgrade*, not the search, and the search now often finishes before the
    /// track it was for comes round.
    ///
    /// If the calling task is cancelled (the queue moved on), nothing is learned: the track stays
    /// pending and is asked about again if the listener comes back to it. That was the single
    /// biggest hole in the Android feature — two seconds on another track recorded a search that
    /// never finished as a settled "nothing better exists".
    ///
    /// - Parameter playingDurationSec: the runtime the *decoder* reports — the one thing here that
    ///   is measured rather than claimed. Candidates have to match it (or the catalogue's, when the
    ///   two disagree severely; see ``effectiveTargetDuration(expectedSec:playingSec:)``).
    /// - Returns: the better stream, or nil — in which case, unless cancelled, this track is not
    ///   asked about again this play.
    public func lookAgain(_ mediaId: String, playingDurationSec: Int?) async -> ResolvedStream? {
        guard let waiting = lock.withLock({ state.pending[mediaId] }) else { return nil }
        func complete(with stream: ResolvedStream?, target: Target) -> ResolvedStream? {
            answered(mediaId, generation: waiting.generation, with: stream, target: target)
        }
        guard search.hasUpgradeSource(excluding: waiting.servedBy) else {
            waiting.inFlight?.cancel()
            return complete(with: nil, target: waiting.target)
        }
        let expectedSec = waiting.target.durationSec
        let effectiveSec = Self.effectiveTargetDuration(expectedSec: expectedSec, playingSec: playingDurationSec)
        if Self.isSevereMismatch(expectedSec: expectedSec, actualSec: playingDurationSec) {
            TrackLog.w(
                Self.logCategory,
                "playing duration (\(playingDurationSec ?? 0) s) drifted severely from catalogue duration "
                    + "(\(expectedSec ?? 0) s); preserving catalogue duration for upgrade",
                about: mediaId
            )
        }
        let target = waiting.target.with(durationSec: effectiveSec)
        let playing = waiting.playing

        // The lookup still running when the fallback won the race gets first refusal: what it
        // returns is the stream that would have played with no seam at all. It is not taken on
        // trust, though — its match was made against a runtime *claimed* by whoever queued the
        // track, and cutting into a track already playing is a stricter question. Measured on
        // Android: a 189-second cut swapped into a 163-second song.
        if let lookup = waiting.inFlight {
            let late = await awaitUnlessCancelled(lookup)
            if Task.isCancelled { return notAnswered(mediaId, generation: waiting.generation) }
            if let late, search.isEligibleUpgrade(late), Self.worthSwapping(late.format, over: playing),
                Self.sameRecording(candidateSec: late.durationSeconds, playingSec: effectiveSec)
            {
                return complete(with: late, target: target)
            }
            // Named, as Android names it: the live lookup logged its find, so a refusal that said
            // nothing would read as a swap that happened.
            if let late {
                let lateLength = late.durationSeconds.map { String($0) } ?? "?"
                let playingLength = effectiveSec.map { String($0) } ?? "?"
                TrackLog.d(
                    Self.logCategory,
                    """
                    '\(target.title)': the live lookup's \(late.format.summary) (\(lateLength) s against\
                     \(playingLength) s playing)\u{20}
                    """
                        + "isn't worth swapping to; searching again",
                    about: mediaId
                )
            }
        }
        if Task.isCancelled { return notAnswered(mediaId, generation: waiting.generation) }

        // `upgradeFor`'s own preconditions: no search without a title, without a length to check
        // candidates against, or for a music video.
        if target.title.trimmingCharacters(in: .whitespaces).isEmpty || target.durationSec == nil || target.isVideo {
            return complete(with: nil, target: target)
        }

        // The lookup finished with nothing better, so the question is asked again from scratch —
        // this time waiting on every module, which is what the live path could not afford.
        do {
            let found = try await search.findUpgrade(
                for: target,
                playing: playing,
                excluding: waiting.servedBy,
                isWorthSwapping: { Self.worthSwapping($0.format, over: playing) }
            )
            if Task.isCancelled { return notAnswered(mediaId, generation: waiting.generation) }
            return complete(with: found, target: target)
        } catch is CancellationError {
            return notAnswered(mediaId, generation: waiting.generation)
        } catch {
            if Task.isCancelled { return notAnswered(mediaId, generation: waiting.generation) }
            // The search itself failed (no network, a source crashed). That is not an answer about
            // this track either, so it stays open for the next look.
            TrackLog.w(Self.logCategory, "second look for '\(target.title)' failed", error: error, about: mediaId)
            return notAnswered(mediaId, generation: waiting.generation)
        }
    }

    /// Records a verdict: the question has been asked, whatever the answer. Leaving it pending would
    /// re-run the whole search on every pause and resume, and leaving it out of `asked` would let
    /// adoptUnresolved offer it again at the next progress sample. Only a *no* ends the race here.
    func answered(
        _ mediaId: String, generation: UUID, with found: ResolvedStream?, target: Target
    ) -> ResolvedStream? {
        let followUp = found.flatMap { stream -> Pending? in
            guard needsLosslessFollowUp(stream.format) else { return nil }
            return Pending(target: target, inFlight: nil, playing: stream.format, servedBy: stream.sourceConfigId)
        }
        let recorded = lock.withLock {
            guard state.pending[mediaId]?.generation == generation else { return false }
            state.pending[mediaId] = nil
            state.asked.insert(mediaId)
            if let followUp { state.followUps[mediaId] = followUp }
            return true
        }
        guard recorded else { return nil }
        if found == nil { nerdStats.onLosslessRaceEnd(mediaId) }
        return found
    }

    /// The search was cancelled on its way to an answer: the track is left exactly as it was found,
    /// still pending, and only the badge goes out.
    private func notAnswered(_ mediaId: String, generation: UUID) -> ResolvedStream? {
        if lock.withLock({ state.pending[mediaId]?.generation == generation }) { nerdStats.onLosslessRaceEnd(mediaId) }
        return nil
    }

    /// Finishes an unsuccessful upgrade for the current play. A replay can try again.
    public func settleUnavailable(_ mediaId: String) {
        let lookup = lock.withLock {
            state.asked.insert(mediaId)
            state.followUps[mediaId] = nil
            state.shelved[mediaId] = nil
            return state.pending.removeValue(forKey: mediaId)?.inFlight
        }
        lookup?.cancel()
        nerdStats.onLosslessRaceEnd(mediaId)
    }

    /// A fresh play of `mediaId` has begun — re-open a verdict that no longer describes what is
    /// playing.
    ///
    /// `asked` is scoped to one playback, and nothing enforced that: playing the same song twice in
    /// one session read the *base* cache entry (YouTube's copy) the second time, and was refused a
    /// second look on the strength of a yes about the upgraded copy it was no longer playing.
    ///
    /// Guarded on the marker: an item that *is* the upgraded copy, or a hand-reverted
    /// `q=original`, is excluded by couldStillUpgrade on its own terms, and re-opening those would
    /// have the swap that just happened looked for again. This is a transition, not a progress
    /// sample, so pausing and resuming does not come through here.
    ///
    /// - Parameter rendition: the item's marker, via ``cacheTag(_:)`` — nil for an ordinary entry.
    public func onPlaybackStarted(_ mediaId: String, rendition: String?) {
        guard rendition == nil else { return }
        _ = lock.withLock { state.asked.remove(mediaId) }
    }

    /// Whether `mediaId` is *known* to be playing YouTube's own copy, so the player menu should
    /// offer to upgrade it rather than to revert it. See the static overload.
    public func isKnownToBePlayingYouTubesOwn(_ mediaId: String, rendition: String?) -> Bool {
        Self.isKnownToBePlayingYouTubesOwn(mediaId, rendition: rendition, streamChoice: streamChoice)
    }
}
