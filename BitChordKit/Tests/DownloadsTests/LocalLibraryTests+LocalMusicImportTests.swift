import AVFoundation
import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Downloads

/// Files import (PORTING.md Q8): copy user-picked audio into the container and read its tags.
@MainActor
final class LocalMusicImportTests: XCTestCase {
    private func taggedM4a(_ url: URL, seconds: Double, title: String, artist: String, album: String) throws -> URL {
        let file = try TestAudio.m4a(seconds: seconds, at: url)
        let tagged = try XCTUnwrap(
            Mp4Tagger.tag(
                try Data(contentsOf: file), title: title, artist: artist, album: album, lyrics: nil,
                cover: TestImages.image(width: 300, height: 300, type: .jpeg), coverIsPng: false))
        try tagged.write(to: file)
        return file
    }

    func testAPickedFileIsCopiedInWithItsOwnTagsAndCover() async throws {
        let dir = try makeTemporaryDirectory()
        let picked = try taggedM4a(
            dir.appending(path: "picked.m4a"), seconds: 3, title: "Picked", artist: "Someone", album: "Theirs")
        let library = DownloadLibrary(store: DownloadStore(root: dir.appending(path: "store")))
        let importer = LocalMusicImporter(library: library)

        let result = await importer.importItems(at: [picked])
        XCTAssertEqual(result.skipped, [])
        let track = try XCTUnwrap(result.imported.first)
        XCTAssertTrue(LocalMusicImporter.isImportedID(track.videoId))
        XCTAssertEqual(track.title, "Picked")
        XCTAssertEqual(track.artist, "Someone")
        XCTAssertEqual(track.albumName, "Theirs")
        XCTAssertEqual(track.durationText, "0:03")
        XCTAssertTrue(try XCTUnwrap(track.thumbnailUrl).hasPrefix("file://"), "the cover is drawn from a sidecar")
        let copy = try XCTUnwrap(track.localPath)
        XCTAssertTrue(copy.contains("/Imported/"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: copy)), try Data(contentsOf: picked))

