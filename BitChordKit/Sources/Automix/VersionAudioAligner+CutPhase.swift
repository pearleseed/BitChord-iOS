// Copyright (C) 2026 Kushagra Singh
//
// This program is free software: you can redistribute it and/or modify it
// under the terms of the GNU General Public License as published by the
// Free Software Foundation, either version 3 of the License, or (at your
// option) any later version.
//
// This program is distributed in the hope that it will be useful, but
// WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General
// Public License for more details.
//
// You should have received a copy of the GNU General Public License along
// with this program. If not, see <https://www.gnu.org/licenses/>.

import BitChordCore
import Foundation
import os

extension VersionAudioAligner {

    /// How far a switch to the other cut has got.
    public enum CutPhase: String, Sendable, Equatable {
        case fetching, measuring, aligned, failed
    }

    /// What the switch to the other cut currently knows: that the other version has been fetched,
    /// that it has been measured, and what shift the transition is going to apply. Kept after the
    /// swap lands, scoped to the pair, so the UI can ignore a record naming another track.
    public struct AlignmentStatus: Sendable, Equatable {
        /// The cut playing when the switch started.
        public var sourceId: String
        /// The cut being switched to.
        public var targetId: String
        public var phase: CutPhase
        /// The shift that will be — or was — applied, once it is known.
        public var offsetMs: Int64?
        /// True when the figure came out of the cache instead of a fresh pass.
        public var fromCache: Bool

        public init(
            sourceId: String, targetId: String, phase: CutPhase, offsetMs: Int64? = nil, fromCache: Bool = false
        ) {
            self.sourceId = sourceId
            self.targetId = targetId
            self.phase = phase
            self.offsetMs = offsetMs
            self.fromCache = fromCache
        }
    }

    /// A peak found by ``crossCorrelate(_:_:hopMs:maxLagSeconds:)``, with the lag range it was
    /// found in. The range is carried out because it is the only way to tell a measured lag from a
    /// lag the window was too small to move past.
    public struct Correlation: Sendable, Equatable {
        public var lagFrames: Int
        public var confidence: Double
        public var floor: Int
        public var ceiling: Int

        public init(lagFrames: Int, confidence: Double, floor: Int, ceiling: Int) {
            self.lagFrames = lagFrames
            self.confidence = confidence
            self.floor = floor
            self.ceiling = ceiling
        }
    }

    private func fetcher(headers: [String: String] = [:]) -> AutomixRemoteAudioFetcher {
        AutomixRemoteAudioFetcher(
            session: session, maxBytes: Self.remoteFetchBytes, headers: headers, patchHead: remoteHeadPatch)
    }

    /// The playback cache the aligner reads openings from.
    public var renditions: AutomixRenditionProvider? {
        get { withLock { $0.renditionProvider } }
        set { withLock { $0.renditionProvider = newValue } }
    }

    private func withLock<T>(_ body: (inout State) -> T) -> T {
        state.withLockUnchecked(body)
    }

    private static func cacheKey(_ source: String, _ target: String) -> String { "\(source)\u{1F}\(target)" }

    // MARK: - Status

    /// The latest status, or nil before any switch.
    public var status: AlignmentStatus? { withLock { $0.currentStatus } }

