import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Downloads

@MainActor
final class LocalPlaylistIndexTests: XCTestCase {

    // MARK: - Required RED/GREEN boundary checks

    func testMissingFileIsRetained() {
        XCTAssertEqual(LocalPlaylistIndex.visibleIDs(saved: ["f1", "f2"], present: ["f2"]), ["f2"])
    }

    func testMissingMediaRetainsItsListPositionWhenRestored() throws {
        let dir = try makeTemporaryDirectory()
        let store = LocalPlaylistStore(directory: dir)
        let playlist = try XCTUnwrap(store.createPlaylist(title: "Road Trip", trackIDs: ["f1", "f2", "f3"]))

        // f1 is absent on disk: f2 and f3 remain visible and playable in order.
        XCTAssertEqual(LocalPlaylistIndex.visibleIDs(saved: playlist.trackIDs, present: ["f3", "f2"]), ["f2", "f3"])

        // Adding a track while f1 is missing preserves f1's slot at index 0.
        XCTAssertTrue(store.addTrack("f4", to: playlist.id))
        let reopened = LocalPlaylistStore(directory: dir)
        let saved = try XCTUnwrap(reopened.playlist(id: playlist.id))
        XCTAssertEqual(saved.trackIDs, ["f1", "f2", "f3", "f4"])

        // Restoring f1 puts it right back at index 0.
        XCTAssertEqual(
            LocalPlaylistIndex.visibleIDs(saved: saved.trackIDs, present: ["f4", "f1", "f2", "f3"]),
            ["f1", "f2", "f3", "f4"]
        )
    }

    // MARK: - Store & DownloadLibrary integration

    func testLocalFavoritesIsAlwaysFirstAndInsertsNewestFirst() throws {
        let dir = try makeTemporaryDirectory()
        let store = LocalPlaylistStore(directory: dir)

        XCTAssertEqual(store.playlists.first?.id, LocalPlaylist.favoritesID)
        XCTAssertTrue(store.playlists.first?.isFavorites == true)
        XCTAssertFalse(store.renamePlaylist(id: LocalPlaylist.favoritesID, to: "Renamed"))
        XCTAssertFalse(store.deletePlaylist(id: LocalPlaylist.favoritesID))

        XCTAssertTrue(store.toggleFavorite("f1"))
        XCTAssertTrue(store.toggleFavorite("f2"))
        XCTAssertTrue(store.isFavorite("f1"))
        XCTAssertTrue(store.isFavorite("f2"))

        let created = try XCTUnwrap(store.createPlaylist(title: "Gym", trackIDs: ["f1"]))
        XCTAssertEqual(store.playlists.map(\.id), [LocalPlaylist.favoritesID, created.id])
        XCTAssertEqual(store.favorites.trackIDs, ["f2", "f1"])

        // Persisted independently of any account across relaunch.
        let reopened = LocalPlaylistStore(directory: dir)
        XCTAssertEqual(reopened.playlists.map(\.id), [LocalPlaylist.favoritesID, created.id])
        XCTAssertEqual(reopened.favorites.trackIDs, ["f2", "f1"])

        // Toggling off removes f2 and keeps f1.
        XCTAssertFalse(reopened.toggleFavorite("f2"))
        XCTAssertEqual(reopened.favorites.trackIDs, ["f1"])
    }

    func testCreateRenameAddRemoveAndDeleteWhileMissingSlotPreserved() throws {
        let dir = try makeTemporaryDirectory()
        let store = LocalPlaylistStore(directory: dir)

        let created = try XCTUnwrap(store.createPlaylist(title: "  Focus  ", trackIDs: ["f1", "f2", "f1", "f3"]))
        XCTAssertEqual(created.title, "Focus")
        XCTAssertEqual(created.trackIDs, ["f1", "f2", "f3"])

        XCTAssertTrue(store.renamePlaylist(id: created.id, to: "Deep Focus"))
        XCTAssertEqual(store.playlist(id: created.id)?.title, "Deep Focus")

        // Upstream LocalPlaylistRemoveSongTest: removing visible index 0 (f2) while f1 is missing
        // must remove f2 and keep f1 at slot 0.
        XCTAssertTrue(store.removeVisibleTrack(at: 0, presentIDs: ["f2", "f3"], from: created.id))
        XCTAssertEqual(store.playlist(id: created.id)?.trackIDs, ["f1", "f3"])
        XCTAssertEqual(
            LocalPlaylistIndex.visibleIDs(
                saved: try XCTUnwrap(store.playlist(id: created.id)).trackIDs,
                present: ["f1", "f3"]
            ),
            ["f1", "f3"]
        )

        XCTAssertTrue(store.deletePlaylist(id: created.id))
        XCTAssertNil(store.playlist(id: created.id))
        XCTAssertEqual(store.playlists.map(\.id), [LocalPlaylist.favoritesID])
    }

