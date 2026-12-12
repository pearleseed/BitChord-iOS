import AVFoundation
import AudioCache
import Automix
import BitChordCore
import Foundation
import ListenTogether
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Sources
import XCTest

@testable import BitChord

/// `file` as an fMP4 HLS package, the shape an add-on's DASH copy arrives in: an init segment that
/// declares no length, then one `moof`/`mdat` segment every `seconds`, and the playlist naming them.
func fragmentedHLS(of file: URL, every seconds: Double) async throws -> (playlist: String, bodies: [String: Data]) {
    let asset = AVURLAsset(url: file)
    let track = try await asset.loadTracks(withMediaType: .audio)[0]
    let format = try await track.load(.formatDescriptions)[0]
    let collector = SegmentCollector()
    let writer = AVAssetWriter(contentType: .mpeg4Movie)
    writer.outputFileTypeProfile = .mpeg4AppleHLS
    writer.preferredOutputSegmentInterval = CMTime(seconds: seconds, preferredTimescale: 1)
    writer.initialSegmentStartTime = .zero
    writer.delegate = collector
    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
    input.expectsMediaDataInRealTime = false
    writer.add(input)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    guard writer.startWriting(), reader.startReading() else {
        throw writer.error ?? reader.error ?? URLError(.cannotCreateFile)
    }
    writer.startSession(atSourceTime: .zero)
    while let sample = output.copyNextSampleBuffer() {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
        input.append(sample)
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? URLError(.cannotCreateFile) }
    var bodies = ["init.mp4": collector.initialization]
    var playlist =
        """
        #EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(Int(seconds))\n#EXT-X-MAP:\
        URI=\"https://cdn.example/init.mp4\"\n
        """
    for (index, segment) in collector.segments.enumerated() {
        bodies["seg\(index).m4s"] = segment
        playlist += "#EXTINF:\(seconds),\nhttps://cdn.example/seg\(index).m4s\n"
    }
    return (playlist + "#EXT-X-ENDLIST\n", bodies)
}

final class SegmentCollector: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
    let lock = NSLock()
    var head = Data()
    var parts: [Data] = []
    var initialization: Data { lock.withLock { head } }
    var segments: [Data] { lock.withLock { parts } }

    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData segmentData: Data, segmentType: AVAssetSegmentType) {
        lock.withLock {
            if segmentType == .initialization { head = segmentData } else { parts.append(segmentData) }
        }
    }
}

/// A quick source (JioSaavn) that answers every track with one stream, once released.
final class QuickCopyStub: @unchecked Sendable {
    let lock = NSLock()
    let stream: ResolvedStream
    var log: [String] = []
    var released = false

    init(_ stream: ResolvedStream) { self.stream = stream }

    var asked: [String] { lock.withLock { log } }

    func release() { lock.withLock { released = true } }

    func answer(_ song: Song) async throws -> ResolvedStream? {
        lock.withLock { log.append(song.videoId) }
        while !lock.withLock({ released }) { try await Task.sleep(for: .milliseconds(20)) }
        return stream
    }
}

/// Answers each resolve with the next of `streams` (the last one again once they run out).
final class SequenceResolver: StreamResolving, @unchecked Sendable {
    let lock = NSLock()
    let streams: [ResolvedStream]
    var log: [StreamRequest] = []

    init(_ streams: [ResolvedStream]) { self.streams = streams }

    var requests: [StreamRequest] { lock.withLock { log } }

    func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
        lock.withLock {
            log.append(request)
            return streams[min(log.count, streams.count) - 1]
        }
    }
}

/// Answers a plain request at once, the way YouTube's leg does, and holds every request that waits
/// for the ranked sources until ``answerSources()``.
final class AddonWaitResolver: StreamResolving, @unchecked Sendable {
    let lock = NSLock()
    var log: [StreamRequest] = []
    var answered = false
    let addonURL: URL?

    init(addonURL: URL? = nil) { self.addonURL = addonURL }

    var requests: [StreamRequest] { lock.withLock { log } }

    func answerSources() { lock.withLock { answered = true } }

    func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
        lock.withLock { log.append(request) }
        if request.waitsForSources {
            while !lock.withLock({ answered }) { try await Task.sleep(for: .milliseconds(20)) }
            return ResolvedStream(
                url: addonURL ?? URL(string: "https://addon.test/\(song.videoId).flac")!, origin: .addon,
                mimeType: addonURL == nil ? "audio/flac" : "audio/wav",
                format: StreamFormat(codec: "flac", sampleRateHz: 44_100, bitDepth: 16))
        }
        return ResolvedStream(
            url: URL(string: "https://youtube.test/\(song.videoId).m4a")!, origin: .youtube, mimeType: "audio/mp4",
            format: StreamFormat(codec: "aac", kbps: 128), belowRequest: true)
    }
}
