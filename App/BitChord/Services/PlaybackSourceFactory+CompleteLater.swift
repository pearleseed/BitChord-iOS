import AVFoundation
import AudioCache
import BitChordCore
import Downloads
import Playback
import PlaybackPolicy
import Sources
import os

extension PlaybackSourceFactory {

    /// Fetches what a played segmented copy is missing (an upgrade starts it mid-track; a seek
    /// skips some), so the entry is whole. The cache joins any fetch the player already has under
    /// way: no byte is fetched twice.
    func completeLater(_ key: AudioCacheKey, source: SegmentedAudioSource, videoId: String) {
        guard let cache else { return }
        let delay = completionDelay
        Task { [weak self] in
            // Still this copy: an upgrade that swapped another in meanwhile leaves this one unread.
            guard (try? await Task.sleep(for: delay)) != nil,
                let self, self.isUnmetered(), self.isPlaying(videoId),
                self.playingKeys.key(for: videoId) == key.rawValue
            else { return }
            let whole = await cache.cacheCompletely(key, source: source)
            TrackLog.d(
                Self.logCategory, "segmented copy \(key) \(whole ? "is whole" : "is not whole yet")", about: videoId)
        }
    }

    /// The engine item for `song`: id per queue slot, lock-screen artwork, the catalogue duration.
    func item(for song: Song) -> PlayableItem {
        var item = PlayableItem(song: song, source: source(for: song), loudnessDb: facts.trackLoudness(song.videoId))
        item.id = engineItemID(for: song)
        if let stream = facts.stream(for: item.id), stream.format != StreamFormat() {
            item.declaredFormat = stream.format
        } else if let badge = Self.declaredFormat(ofDownloadBadge: song.downloadFormat) {
            item.declaredFormat = badge
        }
        return item
    }

    func prepareUpgrade(for song: Song, tag: String, stream: ResolvedStream) -> (
        item: PlayableItem, commit: @MainActor () -> Void
    ) {
        let preparedCache = OSAllocatedUnfairLock<(AudioCacheKey, SegmentedAudioSource?)?>(initialState: nil)
        let source = PlayableItem.Source.asset(
            forcedAssetFactory(for: song, stream: stream, tag: tag, silent: true) { key, segmented in
                preparedCache.withLock { $0 = (key, segmented) }
            })
        let itemID = "\(Self.itemID(for: song))#\(tag)"
        var item = PlayableItem(song: song, source: source, loudnessDb: facts.trackLoudness(song.videoId))
        item.id = itemID
        item.declaredFormat = stream.format
        return (
            item,
            { [weak self] in
                guard let self else { return }
                self.setRendition(tag, stream: stream, for: song)
                if let (key, segmented) = preparedCache.withLock({ $0 }) {
                    self.playingKeys.set(key.rawValue, for: song.videoId, item: itemID)
                    if let segmented { self.completeLater(key, source: segmented, videoId: song.videoId) }
                } else {
                    self.playingKeys.clearCurrent(for: song.videoId, item: itemID)
                }
                self.facts.record(itemID: itemID, stream: stream)
                self.noteResolved(itemID: itemID, videoId: song.videoId, stream: stream)
            }
        )
    }

    /// What a saved file's badge says it is (Downloads' `downloadBadge`: "DOLBY", "FLAC"). The
    /// engine trusts a declared Atmos mix to keep the processing tap off it, so an immersive
    /// download is never folded down by the DSP chain.
    static func declaredFormat(ofDownloadBadge badge: String?) -> StreamFormat? {
        switch badge?.uppercased() {
        case "DOLBY": return StreamFormat(codec: "eac3-joc", channels: 6)
        case "FLAC": return StreamFormat(codec: "flac")
        case "ALAC": return StreamFormat(codec: "alac")
        default: return nil
        }
    }

    /// The engine item id for a queue row: its slot plus the recording, so a version swap in the
    /// same slot is a different item (the engine reuses an opened asset by id) while repeat-one of
    /// the same row is the same item (which the engine loops gaplessly).
    nonisolated static func itemID(for song: Song) -> String {
        "\(song.id)|\(song.videoId)"
    }

    /// An engine item id without its rendition tag: the queue row it plays.
    nonisolated static func baseItemID(_ itemID: String) -> String {
        guard let hash = itemID.lastIndex(of: "#") else { return itemID }
        return String(itemID[..<hash])
    }

    /// The id the engine knows the row by right now: ``itemID(for:)`` plus the rendition tag, if
    /// the row was reopened as another copy.
    func engineItemID(for song: Song) -> String {
        let base = Self.itemID(for: song)
        guard let tag = renditions[base]?.tag else { return base }
        return "\(base)#\(tag)"
    }

    // MARK: - Renditions

    /// Reopens `song`'s row as another copy: `stream` (a quality upgrade the caller already
    /// resolved) or, with a nil stream, whatever the row resolves to now under a new identity.
    func setRendition(_ tag: String, stream: ResolvedStream?, for song: Song) {
        renditions[Self.itemID(for: song)] = (tag, stream)
    }

