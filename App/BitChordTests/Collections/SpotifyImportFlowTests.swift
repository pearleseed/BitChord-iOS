import BitChordCore
import Downloads
import InnerTube
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class SpotifyImportFlowTests: XCTestCase {
    private func sampleTracks() -> [SpotifyTrack] {
        [
            SpotifyTrack(
                position: 0,
                spotifyTrackId: "sp1",
                title: "Instant Crush",
                artist: "Daft Punk",
                album: "Random Access Memories",
                durationMillis: 337_000
            ),
            SpotifyTrack(
                position: 1,
                spotifyTrackId: "sp2",
                title: "Midnight City",
                artist: "M83",
                durationMillis: 243_000
            ),
            SpotifyTrack(
                position: 2,
                spotifyTrackId: "sp3",
                title: "Missing Track",
                artist: "Unknown",
                durationMillis: 190_000
            )
        ]
    }

    private func samplePreview(isPartial: Bool = false) -> SpotifyImportPreview {
        let tracks = sampleTracks()
        let playlist = SpotifyPublicPlaylist(
            id: "37i9dQZF1DXcBWIGoYBM5M",
            sourceURL: URL(string: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")!,
            title: "Synthwave Nights",
            subtitle: "Curated by BitChord",
            tracks: tracks,
            totalTrackCount: isPartial ? 10 : 3,
            isPartial: isPartial,
            partialWarning: isPartial ? "Loaded 3 of 10 tracks. Remaining pages could not be loaded." : nil
        )
        let matchedSong = CollectionsFixtures.song("yt1", "Instant Crush", artist: "Daft Punk", duration: "5:37")
        let ambigA = CollectionsFixtures.song("yt2a", "Midnight City", artist: "M83", duration: "4:03")
        let ambigB = CollectionsFixtures.song("yt2b", "Midnight City (Live)", artist: "M83", duration: "4:12")
        return SpotifyImportPreview(
            playlist: playlist,
            rows: [
                SpotifyMatchedTrack(index: 0, source: tracks[0], status: .matched(matchedSong, score: 95)),
                SpotifyMatchedTrack(index: 1, source: tracks[1], status: .ambiguous([ambigA, ambigB], topScore: 78)),
                SpotifyMatchedTrack(index: 2, source: tracks[2], status: .unmatched(.noResults))
            ]
        )
    }

    func testPreviewAllowsAmbiguousSelectionAndCancellationWritesNothing() async throws {
        try await checkPreviewAndCancellation(compact: false)
    }

    func testPreviewAllowsAmbiguousSelectionInCompactViewport() async throws {
        try await checkPreviewAndCancellation(compact: true)
    }

    private func checkPreviewAndCancellation(compact: Bool) async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        service.isSignedIn = false
        service.listenerKey = nil
        let preview = samplePreview(isPartial: true)
        service.onFetchSpotifyPlaylist = { _ in preview.playlist }
        service.onSpotifyPreview = { _ in preview }

        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let importModel = SpotifyImportModel(store: store)
        model.router.present(.spotifyImport)

        let host = await host(
            SpotifyImportSheet(importModel: importModel),
            model: model,
            inNavigation: false,
            inScene: true,
            settle: 0.4
        )

        // Reproduce a compact viewport where the second row starts offscreen.
        if compact { host.view.frame.size.height = 480 }
        importModel.linkInput = "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"
        await waitUntil("preview button enables") {
            guard
                let button = host.view.accessibleControls(
                    identifier: "spotify.previewButton", label: tr(.spotifyPreviewTracks)
                ).first
            else { return false }
            return !button.accessibilityTraits.contains(.notEnabled)
        }
        let previewControl = await host.view.control(
            identifier: "spotify.previewButton", label: tr(.spotifyPreviewTracks))
        let previewButton = try XCTUnwrap(previewControl, "preview button missing: \(host.view.renderedLabels)")
        XCTAssertFalse(previewButton.accessibilityTraits.contains(.notEnabled))
        XCTAssertTrue(previewButton.accessibilityActivate())

        await waitUntil("preview finishes loading") { importModel.preview != nil }
        XCTAssertEqual(importModel.preview?.matchedCount, 1)
        XCTAssertEqual(importModel.preview?.ambiguousCount, 1)
        XCTAssertEqual(importModel.preview?.unmatchedCount, 1)
        // Matched row starts selected; ambiguous & unmatched start unselected.
        XCTAssertEqual(importModel.preview?.confirmedVideoIDs, ["yt1"])

        // The preview uses a LazyVStack. Bring the second row into the accessibility tree
        // before activating it, even if the keyboard or a compact window reduced the viewport.
        var ambigControl: NSObject?
        await waitUntil("the ambiguous candidate scrolls into view") {
            ambigControl =
                host.view.accessibleControls(
                    identifier: "spotify.candidate.1.1", label: "Midnight City (Live) · M83 · 4:12"
                ).first
            if ambigControl != nil { return true }
            host.view.layoutIfNeeded()
            guard
                let scroll = host.view.allSubviews.compactMap({ $0 as? UIScrollView })
                    .first(where: { $0.contentSize.height > $0.bounds.height })
            else { return false }
            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            return false
        }
        // Select second candidate for the ambiguous row via accessibility tap.
        let ambigButton = try XCTUnwrap(ambigControl, "ambiguous candidate missing: \(host.view.renderedLabels)")
        XCTAssertTrue(ambigButton.accessibilityActivate())
        XCTAssertEqual(importModel.preview?.confirmedVideoIDs, ["yt1", "yt2b"])

        // Cancel before confirming writes nothing anywhere.
        let cancelControl = await host.view.control(identifier: "spotify.cancel", label: tr(.cancel))
        let cancelButton = try XCTUnwrap(cancelControl)
        XCTAssertTrue(cancelButton.accessibilityActivate())
        await waitUntil("cancel dismisses sheet") { model.router.sheet == nil }

        XCTAssertTrue(service.importedCataloguePlaylists.isEmpty)
        XCTAssertTrue(service.createdPlaylists.isEmpty)
        XCTAssertTrue(service.added.isEmpty)
        XCTAssertTrue(model.downloadLibrary.savedPlaylists().isEmpty)
        XCTAssertTrue(model.localPlaylists.namedPlaylists.isEmpty)
        XCTAssertTrue(model.localPlaylists.playlist(id: LocalPlaylist.favoritesID)?.trackIDs.isEmpty ?? true)
    }

    func testSignedOutLocalSavePersistsSeparatelyFromOfflineDownloadsAndOpensDetailPage() async throws {
        await enableAccessibilityTree()
        let dir = makeTemporaryDirectory(self)
        let importedStore = ImportedCataloguePlaylistStore(directory: dir)
        let service = FakeCollectionsService()
        service.isSignedIn = false
        service.listenerKey = nil
        service.importedPlaylistsStore = importedStore

        let preview = samplePreview()
        service.onFetchSpotifyPlaylist = { _ in preview.playlist }
        service.onSpotifyPreview = { _ in preview }

        let downloadLibrary = makeTestDownloadLibrary(self)
        let localPlaylists = LocalPlaylistStore(directory: downloadLibrary.store.root)
        let suite = "bitchord.spotify.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        var launch = AppLaunchOptions()
        launch.restoresQueue = false
        launch.integratesWithSystem = false
        let model = AppModel(
            settings: makeTestSettings(),
            likeState: LikeState(),
            searchHistory: SearchHistory(defaults: defaults),
            network: NetworkMonitor(),
            innerTube: InnerTubeClient(),
            audioCache: nil,
            launch: launch,
            downloadLibrary: downloadLibrary,
            localPlaylists: localPlaylists,
            importedCataloguePlaylists: importedStore
        )
        let store = CollectionsStore(service: service, likeState: model.likeState)
        CollectionsStore.install(store, for: model)
        let engine = model.engine
        addTeardownBlock { @MainActor in engine.shutdown() }

        let importModel = SpotifyImportModel(store: store)
        await importModel.loadPreview(from: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
        importModel.selectCandidate(
            importModel.preview?.rows[1].candidates.first,
            forRowID: preview.rows[1].id
        )
        importModel.playlistTitle = "Late Night Synth"
        importModel.destination = .local

        let outcome = await importModel.confirmSave()
        guard case .local(let saved) = outcome else {
            return XCTFail("Expected .local save outcome, got \(String(describing: outcome))")
        }

        XCTAssertEqual(saved.title, "Late Night Synth")
        XCTAssertEqual(saved.tracks.map(\.videoId), ["yt1", "yt2a"])
        XCTAssertTrue(LocalBrowseID.isCataloguePlaylist(saved.browseId))

        // Catalogue track IDs are NEVER conflated with T26 offline downloaded files or LocalPlaylistStore.
        XCTAssertFalse(downloadLibrary.isDownloaded("yt1"))
        XCTAssertFalse(downloadLibrary.isDownloaded("yt2a"))
        XCTAssertTrue(downloadLibrary.savedPlaylists().isEmpty)
        XCTAssertTrue(localPlaylists.namedPlaylists.isEmpty)
        XCTAssertTrue(localPlaylists.playlist(id: LocalPlaylist.favoritesID)?.trackIDs.isEmpty ?? true)

        // Persisted JSON survives reload independently of YouTube sign-out.
        let reloaded = ImportedCataloguePlaylistStore(directory: dir)
        XCTAssertEqual(reloaded.playlist(browseId: saved.browseId)?.tracks.map(\.videoId), ["yt1", "yt2a"])

        // Opening the imported playlist page works while signed out without calling browseSongs.
        await store.openPage(saved.browseId, seed: nil, type: .playlist)
        XCTAssertEqual(store.page(saved.browseId)?.title, "Late Night Synth")
        XCTAssertEqual(store.page(saved.browseId)?.songs.value?.map(\.videoId), ["yt1", "yt2a"])
        XCTAssertFalse(service.calls.contains("browse:\(saved.browseId)"))

        // Signed-out LibraryScreen renders the Imported playlists shelf with the import tile and saved card.
        let libraryHost = await host(LibraryScreen(), model: model, inScene: true, settle: 0.5)
        let importTile = await libraryHost.view.control(
            identifier: "library.importSpotify", label: tr(.importSpotifyPlaylist))
        XCTAssertNotNil(importTile)
        XCTAssertTrue(libraryHost.view.renderedLabels.contains { $0.contains("Late Night Synth") })

        // Rename and delete via BrowseActionsSheet & CollectionsStore keep ImportedCataloguePlaylistStore in sync.
        store.pageMenuContext = (saved.browseId, saved.tracks)
        let browseActionsHost = await host(
            BrowseActionsSheet(
                item: BrowseItem(
                    browseId: saved.browseId,
                    title: saved.title,
                    subtitle: saved.subtitle,
                    thumbnailUrl: saved.thumbnailUrl,
                    type: .playlist
                )
            ),
            model: model,
            inNavigation: false,
            inScene: true,
            settle: 0.4
        )
        let renameControl = await browseActionsHost.view.control(
            identifier: "browseActions.rename", label: tr(.rename))
        XCTAssertNotNil(renameControl)
        store.renameImportedCataloguePlaylist(saved, to: "Night Drive")
        XCTAssertEqual(store.importedCataloguePlaylist(saved.browseId)?.title, "Night Drive")

        let deleteControl = await browseActionsHost.view.control(
            identifier: "browseActions.delete", label: tr(.deletePlaylist))
        let deleteButton = try XCTUnwrap(deleteControl)
        XCTAssertTrue(deleteButton.accessibilityActivate())
        let confirmControl = await browseActionsHost.view.control(
            identifier: "browseActions.confirmDelete",
            label: tr(.deletePlaylistConfirmation(saved.title))
        )
        let confirmButton = try XCTUnwrap(confirmControl)
        XCTAssertTrue(confirmButton.accessibilityActivate())
        await waitUntil("imported playlist deleted") { store.importedCataloguePlaylists.isEmpty }
        XCTAssertTrue(store.importedCataloguePlaylists.isEmpty)
    }

    func testSignedInSaveTargetsOnlyOwnedYouTubePlaylists() async throws {
        let service = FakeCollectionsService()
        let owned = UserPlaylist(playlistId: "PLowned", title: "My Mix", subtitle: "", thumbnailUrl: nil)
        let stranger = UserPlaylist(playlistId: "PLstranger", title: "Stranger Mix", subtitle: "", thumbnailUrl: nil)
        service.playlists = [stranger, owned]
        service.owned[stranger.browseId] = false
        service.owned[owned.browseId] = true

        let preview = samplePreview()
        service.onFetchSpotifyPlaylist = { _ in preview.playlist }
        service.onSpotifyPreview = { _ in preview }

        let (_, store, _) = makeCollectionsTestModel(self, service: service)
        let importModel = SpotifyImportModel(store: store)
        await importModel.loadPreview(from: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M")

        // Stranger playlist must never be offered as an existing write target.
        XCTAssertEqual(importModel.ownedPlaylists.map(\.playlistId), ["PLowned"])

        // 1) Save to existing owned playlist in source order.
        importModel.selectCandidate(
            importModel.preview?.rows[1].candidates.first,
            forRowID: preview.rows[1].id
        )
        importModel.destination = .existingYouTubePlaylist
        importModel.selectedOwnedPlaylistId = owned.playlistId

        let existingOutcome = await importModel.confirmSave()
        guard case .youtubeExisting(let target, let counts) = existingOutcome else {
            return XCTFail("Expected .youtubeExisting, got \(String(describing: existingOutcome))")
        }
        XCTAssertEqual(target.playlistId, "PLowned")
        XCTAssertEqual(counts.added, 2)
        XCTAssertEqual(service.added.last?.playlistId, "PLowned")
        XCTAssertEqual(service.added.last?.videoIds, ["yt1", "yt2a"])

        // 2) Save to a new owned YouTube playlist in source order.
        importModel.destination = .newYouTubePlaylist
        importModel.newPlaylistPrivacy = .unlisted
        importModel.playlistTitle = "Imported From Spotify"
        let newOutcome = await importModel.confirmSave()
        guard case .youtubeNew(let created) = newOutcome else {
            return XCTFail("Expected .youtubeNew, got \(String(describing: newOutcome))")
        }
        XCTAssertEqual(created.title, "Imported From Spotify")
        XCTAssertEqual(service.createdPlaylists.last?.title, "Imported From Spotify")
        XCTAssertEqual(service.createdPlaylists.last?.privacy, .unlisted)
        XCTAssertEqual(service.createdPlaylists.last?.videoIds, ["yt1", "yt2a"])
    }

    func testCancellingInFlightPreviewWritesNothing() async {
        let service = FakeCollectionsService()
        let started = AppAsyncSignal()
        service.onFetchSpotifyPlaylist = { _ in
            await started.signal()
            try await SyncSignal().wait()
            throw CancellationError()
        }
        let (_, store, _) = makeCollectionsTestModel(self, service: service)
        let importModel = SpotifyImportModel(store: store)
        importModel.linkInput = "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"
        importModel.startPreview()
        await started.wait()
        importModel.cancel()

        XCTAssertEqual(importModel.phase, .input)
        XCTAssertTrue(service.importedCataloguePlaylists.isEmpty)
        XCTAssertTrue(service.createdPlaylists.isEmpty)
        XCTAssertTrue(service.added.isEmpty)
    }

    func testNewPlaylistSheetExposesImportFromSpotifyEntry() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        let (model, _, _) = makeCollectionsTestModel(self, service: service)
        let host = await host(
            PlaylistPickerSheet(songs: []),
            model: model,
            inNavigation: false,
            inScene: true,
            settle: 0.4
        )
        let importControl = await host.view.control(
            identifier: "picker.importSpotify", label: tr(.importSpotifyPlaylist))
        let importButton = try XCTUnwrap(importControl, "picker.importSpotify missing: \(host.view.renderedLabels)")
        XCTAssertTrue(importButton.accessibilityActivate())
        let linkField = await host.view.control(identifier: "spotify.previewButton", label: tr(.spotifyPreviewTracks))
        XCTAssertNotNil(linkField)
    }

    func testSwipeToDismissCancelsInFlightPreview() async throws {
        await enableAccessibilityTree()
        let service = FakeCollectionsService()
        let fetchEntered = expectation(description: "preview fetch entered")
        service.onFetchSpotifyPlaylist = { _ in
            fetchEntered.fulfill()
            try await SyncSignal().wait()
            throw CancellationError()
        }
        let (model, store, _) = makeCollectionsTestModel(self, service: service)
        let importModel = SpotifyImportModel(store: store)
        let box = SheetDismissBox()

        _ = await host(
            SwipeDismissWrapper(box: box, importModel: importModel),
            model: model,
            inNavigation: false,
            inScene: true,
            settle: 0.5
        )

        importModel.linkInput = "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"
        importModel.startPreview()
        await fulfillment(of: [fetchEntered], timeout: 3)
        XCTAssertEqual(importModel.phase, .loading(.fetchingPlaylist))

        // Simulate interactive swipe-to-dismiss without tapping Cancel.
        box.presented = false
        await waitUntil("onDisappear cancels in-flight preview") {
            importModel.phase == .input
        }

        XCTAssertNil(importModel.preview)
        XCTAssertTrue(service.importedCataloguePlaylists.isEmpty)
        XCTAssertTrue(service.createdPlaylists.isEmpty)
        XCTAssertTrue(service.added.isEmpty)
    }
}

@MainActor
@Observable
private final class SheetDismissBox {
    var presented = true
}

private struct SwipeDismissWrapper: View {
    var box: SheetDismissBox
    let importModel: SpotifyImportModel

    var body: some View {
        Color.clear
            .sheet(
                isPresented: Binding(
                    get: { box.presented },
                    set: { box.presented = $0 }
                )
            ) {
                SpotifyImportSheet(importModel: importModel)
            }
    }
}
