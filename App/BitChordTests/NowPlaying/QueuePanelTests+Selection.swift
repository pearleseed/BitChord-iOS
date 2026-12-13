import BitChordCore
import Downloads
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
extension QueuePanelTests {
    func testQueuePanelSelectionUsesOccurrenceKeysAndPreservesOrderAcrossDuplicates() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        let player = harness.player

        let library = makeTestDownloadLibrary(self)
        let downloadsService = FakeDownloadsService(library: library)
        DownloadsContext.install(DownloadsContext(service: downloadsService), for: app)
        let fakeCollections = FakeCollectionsService()
        let store = CollectionsStore(service: fakeCollections, likeState: app.likeState)
        CollectionsStore.install(store, for: app)

        let now = try harness.song("qs-now", seconds: 8)
        let dupManual = try harness.song("qs-dup", seconds: 8)
        let localFile = try TestAudio.tone(seconds: 1.0, format: .m4a, in: makeTemporaryDirectory(self), name: "Local")
        let importedLocal = await LocalMusicImporter(library: library).importItems(at: [localFile])
        var localSong = try XCTUnwrap(importedLocal.imported.first)
        localSong.title = "Local Only Track"
        let dupContext = try harness.song("qs-dup", seconds: 8)

        player.play([now, localSong, dupContext])
        await waitUntil("queue playing") { player.currentSong?.videoId == now.videoId }
        player.playNext([dupManual])
        await waitUntil("manual duplicate queued") { player.sections.user.count == 1 }

        let host = hostInScene(QueuePanel().padding().nowPlayingEnvironment(app: app, harness: harness), test: self)
        try? await Task.sleep(for: .milliseconds(400))

