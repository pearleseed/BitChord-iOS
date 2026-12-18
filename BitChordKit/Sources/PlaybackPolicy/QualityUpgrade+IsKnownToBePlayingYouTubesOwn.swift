import BitChordCore
import Foundation

extension QualityUpgrade {

    /// Whether `mediaId` is *known* to be playing YouTube's own copy.
    ///
    /// Both halves are required, and each rules out a different wrong answer:
    /// - **No upgrade marker on the item.** ``StreamChoice`` records the copy the *first* resolve
    ///   settled on and is not cleared when an upgrade swaps a better one in, so on an upgraded
    ///   track it still names YouTube — and that track is exactly the one that should keep "Revert".
    /// - **A recorded choice that is not a substitute.** None means nothing resolved this track in
    ///   this process — it is playing off the disk cache, contents genuinely unknown — and "Revert"
    ///   stays on offer as the escape hatch for a substitution nothing announced.
    public static func isKnownToBePlayingYouTubesOwn(
        _ mediaId: String,
        rendition: String?,
        streamChoice: StreamChoice = .shared
    ) -> Bool {
        guard rendition == nil else { return false }
        return streamChoice.stream(for: mediaId) != nil && !streamChoice.isSubstitute(mediaId)
    }

    /// Test seam: whether `mediaId` has had its second look this play.
    func hasAnswered(_ mediaId: String) -> Bool {
        withState { $0.asked.contains(mediaId) }
    }

    /// Test seam: puts `mediaId` in the state a completed second look leaves it.
    func markAnsweredForTest(_ mediaId: String) {
        _ = withState { $0.asked.insert(mediaId) }
    }

    /// Abandons the second look for `mediaId` — the queue has moved on. Cancels any lookup it held.
    public func forget(_ mediaId: String) {
        let (pending, followUp): (Pending?, Pending?) = withState { state in
            let pending = state.pending.removeValue(forKey: mediaId)
            let followUp = state.followUps.removeValue(forKey: mediaId)
            state.forced[mediaId] = nil
            state.shelved[mediaId] = nil
            state.auditioning.remove(mediaId)
            // A request made by hand is about the track the listener was listening to. Once the
            // queue has moved off it there is nothing left to honour.
            state.handAsked.remove(mediaId)
            return (pending, followUp)
        }
        pending?.inFlight?.cancel()
        followUp?.inFlight?.cancel()
        nerdStats.onLosslessRaceEnd(mediaId)
    }

    /// The queue moved off `mediaId`: its lookups stop, but an open question stays open and a
    /// shelved copy stays shelved, for a return visit. Coming back to a row whose opened audio the
    /// player still holds resolves nothing, so nothing else would ask again — this is the promise
    /// ``lookAgain(_:playingDurationSec:)`` makes about a cancelled search.
    public func setAside(_ mediaId: String) {
        let (inFlight, followUp): (Task<ResolvedStream?, Never>?, Pending?) = withState { state in
            let inFlight = state.pending[mediaId]?.inFlight
            state.pending[mediaId]?.inFlight = nil
            state.pending[mediaId]?.generation = UUID()
            let followUp = state.followUps.removeValue(forKey: mediaId)
            state.forced[mediaId] = nil
            state.auditioning.remove(mediaId)
            state.handAsked.remove(mediaId)
            return (inFlight, followUp)
        }
        inFlight?.cancel()
        followUp?.inFlight?.cancel()
        nerdStats.onLosslessRaceEnd(mediaId)
    }

    /// Re-opens the upgrade question for `mediaId` because the listener asked (the player menu's
    /// "Upgrade quality"). Both sets this clears hold a *no* that is right for the automatic path
    /// and does not survive being contradicted by the listener. A lookup already in flight is left
    /// alone: it is the answer being waited for, not a stale one.
    public func askByHand(_ mediaId: String) {
        withState { state in
            state.handAsked.insert(mediaId)
            state.asked.remove(mediaId)
            state.refused.remove(mediaId)
        }
    }

