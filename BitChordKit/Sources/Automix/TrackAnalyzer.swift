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

import BitChordCore
import Foundation
import os

/// Produces ``TrackAnalysis`` for tracks that are about to be mixed, and hands it to
/// ``TransitionPlanner``.
///
/// ``analysis(for:)`` is called from the crossfade watcher every tick, so it never blocks or
/// computes: it returns what is already known, and an unanalysed track simply reads as no
/// evidence, which the policy ladder answers with a plain fade.
///
/// Analysis runs one track at a time, off the caller's thread, in up to two passes per track:
/// a head-only pass over whatever opening of a still-downloading track is cached (beat grid and
/// entry points, provisional), and the whole-track pass once a complete copy exists (everything,
/// persisted to ``AutomixAnalysisStore``). A track playing off the device goes straight to the
/// whole-track pass.
///
/// iOS limits background CPU: analysis runs while the app is alive (the audio background mode
/// keeps it so during playback), at the priority ``AutomixAnalysisBudget`` asks for.
///
/// SAFETY: Mutable caches, sets, and release flags are guarded by `lock`; decode/analysis executes on `workQueue`/`jobs`.
public final class TrackAnalyzer: @unchecked Sendable {
    static let logger = BitChordLogging.logger("Automix")

    /// What an unmeasured instant reads as. Below the policy's vocal threshold by design, so
    /// absence of measurement is never mistaken for absence of a vocal, or for the presence of one.
    static let neutralVocal = 0.5

    /// How much more than the average-bitrate estimate of the opening window to insist on before
    /// decoding it: the container header, and an opening rarely at its own average bitrate.
    static let headBytesMargin = 1.35

    /// Floor under the computed threshold, and the whole requirement when the duration is unknown.
    /// Roughly fifteen seconds at 128 kbps.
    static let minHeadBytes: Int64 = 256 * 1024

    /// How much of the container's stated duration must actually decode before the whole-track
    /// pass is trusted. Not 1.0: a decoder legitimately comes up a frame or two short.
    static let minDecodedFraction = 0.95

    /// Refusals before a track is written off as truncated rather than still filling in.
    static let maxShortDecodeAttempts = 3

    /// Clean-slate retries per rendition. One: a second identical answer means the source is
    /// serving that file rather than the cache having mangled it.
    static let maxRenditionDiscards = 1

    /// How far two renditions' container durations may differ and still count as the same cut.
    static let renditionDurationTolerance = 1.0

    /// Stand-in bitrate (about 160 kbps) for a rendition whose length isn't recorded yet, used only
    /// to rank copies against each other.
    static let assumedBytesPerSecond = 20_000.0

    /// The least decoded audio a head-only tempo estimate may rest on: around 24 beats at 120 bpm.
    static let minHeadSeconds = 12.0

    /// How much more of the file has to be cached before the head is worth decoding again.
    static let headRetryGrowth: Int64 = 2

    let renditions: AutomixRenditionProvider?
    private let store: AutomixAnalysisStore?
    let catalogMatcher: AutomixCatalogMatcher?
    private let isStoppedProvider: @Sendable () -> Bool
    let budget: @Sendable () -> AutomixAnalysisBudget
    let tracker: BeatTracker
    let vocals: VocalTracker
    let jobs = AutomixSerialJobs()
    let workQueue = DispatchQueue(label: "com.music.bitchord.automix.analysis")