        // It is in the same library as downloads, and the original can go.
        try FileManager.default.removeItem(at: picked)
        XCTAssertEqual(library.songs().map(\.videoId), [track.videoId])
        XCTAssertEqual(library.importedSongs().count, 1)
        XCTAssertTrue(library.songs(includeImported: false).isEmpty)
        XCTAssertEqual(library.storageUsage().importedCount, 1)
    }

    func testTheSameFileImportedTwiceIsKeptOnce() async throws {
        let dir = try makeTemporaryDirectory()
        let picked = try TestAudio.m4a(seconds: 1, at: dir.appending(path: "Same.m4a"))
        let library = DownloadLibrary(store: DownloadStore(root: dir.appending(path: "store")))
        let importer = LocalMusicImporter(library: library)
        _ = await importer.importItems(at: [picked])
        let again = await importer.importItems(at: [picked])
        XCTAssertTrue(again.imported.isEmpty)
        XCTAssertEqual(again.skipped.map(\.reason), ["Already in your library"])
        XCTAssertEqual(library.songs().count, 1)
        XCTAssertEqual(library.songs().first?.title, "Same", "untagged files are named after the file")
        XCTAssertEqual(library.songs().first?.artist, "Unknown Artist")
    }

    /// A folder goes through the music filter (too short, or under a recordings folder, stays out);
    /// a file picked on its own is the user's decision and comes in whatever its length.
    func testAFolderIsFilteredButASinglePickIsNot() async throws {
        let dir = try makeTemporaryDirectory()
        let folder = dir.appending(path: "Picked Folder", directoryHint: .isDirectory)
        let recordings = folder.appending(path: "Recordings", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
        _ = try TestAudio.m4a(seconds: 31, at: folder.appending(path: "Long Song.m4a"))
        _ = try TestAudio.m4a(seconds: 2, at: folder.appending(path: "Ping.m4a"))
        _ = try TestAudio.m4a(seconds: 31, at: recordings.appending(path: "Interview.m4a"))
        try Data("not audio".utf8).write(to: folder.appending(path: "notes.txt"))
        let library = DownloadLibrary(store: DownloadStore(root: dir.appending(path: "store")))
        let importer = LocalMusicImporter(library: library)

        let fromFolder = await importer.importItems(at: [folder])
        XCTAssertEqual(fromFolder.imported.map(\.title), ["Long Song"])

        let single = await importer.importItems(at: [folder.appending(path: "Ping.m4a")])
        XCTAssertEqual(single.imported.map(\.title), ["Ping"])
    }

    func testAFileAVFoundationCannotPlayIsSkippedWithAReason() async throws {
        let dir = try makeTemporaryDirectory()
        let fake = dir.appending(path: "broken.mp3")
        try Data("definitely not an mp3".utf8).write(to: fake)
        let text = dir.appending(path: "readme.txt")
        try Data("hello".utf8).write(to: text)
        let library = DownloadLibrary(store: DownloadStore(root: dir.appending(path: "store")))
        let result = await LocalMusicImporter(library: library).importItems(at: [fake, text])
        XCTAssertTrue(result.imported.isEmpty)
        XCTAssertEqual(
            result.skipped.map(\.reason), ["Can't be played on this device", "Can't be played on this device"])
        XCTAssertTrue(library.songs().isEmpty)
    }

    /// Two different files with the same name (two albums' `01 Intro.m4a`) both come in.
    func testNameCollisionsGetANumberRatherThanReplacingAFile() async throws {
        let dir = try makeTemporaryDirectory()
        let one = dir.appending(path: "a", directoryHint: .isDirectory)
        let two = dir.appending(path: "b", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: one, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: two, withIntermediateDirectories: true)
        let first = try TestAudio.m4a(seconds: 1, at: one.appending(path: "01 Intro.m4a"))
        let second = try TestAudio.m4a(seconds: 2, at: two.appending(path: "01 Intro.m4a"))
        let library = DownloadLibrary(store: DownloadStore(root: dir.appending(path: "store")))
        let result = await LocalMusicImporter(library: library).importItems(at: [first, second])
        XCTAssertEqual(result.imported.count, 2)
        XCTAssertEqual(
            Set(result.imported.compactMap { $0.localPath.map { ($0 as NSString).lastPathComponent } }),
            ["01 Intro.m4a", "01 Intro (2).m4a"])
    }

    /// Deleting an imported track removes the app's copy and frees its bytes.
    func testDeletingAnImportFreesItsCopy() async throws {
        let dir = try makeTemporaryDirectory()
        let picked = try TestAudio.m4a(seconds: 1, at: dir.appending(path: "Gone.m4a"))
        let library = DownloadLibrary(store: DownloadStore(root: dir.appending(path: "store")))
        let result = await LocalMusicImporter(library: library).importItems(at: [picked])
        let track = try XCTUnwrap(result.imported.first)
        let size = DownloadStore.fileSize(URL(fileURLWithPath: try XCTUnwrap(track.localPath)))
        let deletion = library.delete([track.videoId])
        XCTAssertEqual(deletion.freedBytes, size)
        XCTAssertTrue(library.songs().isEmpty)
    }

    func testFolderImportRespectsConfigurableFilterAndSkipsTruncatedFiles() async throws {
        let dir = try makeTemporaryDirectory()
        let folder = dir.appending(path: "LibraryFolder", directoryHint: .isDirectory)
        let recordings = folder.appending(path: "Recordings", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)

        _ = try TestAudio.m4a(seconds: 30.5, at: folder.appending(path: "Full Track.m4a"))
        _ = try TestAudio.m4a(seconds: 29.0, at: folder.appending(path: "TwentyNine.m4a"))
        _ = try TestAudio.m4a(seconds: 31.0, at: recordings.appending(path: "Voice Take.m4a"))
        _ = try TestAudio.wav(seconds: 3.0, at: folder.appending(path: "Clip.wav"))

        // Truncated audio file must never enter the library regardless of filter setting.
        let validSource = try TestAudio.m4a(seconds: 2.0, at: dir.appending(path: "valid.m4a"))
        let truncatedBytes = try Data(contentsOf: validSource).prefix(64)
        try Data(truncatedBytes).write(to: folder.appending(path: "Truncated.m4a"))

        let filteredLibrary = DownloadLibrary(store: DownloadStore(root: dir.appending(path: "store-filtered")))
        let filteredImporter = LocalMusicImporter(library: filteredLibrary, filterNonMusicAudio: true)
        let filtered = await filteredImporter.importItems(at: [folder])
        XCTAssertEqual(filtered.imported.map(\.title), ["Full Track"])
        XCTAssertTrue(filtered.skipped.contains { $0.name == "Truncated.m4a" })

        let unfilteredLibrary = DownloadLibrary(store: DownloadStore(root: dir.appending(path: "store-unfiltered")))
        let unfilteredImporter = LocalMusicImporter(library: unfilteredLibrary, filterNonMusicAudio: false)
        let unfiltered = await unfilteredImporter.importItems(at: [folder])
        XCTAssertEqual(
            Set(unfiltered.imported.map(\.title)),
            ["Full Track", "TwentyNine", "Voice Take", "Clip"])
        XCTAssertFalse(unfilteredLibrary.songs().contains { $0.title == "Truncated" })
        XCTAssertTrue(unfiltered.skipped.contains { $0.name == "Truncated.m4a" })
    }
}

