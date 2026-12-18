// Modeled on Orchard's own AudioDecoder (https://github.com/SFG5453/Orchard)
// by way of BitChord's Android AudioDecoder, with AVAssetReader standing in
// for the platform MediaCodec path.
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

import AVFoundation
import BitChordCore
import Foundation
import UniformTypeIdentifiers
import os

extension AutomixAudioDecoder {

    /// Decoded mono PCM. `startSeconds` is where the first sample really sits on the track's
    /// timeline, which can be slightly before what was asked for.
    public struct MonoPCM: Sendable, Equatable {
        public var samples: [Float]
        public var sampleRate: Double
        public var startSeconds: Double

        public var durationSeconds: Double { sampleRate > 0 ? Double(samples.count) / sampleRate : 0 }
    }

    /// Decoded planar stereo PCM. A mono source is widened by sharing the same samples on both
    /// sides, which is what the vocal model was trained to see for centre-panned material; more
    /// than two channels keep only the first two, because a downmix would put the centre channel —
    /// where the vocal usually is — into both sides at half level.
    public struct StereoPCM: Sendable, Equatable {
        public var left: [Float]
        public var right: [Float]
        public var sampleRate: Double
        public var startSeconds: Double

        public var durationSeconds: Double { sampleRate > 0 ? Double(left.count) / sampleRate : 0 }
    }

    /// The audio duration the container advertises, without decoding it. Queue metadata isn't
    /// always trustworthy, so this is the fallback when a track's own duration is missing.
    public static func containerDuration(
        of url: URL,
        fetcher: AutomixRemoteAudioFetcher = AutomixRemoteAudioFetcher()
    ) async -> Double? {
        await withLocalCopy(of: url, fetcher: fetcher) { local in
            let asset = AVURLAsset(url: local)
            do {
                guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { return nil }
                let seconds = try await asset.load(.duration).seconds
                return seconds.isFinite && seconds > 0 ? seconds : nil
            } catch {
                logger.debug(
                    """
                    No readable duration in \(local.lastPathComponent, privacy: .private):\
                     \(error.localizedDescription, privacy: .private)
                    """
                )
                return nil
            }
        }
    }

    /// Decodes `start` to `end` seconds of `url`, downmixed to mono.
    ///
    /// With `sampleRate` nil the PCM comes back at the container's own rate. With a rate — the
    /// analyzer's 11,025 Hz is ``analysisSampleRate`` — it is converted with the analyzer's own
    /// windowed-sinc resampler rather than Core Audio's, so the numbers match Android's exactly.
    ///
    /// `abort` is polled once per decoded buffer; answering true abandons the decode as if it had
    /// failed. A whole-track decode is the longest single thing analysis does and holds tens of
    /// megabytes while it runs, so a caller that no longer wants the answer wants it stopped.
    public static func decodeMono(
        _ url: URL,
        from start: Double = 0,
        to end: Double = .infinity,
        sampleRate: Double? = nil,
        fetcher: AutomixRemoteAudioFetcher = AutomixRemoteAudioFetcher(),
        abort: @escaping @Sendable () -> Bool = { false }
    ) async -> MonoPCM? {
        let sink = MonoSink()
        guard let format = await decode(url, from: start, to: end, into: sink, fetcher: fetcher, abort: abort) else {
            return nil
        }
        var pcm = MonoPCM(samples: sink.samples, sampleRate: format.sampleRate, startSeconds: format.startSeconds)
        if let target = sampleRate, abs(target - format.sampleRate) > 1.0 {
            guard let converted = AutomixResampler.resample(pcm.samples, from: format.sampleRate, to: target) else {
                return nil
            }
            pcm = MonoPCM(samples: converted, sampleRate: target, startSeconds: format.startSeconds)
        }
        return pcm
    }

    /// As ``decodeMono(_:from:to:sampleRate:fetcher:abort:)`` at the container's rate, but keeping
    /// the two channels apart. Only the vocal front end needs this: open-unmix was trained on
    /// stereo, and a duplicated mono mix throws away the information it uses to tell a centred
    /// vocal from the instruments around it.
    public static func decodeStereo(
        _ url: URL,
        from start: Double = 0,
        to end: Double = .infinity,
        fetcher: AutomixRemoteAudioFetcher = AutomixRemoteAudioFetcher(),
        abort: @escaping @Sendable () -> Bool = { false }
    ) async -> StereoPCM? {
        let sink = StereoSink()
        guard let format = await decode(url, from: start, to: end, into: sink, fetcher: fetcher, abort: abort) else {
            return nil
        }
        return StereoPCM(
            left: sink.left, right: sink.right, sampleRate: format.sampleRate, startSeconds: format.startSeconds)
    }