    let lock = NSLock()
    var results: [String: TrackAnalysis] = [:]
    var running: Set<String> = []
    var sourceAnalysisURIs: [String: URL] = [:]
    var sourceResolutions: Set<String> = []
    var sourceResolutionAttempted: Set<String> = []
    /// Tracks whose result came from the head pass and is waiting to be superseded.
    var provisional: Set<String> = []
    /// Cached prefix size at the last head attempt on each *rendition* (not track: a track can
    /// move between copies, and a number belonging to one file must not refuse another).
    var headAttempts: [String: Int64] = [:]
    var headSkipLogged: Set<String> = []
    /// Whole-track refusals for decoding short, counted so a rendition still filling its holes
    /// gets a few more chances while a genuinely truncated one stops being re-decoded.
    var shortDecodes: [String: Int] = [:]
    var restoreAttempted: Set<String> = []
    /// Renditions that decoded short despite the cache calling them complete, so the next attempt
    /// at the same track reaches for a *different* copy.
    var badRenditions: Set<String> = []
    /// Copies already put through the whole-track pass. What reopens a written-off track is a copy
    /// nobody has read yet — a quality upgrade, or the head fetch the analyzer itself asked for.
    var triedRenditions: Set<String> = []
    /// Clean-slate discards per rendition, so refuse-delete-refetch cannot loop.
    var discarded: [String: Int] = [:]
    var released = false
    private let memoryWarningObserver: MemoryWarningObserver

    /// - Parameters:
    ///   - renditions: the playback cache. Nil analyses local files only.
    ///   - store: where results persist across launches. Nil keeps them in memory.
    ///   - catalogMatcher: resolves source-backed URIs (`bitchord://source?...`) to a YouTube id.
    ///   - isStopped: read fresh at every entry point and between stages. While true, nothing is
    ///     started and work in flight is abandoned — a Listen Together party never mixes, so
    ///     measuring for it is pure cost.
    ///   - budget: the analysis CPU budget, read per model session and per job.
    public init(
        renditions: AutomixRenditionProvider? = nil,
        store: AutomixAnalysisStore? = AutomixAnalysisStore(),
        catalogMatcher: AutomixCatalogMatcher? = nil,
        isStopped: @escaping @Sendable () -> Bool = { false },
        budget: @escaping @Sendable () -> AutomixAnalysisBudget = { .balanced }
    ) {
        self.renditions = renditions
        self.store = store
        self.catalogMatcher = catalogMatcher
        self.isStoppedProvider = isStopped
        self.budget = budget
        self.tracker = BeatTracker(budget: budget)
        self.vocals = VocalTracker(budget: budget)
        let observer = MemoryWarningObserver()
        self.memoryWarningObserver = observer
        observer.setHandler { [weak self] in
            self?.clearMemoryCaches()
        }
    }

    init(
        renditions: AutomixRenditionProvider?,
        store: AutomixAnalysisStore?,
        catalogMatcher: AutomixCatalogMatcher?,
        isStopped: @escaping @Sendable () -> Bool,
        budget: @escaping @Sendable () -> AutomixAnalysisBudget,
        beatModelURL: URL?,
        vocalModelURL: URL?,
        expectedBeatSHA256: String? = nil,
        expectedVocalSHA256: String? = nil
    ) {
        self.renditions = renditions
        self.store = store
        self.catalogMatcher = catalogMatcher
        self.isStoppedProvider = isStopped
        self.budget = budget
        self.tracker = BeatTracker(modelURL: beatModelURL, expectedSHA256: expectedBeatSHA256, budget: budget)
        self.vocals = VocalTracker(modelURL: vocalModelURL, expectedSHA256: expectedVocalSHA256, budget: budget)
        let observer = MemoryWarningObserver()
        self.memoryWarningObserver = observer
        observer.setHandler { [weak self] in
            self?.clearMemoryCaches()
        }
    }

}

extension TrackAnalyzer {

    var stopped: Bool { isStoppedProvider() || withLock { released } }

    func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - Reading

    /// What is known about `trackId` right now: never a computation, never a block. An empty
    /// analysis for anything not yet finished, which the policy reads as no evidence.
    public func analysis(for trackId: String) -> TrackAnalysis {
        withLock { results[trackId] } ?? TrackAnalysis(trackId: trackId)
    }

    /// True once `trackId` has a result, including a failure.
    public func isAnalysed(_ trackId: String) -> Bool { withLock { results[trackId] != nil } }

