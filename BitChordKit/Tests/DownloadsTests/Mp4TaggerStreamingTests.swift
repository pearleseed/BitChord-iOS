import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import Downloads

@Suite("Mp4Tagger Streaming")
struct Mp4TaggerStreamingTests {
    @Test
    func tagStreamingMatchesInMemoryOutputAndPreservesTags() async throws {
        let dir = try TemporaryDirectory(prefix: "Mp4TaggerStreaming")
        defer { dir.remove() }

        let sourceURL = try TestAudio.m4a(seconds: 1.5, at: dir.url.appending(path: "source.m4a"))
        let sourceData = try Data(contentsOf: sourceURL)
        let cover = TestImages.image(width: 64, height: 64, type: .jpeg)

        let inMemory = try #require(
            Mp4Tagger.tag(
                sourceData,
                title: "Streaming Parity",
                artist: "BitChord",
                album: "Modernization",
                lyrics: "[00:00.50]Streaming check",
                cover: cover,
                coverIsPng: false,
                wordLyrics: "{\"lines\":[]}"
            )
        )

        let streamedURL = dir.url.appending(path: "streamed.m4a")
        let didTag = Mp4Tagger.tagStreaming(
            from: sourceURL,
            to: streamedURL,
            title: "Streaming Parity",
            artist: "BitChord",
            album: "Modernization",
            lyrics: "[00:00.50]Streaming check",
            cover: cover,
            coverIsPng: false,
            wordLyrics: "{\"lines\":[]}"
        )

        #expect(didTag)
        let streamedData = try Data(contentsOf: streamedURL)
        #expect(streamedData == inMemory)

        let embedded = await EmbeddedTags.read(from: streamedURL)
        #expect(embedded.isPlayable)
        #expect(embedded.title == "Streaming Parity")
        #expect(embedded.artist == "BitChord")
        #expect(embedded.album == "Modernization")
        #expect(embedded.lyrics == "[00:00.50]Streaming check")
        #expect(embedded.artwork != nil)
    }

    @Test
    func tagStreamingReturnsFalseOnInvalidOrMissingSource() throws {
        let dir = try TemporaryDirectory(prefix: "Mp4TaggerInvalid")
        defer { dir.remove() }

        let missingURL = dir.url.appending(path: "missing.m4a")
        let outURL = dir.url.appending(path: "out.m4a")
        #expect(
            !Mp4Tagger.tagStreaming(
                from: missingURL,
                to: outURL,
                title: "Song",
                artist: "Artist",
                album: nil,
                lyrics: nil,
                cover: nil,
                coverIsPng: false
            )
        )

        let emptyURL = dir.url.appending(path: "empty.m4a")
        try Data().write(to: emptyURL)
        #expect(
            !Mp4Tagger.tagStreaming(
                from: emptyURL,
                to: outURL,
                title: "Song",
                artist: "Artist",
                album: nil,
                lyrics: nil,
                cover: nil,
                coverIsPng: false
            )
        )
    }
}