    func testMissingImportedFileReappearsAtOriginalPositionAndDeletingPlaylistKeepsAudio() async throws {
        let root = try makeTemporaryDirectory()
        let library = DownloadLibrary(store: DownloadStore(root: root.appending(path: "Downloads")))
        let sourceDir = root.appending(path: "Sources")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

        let url1 = try TestAudio.m4a(seconds: 1.0, at: sourceDir.appending(path: "One.m4a"))
        let url2 = try TestAudio.m4a(seconds: 1.5, at: sourceDir.appending(path: "Two.m4a"))
        let importer = LocalMusicImporter(library: library)
        let imported = await importer.importItems(at: [url1, url2])
        XCTAssertEqual(imported.imported.count, 2)
        let first = imported.imported[0]
        let second = imported.imported[1]

        let playlists = LocalPlaylistStore(directory: library.store.root)
        let mix = try XCTUnwrap(playlists.createPlaylist(title: "Local Mix", trackIDs: [first.videoId, second.videoId]))
        XCTAssertEqual(
            library.visiblePlaylistSongs(savedIDs: mix.trackIDs, among: library.songs()).map(\.videoId),
            [first.videoId, second.videoId]
        )

        // Simulate missing file on disk (e.g. reopened offline while file 1 is gone): second remains playable.
        let firstFile = try XCTUnwrap(library.savedFileURL(for: first.videoId))
        try FileManager.default.removeItem(at: firstFile)
        let afterLoss = library.songs()
        XCTAssertEqual(afterLoss.map(\.videoId), [second.videoId])
        XCTAssertEqual(
            library.visiblePlaylistSongs(savedIDs: mix.trackIDs, among: afterLoss).map(\.videoId),
            [second.videoId]
        )

        // Restoring the file (re-importing the identical audio yields the exact same fingerprint ID)
        // restores it at index 0.
        let reimported = await importer.importItems(at: [url1])
        XCTAssertEqual(reimported.imported.map(\.videoId), [first.videoId])
        let afterRestore = library.songs()
        XCTAssertEqual(
            library.visiblePlaylistSongs(savedIDs: mix.trackIDs, among: afterRestore).map(\.videoId),
            [first.videoId, second.videoId]
        )

        // Deleting the playlist NEVER deletes the audio files from disk or DownloadLibrary.
        XCTAssertTrue(playlists.deletePlaylist(id: mix.id))
        XCTAssertEqual(library.songs().count, 2)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: try XCTUnwrap(library.savedFileURL(for: first.videoId)).path))
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: try XCTUnwrap(library.savedFileURL(for: second.videoId)).path))
    }

    func testAliasTrackIDsResolveAndCorruptPlaylistFileRecoversCleanly() throws {
        let root = try makeTemporaryDirectory()
        let library = DownloadLibrary(store: DownloadStore(root: root))
        try library.store.prepare()
        let file = library.store.tracksDirectory.appending(path: "Artist - Track.m4a")
        try Data(repeating: 7, count: 512).write(to: file)

        let asked = Song(videoId: "zAsked", title: "Track", artist: "Artist")
        let fetched = Song(videoId: "aFetched", title: "Track", artist: "Artist")
        library.remember(asked: asked, fetched: fetched, file: file)

        let playlists = LocalPlaylistStore(directory: root)
        let mix = try XCTUnwrap(playlists.createPlaylist(title: "Aliases", trackIDs: ["zAsked"]))
        let visible = playlists.visibleSongs(for: mix.id, among: library.songs(), library: library)
        XCTAssertEqual(visible.count, 1)
        XCTAssertEqual(library.trackIDs(for: visible[0]).sorted(), ["aFetched", "zAsked"])

        // Corrupt JSON falls back to a clean Favorites-first store and backs up the corrupt file.
        let badDir = try makeTemporaryDirectory()
        try Data("{not-json".utf8).write(to: badDir.appending(path: LocalPlaylistStore.fileName))
        let recovered = LocalPlaylistStore(directory: badDir)
        XCTAssertEqual(recovered.playlists.map(\.id), [LocalPlaylist.favoritesID])
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: badDir.appending(path: LocalPlaylistStore.fileName).appendingPathExtension("corrupt").path
            )
        )
    }
}
