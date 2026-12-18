import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import Downloads

@Suite("DownloadManager Provenance & Transfer")
struct DownloadManagerTransferTests {
    private static func makeHLSPlaylist(durations: [Double]) -> String {
        var playlist =
            "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-MAP:URI=\"https://cdn.example/init.mp4\"\n"
        for (index, duration) in durations.enumerated() {
            playlist += "#EXTINF:\(duration),\nhttps://cdn.example/seg\(index).m4s\n"
        }
        playlist += "#EXT-X-ENDLIST\n"
        return playlist
    }

    @Test
    @MainActor
    func downloadManagerMarksSegmentedProtectedAndSourceMetadata() async throws {
        let dir = try TemporaryDirectory(prefix: "FileTransferManagerMeta")
        defer { dir.remove() }

        let source = try TestAudio.m4a(seconds: 2, at: dir.url.appending(path: "source.m4a"))
        let segments = try await TestAudio.fmp4Segments(from: source)
        let hlsPlaylist = Self.makeHLSPlaylist(durations: segments.durations)
        let directBytes = try Data(contentsOf: source)

        let mediaURL = try #require(URL(string: "https://cdn.example/media.m3u8"))
        let directURL = try #require(URL(string: "https://cdn.example/direct.m4a"))

        let harness = DownloadHarness(
            root: dir.url.appending(path: "store"),
            resolver: FakeResolver { song, _ in
                if song.videoId == "seg1" {
                    return ResolvedStream(
                        url: mediaURL, origin: .addon, mimeType: "application/vnd.apple.mpegurl",
                        format: StreamFormat(codec: "flac"), sourceConfigId: "addon-1"
                    )
                }
                return ResolvedStream(
                    url: directURL, origin: .addon, mimeType: "audio/mp4",
                    format: StreamFormat(codec: "m4a"), sourceConfigId: "addon-2"
                )
            }
        )
        harness.stub.register(host: "cdn.example") { request in
            let name = request.url?.lastPathComponent ?? ""
            if name == "media.m3u8" { return .text(hlsPlaylist) }
            if name == "init.mp4" { return .data(segments.initialization) }
            if name == "direct.m4a" { return .data(directBytes) }
            guard let index = Int(name.dropFirst(3).dropLast(4)), segments.media.indices.contains(index) else {
                return .data(Data())
            }
            return .data(segments.media[index])
        }

        harness.manager.enqueue(Song(videoId: "seg1", title: "Segmented", artist: "Artist"))
        harness.manager.enqueue(
            Song(videoId: "priv1", title: "Private", artist: "Artist", privateUploadOwner: "acct-1:p1")
        )
        await harness.manager.waitUntilIdle()

        let segRecord = try #require(harness.library.records["seg1"])
        #expect(segRecord.isSegmented && !segRecord.isProtected)
        #expect(segRecord.sourceOrigin == .addon && segRecord.sourceConfigId == "addon-1")
        #expect(FileTransferPolicy.evaluate(record: segRecord, in: harness.library.store) == .denied(.segmented))

        let privRecord = try #require(harness.library.records["priv1"])
        #expect(!privRecord.isSegmented && privRecord.isProtected)
        #expect(privRecord.sourceOrigin == .addon && privRecord.sourceConfigId == "addon-2")
        #expect(FileTransferPolicy.evaluate(record: privRecord, in: harness.library.store) == .denied(.protected))
    }

    @Test
    @MainActor
    func downloadManagerAdoptPreservesProvenanceWithoutExistingLibraryEntry() async throws {
        let dir = try TemporaryDirectory(prefix: "FileTransferAdopt")
        defer { dir.remove() }

        let mediaURL = try #require(URL(string: "https://cdn.example/media.m3u8"))
        let harness = DownloadHarness(
            root: dir.url.appending(path: "store"),
            resolver: FakeResolver { _, _ in
                ResolvedStream(
                    url: mediaURL, origin: .addon, mimeType: "application/vnd.apple.mpegurl",
                    format: StreamFormat(codec: "aac"), sourceConfigId: "addon-adopted"
                )
            }
        )
        let song = Song(videoId: "adopt1", title: "Adopted", artist: "Artist")
        try harness.library.store.prepare()
        let preExisting = harness.library.store.tracksDirectory.appending(
            path: DownloadStore.fileName(for: song, extension: "m4a")
        )
        _ = try TestAudio.m4a(seconds: 1, at: preExisting)

        harness.manager.enqueue(song)
        await harness.manager.waitUntilIdle()

        let adopted = try #require(harness.library.records["adopt1"])
        #expect(adopted.isSegmented)
        #expect(adopted.sourceOrigin == .addon)
        #expect(adopted.sourceConfigId == "addon-adopted")
    }
}
