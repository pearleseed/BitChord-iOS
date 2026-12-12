import AVFoundation
import BitChordCore
import BitChordTestSupport
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Downloads

/// Holds a stub responder (which runs on URLProtocol's thread) until the test lets it go.
final class Gate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    let lock = NSLock()
    private var opened = false

    /// Blocks the calling (stub) thread until ``open()``, or `timeout` seconds.
    func wait(timeout: Double = 10) {
        if lock.withLock({ opened }) { return }
        _ = semaphore.wait(timeout: .now() + timeout)
    }

    func open() {
        let first = lock.withLock { () -> Bool in
            defer { opened = true }
            return !opened
        }
        // Enough signals for every thread that may be parked here.
        if first { for _ in 0..<16 { semaphore.signal() } }
    }
}

extension TestAudio {
    /// A file shaped like YouTube's itag 140: an fMP4 init segment whose `moov` *declares* the whole
    /// duration in `mvhd`/`tkhd`/`mdhd` (as googlevideo's does), followed by bare `moof`/`mdat`
    /// fragments.
    static func youtubeShaped(seconds: Double, in directory: URL) async throws -> Data {
        let source = try m4a(seconds: seconds, at: directory.appending(path: "yt-source-\(UUID().uuidString).m4a"))
        let segments = try await fmp4Segments(from: source)
        var file = declaringDurations(segments.initialization, seconds: seconds)
        for segment in segments.media {
            file.append(try Downloader.flatten(segment, isInitialization: false))
        }
        return file
    }

    /// `initialization` with its `mvhd`, `tkhd` and `mdhd` durations set to `seconds`.
    static func declaringDurations(_ initialization: Data, seconds: Double) -> Data {
        var bytes = [UInt8](initialization)
        guard let moov = Mp4Tagger.parseBoxes(bytes, 0, bytes.count).first(where: { $0.type == "moov" }) else {
            return initialization
        }
        func field(_ box: Mp4Tagger.BoxRef, v0 initialValue: Int, v1 bandpass: Int) -> (at: Int, wide: Bool) {
            let wide = bytes[box.contentOffset] == 1
            return (box.contentOffset + (wide ? bandpass : initialValue), wide)
        }
        func put(_ value: UInt64, _ timestamp: (at: Int, wide: Bool)) {
            if timestamp.wide {
                writeU64(&bytes, timestamp.at, value)
            } else {
                writeU32(&bytes, timestamp.at, UInt32(value))
            }
        }
        let children = Mp4Tagger.parseBoxes(bytes, moov.contentOffset, moov.end)
        var movieScale: UInt64 = 1000
        if let mvhd = children.first(where: { $0.type == "mvhd" }) {
            let scale = field(mvhd, v0: 12, v1: 20)
            movieScale = UInt64(readU32(bytes, scale.at))
            put(UInt64(seconds * Double(movieScale)), field(mvhd, v0: 16, v1: 24))
        }
        for trak in children where trak.type == "trak" {
            for child in Mp4Tagger.parseBoxes(bytes, trak.contentOffset, trak.end) {
                if child.type == "tkhd" { put(UInt64(seconds * Double(movieScale)), field(child, v0: 20, v1: 28)) }
                if child.type == "mdia",
                    let mdhd = Mp4Tagger.parseBoxes(bytes, child.contentOffset, child.end).first(where: {
                        $0.type == "mdhd"
                    })
                {
                    let scale = UInt64(readU32(bytes, field(mdhd, v0: 12, v1: 20).at))
                    put(UInt64(seconds * Double(scale)), field(mdhd, v0: 16, v1: 24))
                }
            }
        }
        return Data(bytes)
    }
}