    /// A usable whole-track result cannot be superseded. Avoid resolving its URI
    /// and enumerating cached renditions again on every planning tick.
    private func needsSource(for trackId: String) -> Bool {
        withLock {
            !running.contains(trackId) && (provisional.contains(trackId) || results[trackId]?.isUsable != true)
        }
    }

    /// True while a decode and inference for `trackId` is actually in flight — the difference
    /// between something being wrong and something simply taking the seconds it takes.
    public func isAnalysing(_ trackId: String) -> Bool { withLock { running.contains(trackId) } }

    /// Where `trackId` stands, for stats for nerds and the scrubber marker.
    public func state(of trackId: String) -> AutomixAnalysisState {
        withLock {
            AutomixAnalysisState.of(
                results[trackId] ?? TrackAnalysis(trackId: trackId), running: running.contains(trackId))
        }
    }

    /// Evicts recoverable in-memory analysis caches and releases idle Core ML sessions under memory pressure.
    public func clearMemoryCaches() {
        let idle = withLock { () -> Bool in
            results.removeAll()
            provisional.removeAll()
            shortDecodes.removeAll()
            restoreAttempted.removeAll()
            return running.isEmpty
        }
        if idle {
            tracker.release()
            vocals.release()
        }
    }

    /// Waits until every job queued so far has finished. For callers that want a result now
    /// rather than on a later tick, and for tests.
    public func waitUntilIdle() async { await jobs.drain() }

    // MARK: - Requesting

    /// Queues `trackId` (playing at `uri`) for analysis if it is not already done or in flight.
    /// Cheap to call repeatedly; callers re-request as caching progresses.
    ///
    /// A track with enough of a head cached gets the head pass first — beat grid only, over the
    /// opening window, which is all the incoming side of a transition is read for — because a
    /// track only finishes downloading once it is already playing, so waiting for the whole file
    /// is what left the incoming track of every transition unanalysed. That result is provisional
    /// and is replaced by the whole-track pass as soon as the remaining bytes arrive.
    public func request(trackId: String, uri: URL, durationSeconds: Double) {
        if trackId.isBlank { return }
        // Before anything else this would spend: resolving a source URI alone can put a catalogue
        // match on the network for a track that will never be mixed.
        if stopped { return }
        guard needsSource(for: trackId) else { return }
        guard let analysisURI = analysisURI(for: trackId, playbackURI: uri) else { return }

        // Queued before the cache is even consulted, so a track measured in an earlier session
        // short-circuits the whole path rather than being re-earned from evicted audio.
        restoreOnce(trackId)

        let local = AutomixLocalAudioSource.isLocal(analysisURI)
        let videoId = analysisURI.automixQueryParameter("v")
        let bad = withLock { badRenditions }
        // Complete *and* not already written off: a copy that decoded to nothing is not a copy
        // worth routing to. Not asked of a local file, which is whole from the first tick.
        let complete: [AutomixRendition] =
            local
            ? []
            : (renditions?.renditions(of: analysisURI) ?? [])
                .filter { AutomixAnalysisSource.isCanonicalYouTubeRendition(videoId: videoId, cacheKey: $0.key) }
                .filter { $0.isComplete && !bad.contains($0.key) }
        let usableComplete = local || !complete.isEmpty

        let (recorded, isProvisional, untried) = withLock { () -> (TrackAnalysis?, Bool, Bool) in
            let untried =
                local
                ? !triedRenditions.contains(analysisURI.absoluteString)
                : complete.contains { !triedRenditions.contains($0.key) }
            return (results[trackId], provisional.contains(trackId), untried)
        }
        // Two things are worth superseding: a provisional head result, and a recorded failure once
        // a copy nobody has read yet turns up. Re-deciding a failure against the renditions that
        // produced it would spend the decode again for the same answer.
        let supersedable: Bool
        if let recorded {
            supersedable = isProvisional ? usableComplete : (!recorded.isUsable && untried)
        } else {
            supersedable = false
        }
        if recorded != nil && !supersedable {
            // A provisional result is a placeholder; what supersedes it is bytes, and nothing else
            // ever asks for the rest.
            if isProvisional && !usableComplete { renditions?.requestAnalysisHead(for: analysisURI) }
            return
        }
        // The strike count belongs to the attempt that was given up on; a reopened track starts level.
        if let recorded, !recorded.isUsable { _ = withLock { shortDecodes.removeValue(forKey: trackId) } }

        // One head attempt per growth step. Skipped for a local file: the head pass exists to get
        // ahead of a download, and there is no download.
        let headRendition =
            usableComplete ? nil : headWorthTrying(trackId: trackId, uri: analysisURI, durationSeconds: durationSeconds)
        if !usableComplete && headRendition == nil {
            // Nothing on disk worth decoding, so ask for something.
            renditions?.requestAnalysisHead(for: analysisURI)
            return
        }
        guard withLock({ running.insert(trackId).inserted }) else { return }

        jobs.enqueue { [self] in
            await runPass(
                trackId: trackId,
                uri: analysisURI,
                durationSeconds: durationSeconds,
                usableComplete: usableComplete,
                headRendition: headRendition
            )
        }
    }