    /// Back to the row's ordinary copy.
    func clearRendition(for song: Song) {
        renditions[Self.itemID(for: song)] = nil
    }

    func renditionTag(for song: Song) -> String? {
        renditions[Self.itemID(for: song)]?.tag
    }

    /// The stream a row was forced onto, if any.
    func forcedStream(for song: Song) -> ResolvedStream? {
        renditions[Self.itemID(for: song)]?.stream
    }

    /// The cache entry the row's playing copy was opened under, if any. The cached-track floor reads
    /// this entry's size; Android read it back off the item's URI (`AudioCache.contentLengthOf`).
    func playingCacheKey(for videoId: String) -> AudioCacheKey? {
        playingKeys.key(for: videoId).map { AudioCacheKey(rawValue: $0) }
    }

    /// The full size in bytes of the cache entry the row is playing from, or 0 when nothing is
    /// playing from the cache or the entry's length was never recorded.
    func playingContentLength(for videoId: String) async -> Int64 {
        guard let cache, let key = playingCacheKey(for: videoId) else { return 0 }
        return await cache.contentLength(of: key)
    }

    /// Whether the row's playing copy was served whole from the disk cache — the bytes were already
    /// there, so nothing resolved this process. The cached-track quality upgrade runs only for these.
    func playingFromCache(for videoId: String) -> Bool {
        playingKeys.playedFromCache(videoId)
    }

    /// Drops the tags of rows no longer in `keeping` (base ids).
    func retainRenditions(for keeping: Set<String>) {
        renditions = renditions.filter { keeping.contains($0.key) }
    }

    func noteResolved(itemID: String, videoId: String, stream: ResolvedStream) {
        if let loudness = stream.loudnessDb {
            noteLoudness(loudness, forTrack: videoId)
        } else {
            learnLoudness(of: videoId)
        }
        onResolved?(itemID, stream)
    }

    func noteLoudness(_ decibels: Double, forTrack videoId: String) {
        if facts.noteLoudness(decibels, forTrack: videoId) { onLoudness?(videoId) }
    }

    /// An add-on's copy carries no loudness figure, and a track played whole from disk resolves
    /// nothing: YouTube's figure for the recording is fetched and handed to any deck playing it.
    /// After the track's start, not during it (Android's `LOUDNESS_RETRY_MS`): by then the race's
    /// YouTube leg has usually resolved it, and the resolver memoises.
    func learnLoudness(of videoId: String) {
        guard facts.trackLoudness(videoId) == nil, SourceRegistry.parseTrackKey(videoId) == nil, let youTube else {
            return
        }
        let request = self.request()
        Task { [weak self] in
            try? await Task.sleep(for: Self.loudnessLookupDelay)
            guard let self, self.facts.trackLoudness(videoId) == nil else { return }
            let song = Song(videoId: videoId, title: "", artist: "")
            guard let decibels = try? await youTube.resolveStream(for: song, request: request).loudnessDb else {
                return
            }
            self.noteLoudness(decibels, forTrack: videoId)
        }
    }

    /// Preflight check for local-file playback before a song enters the playback queue.
    ///
    /// Rejects unsupported extensions (DSF, DFF, WebM/Opus, Ogg), disguised unsupported containers,
    /// empty files, and structurally truncated local files while leaving remote/streaming rows
    /// untouched.
    func localPlaybackRejection(for song: Song) -> FormatEligibility.Rejection? {
        guard song.privateUploadOwner == nil else { return nil }
        if let local = Self.localFileURL(of: song) {
            return FormatEligibility.preflightLocalFile(at: local)
        }
        if networkSource(song) != nil { return nil }
        if let saved = savedFile(song) {
            return FormatEligibility.preflightLocalFile(at: saved.url)
        }
        return nil
    }

    /// Whether `song` is allowed to enter the playback queue.
    func isQueueable(_ song: Song) -> Bool {
        localPlaybackRejection(for: song) == nil
    }

