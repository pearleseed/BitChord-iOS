import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Sources

/// YouTube's resolver, answering after `delay` ms with an AAC stream (or failing).
struct FakeYouTubeResolver: StreamResolving {
    let delay: UInt64
    var fails = false

    func resolveStream(for song: Song, request: StreamRequest) async throws -> ResolvedStream {
        try await Task.sleep(nanoseconds: delay * 1_000_000)
        if fails { throw URLError(.resourceUnavailable) }
        return ResolvedStream(
            url: URL(string: "https://rr1.googlevideo.com/videoplayback?id=\(song.videoId)")!, origin: .youtube,
            mimeType: "audio/mp4", format: StreamFormat(codec: "aac", kbps: 128))
    }
}
