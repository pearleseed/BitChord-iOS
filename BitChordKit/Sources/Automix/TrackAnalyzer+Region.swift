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

    /// Decodes one stereo region and runs both models over it, returning only their results. The
    /// extractor can start slightly before what was asked for, so the region's real start is what
    /// beat times are stated against.
    func region(
        _ url: URL,
        from start: Double,
        to end: Double,
        features: TrackFeatures.Features?,
        deriveFeatures: Bool = false
    ) async -> Region? {
        let abort: @Sendable () -> Bool = { [weak self] in self?.stopped ?? true }
        guard
            let stereo = await AutomixLocalAudioSource.withAccess(
                to: url,
                {
                    await AutomixAudioDecoder.decodeStereo(url, from: start, to: end, abort: abort)
                })
        else {
            Self.logger.debug("Region [\(start), \(end)) would not open")
            return nil
        }
        if Double(stereo.left.count) < stereo.sampleRate {
            Self.logger.debug("Region [\(start), \(end)) decoded \(stereo.left.count) frames; too few")
            return nil
        }
        let seconds = stereo.durationSeconds
        let tracker = self.tracker
        let vocals = self.vocals
        return await onWorker { () -> Region in
            // The full-rate mono downmix is the largest single allocation here and is read exactly
            // twice, so both of its readers are fed inside one scope that releases it.
            let (forModel, derived) = Self.regionInputs(
                stereo,
                seconds: seconds,
                deriveFeatures: deriveFeatures,
                modelInput: tracker.isConfigured
            )
            return Region(
                grid: forModel.flatMap { tracker.track($0, offsetSeconds: stereo.startSeconds) },
                vocalMask: features.flatMap {
                    Self.vocalMask(stereo, features: $0, actualStart: stereo.startSeconds, vocals: vocals)
                },
                seconds: seconds,
                features: derived
            )
        }
    }

    private static func regionInputs(
        _ stereo: AutomixAudioDecoder.StereoPCM,
        seconds: Double,
        deriveFeatures: Bool,
        modelInput: Bool
    ) -> (forModel: [Float]?, derived: TrackFeatures.Features?) {
        var mono = [Float](repeating: 0, count: stereo.left.count)
        for index in mono.indices { mono[index] = (stereo.left[index] + stereo.right[index]) * 0.5 }
        // Not made at all without a beat model to read it: the resample is a full pass over the
        // window at the source rate.
        let forModel: [Float]?
        if !modelInput {
            forModel = nil
        } else if abs(stereo.sampleRate - MelSpectrogram.sampleRate) > 1 {
            forModel = AutomixResampler.resample(mono, from: stereo.sampleRate, to: MelSpectrogram.sampleRate)
        } else {
            forModel = mono
        }
        var derived: TrackFeatures.Features?
        if deriveFeatures {
            let forFeatures =
                abs(stereo.sampleRate - TrackFeatures.sampleRate) > 1
                ? AutomixResampler.resample(mono, from: stereo.sampleRate, to: TrackFeatures.sampleRate)
                : mono
            derived = forFeatures.flatMap { TrackFeatures.analyze($0, durationSeconds: seconds) }
        }
        return (forModel, derived)
    }

    /// A vocal-presence value for every point on the energy curve, filled only where the model
    /// actually ran. Everywhere else stays at ``neutralVocal``, below the policy's threshold, so
    /// unmeasured material can never trip vocal logic in either direction.
    static func vocalMask(
        _ stereo: AutomixAudioDecoder.StereoPCM,
        features: TrackFeatures.Features,
        actualStart: Double,
        vocals: VocalTracker
    ) -> [Double]? {
        let curve = features.energyCurve
        // Android asks whether the native front end loaded; here the equivalent question is
        // whether there is a model to run, asked before the channels are copied and resampled.
        if curve.isEmpty || !vocals.isConfigured { return nil }

        // The beat model's window is longer than the vocal model's fixed input, so the region is
        // trimmed rather than refused. Two frames of margin absorb the ±1 sample a rate conversion
        // can land on.
        let maxSeconds =
            Double(VocalTracker.fixedFrames - 2) * Double(VocalSpectrogram.hop) / VocalSpectrogram.sampleRate
        let maxSamples = min(Int(maxSeconds * stereo.sampleRate), stereo.left.count)
        if maxSamples <= 0 { return nil }
        let left = maxSamples < stereo.left.count ? Array(stereo.left.prefix(maxSamples)) : stereo.left
        let right = maxSamples < stereo.right.count ? Array(stereo.right.prefix(maxSamples)) : stereo.right

        guard let values = vocals.track(left: left, right: right, sampleRate: stereo.sampleRate) else { return nil }

        var mask = [Double](repeating: neutralVocal, count: curve.count)
        for index in curve.indices {
            let frame = Int((curve[index].time - actualStart) * VocalSpectrogram.frameRate)
            if values.indices.contains(frame) { mask[index] = Double(values[frame]) }
        }
        return mask
    }

    /// Overlays the head and tail masks onto one full-length curve, or nil when neither ran —
    /// which the caller answers by keeping the DSP heuristic.
    static func mergeMasks(size: Int, head: [Double]?, tail: [Double]?) -> [Double]? {
        if size <= 0 || (head == nil && tail == nil) { return nil }
        var merged = [Double](repeating: neutralVocal, count: size)
        for source in [head, tail].compactMap({ $0 }) {
            for index in merged.indices where index < source.count && source[index] != neutralVocal {
                merged[index] = source[index]
            }
        }
        return merged
    }

    /// Recorded ready-but-empty so a track that cannot be decoded is not retried every tick.
    func empty(_ trackId: String, _ durationSeconds: Double) -> TrackAnalysis {
        TrackAnalysis(status: TrackAnalysis.statusReady, trackId: trackId, duration: durationSeconds)
    }

    /// Runs CPU-heavy synchronous work (the C++ analyzer, the models) on the analysis queue at the
    /// budget's priority, keeping it off Swift's cooperative pool.
    func onWorker<T>(_ body: @escaping () -> T) async -> T {
        let qos = budget().qos
        let work = UncheckedSendable(body)
        return await withCheckedContinuation { continuation in
            workQueue.async(qos: qos) {
                continuation.resume(returning: UncheckedSendable(work.value()).value)
            }
        }
    }

    /// Stops everything: queued work is dropped, work in flight is abandoned at its next check,
    /// and every model session and bookkeeping set is released.
    public func release() {
        withLock {
            released = true
            // A job dropped with the queue never reaches the defer that would clear its entry.
            running.removeAll()
            sourceAnalysisURIs.removeAll()
            sourceResolutions.removeAll()
            sourceResolutionAttempted.removeAll()
            headAttempts.removeAll()
            headSkipLogged.removeAll()
            provisional.removeAll()
            restoreAttempted.removeAll()
            shortDecodes.removeAll()
            badRenditions.removeAll()
            triedRenditions.removeAll()
            discarded.removeAll()
        }
        jobs.close()
        tracker.release()
        vocals.release()
    }
}

