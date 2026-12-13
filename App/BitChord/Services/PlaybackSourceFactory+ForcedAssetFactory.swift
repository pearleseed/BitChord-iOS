import AVFoundation
import AudioCache
import BitChordCore
import Playback
import PlaybackPolicy
import Sources
import os

extension PlaybackSourceFactory {

    /// A stream found for a row that is already playing (a quality upgrade): no resolving, and
    /// cached under its own rendition key (`<id>#hifi`), as Android's `QualityUpgrade.cacheTag` did.
    ///
    /// `silent` is the upgrade's proof (the copy opened before a note of the playing one is
    /// touched): it fills the same cache entry but reports nothing — no stream facts, no
    /// `onResolved`, no playing cache key — since the row is still playing its old copy and the
    /// proof may yet reject this one.
    ///
    /// `key` is the entry to fill when it isn't the rendition's: a silent reopen of a copy already
    /// under another key.
    func forcedAssetFactory(
        for song: Song, stream: ResolvedStream, tag: String, silent: Bool = false, key: AudioCacheKey? = nil,
        cachePrepared: (@Sendable (AudioCacheKey, SegmentedAudioSource?) -> Void)? = nil
    ) -> PlayableItem.AssetFactory {
        let cache = self.cache
        let facts = self.facts
        let session = self.session
        let onRefused = self.onRefused
        // The id the row will have once it is on this copy, not the one it has now.
        let itemID = "\(Self.itemID(for: song))#\(tag)"
        let key = key ?? AudioCacheKey(trackID: song.videoId, rendition: tag)
        let playingKeys = self.playingKeys
        let segmented = self.segmented
        return { [weak self] in
            if !silent {
                facts.record(itemID: itemID, stream: stream)
                let factory = self
                await MainActor.run { factory?.noteResolved(itemID: itemID, videoId: song.videoId, stream: stream) }
            }
            // A playlist stream goes through the cache as one file, so it is fetched once and kept.
            if let cache, SegmentedAudioSource.handles(stream), let source = await segmented?.source(for: stream) {
                cachePrepared?(key, source)
                if !silent {
                    playingKeys.set(key.rawValue, for: song.videoId, item: itemID)
                    let factory = self
                    await MainActor.run { factory?.completeLater(key, source: source, videoId: song.videoId) }
                }
                return cache.makeAsset(for: key, source: source)
            }
            // Let go of mid-wait: not settled on the playlist, which the engine would keep for this
            // item's next open.
            if SegmentedAudioSource.handles(stream) { try Task.checkCancellation() }
            if SourcePlaylistLoader.handles(stream.url) {
                var options: [String: Any] = [:]
                if !stream.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = stream.headers }
                let asset = AVURLAsset(url: stream.url, options: options)
                SourcePlaylistLoader.shared.attach(to: asset)
                return asset
            }
            guard let cache else { return PlaybackSourceFactory.plainAsset(for: stream) }
            cachePrepared?(key, nil)
            if !silent { playingKeys.set(key.rawValue, for: song.videoId, item: itemID) }
            return cache.makeAsset(for: key, stream: stream, session: session, refresh: nil, onRefused: onRefused)
        }
    }

    /// Empties the upgrade's cache slot before its copy is warmed and proved (Android's
    /// `discardRendition` ahead of `auditionUpgrade`). `<id>#hifi` names a slot, not a file: bytes
    /// an earlier attempt left there belong to another candidate (another catalogue, master or
    /// length), and the player reads them and the new copy's as one stream. The cache outlives the
    /// launch and the generation tag restarts at `hifi`, so an earlier session's leftovers are in
    /// the way too.
    ///
    /// Exempt: a slot this session already filled from the same URL (a shelved upgrade proved again),
    /// whose bytes are the copy's own and would be paid for twice; and the entry the row is playing.
    func emptyUpgradeSlot(for song: Song, stream: ResolvedStream, tag: String) async {
        let key = AudioCacheKey(trackID: song.videoId, rendition: tag)
        guard !Task.isCancelled, let cache, upgradeSlotOrigins[key] != stream.url,
            playingKeys.key(for: song.videoId) != key.rawValue
        else { return }
        await cache.discardRendition(key)
        guard !Task.isCancelled else { return }
        upgradeSlotOrigins[key] = stream.url
    }

    /// The upgrade slot this session filled from `stream`'s URL, if any: where a shelved copy's
    /// bytes already are, so proving it again reads them instead of fetching them into the other slot.
    func upgradeSlot(holding stream: ResolvedStream, for song: Song) -> AudioCacheKey? {
        upgradeSlotOrigins.first { $0.key.trackID == song.videoId && $0.value == stream.url }?.key
    }

    /// The upgrade rendition's header, pulled onto disk before the proof and the swap. Android warms
    /// a fixed `UPGRADE_HEADER_BYTES` from byte zero ahead of the audition; this warms what the
    /// container declares (see ``UpgradeWarm``) and answers the layout
    /// ``warmUpgradeSwapPoint(for:stream:tag:layout:position:duration:)`` maps the playhead with.
    /// Nil for a stream the cache never serves, and for a container this can't read, which gets
    /// Android's fixed opening instead.
    ///
    /// The entry is the one ``forcedAssetFactory(for:stream:tag:silent:)`` fills. The first read is
    /// the size of HTTPAudioSource's length probe: an upgrade's URL never states its length, so
    /// those bytes are on the wire before anything else, and keeping all of them costs nothing.
    func warmUpgradeHead(for song: Song, stream: ResolvedStream, tag: String) async -> UpgradeWarm.Layout? {
        guard let cache, let source = upgradeSource(for: stream) else { return nil }
        let key = AudioCacheKey(trackID: song.videoId, rendition: tag)
        var through = HTTPAudioSource.probeBytes
        // One read for nearly every file; another when a cover pushes the header past the probe.
        for _ in 0..<4 {
            await cache.warmRange(key, source: source, range: 0..<through)
            let length = await cache.contentLength(of: key)
            guard length > 0, let reader = await cache.reader(for: key, requireComplete: false) else { return nil }
            let prefix = await reader.read(at: 0, count: Int(min(through, length)))
            switch UpgradeWarm.scan(prefix, length: length) {
            case .found(let layout):
                if layout.headerRange.upperBound > through {
                    await cache.warmRange(key, source: source, range: through..<layout.headerRange.upperBound)
                }
                return layout
            case .needMore(let next) where next <= UpgradeWarm.headerCapBytes:
                through = max(next, through + 1)
            case .needMore, .unknown:
                await cache.warmRange(key, source: source, range: 0..<UpgradeWarm.headerCapBytes)
                return nil
            }
        }
        await cache.warmRange(key, source: source, range: 0..<UpgradeWarm.headerCapBytes)
        return nil
    }

    /// The bytes at the swap point, on disk before the swap: a window around `position` seconds
    /// into the copy, mapped through `layout` (see ``UpgradeWarm/window(_:position:duration:)``).
    /// The copy replaces one already playing, so after its header the swap's first read lands
    /// here, not at the copy's start.
    @discardableResult
    func warmUpgradeSwapPoint(
        for song: Song, stream: ResolvedStream, tag: String, layout: UpgradeWarm.Layout,
        position: TimeInterval, duration: TimeInterval
    ) async -> Range<Int64>? {
        guard let cache, let source = upgradeSource(for: stream),
            let window = UpgradeWarm.window(layout, position: position, duration: duration)
        else { return nil }
        await cache.warmRange(AudioCacheKey(trackID: song.videoId, rendition: tag), source: source, range: window)
        return window
    }

    /// What an upgrade's warm-ups fetch through (the session read-ahead and playback use), or nil
    /// for a stream the cache never serves: a file on this device, HLS, or a playlist the source
    /// loader answers itself. No re-mint on refusal, as in ``forcedAssetFactory(for:stream:tag:silent:)``:
    /// a fresh URL could splice another file into the rendition entry, and a dead one fails the
    /// proof that follows.
    private func upgradeSource(for stream: ResolvedStream) -> HTTPAudioSource? {
        guard !stream.url.isFileURL, !stream.isHLS, !SourcePlaylistLoader.handles(stream.url) else { return nil }
        return HTTPAudioSource(stream: stream, session: session, onRefused: onRefused)
    }

    /// A file URL a row points at directly (Files imports, network-library rows already copied).
    /// A download's `localUri` whose file is gone (deleted, or a path from before the app's
    /// container moved) is skipped, so the row plays from the download library or streams, as
    /// Android's `restreamMissingLocalFile` does. A row whose id is the path has nothing else
    /// behind it and keeps the path, so the engine reports the missing file.
    static func localFileURL(of song: Song) -> URL? {
        for raw in [song.localUri, song.localPath, song.videoId].compactMap({ $0 }) {
            let url = raw.hasPrefix("file://") ? URL(string: raw) : raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : nil
            guard let url else { continue }
            if raw == song.videoId || FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                return url
            }
        }
        return nil
    }

    /// The whole copy on disk a row plays without resolving, best first: the copy a quality upgrade
    /// left (`hifi-2`, `hifi`) or the substitute when lossless is wanted and the row isn't pinned
    /// to YouTube's own, then YouTube's. With no connection nothing can be resolved, so the largest
    /// whole copy plays — the offline backup's promise — except a substitute or an upgrade's copy
    /// for a row pinned to YouTube's own: either can be a different cut, and the listener asked not
    /// to hear it.
    ///
    /// With Atmos off, a copy that may be an Atmos mix never plays off the disk, online or not: an
    /// upgrade's (its entry doesn't say what format it holds) or the substitute fetched with Atmos
    /// on (see ``AudioCacheKey/substitute(videoId:atmosAllowed:)``).
    ///
    /// `asksSourcesFirst` (Direct source stream's Always, with a source ranked above YouTube): online
    /// and not pinned, YouTube's copy isn't played off the disk before the ranked sources are asked
    /// (Android's `settleDirectEntry`), so nil and the race runs. If YouTube wins it, its entry
    /// serves the bytes; a source's answer fills its own key, so YouTube's needn't be deleted.
    nonisolated static func cachedCopy(
        among known: [AudioCacheRendition], videoId: String, pinned: Bool,
        wantsLossless: Bool, atmosAllowed: Bool, offline: Bool,
        asksSourcesFirst: Bool = false,
        wantsPremium: Bool = false
    ) -> AudioCacheKey? {
        let complete = known.filter {
            $0.isComplete && playsOffDisk($0.key, pinned: pinned, atmosAllowed: atmosAllowed)
        }
        let whole = complete.map(\.key)
        var preferred: [AudioCacheKey] = []
        if !pinned, wantsLossless {
            preferred += [
                AudioCacheKey(trackID: videoId, rendition: "hifi-2"),
                AudioCacheKey(trackID: videoId, rendition: "hifi"),
                .substitute(videoId: videoId, atmosAllowed: atmosAllowed)
            ]
        }
        if wantsPremium {
            preferred.append(.youtube(videoId: videoId, rendition: "premium"))
        }
        preferred.append(.youtube(videoId: videoId))
        if let key = preferred.first(where: whole.contains) {
            if !offline {
                if wantsPremium, key == .youtube(videoId: videoId) { return nil }
                if asksSourcesFirst, !pinned,
                    key == .youtube(videoId: videoId) || key == .youtube(videoId: videoId, rendition: "premium")
                {
                    return nil
                }
            }
            return key
        }
        guard offline else { return nil }
        return complete.max { $0.contentLength < $1.contentLength }?.key
    }

    /// Whether a whole copy under `key` may play off the disk for a row (the offline backup lists by
    /// the same rule): not a substitute or an upgrade's copy when the row is pinned to YouTube's own,
    /// and with Atmos off, nothing that may be an Atmos mix: an upgrade's copy, or the substitute
    /// fetched while Atmos was on (`#alt`, where `#alt-noatmos` is the one fetched with it off).
    nonisolated static func playsOffDisk(_ key: AudioCacheKey, pinned: Bool, atmosAllowed: Bool) -> Bool {
        let upgrade = isUpgradeCopy(key)
        let mayBeAtmos = upgrade || key == .substitute(videoId: key.trackID, atmosAllowed: true)
        return !(pinned && (key.isSubstitute || upgrade)) && !(mayBeAtmos && !atmosAllowed)
    }

    /// Whether `key` is a quality upgrade's copy (`#hifi`, `#hifi-2`): a ranked source's, above
    /// YouTube, in a format its entry doesn't record.
    nonisolated static func isUpgradeCopy(_ key: AudioCacheKey) -> Bool {
        key.rendition?.hasPrefix("hifi") == true
    }
}
