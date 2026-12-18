import AVFoundation
import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Downloads

// The library side: what is on the device, how the Downloads page lists it, deleting and storage,
// and Files import (PORTING.md Q8, the iOS replacement for LocalMediaRepository).

/// Android's LocalMediaFilterTest, plus the formats iOS can't play.
final class LocalMediaFilterTests: XCTestCase {
    func testRejectsShortAudio() {
        XCTAssertFalse(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 29_999, displayName: "effect.mp3",
                path: "/Users/me/Music/effect.mp3"))
    }

    func testRejectsWaveAndRecorderFiles() {
        XCTAssertFalse(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 180_000, displayName: "recording.wav",
                path: "/Users/me/Recordings/recording.wav"))
        XCTAssertFalse(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 180_000, displayName: "voice-note.mp3",
                path: "/Users/me/Voice Recorder/voice-note.mp3"))
        XCTAssertFalse(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 180_000, displayName: "Memo.m4a",
                path: "/private/var/mobile/Voice Memos/Memo.m4a"))
    }

    func testKeepsSupportedMusicFiles() {
        XCTAssertTrue(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 50_000, displayName: "Song.flac",
                path: "/Users/me/Music/Artist/Song.flac"))
        XCTAssertTrue(LocalMediaFilter.isEligibleLocalMusic(durationMs: 50_000, displayName: "Song.M4A", path: nil))
    }

    /// Ogg, Opus and WebM are Android music formats AVPlayer can't open, so they are never imported.
    func testFormatsAVPlayerCannotOpenAreNotMusicHere() {
        for name in ["a.ogg", "a.opus", "a.webm"] {
            XCTAssertFalse(
                LocalMediaFilter.isEligibleLocalMusic(durationMs: 200_000, displayName: name, path: "/Music/\(name)"),
                name)
            XCTAssertFalse(LocalMediaFilter.isPlayableAudioFileName(name), name)
        }
        XCTAssertTrue(LocalMediaFilter.isPlayableAudioFileName("take.WAV"))
        XCTAssertFalse(LocalMediaFilter.isPlayableAudioFileName("cover.jpg"))
    }

    func testBoundaryDurationsAndConfigurableFilterToggle() {
        // Boundary: 29s / 29.999s vs 30s.
        XCTAssertFalse(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 29_000, displayName: "Short.m4a", path: "/Music/Short.m4a",
                filterNonMusicAudio: true))
        XCTAssertFalse(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 29_999, displayName: "Almost.m4a", path: "/Music/Almost.m4a",
                filterNonMusicAudio: true))
        XCTAssertTrue(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 30_000, displayName: "Exact.m4a", path: "/Music/Exact.m4a",
                filterNonMusicAudio: true))

        // With folder filter disabled, short clips, WAVs, and recordings folders are allowed.
        XCTAssertTrue(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 29_000, displayName: "Short.m4a", path: "/Music/Short.m4a",
                filterNonMusicAudio: false))
        XCTAssertTrue(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 5_000, displayName: "Take.wav", path: "/Users/me/Recordings/Take.wav",
                filterNonMusicAudio: false))
        XCTAssertTrue(
            LocalMediaFilter.isEligibleLocalMusic(
                durationMs: 12_000, displayName: "Memo.m4a", path: "/Voice Memos/Memo.m4a",
                filterNonMusicAudio: false))

        // Unsupported formats remain rejected even when filtering is disabled.
        for name in ["a.ogg", "a.opus", "a.webm", "notes.txt"] {
            XCTAssertFalse(
                LocalMediaFilter.isEligibleLocalMusic(
                    durationMs: 180_000, displayName: name, path: "/Music/\(name)",
                    filterNonMusicAudio: false),
                name)
        }
    }
}