    /// The analyzer's own rate, 11,025 Hz (see `audio_analysis.h`).
    public static var analysisSampleRate: Double { TrackFeatures.sampleRate }

    // MARK: - Decode loop

    /// What a decode learned about its output, once it has run.
    struct DecodedFormat {
        var sampleRate: Double
        var startSeconds: Double
    }

    /// Reduces each decoded buffer as it arrives, so a whole-track decode never holds the
    /// interleaved multichannel audio at once — only what the caller actually keeps.
    ///
    /// SAFETY: Owned and mutated exclusively on the caller's single decode queue (one decode per sink).
    class PCMSink: @unchecked Sendable {
        func consume(_ interleaved: UnsafeBufferPointer<Float>, channels: Int) {}
        /// Frames consumed so far.
        var frames: Int { 0 }
        var isEmpty: Bool { frames == 0 }
        /// How many AVAssetReaders this decode has constructed for a range. Constructing one
        /// parses the container and re-resolves the track — the cost the recovery pass bounds —
        /// and nothing else exposes it; the recovery tests are its only reader. Written and read
        /// on the decode queue, one decode per sink.
        var readerStarts = 0
    }

    /// Downmixes to mono: the mean of every channel.
    ///
    /// SAFETY: Inherits single-decode-queue confinement from `PCMSink`.
    final class MonoSink: PCMSink, @unchecked Sendable {
        var samples: [Float] = []

        override func consume(_ interleaved: UnsafeBufferPointer<Float>, channels: Int) {
            let frames = interleaved.count / channels
            for frame in 0..<frames {
                var sum: Float = 0
                let base = frame * channels
                for channel in 0..<channels { sum += interleaved[base + channel] }
                samples.append(sum / Float(channels))
            }
        }

        override var frames: Int { samples.count }
    }

    /// Keeps the first two channels apart; a mono source is duplicated onto both sides.
    ///
    /// SAFETY: Inherits single-decode-queue confinement from `PCMSink`.
    final class StereoSink: PCMSink, @unchecked Sendable {
        var left: [Float] = []
        var right: [Float] = []

        override func consume(_ interleaved: UnsafeBufferPointer<Float>, channels: Int) {
            let frames = interleaved.count / channels
            for frame in 0..<frames {
                let base = frame * channels
                left.append(interleaved[base])
                right.append(channels > 1 ? interleaved[base + 1] : interleaved[base])
            }
        }

        override var frames: Int { left.count }
    }

    /// Whether AVAssetReader can open `url` in place. `ipod-library://` asset URLs from the media
    /// library count as local; they are not network resources.
    static func isReadableInPlace(_ url: URL) -> Bool {
        url.isFileURL || url.scheme?.lowercased() == "ipod-library"
    }

    private static func withLocalCopy<T>(
        of url: URL,
        fetcher: AutomixRemoteAudioFetcher,
        _ body: (URL) async -> T?
    ) async -> T? {
        if isReadableInPlace(url) { return await body(url) }
        let local: URL
        do {
            local = try await fetcher.localCopy(of: url)
        } catch {
            logger.debug(
                "Could not fetch a remote asset for decoding: \(error.localizedDescription, privacy: .private)")
            return nil
        }
        defer { try? FileManager.default.removeItem(at: local) }
        return await body(local)
    }

    /// Shared by the mono and stereo entry points so there is one read loop to get right rather
    /// than two that can drift apart; all that differs between them is the sink.
    static func decode(
        _ url: URL,
        from start: Double,
        to end: Double,
        into sink: PCMSink,
        fetcher: AutomixRemoteAudioFetcher = AutomixRemoteAudioFetcher(),
        abort: @escaping @Sendable () -> Bool
    ) async -> DecodedFormat? {
        if !(end > start) { return nil }
        return await withLocalCopy(of: url, fetcher: fetcher) { local in
            let asset = AVURLAsset(url: local)
            let track: AVAssetTrack
            do {
                guard let first = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
                track = first
            } catch {
                logger.debug(
                    """
                    Could not open \(local.lastPathComponent, privacy: .private):\
                     \(error.localizedDescription, privacy: .private)
                    """
                )
                return nil
            }
            let job = UncheckedSendable((asset, track, sink))
            return await withCheckedContinuation { continuation in
                decodeQueue.async {
                    let (asset, track, sink) = job.value
                    continuation.resume(
                        returning: read(asset: asset, track: track, start: start, end: end, sink: sink, abort: abort))
                }
            }
        }
    }