        let selectControl = await host.view.control(identifier: "queue.select", label: L10n.select)
        let selectButton = try XCTUnwrap(selectControl, "Select button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(selectButton.accessibilityActivate())

        let saveDisabledControl = await host.view.control(
            identifier: "queue.saveToPlaylist", label: L10n.saveToPlaylist)
        let saveDisabled = try XCTUnwrap(saveDisabledControl, "Save button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(saveDisabled.accessibilityTraits.contains(.notEnabled))

        // Select the second duplicate (context) FIRST, then local, then the first duplicate (user) LAST.
        await waitUntil("queue rows render in accessibility tree") {
            host.view.renderedLabels.contains { $0.contains("Local Only Track") }
        }
        let dupElements = elements(in: host.view, labelContaining: dupManual.title)
        XCTAssertEqual(
            dupElements.count, 2,
            "expected two distinct duplicate occurrences in \(host.view.renderedLabels)")
        let localElement = try XCTUnwrap(
            elements(in: host.view, labelContaining: "Local Only Track").first,
            "Local row missing in \(host.view.renderedLabels)"
        )

        XCTAssertTrue(dupElements[1].accessibilityActivate())
        XCTAssertTrue(localElement.accessibilityActivate())
        XCTAssertTrue(dupElements[0].accessibilityActivate())

        await waitUntil("3 rows selected") {
            host.view.renderedLabels.contains("3 \(L10n.selected)")
        }

        let saveEnabledControl = await host.view.control(identifier: "queue.saveToPlaylist", label: L10n.saveToPlaylist)
        let saveEnabled = try XCTUnwrap(saveEnabledControl)
        XCTAssertFalse(saveEnabled.accessibilityTraits.contains(.notEnabled))
        XCTAssertTrue(saveEnabled.accessibilityActivate())

        await waitUntil("queue playlist picker presented") { app.router.sheet != nil }
        guard case .queuePlaylistPicker(let pickedSongs) = app.router.sheet else {
            return XCTFail("expected .queuePlaylistPicker, got \(String(describing: app.router.sheet))")
        }
        // Retained playback order: user duplicate, local song, context duplicate, with distinct occurrence IDs.
        XCTAssertEqual(pickedSongs.map(\.videoId), [dupManual.videoId, localSong.videoId, dupContext.videoId])
        XCTAssertEqual(Set(pickedSongs.compactMap(\.queueEntryId)).count, 3)
        XCTAssertEqual(pickedSongs[0].queueEntryId, player.sections.user[0].song.queueEntryId)
        XCTAssertEqual(pickedSongs[2].queueEntryId, player.sections.context[1].song.queueEntryId)
    }

    func testQueuePanelCancelAndDoneLeaveStoresAndQueueUntouched() async throws {
        await enableAccessibilityTree()
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        let player = harness.player

        let library = makeTestDownloadLibrary(self)
        let downloadsService = FakeDownloadsService(library: library)
        let playlist = try XCTUnwrap(downloadsService.localPlaylists.createPlaylist(title: "Keep Empty"))
        DownloadsContext.install(DownloadsContext(service: downloadsService), for: app)
        let fakeCollections = FakeCollectionsService()
        let store = CollectionsStore(service: fakeCollections, likeState: app.likeState)
        CollectionsStore.install(store, for: app)

        let now = try harness.song("qc-now", seconds: 8)
        let next = try harness.song("qc-next", seconds: 8)
        player.play([now, next])
        await waitUntil("playing") { player.currentSong?.videoId == now.videoId }
        let entryIDsBefore = player.songs.compactMap(\.queueEntryId)

        let host = hostInScene(QueuePanel().padding().nowPlayingEnvironment(app: app, harness: harness), test: self)
        try? await Task.sleep(for: .milliseconds(400))

        // Enter selection, pick a row, tap Cancel -> exits selection, touches nothing.
        let select1Control = await host.view.control(identifier: "queue.select", label: L10n.select)
        let select1 = try XCTUnwrap(select1Control)
        XCTAssertTrue(select1.accessibilityActivate())
        await waitUntil("next row appears in accessibility tree") {
            host.view.renderedLabels.contains { $0.contains(next.title) }
        }
        let row1 = try XCTUnwrap(elements(in: host.view, labelContaining: next.title).first)
        XCTAssertTrue(row1.accessibilityActivate())
        let cancelControl = await host.view.control(identifier: "queue.cancelSelection", label: L10n.cancel)
        let cancel = try XCTUnwrap(cancelControl)
        XCTAssertTrue(cancel.accessibilityActivate())
        await waitUntil("selection exited on cancel") {
            !host.view.renderedIdentifiers.contains("queue.selectionBar")
        }

        // Enter selection, pick a row, tap Done -> exits selection, touches nothing.
        let select2Control = await host.view.control(identifier: "queue.select", label: L10n.select)
        let select2 = try XCTUnwrap(select2Control)
        XCTAssertTrue(select2.accessibilityActivate())
        let row2 = try XCTUnwrap(elements(in: host.view, labelContaining: next.title).first)
        XCTAssertTrue(row2.accessibilityActivate())
        let doneControl = await host.view.control(identifier: "queue.done", label: L10n.done)
        let done = try XCTUnwrap(doneControl)
        XCTAssertTrue(done.accessibilityActivate())
        await waitUntil("selection exited on done") {
            !host.view.renderedIdentifiers.contains("queue.selectionBar")
        }

        XCTAssertNil(app.router.sheet)
        XCTAssertTrue(fakeCollections.added.isEmpty)
        XCTAssertTrue(downloadsService.localPlaylists.playlist(id: playlist.id)?.trackIDs.isEmpty ?? false)
        XCTAssertEqual(player.songs.compactMap(\.queueEntryId), entryIDsBefore)
        XCTAssertEqual(store.queueSaveRevision, 0)
    }

    private func elements(in root: UIView, labelContaining text: String) -> [NSObject] {
        var found: [NSObject] = []
        func walk(_ element: Any) {
            if let view = element as? UIView {
                if let axElements = view.accessibilityElements, !axElements.isEmpty {
                    axElements.forEach(walk)
                } else {
                    for child in view.subviews { walk(child) }
                }
                return
            }
            if let object = element as? NSObject {
                if let label = object.accessibilityLabel, label.contains(text) {
                    found.append(object)
                }
                for child in object.accessibilityElements ?? [] { walk(child) }
            }
        }
        walk(root)
        return found
    }
}
