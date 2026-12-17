import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Downloads

final class FileTransferPolicyTests: XCTestCase {
    func testRejectSegmented() {
        XCTAssertEqual(FileTransferPolicy.exportable(singleFile: false, permitted: true), false)
    }

    func testExportableRequiresBothSingleFileAndPermission() {
        XCTAssertTrue(FileTransferPolicy.exportable(singleFile: true, permitted: true))
        XCTAssertFalse(FileTransferPolicy.exportable(singleFile: true, permitted: false))
        XCTAssertFalse(FileTransferPolicy.exportable(singleFile: false, permitted: false))
    }

    func testEvaluateDeniesProtectedSegmentedAndUnpermittedDownloads() throws {
        let dir = try makeTemporaryDirectory()
        let store = DownloadStore(root: dir.appending(path: "store", directoryHint: .isDirectory))
        try store.prepare()
        let file = try TestAudio.m4a(seconds: 2, at: store.tracksDirectory.appending(path: "Artist - Song.m4a"))
        let relativePath = try XCTUnwrap(store.relativePath(of: file))

        let normalRecord = SavedTrackRecord(
            videoId: "v1", title: "Song", artist: "Artist", path: relativePath, origin: .download)
        let allowed = FileTransferPolicy.evaluate(record: normalRecord, in: store)
        XCTAssertTrue(allowed.isAllowed)
        XCTAssertEqual(allowed.fileURL?.standardizedFileURL, file.standardizedFileURL)

        let segmentedRecord = SavedTrackRecord(
            videoId: "v2", title: "Segmented", artist: "Artist", path: relativePath, origin: .download,
            isSegmented: true)
        XCTAssertEqual(
            FileTransferPolicy.evaluate(record: segmentedRecord, in: store),
            .denied(.segmented))

        let protectedRecord = SavedTrackRecord(
            videoId: "v3", title: "Private", artist: "Artist", path: relativePath, origin: .download,
            isProtected: true)
        XCTAssertEqual(
            FileTransferPolicy.evaluate(record: protectedRecord, in: store),
            .denied(.protected))

        XCTAssertEqual(
            FileTransferPolicy.evaluate(record: normalRecord, in: store, isProtected: true),
            .denied(.protected))

        XCTAssertEqual(
            FileTransferPolicy.evaluate(record: normalRecord, in: store, isSourcePermitted: false),
            .denied(.sourceNotPermitted))

        let missingRecord = SavedTrackRecord(
            videoId: "v4", title: "Missing", artist: "Artist", path: "Tracks/missing.m4a", origin: .download)
        XCTAssertEqual(
            FileTransferPolicy.evaluate(record: missingRecord, in: store),
            .denied(.missingFile))

        let directoryURL = dir.appending(path: "package.movpkg", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        XCTAssertEqual(
            FileTransferPolicy.evaluate(fileURL: directoryURL),
            .denied(.notSingleFile))

        XCTAssertEqual(
            FileTransferPolicy.evaluate(fileURL: URL(string: "https://example.com/track.m4a")),
            .denied(.missingFile))
    }

    func testCancelledExportLeavesNoPartialDestination() async throws {
        actor Gate {
            private var released = false
            private var waiter: CheckedContinuation<Void, Never>?

            func wait() async {
                guard !released else { return }
                await withCheckedContinuation { continuation in
                    if released {
                        continuation.resume()
                    } else {
                        waiter = continuation
                    }
                }
            }

            func release() {
                released = true
                waiter?.resume()
                waiter = nil
            }
        }

        let dir = try makeTemporaryDirectory()
        let source = dir.appending(path: "Track.m4a")
        // Large enough to span multiple chunks so cancellation happens mid-copy.
        try Data(repeating: 0x5A, count: 64 * 1024).write(to: source)
        let destinationDir = dir.appending(path: "Exported", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let started = expectation(description: "first chunk written")
        let gate = Gate()
        let exportTask = Task {
            try await FileTransferPolicy.exportFile(
                from: source,
                toDirectory: destinationDir,
                preferredFileName: "Artist - Track.m4a",
                chunkSize: 4 * 1024
            ) { written in
                if written == 4 * 1024 {
                    started.fulfill()
                    await gate.wait()
                }
            }
        }

        await fulfillment(of: [started], timeout: 2.0)
        exportTask.cancel()
        await gate.release()
        do {
            _ = try await exportTask.value
            XCTFail("Expected cancelled export to throw")
        } catch is CancellationError {
            // Expected.
        }

        let remaining = try FileManager.default.contentsOfDirectory(atPath: destinationDir.path(percentEncoded: false))
        XCTAssertTrue(
            remaining.isEmpty,
            "Cancelled export must leave neither a partial destination nor stray temp files: \(remaining)")
    }

    func testExportAvoidsOverwritingExistingDestinationAndPreservesEmbeddedTags() async throws {
        let dir = try makeTemporaryDirectory()
        let source = try TestAudio.m4a(seconds: 2, at: dir.appending(path: "source.m4a"))
        let cover = TestImages.image(width: 200, height: 200, type: .jpeg)
        let tagged = try XCTUnwrap(
            Mp4Tagger.tag(
                try Data(contentsOf: source),
                title: "Midnight Run",
                artist: "Synth Wave",
                album: "Night Drive",
                lyrics: "[00:01.00]City lights",
                cover: cover,
                coverIsPng: false
            ))
        try tagged.write(to: source)

        let destinationDir = dir.appending(path: "FilesExport", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let existing = destinationDir.appending(path: "Synth Wave - Midnight Run.m4a")
        let sentinel = Data("existing-user-file".utf8)
        try sentinel.write(to: existing)

        let exported = try await FileTransferPolicy.exportFile(
            from: source,
            toDirectory: destinationDir,
            preferredFileName: "Synth Wave - Midnight Run.m4a"
        )

        XCTAssertEqual(exported.lastPathComponent, "Synth Wave - Midnight Run (2).m4a")
        XCTAssertEqual(try Data(contentsOf: existing), sentinel, "existing file must not be overwritten")
        XCTAssertEqual(try Data(contentsOf: exported), try Data(contentsOf: source))

        let tags = await EmbeddedTags.read(from: exported)
        XCTAssertTrue(tags.isPlayable)
        XCTAssertEqual(tags.title, "Midnight Run")
        XCTAssertEqual(tags.artist, "Synth Wave")
        XCTAssertEqual(tags.album, "Night Drive")
        XCTAssertEqual(tags.lyrics, "[00:01.00]City lights")
        XCTAssertNotNil(tags.artwork)
    }

    func testExportRejectsIneligibleTransferBeforeTouchingDestination() async throws {
        let dir = try makeTemporaryDirectory()
        let destinationDir = dir.appending(path: "Exported", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        do {
            _ = try await FileTransferPolicy.export(.denied(.sourceNotPermitted), toDirectory: destinationDir)
            XCTFail("Expected ExportError.notEligible")
        } catch let error as FileTransferPolicy.ExportError {
            XCTAssertEqual(error, .notEligible(.sourceNotPermitted))
        }

        let remaining = try FileManager.default.contentsOfDirectory(atPath: destinationDir.path(percentEncoded: false))
        XCTAssertTrue(remaining.isEmpty)
    }

    func testLegacySavedTrackRecordDecodesWithoutExportMetadata() throws {
        let json = """
            {
              "videoId": "legacy1",
              "title": "Old Download",
              "artist": "Classic Artist",
              "path": "Tracks/Classic Artist - Old Download.m4a",
              "origin": "DOWNLOAD"
            }
            """
        let decoded = try JSONDecoder().decode(SavedTrackRecord.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.videoId, "legacy1")
        XCTAssertFalse(decoded.isSegmented)
        XCTAssertFalse(decoded.isProtected)
        XCTAssertNil(decoded.sourceOrigin)
        XCTAssertNil(decoded.sourceConfigId)
    }

    @MainActor
    func testDownloadManagerMarksSegmentedProtectedAndSourceMetadata() async throws {
        let dir = try makeTemporaryDirectory()
        let source = try TestAudio.m4a(seconds: 2, at: dir.appending(path: "source.m4a"))
        let segments = try await TestAudio.fmp4Segments(from: source)
        var playlist =
            "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-MAP:URI=\"https://cdn.example/init.mp4\"\n"
        for (index, duration) in segments.durations.enumerated() {
            playlist += "#EXTINF:\(duration),\nhttps://cdn.example/seg\(index).m4s\n"
        }
        playlist += "#EXT-X-ENDLIST\n"
        let hlsPlaylist = playlist
        let directBytes = try Data(contentsOf: source)

        let harness = DownloadHarness(
            root: dir.appending(path: "store"),
            resolver: FakeResolver { song, _ in
                if song.videoId == "seg1" {
                    return ResolvedStream(
                        url: URL(string: "https://cdn.example/media.m3u8")!,
                        origin: .addon,
                        mimeType: "application/vnd.apple.mpegurl",
                        format: StreamFormat(codec: "flac"),
                        sourceConfigId: "addon-1"
                    )
                }
                return ResolvedStream(
                    url: URL(string: "https://cdn.example/direct.m4a")!,
                    origin: .addon,
                    mimeType: "audio/mp4",
                    format: StreamFormat(codec: "m4a"),
                    sourceConfigId: "addon-2"
                )
            }
        )
        harness.stub.register(host: "cdn.example") { request in
            let name = request.url!.lastPathComponent
            if name == "media.m3u8" { return .text(hlsPlaylist) }
            if name == "init.mp4" { return .data(segments.initialization) }
            if name == "direct.m4a" { return .data(directBytes) }
            let index = Int(name.dropFirst(3).dropLast(4))!
            return .data(segments.media[index])
        }

        let segmentedSong = Song(videoId: "seg1", title: "Segmented", artist: "Artist")
        let privateSong = Song(
            videoId: "priv1", title: "Private", artist: "Artist", privateUploadOwner: "acct-1:p1")
        harness.manager.enqueue(segmentedSong)
        harness.manager.enqueue(privateSong)
        await harness.manager.waitUntilIdle()

        let segRecord = try XCTUnwrap(harness.library.records["seg1"])
        XCTAssertTrue(segRecord.isSegmented)
        XCTAssertFalse(segRecord.isProtected)
        XCTAssertEqual(segRecord.sourceOrigin, .addon)
        XCTAssertEqual(segRecord.sourceConfigId, "addon-1")
        XCTAssertEqual(
            FileTransferPolicy.evaluate(record: segRecord, in: harness.library.store),
            .denied(.segmented))

        let privRecord = try XCTUnwrap(harness.library.records["priv1"])
        XCTAssertFalse(privRecord.isSegmented)
        XCTAssertTrue(privRecord.isProtected)
        XCTAssertEqual(privRecord.sourceOrigin, .addon)
        XCTAssertEqual(privRecord.sourceConfigId, "addon-2")
        XCTAssertEqual(
            FileTransferPolicy.evaluate(record: privRecord, in: harness.library.store),
            .denied(.protected))
    }

    @MainActor
    func testDownloadManagerAdoptPreservesProvenanceWithoutExistingLibraryEntry() async throws {
        let dir = try makeTemporaryDirectory()
        let storeRoot = dir.appending(path: "store")
        let harness = DownloadHarness(
            root: storeRoot,
            resolver: FakeResolver { _, _ in
                ResolvedStream(
                    url: URL(string: "https://cdn.example/media.m3u8")!,
                    origin: .addon,
                    mimeType: "application/vnd.apple.mpegurl",
                    format: StreamFormat(codec: "aac"),
                    sourceConfigId: "addon-adopted"
                )
            }
        )
        let song = Song(videoId: "adopt1", title: "Adopted", artist: "Artist")
        try harness.library.store.prepare()
        let preExisting = harness.library.store.tracksDirectory.appending(
            path: DownloadStore.fileName(for: song, extension: "m4a"))
        _ = try TestAudio.m4a(seconds: 1, at: preExisting)

        harness.manager.enqueue(song)
        await harness.manager.waitUntilIdle()

        let adopted = try XCTUnwrap(harness.library.records["adopt1"])
        XCTAssertTrue(adopted.isSegmented)
        XCTAssertEqual(adopted.sourceOrigin, .addon)
        XCTAssertEqual(adopted.sourceConfigId, "addon-adopted")
    }
}