/// A single-consumer queue of async jobs: Android's single-threaded executor, for work that has
/// to await (asset loading) between its synchronous stages.
final class AutomixSerialJobs: @unchecked Sendable {
    typealias Job = @Sendable () async -> Void

    /// A drain marker is not work: it resolves whether or not the queue was closed, or a caller
    /// waiting on it is stranded.
    private enum Item: Sendable {
        case work(Job)
        case marker(CheckedContinuation<Void, Never>)
    }

    private final class Closed: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        func set() {
            lock.lock()
            value = true
            lock.unlock()
        }
    }

    private let continuation: AsyncStream<Item>.Continuation
    private let closed = Closed()

    init() {
        let (stream, continuation) = AsyncStream<Item>.makeStream()
        self.continuation = continuation
        let closed = closed
        Task.detached(priority: .utility) {
            for await item in stream {
                switch item {
                case .work(let job): if !closed.isSet { await job() }
                case .marker(let done): done.resume()
                }
            }
        }
    }

    func enqueue(_ job: @escaping Job) {
        continuation.yield(.work(job))
    }

    /// Returns once every job enqueued before this call has run or, if the queue is closed first,
    /// been dropped (or at once if it is already closed).
    func drain() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            if case .terminated = continuation.yield(.marker(done)) { done.resume() }
        }
    }

    /// Drops everything not yet started. A job already running is not interrupted; it stops at
    /// its own next check.
    func close() {
        closed.set()
        continuation.finish()
    }

    deinit { close() }
}