/// The AVFoundation double-duration fix for fragmented MP4 (no Android counterpart).
final class FragmentedMP4DurationTests: XCTestCase {
    private func realHeader() throws -> [UInt8] {
        [UInt8](try FixtureLoader(bundle: .module).data("itag140_init_segment.mp4"))
    }

    /// The real googlevideo header: `mvhd`, `tkhd` and `mdhd` declare 213 s, and exactly those
    /// three fields are zeroed.
    func testTheRealYouTubeHeaderHasExactlyItsThreeDeclaredDurationsZeroed() throws {
        let original = try realHeader()
        var patched = original
        XCTAssertEqual(FragmentedMP4Durations.patch(&patched), 3)
        XCTAssertEqual(patched.count, original.count)
        let changed = zip(original, patched).filter { $0 != $1 }.count
        XCTAssertGreaterThan(changed, 0)
        XCTAssertLessThanOrEqual(changed, 12, "three 32-bit fields and nothing else")
        var again = patched
        XCTAssertEqual(FragmentedMP4Durations.patch(&again), 0, "patching twice changes nothing")
        XCTAssertEqual(again, patched)
    }

    /// An ordinary MP4 declares its real length there; zeroing it would break the file.
    func testAnOrdinaryMp4IsLeftAlone() throws {
        let file = try TestAudio.m4a(seconds: 1, at: try makeTemporaryDirectory().appending(path: "plain.m4a"))
        let before = try Data(contentsOf: file)
        XCTAssertEqual(try FragmentedMP4Durations.patchFile(at: file), 0)
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    /// On a whole file, the patch is what makes AVFoundation read the true length.
    func testAVFoundationReadsAPatchedFileAtItsTrueLength() async throws {
        let dir = try makeTemporaryDirectory()
        let file = dir.appending(path: "shaped.m4a")
        try await TestAudio.youtubeShaped(seconds: 3, in: dir).write(to: file)
        XCTAssertEqual(try FragmentedMP4Durations.patchFile(at: file), 3)
        let tags = await EmbeddedTags.read(from: file)
        XCTAssertEqual(try XCTUnwrap(tags.durationSeconds), 3, accuracy: 0.2)
    }

    /// Tagging YouTube's layout (`moov` then `sidx` then fragments) leaves the `sidx` byte-for-byte:
    /// its offsets are relative, and it moves with everything after the `moov`.
    func testTaggingTheRealYouTubeHeaderKeepsItsLayout() throws {
        let original = try realHeader()
        let tagged = [UInt8](
            try XCTUnwrap(
                Mp4Tagger.tag(
                    Data(original), title: "T", artist: "A", album: nil, lyrics: nil,
                    cover: nil, coverIsPng: false)))
        let before = Mp4Tagger.parseBoxes(original, 0, original.count)
        let after = Mp4Tagger.parseBoxes(tagged, 0, tagged.count)
        XCTAssertEqual(after.map(\.type), before.map(\.type))
        let sidxBefore = try XCTUnwrap(before.first { $0.type == "sidx" })
        let sidxAfter = try XCTUnwrap(after.first { $0.type == "sidx" })
        XCTAssertEqual(
            Array(tagged[sidxAfter.offset..<sidxAfter.end]), Array(original[sidxBefore.offset..<sidxBefore.end]))
        var patched = tagged
        XCTAssertEqual(FragmentedMP4Durations.patch(&patched), 3, "the patch still finds the moov after tagging")
    }
}
