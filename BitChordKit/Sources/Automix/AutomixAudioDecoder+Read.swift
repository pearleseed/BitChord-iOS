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

    /// Reads `start..<end` into `sink`, recovering the tail of a file that stops partway.
    ///
    /// AVAssetReader decodes ahead in batches, and when it runs into the end of a partially
    /// written file it fails the whole batch in flight — measured, up to ten seconds of audio that
    /// *is* on disk never reaches the caller. MediaExtractor on Android hands back everything up
    /// to the missing byte, and the head pass is sized around that: it wants twelve seconds of a
    /// cached opening, not twenty-two. So when a read fails, ``recover(from:to:sampleRate:read:)``
    /// re-reads the rest from where the audio stopped, in ranges that double until one stops
    /// partway and then shrink back. It ends when a range adds no meaningful audio, when it hits
    /// its reader budget (``recoveryReaderBudget(from:to:)``), or when the caller aborts — every
    /// reader start-up re-parses the container and re-seeks, so the number of them has to stay
    /// small.
    static func read(
        asset: AVAsset,
        track: AVAssetTrack,
        start: Double,
        end: Double,
        sink: PCMSink,
        abort: () -> Bool
    ) -> DecodedFormat? {
        var state = ReadState()
        let outcome = readRange(
            asset: asset, track: track, start: start, end: end, sink: sink, state: &state, abort: abort)
        if outcome == .failed {
            let aborted = Self.recover(
                from: state.decodedEnd ?? max(0, start), to: end, sampleRate: state.sampleRate
            ) { rangeStart, rangeEnd in
                let before = sink.frames
                let result = readRange(
                    asset: asset, track: track, start: rangeStart, end: rangeEnd, sink: sink, state: &state,
                    abort: abort)
                return RecoveryRead(
                    aborted: result == .aborted,
                    finished: result == .finished,
                    framesAdded: sink.frames - before,
                    decodedEnd: state.decodedEnd
                )
            }
            if aborted { return nil }
        }
        if outcome == .aborted { return nil }
        guard !sink.isEmpty, state.sampleRate > 0, let actualStart = state.actualStart else { return nil }
        return DecodedFormat(sampleRate: state.sampleRate, startSeconds: actualStart)
    }

    /// What the reads of one decode have learned so far.
    private struct ReadState {
        var channels = 0
        var sampleRate = 0.0
        /// Where the first sample of the whole decode sits on the track's timeline.
        var actualStart: Double?
        /// Where the audio handed to the sink so far ends, on the track's timeline.
        var decodedEnd: Double?
    }

    private enum RangeOutcome { case finished, failed, aborted, unopened }

    /// Frames at the front of a decoded buffer that the sink already holds, because the reader
    /// primed before its seek point or a coarse seek landed early. Dropping them keeps the sink a
    /// single gapless timeline and keeps a recovery range — which starts where the sink's audio
    /// ended — from decoding those frames a second time.
    static func leadingOverlapFrames(
        presentation: Double,
        decodedEnd: Double?,
        sampleRate: Double,
        frames: Int
    ) -> Int {
        guard presentation.isFinite, let decodedEnd, presentation < decodedEnd, sampleRate > 0 else { return 0 }
        // Compare before converting: a corrupt container can make the product overflow to +∞, and
        // `Int(_: Double)` traps on anything outside its range.
        let overlap = (decodedEnd - presentation) * sampleRate
        if overlap >= Double(frames) { return frames }
        return overlap > 0 ? Int(overlap.rounded()) : 0
    }

    private static func readRange(
        asset: AVAsset,
        track: AVAssetTrack,
        start: Double,
        end: Double,
        sink: PCMSink,
        state: inout ReadState,
        abort: () -> Bool
    ) -> RangeOutcome {
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            logger.debug("No reader: \(error.localizedDescription, privacy: .public)")
            return .unopened
        }
        // Counted once the reader exists, before it can fail to open: constructing it parses the
        // container and re-resolves the track, which is the cost the recovery bound is about.
        sink.readerStarts += 1
        let startTime = CMTime(seconds: max(0, start), preferredTimescale: 1_000_000)
        let duration =
            end.isFinite
            ? CMTime(seconds: end - max(0, start), preferredTimescale: 1_000_000)
            : CMTime.positiveInfinity
        reader.timeRange = CMTimeRange(start: startTime, duration: duration)

        // Float32 interleaved at the track's own rate and channel count: the sink decides how to
        // reduce channels, and resampling is done by the analyzer's filter, not here.
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false
            ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return .unopened }
        reader.add(output)
        guard reader.startReading() else {
            logger.debug("Reader would not start: \(reader.error?.localizedDescription ?? "unknown", privacy: .public)")
            return .unopened
        }

        var scratch: [Float] = []
        while true {
            // Polled per buffer: everything decoded so far goes with the abort, and on a long
            // track that is most of what the analysis costs in both time and memory.
            if abort() {
                reader.cancelReading()
                return .aborted
            }
            guard let buffer = output.copyNextSampleBuffer() else { break }
            if let format = CMSampleBufferGetFormatDescription(buffer),
                let description = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
            {
                if state.channels == 0 {
                    state.channels = Int(description.mChannelsPerFrame)
                    state.sampleRate = description.mSampleRate
                } else if Int(description.mChannelsPerFrame) != state.channels {
                    // A mid-stream layout change would scramble the interleave; stop here.
                    break
                }
            }
            let channels = state.channels
            if channels <= 0 { continue }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let floats = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.stride
            let usable = floats - floats % channels
            if usable == 0 { continue }
            if scratch.count < floats { scratch = [Float](repeating: 0, count: floats) }
            let status = scratch.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(
                    block,
                    atOffset: 0,
                    dataLength: usable * MemoryLayout<Float>.stride,
                    destination: bytes.baseAddress!
                )
            }
            if status != kCMBlockBufferNoErr { continue }
            let presentation = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            if state.actualStart == nil {
                state.actualStart = presentation.isFinite ? presentation : max(0, start)
            }
            // A re-read can hand back audio already in the sink: the decoder primes before the
            // seek point and a coarse seek lands early. Drop the overlap so the sink stays one
            // gapless timeline and the next range — which starts at `decodedEnd` — does not decode
            // those frames a second time.
            let frames = usable / channels
            let leading = leadingOverlapFrames(
                presentation: presentation,
                decodedEnd: state.decodedEnd,
                sampleRate: state.sampleRate,
                frames: frames
            )
            let kept = usable - leading * channels
            if kept > 0 {
                scratch.withUnsafeBufferPointer { pointer in
                    sink.consume(
                        UnsafeBufferPointer(rebasing: pointer[(leading * channels)..<usable]), channels: channels)
                }
            }
            if presentation.isFinite {
                // `max` because a buffer wholly behind the seek point leaves `decodedEnd` where it
                // was rather than moving it back.
                let end = presentation + Double(frames) / state.sampleRate
                state.decodedEnd = max(state.decodedEnd ?? end, end)
            } else if let decodedEnd = state.decodedEnd {
                state.decodedEnd = decodedEnd + Double(frames) / state.sampleRate
            }
        }

        if reader.status == .failed {
            // A file that stops partway — a cached head, a truncated download — fails the reader
            // near the first missing byte. What decoded before that is still the track's audio;
            // the whole-track pass has its own short-decode guard against mistaking it for the
            // complete track.
            logger.debug("Reader stopped early: \(reader.error?.localizedDescription ?? "unknown", privacy: .public)")
            return .failed
        }
        return .finished
    }
}