    /// The session side of "Upgrade quality" (Android `PlaybackService.upgradeQualityNow`).
    ///
    /// Ignored without charging the cooldown when this track's upgrade is already running (the UI
    /// disables the row too, but this is the authoritative boundary for controllers like CarPlay).
    /// Otherwise throttled to one accepted request per ``manualUpgradeCooldownMs``; when accepted,
    /// the track is unpinned from its original, its verdicts are reopened (``askByHand(_:)``), and
    /// the caller should drop any completed addon answers for it and start the second look.
    ///
    /// Nothing is replaced: the item is left playing and the search runs under it, so the listener
    /// hears one cut — for the change they asked for — instead of a pointless restart first.
    ///
    /// - Parameters:
    ///   - nowMs: a monotonic clock in milliseconds.
    ///   - upgradeRunning: whether the player's own upgrade job for this track is active.
    public func requestByHand(
        _ mediaId: String,
        nowMs: Int64,
        upgradeRunning: Bool,
        originalVersion: OriginalVersion = .shared
    ) -> ManualUpgradeOutcome {
        if nerdStats.isRacing(mediaId) || upgradeRunning {
            TrackLog.d(
                Self.logCategory, "manual upgrade ignored for \(mediaId): upgrade already running", about: mediaId)
            return .alreadyRunning
        }
        let remaining = manualThrottle.tryAcquire(nowMs: nowMs)
        if remaining > 0 {
            TrackLog.d(
                Self.logCategory, "manual upgrade ignored for \(mediaId): \(remaining)ms cooldown remaining",
                about: mediaId)
            return .coolingDown(remainingMs: remaining)
        }
        originalVersion.unpin(mediaId)
        askByHand(mediaId)
        TrackLog.d(Self.logCategory, "upgrade asked for by hand for \(mediaId)", about: mediaId)
        return .accepted
    }

    /// The sources' completed answers, dropped ahead of a look the listener asked for (see
    /// ``QualityUpgradeSearching/clearCompletedAnswers()``).
    public func clearCompletedAnswers() async {
        await search.clearCompletedAnswers()
    }

    // MARK: The ceiling

    /// Whether the ceiling in force still pays for `stream`'s source (Android
    /// `SourceRegistry.permitsForPlayback`). A stream found or shelved under a higher ceiling (on
    /// Wi-Fi, before the listener left the house) is asked again where it would be warmed and where
    /// it would be swapped in. A stream no source kind serves (a file, a share) is a yes, as is
    /// YouTube's, which every rung permits.
    public func permitsForPlayback(_ stream: ResolvedStream) -> Bool {
        guard let kind = stream.origin.sourceKind else { return true }
        return requestForNow().permits(kind) && search.isEligibleUpgrade(stream)
    }

    /// The ceiling was lowered (Android `QualityUpgrade.onCeilingLowered`):
    /// - a live lookup still running for a pending track was started against sources the new
    ///   ceiling may not pay for; it is cancelled and the track left pending, so the next look asks
    ///   afresh;
    /// - follow-ups only ever chase a lossless copy, which a lowered ceiling no longer asks for;
    /// - a shelved or forced stream from a source the ceiling now skips is dropped, except a forced
    ///   one in `keep`: the copy the player is reading, which plays out.
    public func onCeilingLowered(keep: Set<String>, permitted: (ResolvedStream) -> Bool) {
        let (lookups, followUps): ([Task<ResolvedStream?, Never>], [Pending]) = withState { state in
            let lookups = state.pending.values.compactMap(\.inFlight)
            for id in state.pending.keys {
                state.pending[id]?.inFlight = nil
                state.pending[id]?.generation = UUID()
            }
            let followUps = Array(state.followUps.values)
            state.followUps.removeAll()
            state.shelved = state.shelved.filter { permitted($0.value) }
            state.forced = state.forced.filter { keep.contains($0.key) || permitted($0.value) }
            return (lookups, followUps)
        }
        for task in lookups { task.cancel() }
        for followUp in followUps { followUp.inFlight?.cancel() }
    }

