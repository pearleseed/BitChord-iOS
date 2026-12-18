// Modeled on Orchard's own TrackAnalyzer (https://github.com/SFG5453/Orchard).
// Phase 1 is the DSP-only pass (AutomixAnalyzer/analyzer/audio_analysis.cpp);
// Phase 2 adds the Beat This! Core ML model (see BeatTracker) and Phase 3 the
// open-unmix vocal mask (see VocalTracker), both over the head and tail of
// the track, which is the only part a transition ever reads.
//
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

import Foundation
import os

extension TrackAnalyzer {

    // MARK: - Choosing a copy

    /// Whether enough of `uri`'s head is on disk to be worth a decode, claiming the attempt if so.
    ///
    /// The byte threshold is derived from the rendition's own average bitrate where the duration
    /// is known, because "twelve seconds of audio" is a wildly different number of bytes at 96 kbps
    /// and at lossless. An attempt is allowed again only when the cached prefix has doubled since
    /// the last one, so a track gets a handful of tries spread across its download.
    func headWorthTrying(trackId: String, uri: URL, durationSeconds: Double) -> AutomixRendition? {
        guard let renditions else { return nil }
        let videoId = uri.automixQueryParameter("v")
        let (bad, attempts) = withLock { (badRenditions, headAttempts) }
        // Across every rendition of the recording, with the growth guard applied as a filter
        // rather than to the winner, so a refused best candidate does not end the search.
        let candidate = renditions.renditions(of: uri)
            .filter { AutomixAnalysisSource.isCanonicalYouTubeRendition(videoId: videoId, cacheKey: $0.key) }
            .filter { $0.cachedPrefix > 0 && !bad.contains($0.key) }
            .filter { rendition in
                guard let previous = attempts[rendition.key] else { return true }
                return rendition.cachedPrefix >= previous * Self.headRetryGrowth
            }
            // Most *audio*, not most bytes: renditions differ in bitrate.
            .max {
                headSeconds(of: $0, durationSeconds: durationSeconds)
                    < headSeconds(of: $1, durationSeconds: durationSeconds)
            }
        guard let candidate else { return nil }

        let prefix = candidate.cachedPrefix
        let total = candidate.contentLength
        let needed: Int64
        if durationSeconds.isFinite && durationSeconds > Self.minHeadSeconds && total > 0 {
            let bytesPerSecond = Double(total) / durationSeconds
            needed = min(
                max(Int64(Self.minHeadSeconds * bytesPerSecond * Self.headBytesMargin), Self.minHeadBytes), total)
        } else {
            needed = Self.minHeadBytes
        }
        if prefix < needed {
            let firstTime = withLock { headSkipLogged.insert("\(trackId)@\(candidate.key)").inserted }
            if firstTime {
                Self.logger.debug(
                    """
                    Head pass for \(trackId, privacy: .private) waiting: \(prefix / 1024)kB cached of\
                     \(needed / 1024)kB needed (rendition \(candidate.key, privacy: .private))
                    """
                )
            }
            return nil
        }
        withLock { headAttempts[candidate.key] = prefix }
        return candidate
    }

    /// Roughly how many seconds of audio a rendition's cached prefix holds. The assumed bitrate
    /// stands in where the length isn't known — which is precisely the case for a head just
    /// fetched with a bounded request.
    private func headSeconds(of rendition: AutomixRendition, durationSeconds: Double) -> Double {
        if rendition.contentLength > 0 && durationSeconds.isFinite && durationSeconds > 0 {
            return Double(rendition.cachedPrefix) * durationSeconds / Double(rendition.contentLength)
        }
        return Double(rendition.cachedPrefix) / Self.assumedBytesPerSecond
    }