/// Sorting, searching and grouping for the Songs / Artists / Albums tabs.
final class LocalLibraryListingTests: XCTestCase {
    private func row(
        _ id: String, _ title: String, artist: String = "A", album: String? = nil, added: Int64? = nil,
        modified: Int64? = nil
    ) -> Song {
        Song(
            videoId: id, title: title, artist: artist, albumName: album, localDateAddedSeconds: added,
            localDateModifiedSeconds: modified)
    }

    func testTitleOrdersIgnoreCaseAndKeepTiesInTheirOrder() {
        let songs = [row("1", "beta"), row("2", "Alpha"), row("3", "alpha"), row("4", "Gamma")]
        XCTAssertEqual(LocalLibraryListing.sorted(songs, by: .titleAsc).map(\.videoId), ["2", "3", "1", "4"])
        XCTAssertEqual(LocalLibraryListing.sorted(songs, by: .titleDesc).map(\.videoId), ["4", "1", "2", "3"])
    }

    /// Newest first; a track with no date sorts last; the title breaks ties.
    func testDateOrdersAreNewestFirstWithUndatedLast() {
        let songs = [
            row("old", "Old", added: 100, modified: 900), row("none", "None"),
            row("newB", "B", added: 300, modified: 300), row("newA", "A", added: 300, modified: 100)
        ]
        XCTAssertEqual(
            LocalLibraryListing.sorted(songs, by: .dateAdded).map(\.videoId), ["newA", "newB", "old", "none"])
        XCTAssertEqual(
            LocalLibraryListing.sorted(songs, by: .dateModified).map(\.videoId), ["old", "newB", "newA", "none"])
    }

    func testSearchMatchesTitleArtistOrAlbumCaseInsensitively() {
        let songs = [
            row("1", "Blinding Lights", artist: "The Weeknd", album: "After Hours"),
            row("2", "Levitating", artist: "Dua Lipa", album: "Future Nostalgia")
        ]
        XCTAssertEqual(LocalLibraryListing.songs(songs, matching: "blinding").map(\.videoId), ["1"])
        XCTAssertEqual(LocalLibraryListing.songs(songs, matching: "DUA").map(\.videoId), ["2"])
        XCTAssertEqual(LocalLibraryListing.songs(songs, matching: "nostalgia").map(\.videoId), ["2"])
        XCTAssertEqual(LocalLibraryListing.songs(songs, matching: "  ").count, 2, "a blank query is everything")
        XCTAssertTrue(LocalLibraryListing.songs(songs, matching: "zzz").isEmpty)
    }

    func testArtistsAreOneRowPerArtistInNameOrderKeepingTrackOrder() {
        let songs = [row("1", "x", artist: "Zed"), row("2", "y", artist: "abba"), row("3", "z", artist: "Zed")]
        let artists = LocalLibraryListing.artists(in: songs)
        XCTAssertEqual(artists.map(\.name), ["abba", "Zed"])
        XCTAssertEqual(artists[1].songs.map(\.videoId), ["1", "3"])
        XCTAssertEqual(LocalLibraryListing.artists(in: songs, matching: "ze").map(\.name), ["Zed"])
    }

    /// A release downloaded whole wins over the tag grouping of the same name, and leads the list;
    /// tracks with no album tag have no Albums row.
    func testAlbumsMergeAskedReleasesWithTagGroupingsWithoutDoubling() {
        let songs = [
            row("1", "a", artist: "X", album: "Named"), row("2", "b", artist: "X", album: "Named"),
            row("3", "c", artist: "Y", album: "Another"), row("4", "d", artist: "Y")
        ]
        let asked = DownloadedCollection(
            id: "MPREb_1", title: "Named", subtitle: "", thumbnailUrl: nil, playlist: false,
            songs: [songs[0], songs[1]])
        let mix = DownloadedCollection(
            id: "VLPL1", title: "Mix", subtitle: "Me", thumbnailUrl: nil, playlist: true, songs: [songs[3]])
        let albums = LocalLibraryListing.albums(in: songs, collections: [asked, mix])
        XCTAssertEqual(albums.map(\.key), ["asked:VLPL1", "asked:MPREb_1", "tagged:Another"])
        XCTAssertEqual(albums[1].artist, "X", "an album with no subtitle is billed to its first track's artist")
        XCTAssertEqual(albums[0].artist, "Me")
        XCTAssertEqual(Set(albums.map(\.id)).count, albums.count, "keys are unique for ForEach")
        XCTAssertEqual(
            LocalLibraryListing.albums(in: songs, collections: [asked, mix], matching: "anoth").map(\.title),
            ["Another"])
    }
}