/// Carries a value the compiler cannot prove Sendable across a queue hop whose ownership is
/// already exclusive: the decode loop is the only thing touching the reader, track and sink.
struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Fetches a remote audio asset to a temporary file so AVAssetReader, which refuses non-local
/// URLs, can decode it.
///
/// Networking goes through the injected `URLSession`, so tests can stub it. `maxBytes` bounds the
/// download to the opening of the file — enough for a head region of any container that keeps its
/// index up front (MP3, ADTS, fast-start M4A, YouTube's fragmented M4A).
///
/// A resolved YouTube stream needs two things from its caller that this module cannot know:
/// `headers`, the resolver's `mediaHeaders`, which have to go out on every media request or the
/// server refuses or truncates the response; and `patchHead`, which the app wires to
/// StreamResolution's `YouTubeMP4InitSegment.patchDurations(in:)`, because AVFoundation reports
/// YouTube's fragmented AAC at twice its real length unless the `moov` durations are zeroed. The
/// patch is applied to the opening of the downloaded copy before anything reads it.
public struct AutomixRemoteAudioFetcher: Sendable {
    /// How much of the opening ``patchHead`` is handed: a fragmented `moov` is well under this.
    public static let patchWindowBytes = 1_024 * 1_024

    public var session: URLSession
    public var directory: URL
    public var maxBytes: Int64?
    public var headers: [String: String]
    public var patchHead: (@Sendable (inout Data) -> Void)?

    public init(
        session: URLSession = BitChordHTTP.session,
        directory: URL = FileManager.default.temporaryDirectory,
        maxBytes: Int64? = nil,
        headers: [String: String] = [:],
        patchHead: (@Sendable (inout Data) -> Void)? = nil
    ) {
        self.session = session
        self.directory = directory
        self.maxBytes = maxBytes
        self.headers = headers
        self.patchHead = patchHead
    }

    public enum FetchError: Error, Equatable {
        case httpStatus(Int)
        case empty
    }

    /// Downloads `url` (or its first ``maxBytes``) and returns the local file. The caller deletes it.
    public func localCopy(of url: URL) async throws -> URL {
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let maxBytes, maxBytes > 0 {
            request.setValue("bytes=0-\(maxBytes - 1)", forHTTPHeaderField: "Range")
        }
        let (downloaded, response) = try await session.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: downloaded)
            throw FetchError.httpStatus(http.statusCode)
        }
        // AVFoundation picks a parser from the extension, so the copy keeps the remote one, or
        // takes one from the response's MIME type when the URL has none (googlevideo's
        // `/videoplayback` has none).
        var fileExtension = url.pathExtension
        if fileExtension.isEmpty, let mime = response.mimeType,
            let type = UTType(mimeType: mime), let preferred = type.preferredFilenameExtension
        {
            fileExtension = preferred
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var destination = directory.appendingPathComponent("automix-\(UUID().uuidString)")
        if !fileExtension.isEmpty { destination.appendPathExtension(fileExtension) }
        try FileManager.default.moveItem(at: downloaded, to: destination)
        let size =
            (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
        if size <= 0 {
            try? FileManager.default.removeItem(at: destination)
            throw FetchError.empty
        }
        if let patchHead {
            do {
                try Self.patchOpening(of: destination, with: patchHead)
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
        }
        return destination
    }

    /// Hands the opening of `file` to `patch` and writes it back in place when it changed. The
    /// patch only rewrites header fields, so the length never changes.
    static func patchOpening(of file: URL, with patch: (inout Data) -> Void) throws {
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let original = try handle.read(upToCount: patchWindowBytes) ?? Data()
        var patched = original
        patch(&patched)
        guard patched != original, patched.count == original.count else { return }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: patched)
    }
}