    /// Picks which rendition to analyse: the lightest one that is both complete and the same cut
    /// as the track being played. The duration check is what makes sharing safe: a `#alt` copy
    /// can be a radio edit, and a beat grid borrowed across that would put every anchor seconds out.
    private func chooseRendition(trackId: String, uri: URL, durationSeconds: Double) async -> AutomixRendition? {
        guard let renditions else { return nil }
        let videoId = uri.automixQueryParameter("v")
        let bad = withLock { badRenditions }
        let complete = renditions.renditions(of: uri)
            .filter { AutomixAnalysisSource.isCanonicalYouTubeRendition(videoId: videoId, cacheKey: $0.key) }
            .filter { $0.isComplete && !bad.contains($0.key) }
        if complete.isEmpty { return nil }

        let own = renditions.cacheKey(of: uri)
        guard durationSeconds.isFinite && durationSeconds > 0 else {
            // Without a length to check a sibling against, only the player's own copy can be
            // trusted — or the only copy there is, since one copy is not a choice between cuts.
            if let mine = complete.first(where: { $0.key == own }) { return mine }
            if complete.count == 1 {
                Self.logger.debug(
                    """
                    Analysing \(trackId, privacy: .private) from its only cached rendition\
                     \(complete[0].key, privacy: .private); no duration to check it against
                    """
                )
                return complete[0]
            }
            return nil
        }

        for candidate in complete {
            guard let length = await AutomixAudioDecoder.containerDuration(of: candidate.fileURL), length > 0 else {
                continue
            }
            if abs(length - durationSeconds) > Self.renditionDurationTolerance {
                Self.logger.debug(
                    """
                    Rendition \(candidate.key, privacy: .private) rejected for \(trackId, privacy: .private):\
                     \(length)s against \(durationSeconds)s expected
                    """
                )
                continue
            }
            if candidate.key != own {
                Self.logger.debug(
                    "Analysing \(trackId, privacy: .private) from lighter rendition \(candidate.key, privacy: .private)"
                )
            }
            return candidate
        }
        return nil
    }

    /// Where a whole-track pass reads its audio from, and the identity the retry bookkeeping keys
    /// off. `rendition` nil means a local file: exactly one copy, and not ours to delete.
    struct Copy {
        var key: String
        var rendition: AutomixRendition?
        var url: URL
    }

    func copyToRead(trackId: String, uri: URL, durationSeconds: Double) async -> Copy? {
        if AutomixLocalAudioSource.isLocal(uri) {
            // An unreadable file is still returned as a copy: its key is what marks the file as
            // tried, so it is not re-checked on every tick. Decoding it simply comes back empty.
            if !AutomixLocalAudioSource.isReadable(uri) {
                Self.logger.debug("Cannot open \(uri.lastPathComponent, privacy: .private) for analysis")
            }
            return Copy(key: uri.absoluteString, rendition: nil, url: uri)
        }
        guard let rendition = await chooseRendition(trackId: trackId, uri: uri, durationSeconds: durationSeconds) else {
            return nil
        }
        return Copy(key: rendition.key, rendition: rendition, url: rendition.fileURL)
    }

    /// Source-backed playback URIs (JioSaavn, add-ons) carry the same identity hints as a YouTube
    /// item. Resolve that identity once, then keep playback on its original URI while analysis
    /// reads the separately pinned YouTube entry.
    func analysisURI(for trackId: String, playbackURI: URL) -> URL? {
        if playbackURI.automixQueryParameter("v") != nil || playbackURI.host != "source" { return playbackURI }
        let claim = withLock { () -> URL?? in
            if let resolved = sourceAnalysisURIs[trackId] { return .some(resolved) }
            if sourceResolutionAttempted.contains(trackId) { return .some(nil) }
            if !sourceResolutions.insert(trackId).inserted { return .some(nil) }
            return nil
        }
        if let answered = claim { return answered }
        guard let catalogMatcher else {
            withLock {
                sourceResolutionAttempted.insert(trackId)
                sourceResolutions.remove(trackId)
            }
            return nil
        }
        Task.detached(priority: .utility) { [self] in
            let videoId = await catalogMatcher.youTubeVideoId(forSourceURI: playbackURI)
            withLock {
                if let videoId, let resolved = URL(string: AutomixAnalysisSource.opusURI(videoId: videoId)) {
                    sourceAnalysisURIs[trackId] = resolved
                }
                sourceResolutionAttempted.insert(trackId)
                sourceResolutions.remove(trackId)
            }
            if let videoId {
                Self.logger.debug(
                    "Automix analysis for \(trackId, privacy: .private) will use YouTube \(videoId, privacy: .private)")
            } else {
                Self.logger.debug("No YouTube match for Automix analysis of \(trackId, privacy: .private)")
            }
        }
        return nil
    }
}