    /// Where the row's audio comes from:
    /// 1. a file on this device (an import, or a download — YouTube downloads through the cache's
    ///    file source so their duration is patched), rejected upfront if unsupported or truncated;
    /// 2. otherwise a stream, resolved when the engine asks and served through the audio cache
    ///    (range-chunked with the stream's headers, written to disk as it plays), except HLS, which
    ///    AVFoundation fetches itself (a converted DASH manifest through SourcePlaylistLoader).
    func source(for song: Song) -> PlayableItem.Source {
        if song.privateUploadOwner != nil {
            // No shared download, substitute, read-ahead URL or disk bytes can establish ownership.
            let original = youTube ?? resolver
            let request = self.request
            return .resolvedAsset {
                let stream = try await original.resolveStream(for: song, request: request())
                return (PlaybackSourceFactory.plainAsset(for: stream), stream)
            }
        }
        if let local = Self.localFileURL(of: song) {
            if let rejection = FormatEligibility.preflightLocalFile(at: local) {
                let message = DownloadsText.localRejectionMessage(rejection)
                return .asset { throw PlaybackSourceError.unsupportedLocalFile(local, message) }
            }
            return .file(local)
        }
        if let remote = networkSource(song) {
            guard let cache else {
                return .asset { throw PlaybackSourceError.missingLocalFile(URL(fileURLWithPath: song.videoId)) }
            }
            let key = AudioCacheKey(trackID: song.videoId)
            return .asset { cache.makeAsset(for: key, source: remote) }
        }
        if let saved = savedFile(song) {
            if let rejection = FormatEligibility.preflightLocalFile(at: saved.url) {
                let message = DownloadsText.localRejectionMessage(rejection)
                return .asset { throw PlaybackSourceError.unsupportedLocalFile(saved.url, message) }
            }
            guard saved.isYouTubeOrigin, let cache else { return .file(saved.url) }
            let key = AudioCacheKey.youtube(videoId: song.videoId, rendition: "download")
            let file = FileAudioSource(url: saved.url, mimeType: "audio/mp4", requiresYouTubeDurationFix: true)
            return .asset { cache.makeAsset(for: key, source: file) }
        }
        if let rendition = renditions[Self.itemID(for: song)], let stream = rendition.stream {
            return .asset(forcedAssetFactory(for: song, stream: stream, tag: rendition.tag))
        }
        return .resolvedAsset(streamAssetFactory(for: song))
    }

    /// What the engine reopens a failed item with (the engine's ``PlaybackSourceRecovery``;
    /// Android's `restreamMissingLocalFile` and the cache discard in `recoverFrom`).
    ///
    /// - A download whose file is gone is forgotten and the row rebuilt without it, which sends it
    ///   down the streaming branch of ``source(for:)``. A row with nothing else behind it (its id is
    ///   the missing path) comes back nil, so the failure stands instead of reopening the same path.
    /// - A dying stream has its cached bytes thrown away, since an entry filled from two different
    ///   files reads fine until playback reaches the seam, and is rebuilt so it resolves afresh.
    ///   After a network fault, or with no connection, copies on disk in full are kept: the
    ///   network failing says nothing against them, and offline they are all there is to play.
    /// - A failure of the system's (a media-services reset) says nothing against anything: not a byte
    ///   goes, and the copy that was playing opens again with no resolve, since a resolve could land
    ///   on another copy, and bytes of two files in one entry are that seam. Played whole off the
    ///   disk, nothing resolved it and the row's own source finds it there again.
    func recoveredSource(for item: PlayableItem, reason: RecoveryReason) async -> PlayableItem.Source? {
        guard let song = item.song else { return nil }
        switch reason {
        case .missingLocalFile(let gone):
            forgetMissing(song)
            let restreamed = source(for: song)
            if case .file(let url) = restreamed, url == gone { return nil }
            return restreamed
        case .retry(_, let networkFault):
            await cache?.discard(trackID: song.videoId, keepComplete: networkFault || isOffline())
            // A dead stream read-ahead found is not opened again: the row resolves afresh.
            readAheadStreams.forget(song.videoId)
            return source(for: song)
        case .systemFault:
            guard let stream = facts.stream(for: item.id) else { return nil }
            let key = playingCacheKey(for: song.videoId)
            return .asset(
                forcedAssetFactory(for: song, stream: stream, tag: key?.rendition ?? "", silent: true, key: key))
        }
    }

    /// Whether `item` died on a copy above YouTube with a YouTube upload behind it: a substitute, or
    /// an upgrade's copy (Android's `PlaybackFallback.isAlternative`). Retried as it is, the same
    /// deterministic lookup wins again and hands back the same dead copy. A source's own catalogue
    /// row is that source's or nothing, as on Android, and a row already on YouTube's walk (pinned,
    /// or refused after an earlier fallback) has nothing better to fall back to.
    func diedAboveYouTube(_ item: PlayableItem) -> Bool {
        guard let song = item.song, SourceRegistry.parseTrackKey(song.videoId) == nil, !isPinnedToYouTube(song),
            youTube != nil
        else { return false }
        if let stream = facts.stream(for: item.id) { return stream.origin != .youtube }
        // Played whole off the disk, so nothing resolved: the copy it was read from says.
        guard let key = playingCacheKey(for: song.videoId) else { return false }
        return key.isSubstitute || Self.isUpgradeCopy(key)
    }

    /// Puts `song`'s row onto YouTube's own upload after its copy above YouTube died (Android's
    /// `fallbackFailedAlternativeToYouTube`): no substitute is raced for it for
    /// ``StreamChoice/refusalPeriod``, and the row becomes its `original` rendition, a new engine
    /// item resolved through `youTube`.
    func fallBackToYouTube(_ song: Song) {
        streamChoice.refuseSubstitutes(for: song.videoId)
        setRendition("original", stream: nil, for: song)
    }
}
