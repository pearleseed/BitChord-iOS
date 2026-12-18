import AVFoundation
import BitChordCore
import Lyrics
import UIKit

/// Own the silent intermediate and the finished movie until activity presentation ends.
final class LyricsMovie: Identifiable, Sendable {
    enum Failure: Error { case unavailable, encoding }
    let url: URL

    private init(url: URL) { self.url = url }

    func remove() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    deinit { remove() }

    static func make(
        _ request: LyricsShareRequest, story: Bool, logo: Bool, audio: Bool,
        root: URL = FileManager.default.temporaryDirectory
    ) async throws -> LyricsMovie {
        guard request.source?.allowsExport != false, let clip = request.clip else { throw Failure.unavailable }
        try Task.checkCancellation()
        let directory = root.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let silent = directory.appending(path: "Lyrics.mp4")
            var cover: UIImage?
            if let url = request.artworkUrl { cover = await ReplayPoster.loadCover(url) }
            let content = LyricsShareCard.Content(request: request, story: story, cover: cover, logo: logo)
            try await encode(content, clip: clip, to: silent)
            try Task.checkCancellation()
            if audio, let source = request.importedAudio {
                let mixed = directory.appending(path: "Lyrics with audio.mp4")
                do {
                    try await mix(source, video: silent, clip: clip, to: mixed)
                    try Task.checkCancellation()
                    return LyricsMovie(url: mixed)
                } catch {
                    try Task.checkCancellation()
                    try? FileManager.default.removeItem(at: mixed)
                }
            }
            return LyricsMovie(url: silent)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func time(_ ms: Int) -> CMTime { CMTime(value: Int64(ms), timescale: 1000) }

    /// Variable frame rate. A card stays on screen until a highlight starts or ends.
    private static func encode(_ card: LyricsShareCard.Content, clip: LyricClipTimeline, to url: URL) async throws {
        try Task.checkCancellation()
        var content = card
        content.outputMs = 0
        guard let initial = LyricsShareCard.draw(content).cgImage else { throw Failure.encoding }
        let width = initial.width
        let height = (initial.height + 1) / 2 * 2
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false]
            ])
        input.mediaTimeScale = 1000
        let adapter = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
            ])
        guard writer.canAdd(input) else { throw Failure.encoding }
        writer.add(input)
        guard writer.startWriting() else { throw Failure.encoding }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adapter.pixelBufferPool else { throw Failure.encoding }
        let context = CIContext()
        var stamps = Set(clip.highlights.flatMap { [$0.lowerBound, $0.upperBound] })
        stamps.insert(clip.durationMs - 1)
        for stamp in stamps.sorted() where stamp < clip.durationMs {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw Failure.encoding }
                try await Task.sleep(for: .milliseconds(5))
            }
            try Task.checkCancellation()
            content.outputMs = stamp
            try autoreleasepool {
                var buffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                    let buffer, let frame = stamp == 0 ? initial : LyricsShareCard.draw(content).cgImage
                else { throw Failure.encoding }
                context.render(CIImage(cgImage: frame), to: buffer)
                guard adapter.append(buffer, withPresentationTime: time(stamp)) else { throw Failure.encoding }
            }
        }
        writer.endSession(atSourceTime: time(clip.durationMs))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw Failure.encoding }
    }

    private static func mix(_ source: URL, video: URL, clip: LyricClipTimeline, to url: URL) async throws {
        let asset = AVURLAsset(url: source)
        let movie = AVURLAsset(url: video)
        let composition = AVMutableComposition()
        guard let audio = try await asset.loadTracks(withMediaType: .audio).first,
            let picture = try await movie.loadTracks(withMediaType: .video).first,
            let sound = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
            let frames = composition.addMutableTrack(
                withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.unavailable }
        try frames.insertTimeRange(CMTimeRange(start: .zero, duration: time(clip.durationMs)), of: picture, at: .zero)
        var position = 0
        let available = try await audio.load(.timeRange)
        for range in clip.ranges {
            try Task.checkCancellation()
            let part = CMTimeRange(start: time(range.lowerBound), duration: time(range.count))
            guard available.containsTimeRange(part) else { throw Failure.unavailable }
            try sound.insertTimeRange(part, of: audio, at: time(position))
            position += range.count
        }
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)
        else { throw Failure.unavailable }
        export.outputURL = url
        export.outputFileType = .mp4
        let box = UncheckedSendableBox(export)
        await withTaskCancellationHandler {
            await box.value.export()
        } onCancel: {
            box.value.cancelExport()
        }
        guard box.value.status == .completed else { throw Failure.encoding }
    }
}
