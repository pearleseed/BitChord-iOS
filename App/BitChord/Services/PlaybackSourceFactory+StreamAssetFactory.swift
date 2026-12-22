import AVFoundation
import AudioCache
import BitChordCore
import Playback
import PlaybackPolicy
import Sources
import os

extension PlaybackSourceFactory {

    /// Opens the row and says what it opened: the stream it resolved, or nil for a copy played whole
    /// off the disk, so the engine never takes the format of an earlier resolve for it.
    func streamAssetFactory(for song: Song) -> PlayableItem.ResolvedAssetFactory {
        let youTube = self.youTube
        let pinned = isPinnedToYouTube(song)
        let resolver = pinned ? youTube! : self.resolver
        let cache = self.cache
        let facts = self.facts
        let session = self.session
        let request = self.request
        let atmosAllowed = self.atmosAllowed
        let onRefused = self.onRefused
        let isOffline = self.isOffline
        let segmented = self.segmented
        let itemID = engineItemID(for: song)
        let sourceKey = SourceRegistry.parseTrackKey(song.videoId)
        let playingKeys = self.playingKeys
        let readAheadStreams = self.readAheadStreams
        let lookupJoinWait = self.lookupJoinWait
        let canSubstitute = self.canSubstitute
        let quickCopy = self.quickCopy
        let queueChanges = self.queueChanges
        let soundingWait = self.soundingWait
        let premiumEnabled = self.premiumEnabled
        return { [weak self] in
            #if DEBUG
                let trace = LoadingTrace.startup ?? LoadingTrace()
            #else
                let trace = LoadingTrace()
            #endif
            trace.mark("open")
            defer { trace.mark(Task.isCancelled ? "cancelled" : "open ended") }
            let wanted = request()
            let atmos = atmosAllowed()
            let wantsPremium = premiumEnabled() && (wanted.maxKbps ?? Int.max) >= 256
            let started = ContinuousClock.now
            // A track already whole on disk plays without resolving anything (airplane mode), from
            // the rendition this request would have picked. One question to the store, not three:
            // every rendition the row owns, with whether each is whole.
            if let cache {
                var cachedKey: AudioCacheKey?
                if let sourceKey {
                    let key = AudioCacheKey.source(sourceKey.configId, track: sourceKey.trackId)
                    if resolver.permitsPlayback(sourceID: sourceKey.configId), await cache.isFullyCached(key) {
                        cachedKey = key
                    }
                } else {
                    // Played from the Offline backup page: the listener asked for what is on this
                    // device, so it starts off the disk and any better copy swaps in afterwards.
                    let fromBackup = song.playbackSourceId == LocalBrowseID.offlineBackup
                    let asksFirst = wanted.waitsForSources && canSubstitute(wanted) && !fromBackup
                    let known = await cache.renditions(ofTrack: song.videoId)
                    cachedKey = PlaybackSourceFactory.cachedCopy(
                        among: known, videoId: song.videoId, pinned: pinned,
                        wantsLossless: wanted.wantsLossless, atmosAllowed: atmos, offline: isOffline(),
                        asksSourcesFirst: asksFirst, wantsPremium: wantsPremium)
                    if cachedKey == nil, asksFirst,
                        known.contains(where: { $0.isComplete && $0.key == .youtube(videoId: song.videoId) })
                    {
                        TrackLog.d(
                            PlaybackSourceFactory.logCategory,
                            """
                            '\(song.title)': YouTube's copy is whole on disk; the ranked sources are asked first\
                             (Always)
                            """,
                            about: song.videoId)
                    }
                }
                if let cachedKey {
                    trace.mark("disk hit")
                    TrackLog.d(
                        PlaybackSourceFactory.logCategory,
                        "'\(song.title)' is whole on disk (\(cachedKey)); no resolve, \(TrackLog.ms(since: started))ms",
                        about: song.videoId)
                    playingKeys.set(cachedKey.rawValue, for: song.videoId, item: itemID, fromCache: true)
                    // An earlier resolve of this item may have been another copy (the add-on's, before
                    // YouTube's was whole): left in place, it would declare that copy's format and
                    // count a retry of this one as dying above YouTube.
                    facts.forget(itemID: itemID)
                    let factory = self
                    await MainActor.run {
                        factory?.learnLoudness(of: song.videoId)
                        factory?.onOpenedFromDisk?(itemID)
                    }
                    let lazy = HTTPAudioSource(session: session, onRefused: onRefused) {
                        try await resolver.resolveStream(for: song, request: wanted)
                    }
                    return (cache.makeAsset(for: cachedKey, source: lazy), nil)
                }
            }

            let readsAhead = wanted.readsAheadFromSources && !pinned
            // Off: the quick sources' copy (JioSaavn) of a row opened ahead, shared with read-ahead,
            // which puts that same copy's bytes on disk.
            let quickFind =
                pinned || sourceKey != nil || isOffline() || wanted.waitsForSources || wanted.readsAheadFromSources
                    || !canSubstitute(wanted)
                ? nil : PlaybackSourceFactory.quickFind(quickCopy, song: song, request: wanted)
            // The ranked sources' copy asked for again, at play-time limits.
            let waitingRace: HTTPAudioSource.Resolver = {
                var asked = wanted
                asked.waitsForSources = true
                asked.readsAheadFromSources = false
                return try await TrackLog.about(song.videoId) {
                    try await resolver.resolveStream(for: song, request: asked)
                }
            }
            // How a copy found ahead of time is found again once it is past its freshness: by the
            // time a long track hands over to it, its URL may be dead (see `refresh` below).
            var refind: HTTPAudioSource.Resolver?
            let picked: ResolvedStream
            if readsAhead || quickFind != nil,
                let found = readAheadStreams.stream(for: song.videoId, request: wanted, atmosAllowed: atmos)
            {
                // The copy read-ahead found plays from its first second, with nothing resolved again.
                trace.mark("read ahead hit")
                picked = found
                refind = quickFind ?? waitingRace
                TrackLog.d(
                    PlaybackSourceFactory.logCategory,
                    "'\(song.title)' plays the \(found.origin) \(found.format.summary) stream read-ahead found",
                    about: song.videoId)
            } else {
                let factory = self
                let ahead = await MainActor.run { factory.map { !$0.isPlaying(song.videoId) } ?? false }
                if ahead {
                    // Nothing is looked up for a row ahead until the playing track sounds: on a weak
                    // link, its start has the connection to itself.
                    await PlaybackSourceFactory.held(
                        until: {
                            await MainActor.run {
                                factory.map { $0.isSounding() || $0.isPlaying(song.videoId) } ?? true
                            }
                        },
                        atMost: soundingWait, changes: queueChanges)
                    try Task.checkCancellation()
                }
                // Queue only: a row opened ahead of time (the engine's gapless preload), one a look
                // ahead is still finding, or one whose found copy went stale, waits for the ranked
                // sources' copy, so it starts on it. A row nobody looked for and that is wanted now
                // (tapped from a search) starts as with Off.
                let joins =
                    readsAhead
                    && (ahead || readAheadStreams.hasLookAhead(for: song.videoId, request: wanted, atmosAllowed: atmos))
                TrackLog.d(
                    PlaybackSourceFactory.logCategory,
                    "resolving '\(song.title)' (\(wanted.tier))"
                        + (joins ? (ahead ? " ahead of time" : " with its look ahead") : ""),
                    about: song.videoId)
                do {
                    // Filed under the track, so the race's own lines (each source, each add-on call)
                    // land in this track's log rather than in every track's.
                    if joins {
                        let lookup = readAheadStreams.lookUp(song.videoId, request: wanted, atmosAllowed: atmos) {
                            var asked = wanted
                            asked.waitsForSources = true
                            return try await TrackLog.about(song.videoId) {
                                try await resolver.resolveStream(for: song, request: asked)
                            }
                        }
                        // As long as the lookup takes while nobody is listening yet; once the row is
                        // playing, until `lookupJoinWait` after the lookup started.
                        var found = await PlaybackSourceFactory.waitedFor(
                            lookup.task, until: { await MainActor.run { factory?.isPlaying(song.videoId) ?? true } },
                            changes: queueChanges)
                        try Task.checkCancellation()
                        if found == nil {
                            let left = lookupJoinWait - (ContinuousClock.now - lookup.startedAt)
                            if left > .zero {
                                let task = lookup.task
                                found = await withDeadline(left) { try? await task.value }
                            }
                            try Task.checkCancellation()
                        }
                        if let found, !found.belowRequest {
                            picked = found
                            refind = waitingRace
                        } else {
                            // The sources had nothing, or not in time: it starts now, as a tapped
                            // row does, and the upgrade can still swap their copy in.
                            TrackLog.d(
                                PlaybackSourceFactory.logCategory, "'\(song.title)' starts without its sources' copy",
                                about: song.videoId)
                            picked = try await TrackLog.about(song.videoId) {
                                try await resolver.resolveStream(for: song, request: wanted)
                            }
                        }
                    } else if let quickFind, ahead {
                        // Off: the quick sources are asked first, until the row is reached. Their copy
                        // is what read-ahead fetches; without one the row races as before.
                        let lookup = readAheadStreams.lookUp(
                            song.videoId, request: wanted, atmosAllowed: atmos, resolve: quickFind)
                        let found = await PlaybackSourceFactory.waitedFor(
                            lookup.task, until: { await MainActor.run { factory?.isPlaying(song.videoId) ?? true } },
                            changes: queueChanges)
                        try Task.checkCancellation()
                        if let found {
                            picked = found
                            refind = quickFind
                        } else {
                            // Let go of, so a late answer isn't kept and fetched under the key this
                            // row's own copy fills.
                            readAheadStreams.forget(song.videoId)
                            picked = try await TrackLog.about(song.videoId) {
                                try await resolver.resolveStream(for: song, request: wanted)
                            }
                        }
                    } else {
                        // Off: a quick lookup still running for a row that races now is let go of, as above.
                        if quickFind != nil { readAheadStreams.forget(song.videoId) }
                        picked = try await TrackLog.about(song.videoId) {
                            try await resolver.resolveStream(for: song, request: wanted)
                        }
                        // Always: the next row resolved while the playing one runs.
                        if ahead, wanted.waitsForSources, !pinned { refind = waitingRace }
                    }
                } catch {
                    TrackLog.w(
                        PlaybackSourceFactory.logCategory,
                        "resolving '\(song.title)' failed after \(TrackLog.ms(since: started))ms", error: error,
                        about: song.videoId)
                    throw error
                }
                TrackLog.d(
                    PlaybackSourceFactory.logCategory,
                    """
                    resolved '\(song.title)' in \(TrackLog.ms(since: started))ms: \(picked.origin)\
                     \(picked.format.summary)
                    """
                        + (picked.belowRequest ? " (below request)" : ""), about: song.videoId)
            }
            var stamped = picked
            // Cached progressive audio refreshes on the first byte read, preserving the
            // selected source. A plain asset has no such hook, so renew it before opening.
            let disabled = picked.sourceConfigId.map { !resolver.permitsPlayback(sourceID: $0) } ?? false
            var needsFallback = disabled
            if !disabled, let renew = refind, picked.isExpired(),
                cache == nil || picked.isHLS || SourcePlaylistLoader.handles(picked.url)
            {
                if let fresh = try? await renew(), !fresh.isExpired(margin: 0),
                    fresh.sourceConfigId.map({ resolver.permitsPlayback(sourceID: $0) }) ?? true
                {
                    stamped = fresh
                } else {
                    needsFallback = true
                }
                try Task.checkCancellation()
            }
            if needsFallback {
                readAheadStreams.forget(song.videoId)
                stamped = try await resolver.resolveStream(for: song, request: wanted)
                refind = nil
            }
            if refind != nil, stamped.origin != .youtube {
                // A copy found ahead counts as expired past its freshness, so the byte source finds
                // it again before reading on (a lookup already stamped it when it was found).
                stamped.expiresAt = min(
                    stamped.expiresAt ?? .distantFuture, Date().addingTimeInterval(ReadAheadStreams.freshness))
            }
            trace.mark("stream ready")
            let stream = stamped
            let refindAhead = refind
            facts.record(itemID: itemID, stream: stream)
            let factory = self
            await MainActor.run { factory?.noteResolved(itemID: itemID, videoId: song.videoId, stream: stream) }

            // A substitute's URL is re-minted by the engine's retry, which calls this factory again;
            // re-resolving freely here could come back with YouTube's file, or another source's,
            // under the same key. Only a copy found ahead of time is found again here, once stale or
            // refused, and only a copy from the same source is taken.
            let foundAgain: HTTPAudioSource.Resolver?
            if let refindAhead {
                foundAgain = {
                    let refreshed = try? await refindAhead()
                    if let id = stream.sourceConfigId, !resolver.permitsPlayback(sourceID: id) {
                        throw SourceResolutionError.noSource(song.title)
                    }
                    if let fresh = refreshed, fresh.origin == stream.origin,
                        fresh.sourceConfigId == stream.sourceConfigId
                    {
                        return fresh
                    }
                    // Nobody else's copy: the one found plays on until its server refuses it.
                    var unchanged = stream
                    unchanged.expiresAt = nil
                    return unchanged
                }
            } else {
                foundAgain = nil
            }

            // A playlist stream goes through the cache as one file, so it is fetched once and kept,
            // its segment links found again as an HTTP copy's URL is. A row opened ahead waits for
            // its layout until it is reached: the playlist it would otherwise settle on is uncached
            // for the whole play and starts with nothing buffered.
            if let cache, stream.origin != .youtube, SegmentedAudioSource.handles(stream),
                let source = await segmented?.source(
                    for: stream, refresh: foundAgain,
                    listening: { await MainActor.run { factory?.isPlaying(song.videoId) ?? true } })
            {
                let key =
                    sourceKey.map { AudioCacheKey.source($0.configId, track: $0.trackId) }
                    ?? .substitute(videoId: song.videoId, atmosAllowed: atmos)
                playingKeys.set(key.rawValue, for: song.videoId, item: itemID)
                let factory = self
                await MainActor.run { factory?.completeLater(key, source: source, videoId: song.videoId) }
                return (cache.makeAsset(for: key, source: source), stream)
            }
            // Let go of mid-wait: not settled on the playlist, which the engine would keep for this
            // item's next open.
            if SegmentedAudioSource.handles(stream) { try Task.checkCancellation() }
            if SourcePlaylistLoader.handles(stream.url) {
                // A DASH manifest converted to HLS: AVFoundation refuses a file:// playlist with
                // remote segments, so the loader answers the custom scheme (Sources report).
                var options: [String: Any] = [:]
                if !stream.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = stream.headers }
                let asset = AVURLAsset(url: stream.url, options: options)
                SourcePlaylistLoader.shared.attach(to: asset)
                return (asset, stream)
            }
            guard let cache else { return (PlaybackSourceFactory.plainAsset(for: stream), stream) }

            let key: AudioCacheKey
            let refresh: HTTPAudioSource.Resolver?
            switch stream.origin {
            case .youtube:
                let premiumRendition = (stream.format.kbps ?? 0) >= 256 ? "premium" : nil
                key = .youtube(videoId: song.videoId, rendition: premiumRendition)
                if let youTube {
                    refresh = { try await youTube.resolveStream(for: song, request: wanted) }
                } else {
                    refresh = nil
                }
            default:
                if let sourceKey {
                    key = AudioCacheKey.source(sourceKey.configId, track: sourceKey.trackId)
                } else {
                    key = .substitute(videoId: song.videoId, atmosAllowed: atmos)
                }
                refresh = foundAgain
            }
            playingKeys.set(key.rawValue, for: song.videoId, item: itemID)
            return (
                cache.makeAsset(for: key, stream: stream, session: session, refresh: refresh, onRefused: onRefused),
                stream
            )
        }
    }
}