    /// Abandons the second look for every track at once, because the player all of it was about is
    /// gone. Makes a warm restart of the Playback engine behave like a cold one: on Android a
    /// surviving process kept `asked` from last session's *successful* upgrade and refused the same
    /// track its second look for ever after.
    ///
    /// ``StreamChoice`` is deliberately not reset: it records which source is filling each on-disk
    /// cache entry, and those entries outlive the player.
    public func forgetLastSession() {
        let ids: Set<String> = withState { state in
            Set(state.pending.keys)
                .union(state.followUps.keys)
                .union(state.forced.keys)
                .union(state.shelved.keys)
                .union(state.auditioning)
        }
        // Via forget, so a live lookup is torn down properly and its badge goes out with it.
        ids.forEach(forget)
        withState { state in
            state.asked.removeAll()
            state.refused.removeAll()
        }
    }

    // MARK: Handing the stream to the player

    /// Parks `stream` for `mediaId`, to be picked up when the item is reopened.
    public func force(_ mediaId: String, stream: ResolvedStream) {
        withState { $0.forced[mediaId] = stream }
    }

    /// Re-arms the lossless pass only after a lossy stream has actually swapped in. A failed
    /// audition must leave the original search as the last word rather than trigger a second
    /// interruption attempt.
    @discardableResult
    public func continueAfterLossySwap(_ mediaId: String) -> Bool {
        let rearmed: Bool = withState { state in
            guard let next = state.followUps.removeValue(forKey: mediaId) else { return false }
            state.pending[mediaId] = next
            state.asked.remove(mediaId)
            return true
        }
        if rearmed { nerdStats.onLosslessRaceStart(mediaId) }
        return rearmed
    }

    /// The upgraded stream for a playback URI carrying an upgrade marker, or nil.
    ///
    /// Read rather than consumed: a player reopens a source more than once over a track's life (a
    /// seek past the buffer, a resume, a cache miss) and each has to arrive at the same bytes.
    public func forcedStream(_ uri: String) -> ResolvedStream? {
        guard PlaybackURI.queryValue(Self.marker, in: uri)?.hasPrefix(Self.upgraded) == true,
            let videoId = PlaybackURI.queryValue(PlaybackURI.videoIdParameter, in: uri)
        else { return nil }
        return withState { $0.forced[videoId] }
    }

    /// The same URI, marked so the player rebuilds it and each upgrade gets its own cache entry:
    /// `q=hifi`, then `q=hifi-2`, `q=hifi-3`…
    ///
    /// Replaces rather than duplicates the marker (the first duplicate wins on lookup, which would
    /// send the second stream back into the first upgrade's cache entry). A revert's `original` is
    /// not a generation to count from — read as one, the first swap after a revert came out as
    /// `hifi-2`, which the player refuses, so the lossless pass could never run. And
    /// `direct_youtube=1` is dropped: a reverted item says "this exact YouTube rendition", which the
    /// resolver honours before it looks for a forced stream, so an upgrade built on it would cut the
    /// audio and hand back the very copy it was replacing (see ``askByHand(_:)``).
    public static func upgradedURI(_ uri: String) -> String {
        let markerStart = "&\(marker)="
        let previousRaw = String(uri.after(markerStart, missing: "").before("&"))
        let previous: String? =
            previousRaw.trimmingCharacters(in: .whitespaces).isEmpty || previousRaw == original
            ? nil
            : previousRaw
        let previousGeneration =
            previous.flatMap { value -> Int? in
                let stripped = value.hasPrefix("\(upgraded)-") ? String(value.dropFirst(upgraded.count + 1)) : value
                return Int(stripped)
            } ?? 1
        let tag = previous == nil ? upgraded : "\(upgraded)-\(previousGeneration + 1)"
        return String(uri.before(markerStart))
            .replacingOccurrences(of: "&\(PlaybackURI.directYouTubeParameter)=1", with: "")
            + "\(markerStart)\(tag)"
    }

    /// The rendition suffix that keeps an upgraded track's bytes off the copy it replaced (the
    /// AudioCache key factory appends it), or nil for an ordinary entry.
    public static func cacheTag(_ uri: String) -> String? {
        PlaybackURI.queryValue(marker, in: uri)
    }
}
