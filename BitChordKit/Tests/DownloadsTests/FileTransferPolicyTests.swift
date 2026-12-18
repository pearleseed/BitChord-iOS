import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import Downloads

@Suite("File Transfer Policy")
struct FileTransferPolicyTests {
    @Test(arguments: [
        (false, true, false),
        (true, true, true),
        (true, false, false),
        (false, false, false)
    ])
    func exportableRequiresBothSingleFileAndPermission(
        singleFile: Bool,
        permitted: Bool,
        expected: Bool
    ) {
        #expect(FileTransferPolicy.exportable(singleFile: singleFile, permitted: permitted) == expected)
    }

    @Test
    func evaluateDeniesProtectedSegmentedAndUnpermittedDownloads() throws {
        let dir = try TemporaryDirectory(prefix: "FileTransferEvaluate")
        defer { dir.remove() }

        let store = DownloadStore(root: dir.url.appending(path: "store", directoryHint: .isDirectory))
        try store.prepare()
        let file = try TestAudio.m4a(seconds: 2, at: store.tracksDirectory.appending(path: "Artist - Song.m4a"))
        let relativePath = try #require(store.relativePath(of: file))

        let normalRecord = SavedTrackRecord(
            videoId: "v1", title: "Song", artist: "Artist", path: relativePath, origin: .download
        )
        let allowed = FileTransferPolicy.evaluate(record: normalRecord, in: store)
        #expect(allowed.isAllowed)
        #expect(allowed.fileURL?.standardizedFileURL == file.standardizedFileURL)

        let segmentedRecord = SavedTrackRecord(
            videoId: "v2", title: "Segmented", artist: "Artist", path: relativePath, origin: .download,
            isSegmented: true
        )
        #expect(FileTransferPolicy.evaluate(record: segmentedRecord, in: store) == .denied(.segmented))

        let protectedRecord = SavedTrackRecord(
            videoId: "v3", title: "Private", artist: "Artist", path: relativePath, origin: .download,
            isProtected: true
        )
        #expect(FileTransferPolicy.evaluate(record: protectedRecord, in: store) == .denied(.protected))
        #expect(
            FileTransferPolicy.evaluate(record: normalRecord, in: store, isProtected: true) == .denied(.protected)
        )
        #expect(
            FileTransferPolicy.evaluate(record: normalRecord, in: store, isSourcePermitted: false)
                == .denied(.sourceNotPermitted)
        )

        let missingRecord = SavedTrackRecord(
            videoId: "v4", title: "Missing", artist: "Artist", path: "Tracks/missing.m4a", origin: .download
        )
        #expect(FileTransferPolicy.evaluate(record: missingRecord, in: store) == .denied(.missingFile))

        let directoryURL = dir.url.appending(path: "package.movpkg", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        #expect(FileTransferPolicy.evaluate(fileURL: directoryURL) == .denied(.notSingleFile))
        #expect(
            FileTransferPolicy.evaluate(fileURL: URL(string: "https://example.com/track.m4a"))
                == .denied(.missingFile)
        )
    }

    @Test
    func cancelledExportLeavesNoPartialDestination() async throws {
        actor Gate {
            private var released = false
            private var waiter: CheckedContinuation<Void, Never>?

            func wait() async {
                guard !released else { return }
                await withCheckedContinuation { continuation in
                    if released { continuation.resume() } else { waiter = continuation }
                }
            }

            func release() {
                released = true
                waiter?.resume()
                waiter = nil
            }
        }

        let dir = try TemporaryDirectory(prefix: "FileTransferCancel")
        defer { dir.remove() }
        let source = dir.url.appending(path: "Track.m4a")
        try Data(repeating: 0x5A, count: 64 * 1024).write(to: source)
        let destinationDir = dir.url.appending(path: "Exported", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let started = AsyncSignal()
        let gate = Gate()
        let exportTask = Task {
            try await FileTransferPolicy.exportFile(
                from: source, toDirectory: destinationDir, preferredFileName: "Artist - Track.m4a",
                chunkSize: 4 * 1024
            ) { written in
                if written == 4 * 1024 {
                    await started.signal()
                    await gate.wait()
                }
            }
        }

        try await started.wait(timeout: .seconds(2))
        exportTask.cancel()
        await gate.release()
        await #expect(throws: CancellationError.self) { _ = try await exportTask.value }

        let remaining = try FileManager.default.contentsOfDirectory(atPath: destinationDir.path(percentEncoded: false))
        #expect(remaining.isEmpty)
    }

    @Test
    func exportAvoidsOverwritingExistingDestinationAndPreservesEmbeddedTags() async throws {
        let dir = try TemporaryDirectory(prefix: "FileTransferTags")
        defer { dir.remove() }

        let source = try TestAudio.m4a(seconds: 2, at: dir.url.appending(path: "source.m4a"))
        let cover = TestImages.image(width: 200, height: 200, type: .jpeg)
        let tagged = try #require(
            Mp4Tagger.tag(
                try Data(contentsOf: source),
                title: "Midnight Run", artist: "Synth Wave", album: "Night Drive",
                lyrics: "[00:01.00]City lights", cover: cover, coverIsPng: false
            )
        )
        try tagged.write(to: source)

        let destinationDir = dir.url.appending(path: "FilesExport", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let existing = destinationDir.appending(path: "Synth Wave - Midnight Run.m4a")
        let sentinel = Data("existing-user-file".utf8)
        try sentinel.write(to: existing)

        let exported = try await FileTransferPolicy.exportFile(
            from: source, toDirectory: destinationDir, preferredFileName: "Synth Wave - Midnight Run.m4a"
        )

        #expect(exported.lastPathComponent == "Synth Wave - Midnight Run (2).m4a")
        #expect(try Data(contentsOf: existing) == sentinel)
        #expect(try Data(contentsOf: exported) == (try Data(contentsOf: source)))

        let tags = await EmbeddedTags.read(from: exported)
        #expect(tags.isPlayable && tags.title == "Midnight Run" && tags.artist == "Synth Wave")
        #expect(tags.album == "Night Drive" && tags.lyrics == "[00:01.00]City lights" && tags.artwork != nil)
    }

    @Test
    func exportRejectsIneligibleTransferBeforeTouchingDestination() async throws {
        let dir = try TemporaryDirectory(prefix: "FileTransferIneligible")
        defer { dir.remove() }

        let destinationDir = dir.url.appending(path: "Exported", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        await #expect(throws: FileTransferPolicy.ExportError.notEligible(.sourceNotPermitted)) {
            _ = try await FileTransferPolicy.export(.denied(.sourceNotPermitted), toDirectory: destinationDir)
        }

        let remaining = try FileManager.default.contentsOfDirectory(atPath: destinationDir.path(percentEncoded: false))
        #expect(remaining.isEmpty)
    }

    @Test
    func legacySavedTrackRecordDecodesWithoutExportMetadata() throws {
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
        #expect(decoded.videoId == "legacy1")
        #expect(!decoded.isSegmented && !decoded.isProtected)
        #expect(decoded.sourceOrigin == nil && decoded.sourceConfigId == nil)
    }
}