    /// The current status and every change after it, for a view's `.task { for await ... }`.
    public func statusUpdates() -> AsyncStream<AlignmentStatus?> {
        AsyncStream { continuation in
            let id = UUID()
            let current = withLock { state -> AlignmentStatus? in
                state.observers[id] = continuation
                return state.currentStatus
            }
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                _ = self.withLock { $0.observers.removeValue(forKey: id) }
            }
        }
    }

    private func publish(_ status: AlignmentStatus?) {
        let targets = withLock { state -> [AsyncStream<AlignmentStatus?>.Continuation] in
            state.currentStatus = status
            return Array(state.observers.values)
        }
        for observer in targets { observer.yield(status) }
    }

    /// Opens a switch's status at fetching and returns the token later phases must present.
    ///
    /// A switch is only cancelled at its next suspension point, so the pass that already lost can
    /// still publish; the token is what stops it describing the replacement's switch.
    public func beginAttempt(sourceId: String, targetId: String) -> Int64 {
        let token = withLock { state -> Int64 in
            state.attempt += 1
            return state.attempt
        }
        publish(AlignmentStatus(sourceId: sourceId, targetId: targetId, phase: .fetching))
        return token
    }

    /// Moves the attempt named by `token` on to `phase`; does nothing if a later attempt has
    /// taken over since. Non-suspending, so a cancelled task can still record its outcome.
    public func publishPhase(_ token: Int64, phase: CutPhase, offsetMs: Int64? = nil, fromCache: Bool = false) {
        let next = withLock { state -> AlignmentStatus? in
            guard state.attempt == token, var status = state.currentStatus else { return nil }
            status.phase = phase
            status.offsetMs = offsetMs
            status.fromCache = fromCache
            return status
        }
        if let next { publish(next) }
    }

    // MARK: - Offsets

    /// The cached offset in milliseconds, 0 for the same id, or nil if never measured.
    public func cachedOffsetMs(sourceVideoId: String, targetVideoId: String) -> Int64? {
        if sourceVideoId == targetVideoId { return 0 }
        return withLock { $0.offsetCache[Self.cacheKey(sourceVideoId, targetVideoId)] }
    }

    /// Where to start `target` so it carries on from `sourcePositionMs` of the source version.
    public static func targetPositionMs(sourcePositionMs: Int64, offsetMs: Int64) -> Int64 {
        max(0, sourcePositionMs + offsetMs)
    }

    /// Measures (or recalls) the offset from `source` to `target`, in milliseconds:
    /// `target timestamp = source timestamp + offset`.
    ///
    /// **Nil means it could not be measured** — no audio to read, a container that would not
    /// decode, a correlation too weak to believe, a peak pinned to the searchable edge. Callers must
    /// not fold that into 0, which is a real answer meaning both cuts open on the same second.
    public func findOffsetMs(source: VersionAlignmentTrack, target: VersionAlignmentTrack) async -> Int64? {
        if source.videoId == target.videoId { return 0 }
        if let cached = cachedOffsetMs(sourceVideoId: source.videoId, targetVideoId: target.videoId) { return cached }
        guard let sourceURL = audioURL(for: source), let targetURL = audioURL(for: target) else {
            Self.logger.warning("Alignment for '\(source.title, privacy: .private)': no audio to measure against")
            return nil
        }
        // Headers belong to the remote copy only; a cached or local file ignores them.
        return await measure(
            sourceURL: sourceURL,
            targetURL: targetURL,
            sourceFetcher: fetcher(headers: sourceURL == source.remoteAudioURL ? source.remoteAudioHeaders : [:]),
            targetFetcher: fetcher(headers: targetURL == target.remoteAudioURL ? target.remoteAudioHeaders : [:]),
            sourceId: source.videoId,
            targetId: target.videoId,
            label: source.title
        )
    }

    /// The measurement itself, over two audio URLs (local files, or remote assets whose openings
    /// are fetched first). Caches the result under the two ids on success.
    public func findOffsetMs(
        sourceURL: URL, targetURL: URL, sourceId: String, targetId: String, label: String = ""
    ) async -> Int64? {
        if sourceId == targetId { return 0 }
        return await measure(
            sourceURL: sourceURL,
            targetURL: targetURL,
            sourceFetcher: fetcher(),
            targetFetcher: fetcher(),
            sourceId: sourceId,
            targetId: targetId,
            label: label
        )
    }

    func measure(
        sourceURL: URL,
        targetURL: URL,
        sourceFetcher: AutomixRemoteAudioFetcher,
        targetFetcher: AutomixRemoteAudioFetcher,
        sourceId: String,
        targetId: String,
        label: String
    ) async -> Int64? {
        // Both decodes at once rather than one after the other: the measurement runs against the
        // switch's deadline, and a result landing past it is discarded as if it never happened.
        let started = Date()
        async let sourceDecode = AutomixLocalAudioSource.withAccess(to: sourceURL) {
            await AutomixAudioDecoder.decodeMono(sourceURL, from: 0, to: Self.regionSeconds, fetcher: sourceFetcher)
        }
        async let targetDecode = AutomixLocalAudioSource.withAccess(to: targetURL) {
            await AutomixAudioDecoder.decodeMono(targetURL, from: 0, to: Self.regionSeconds, fetcher: targetFetcher)
        }
        guard let sourcePCM = await sourceDecode, let targetPCM = await targetDecode,
            !sourcePCM.samples.isEmpty, !targetPCM.samples.isEmpty
        else { return nil }
        let decodeMs = Int(Date().timeIntervalSince(started) * 1000)

        let correlation = await Task.detached(priority: .userInitiated) {
            Self.crossCorrelate(
                Self.energyEnvelope(sourcePCM.samples, sampleRate: sourcePCM.sampleRate),
                Self.energyEnvelope(targetPCM.samples, sampleRate: targetPCM.sampleRate)
            )
        }.value
        Self.logger.debug(
            """
            Alignment for '\(label, privacy: .private)': decode=\(decodeMs)ms\
             lagFrames=\(correlation.lagFrames) conf=\(correlation.confidence)\
             range=\(correlation.floor)..\(correlation.ceiling)
            """
        )

        guard let lagFrames = Self.acceptedLag(correlation) else {
            Self.logger.warning(
                """
                Alignment for '\(label, privacy: .private)': no believable peak (conf\
                 \(correlation.confidence), lag \(correlation.lagFrames) of\
                 \(correlation.floor)..\(correlation.ceiling)) — no shift measured
                """
            )
            return nil
        }

        let lagMs = Int64(Double(lagFrames) * Self.hopMs)
        let startDifferenceMs = Int64((targetPCM.startSeconds - sourcePCM.startSeconds) * 1000)
        let offset = lagMs + startDifferenceMs
        withLock { state in
            state.offsetCache[Self.cacheKey(sourceId, targetId)] = offset
            state.offsetCache[Self.cacheKey(targetId, sourceId)] = -offset
        }
        return offset
    }

    /// The copy of `track` worth measuring: its local file (when it can still be read, since a
    /// stale `Song.localUri` must not shut out a cached or remote copy), else the largest
    /// same-source opening in the cache (a substitute `#alt` only when nothing else is there), else its remote audio.
    ///
    /// Ordered by bytes because neither URI names a particular copy, and a stub a second long can
    /// only correlate to garbage.
    func audioURL(for track: VersionAlignmentTrack) -> URL? {
        if let local = track.localURL, AutomixLocalAudioSource.isReadable(local) { return local }
        if let provider = renditions,
            let watch = URL(string: "bitchord://watch?v=\(track.videoId)")
        {
            let onDisk = provider.renditions(of: watch)
            let sameSource = onDisk.filter { !$0.key.hasSuffix("#alt") }.max { $0.cachedPrefix < $1.cachedPrefix }
            let pick =
                sameSource.flatMap { $0.cachedPrefix >= Self.minAlignmentPrefixBytes ? $0 : nil }
                ?? onDisk.max { $0.cachedPrefix < $1.cachedPrefix }
            if let pick { return pick.fileURL }
        }
        return track.remoteAudioURL
    }

    /// The lag a correlation measured, or nil when it measured nothing believable: a confidence
    /// under ``minConfidence``, or a peak sitting on the edge of the searchable range. The second
    /// is what a truncated head looks like from here — the true lag is further out than the bytes
    /// reach, and the best the window can do is pin itself to its limit and report that.
    static func acceptedLag(_ correlation: Correlation) -> Int? {
        guard correlation.confidence >= minConfidence else { return nil }
        if correlation.lagFrames == correlation.floor || correlation.lagFrames == correlation.ceiling { return nil }
        return correlation.lagFrames
    }
}