/// Deleting, pruning and the storage report.
@MainActor
final class DownloadLibraryStorageTests: XCTestCase {
    private func saveTwo(_ harness: DownloadHarness) async {
        harness.serveYouTube(Data(repeating: 1, count: 4_000))
        harness.serveArtwork()
        harness.manager.enqueue(song("a", title: "A", thumbnail: "https://lh3.googleusercontent.com/one=w120-h120"))
        harness.manager.enqueue(song("b", title: "B", thumbnail: "https://lh3.googleusercontent.com/two=w120-h120"))
        await harness.manager.waitUntilIdle()
    }

    /// The Downloads page's multi-select delete: the files go, the records go, and the space it
    /// reports is the space that was actually taken, covers included.
    func testMultiSelectDeleteFreesTheStorageItReports() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        await saveTwo(harness)
        let before = harness.library.storageUsage()
        XCTAssertEqual(before.downloadedCount, 2)
        XCTAssertEqual(before.downloadedBytes, 8_000)
        XCTAssertGreaterThan(before.artworkBytes, 0)
        XCTAssertEqual(before.partialBytes, 0)
        XCTAssertNotNil(before.availableBytes)
        XCTAssertEqual(before.totalBytes, before.downloadedBytes + before.artworkBytes)

        let deletion = harness.library.delete(["a", "b"])
        XCTAssertEqual(deletion.deletedFiles, 2)
        XCTAssertEqual(deletion.freedBytes, before.downloadedBytes + before.artworkBytes)