    private func runPass(
        trackId: String,
        uri: URL,
        durationSeconds: Double,
        usableComplete: Bool,
        headRendition: AutomixRendition?
    ) async {
        defer {
            let idle = withLock { () -> Bool in
                running.remove(trackId)
                return running.isEmpty
            }
            // The sessions hold a parsed graph and its buffers for as long as they are open,
            // which a backgrounded music player cannot justify between transitions.
            if idle {
                tracker.release()
                vocals.release()
            }
        }
        // A stored result restored after this was queued makes the pass redundant; a provisional
        // one is exempt, since superseding it is the point.
        let skip = withLock { () -> Bool in
            guard let landed = results[trackId] else { return false }
            return landed.isUsable && !provisional.contains(trackId)
        }
        if skip || stopped { return }

        if usableComplete {
            let outcome = await analyze(trackId: trackId, uri: uri, durationSeconds: durationSeconds)
            if let whole = outcome.analysis {
                withLock {
                    results[trackId] = whole
                    provisional.remove(trackId)
                    shortDecodes.removeValue(forKey: trackId)
                    restoreAttempted.insert(trackId)
                }
                // Only the whole-track pass is persisted: a head result is deliberately partial.
                store?.save(trackId, whole)
            } else if outcome.decodedShort {
                withLock {
                    let strikes = (shortDecodes[trackId] ?? 0) + 1
                    shortDecodes[trackId] = strikes
                    guard strikes >= Self.maxShortDecodeAttempts else { return }
                    Self.logger.warning(
                        "Giving up on \(trackId, privacy: .private) after \(Self.maxShortDecodeAttempts) short decodes")
                    // A provisional head result already published stays: partial beats empty.
                    if !provisional.contains(trackId) {
                        results[trackId] = TrackAnalysis(
                            status: TrackAnalysis.statusReady, trackId: trackId, duration: durationSeconds)
                    }
                }
            }
        } else if let headRendition,
            let head = await analyzeHead(
                trackId: trackId, uri: uri, durationSeconds: durationSeconds, rendition: headRendition)
        {
            // Marked before it is published, so a reader can never see a provisional result that is
            // not flagged as one.
            withLock {
                provisional.insert(trackId)
                results[trackId] = head
            }
        }
    }

    /// Looks `trackId` up on disk, once per session, off the caller's thread.
    private func restoreOnce(_ trackId: String) {
        let first = withLock { () -> Bool in
            if results[trackId] != nil { return false }
            return restoreAttempted.insert(trackId).inserted
        }
        guard first, let store else { return }
        jobs.enqueue { [self] in
            guard let stored = store.load(trackId) else { return }
            Self.logger.debug(
                "Restored analysis for \(trackId, privacy: .private): bpm=\(stored.bpm) conf=\(stored.beatConfidence)")
            withLock {
                if results[trackId] == nil { results[trackId] = stored }
            }
        }
    }
}
