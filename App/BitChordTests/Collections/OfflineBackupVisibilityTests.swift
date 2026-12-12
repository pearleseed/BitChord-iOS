import AudioCache
import BitChordCore
import XCTest

@testable import BitChord

@MainActor
final class OfflineBackupVisibilityTests: XCTestCase {
    func testHideWithoutClearing() async throws {
        let settings = makeSettingsTestSettings()
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let key = AudioCacheKey.youtube(videoId: "visible")
        let filled = await cache.cacheCompletely(
            key, source: InMemoryAudioSource(data: Data(repeating: 7, count: 200_000), mimeType: "audio/mp4"))
        XCTAssertTrue(filled)
        func folders() -> [String] {
            LibraryShelves.onDevice(settings: settings, downloadedPlaylists: []).items.compactMap(\.browseId)
        }
        let original = folders()
        XCTAssertTrue(original.contains(LocalBrowseID.offlineBackup))
        settings.showCacheFolder = false
        XCTAssertEqual(folders(), original.filter { $0 != LocalBrowseID.offlineBackup })
        let retained = await cache.isFullyCached(key)
        XCTAssertTrue(retained)
        _ = await cache.clear()
        settings.showCacheFolder = true
        XCTAssertEqual(folders(), original)
        let stale = await cache.isFullyCached(key)
        XCTAssertFalse(stale)
    }

    func testBackupAndMissingKey() async {
        let settings = makeSettingsTestSettings()
        settings.showCacheFolder = false
        let backup = settings.exportPrefs()
        _ = settings.importPrefs([:])
        XCTAssertTrue(settings.showCacheFolder)
        _ = settings.importPrefs(backup)
        XCTAssertFalse(settings.showCacheFolder)
    }
}