        let after = harness.library.storageUsage()
        XCTAssertEqual(after.totalBytes, 0)
        XCTAssertTrue(harness.library.songs().isEmpty)
        XCTAssertFalse(harness.library.isDownloaded("a"))
        let files = try FileManager.default.contentsOfDirectory(
            atPath: harness.library.store.tracksDirectory.path(percentEncoded: false))
        XCTAssertTrue(files.isEmpty)
        XCTAssertEqual(
            DownloadStorageUsage.formatted(8_000), ByteCountFormatter.string(fromByteCount: 8_000, countStyle: .file))
    }

    /// A file the system refuses to remove stays in the library, so the page can still list it
    /// and a later delete can still reach it.
    func testAFileThatCannotBeRemovedKeepsItsRecord() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        await saveTwo(harness)
        let tracks = harness.library.store.tracksDirectory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tracks)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tracks) }

        let deletion = harness.library.delete(["a"])
        XCTAssertEqual(deletion.deletedFiles, 0)
        XCTAssertTrue(harness.library.isDownloaded("a"), "the file is still there, so is its row")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tracks)
        XCTAssertEqual(harness.library.delete(["a"]).deletedFiles, 1)
        XCTAssertFalse(harness.library.isDownloaded("a"))
    }

    /// Two tracks off one album share a cover; deleting one keeps it for the other.
    func testACoverStillInUseSurvivesDeletingOneOfItsTracks() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(Data(repeating: 2, count: 1_000))
        harness.serveArtwork()
        let cover = "https://lh3.googleusercontent.com/shared=w120-h120"
        harness.manager.download([song("s1", title: "S1", thumbnail: cover), song("s2", title: "S2", thumbnail: cover)])
        await harness.manager.waitUntilIdle()
        let path = try XCTUnwrap(harness.library.records["s1"]?.artworkPath)
        XCTAssertEqual(harness.library.records["s2"]?.artworkPath, path)

        let deletion = harness.library.delete(["s1"])
        XCTAssertEqual(deletion.freedBytes, 1_000, "the shared cover is not counted as freed")
        XCTAssertTrue(harness.library.store.exists(relativePath: path))
        XCTAssertTrue(try XCTUnwrap(harness.library.song(for: "s2")?.thumbnailUrl).hasPrefix("file://"))
    }

    /// A record outliving its file is pruned the first time it is read, every alias with it.
    func testAFileGoneFromUnderItsRecordIsPrunedOnRead() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        await saveTwo(harness)
        let file = try XCTUnwrap(harness.library.savedFileURL(for: "a"))
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(harness.library.isDownloaded("a"), "the cheap badge check is unverified")
        XCTAssertEqual(harness.library.songs().map(\.videoId), ["b"])
        XCTAssertFalse(harness.library.isDownloaded("a"))
        XCTAssertTrue(DownloadLibrary.isMissingLocalFile(file.absoluteString))
        XCTAssertFalse(
            DownloadLibrary.isMissingLocalFile("https://example.com/a.m4a"),
            "not a file:// URL: can't tell, so not missing")

        // The record is on disk too: a relaunch doesn't bring it back.
        await harness.library.flushPersistence()
        let reopened = DownloadLibrary(store: harness.library.store)
        XCTAssertNil(reopened.records["a"])
        XCTAssertNotNil(reopened.records["b"])
    }

    /// The Downloads page lists with the file checks off the main actor, and comes to the same
    /// rows as the listing on it: the files that are there, each with its saved cover, and the record
    /// pruned of the one that isn't.
    func testTheListingDoneOffTheMainActorFindsTheSameFilesAndPrunesTheGoneOne() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        await saveTwo(harness)
        let expected = harness.library.songs()
        XCTAssertTrue(
            expected.allSatisfy { $0.thumbnailUrl?.hasPrefix("file://") == true }, "each row draws its saved cover")

        let listed = await harness.library.listSongs()
        XCTAssertEqual(listed, expected)

        try FileManager.default.removeItem(at: try XCTUnwrap(harness.library.savedFileURL(for: "a")))
        let afterRemoval = await harness.library.listSongs(includeImported: false)
        XCTAssertEqual(afterRemoval.map(\.videoId), ["b"])
        XCTAssertNil(harness.library.records["a"], "the record goes with its file")
    }

    /// Playback's recovery path: a read failed, so the record goes without a check.
    func testForgetMissingDropsTheRecord() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        await saveTwo(harness)
        harness.library.forgetMissing("a")
        XCTAssertNil(harness.library.records["a"])
        XCTAssertNotNil(harness.library.records["b"])
    }

    /// Unfinished bytes show up as partials, so the storage screen accounts for every byte.
    func testUnfinishedDownloadsAreReportedAsPartials() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        let pending = try harness.library.store.begin(name: "Half.m4a")
        try Data(repeating: 9, count: 1_234).write(to: pending.partURL)
        XCTAssertEqual(harness.library.storageUsage().partialBytes, 1_234)
    }

    /// Deleting a release takes its files off the device and forgets the release.
    func testDeletingACollectionDeletesItsFiles() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(Data(repeating: 3, count: 500))
        harness.manager.download([song("c1"), song("c2")], as: DownloadTarget(id: "MPREb_x", title: "X"))
        await harness.manager.waitUntilIdle()
        let deletion = try XCTUnwrap(harness.library.deleteCollection("MPREb_x"))
        XCTAssertEqual(deletion.deletedFiles, 2)
        XCTAssertEqual(deletion.freedBytes, 1_000)
        XCTAssertNil(harness.library.collections["MPREb_x"])
        XCTAssertTrue(harness.library.songs().isEmpty)
    }
}