    /// The most reader start-ups one recovery pass may use for `start..<end`. The range term
    /// matters because chunks stop doubling at ``recoveryMaxChunkSeconds``: without it, a long
    /// range would need one reader per chunk and the floor would cut off its tail.
    ///
    /// It is a compromise, not a bound on the walk: a range that keeps stopping partway is reset
    /// to ``recoveryInitialChunkSeconds`` each time, so a file broken throughout can still exhaust
    /// the budget before the range does — it just fails slowly and loudly rather than silently.
    ///
    /// An infinite `end` — what ``decodeMono(_:from:to:sampleRate:fetcher:abort:)`` and
    /// ``decodeStereo(_:from:to:fetcher:abort:)`` default to — cannot be measured, so such a
    /// whole-track recovery gets the flat floor: it is capped at ``recoveryMaxReaders`` readers
    /// whatever the track's length. The bounded internal call sites scale with their range.
    static func recoveryReaderBudget(from start: Double, to end: Double) -> Int {
        guard end.isFinite else { return recoveryMaxReaders }
        let range = max(0, end - start)
        // A finite but absurd `end` — a corrupt duration — must only widen the budget, not trap.
        let chunks = range / recoveryMaxChunkSeconds
        return chunks < Double(Int.max - recoveryMaxReaders) ? recoveryMaxReaders + Int(chunks) : Int.max
    }

    /// What one recovery re-read returned, reduced to what the schedule needs.
    struct RecoveryRead: Equatable {
        /// The caller's `abort` answered true during the read.
        var aborted = false
        /// The reader decoded its whole range, so the next range may be longer.
        var finished = false
        /// Frames this range appended to the sink.
        var framesAdded = 0
        /// Where the audio this range delivered ends, on the track's timeline.
        var decodedEnd: Double?
    }

    /// Walks the re-read ranges for a read that failed partway, calling `read` one range at a time
    /// until a range adds no meaningful audio, the reader budget is reached, or the caller aborts.
    /// Returns whether the caller's `abort` ended it.
    ///
    /// Separate from ``read(asset:track:start:end:sink:abort:)`` so the schedule — the doubling,
    /// the drop-back, the stop — is one piece a test can drive without AVFoundation.
    @discardableResult
    static func recover(
        from start: Double,
        to end: Double,
        sampleRate: Double,
        read: (_ start: Double, _ end: Double) -> RecoveryRead
    ) -> Bool {
        guard sampleRate > 0 else { return false }
        let budget = recoveryReaderBudget(from: start, to: end)
        var cursor = start
        var chunk = recoveryInitialChunkSeconds
        var readers = 0
        while cursor < end - recoveryMinAdvanceSeconds, readers < budget {
            readers += 1
            let result = read(cursor, min(end, cursor + chunk))
            if result.aborted { return true }
            let advance = Double(result.framesAdded) / sampleRate
            // `decodedEnd` is where the sink actually got to. The next range must not start past
            // it or audio in between would be skipped; only fall back to what the frames implied
            // when the reader gave no timeline at all.
            let reached = result.decodedEnd ?? (cursor + advance)
            if advance < recoveryMinAdvanceSeconds {
                // Nothing, or only the cut's own fragment, came back. A longer range can trip the
                // truncation before the decoder reaches bytes that are there, so retry once from
                // where the audio actually got to, with the shortest range. It must not retry
                // from the stale cursor: the fragment is already in the sink and would be decoded
                // twice.
                guard chunk > recoveryInitialChunkSeconds else { return false }
                cursor = max(reached, cursor)
                chunk = recoveryInitialChunkSeconds
                continue
            }
            // The cursor must pass where it was, or the loop re-reads the same place forever; it
            // never needed to start past `reached`, so stopping is the honest outcome when a
            // reader only ever hands back audio behind its own seek.
            guard reached > cursor else { return false }
            cursor = reached
            chunk =
                result.finished
                ? min(chunk * 2, recoveryMaxChunkSeconds)
                : recoveryInitialChunkSeconds
        }
        if readers >= budget, cursor < end - recoveryMinAdvanceSeconds {
            logger.debug("Recovery stopped at its \(budget, privacy: .public)-reader budget")
        }
        return false
    }
}
