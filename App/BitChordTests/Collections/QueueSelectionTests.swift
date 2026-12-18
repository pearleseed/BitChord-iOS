import BitChordCore
import Downloads
import InnerTube
import NetworkLibrary
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

@MainActor
final class QueueSelectionTests: XCTestCase {
    func testMixedDestinations() {
        XCTAssertEqual(QueueSelection.orderedSelection(queue: ["a", "local", "b"], checked: ["b", "a"]), ["a", "b"])
    }

    func testMixedDestinationsExposePartialSuccess() async throws {
        let library = makeTestDownloadLibrary(self)
        let dir = makeTemporaryDirectory(self)
        let importedFile = try TestAudio.tone(seconds: 1.0, format: .m4a, in: dir, name: "Imported")
        let importedResult = await LocalMusicImporter(library: library).importItems(at: [importedFile])
        let localSong = try XCTUnwrap(importedResult.imported.first)
        let localPlaylists = LocalPlaylistStore(directory: library.store.root)
        let localTarget = try XCTUnwrap(
            localPlaylists.createPlaylist(title: "Device Mix", trackIDs: [localSong.videoId]))

        let onlineNew = CollectionsFixtures.song("onlineNew", "Online New")
        let onlineDup = CollectionsFixtures.song("onlineDup", "Online Dup")
        let onlineFail = CollectionsFixtures.song("onlineFail", "Online Fail")
        let smbSong = Song(
            videoId: SmbConfig.idFor(host: "nas.local", share: "Music", path: "Track.flac"),
            title: "SMB Track",
            artist: "Artist",
            localUri: "smb://nas.local/Music/Track.flac"
        )
        let secondFile = try TestAudio.tone(seconds: 1.5, format: .m4a, in: dir, name: "Second Local")
        let secondImported = await LocalMusicImporter(library: library).importItems(at: [secondFile])
        let secondLocal = try XCTUnwrap(secondImported.imported.first)

        let selectedInQueueOrder = [onlineDup, localSong, onlineNew, secondLocal, smbSong, onlineFail]

        let service = FakeCollectionsService()
        let playlistOK = UserPlaylist(playlistId: "PLok", title: "Online OK", subtitle: "", thumbnailUrl: nil)
        let playlistRefuses = UserPlaylist(
            playlistId: "PLrefuses", title: "Online Fail", subtitle: "", thumbnailUrl: nil)
        service.allSongsById[playlistOK.browseId] = [onlineDup]
        service.addFailures = [playlistRefuses.playlistId]
        let (_, store, _) = makeCollectionsTestModel(self, service: service)

        let summary = await QueueSelection.save(
            songs: selectedInQueueOrder,
            toOnlinePlaylists: [playlistOK, playlistRefuses],
            localPlaylists: [localTarget],
            collectionsStore: store,
            localPlaylistStore: localPlaylists,
            isDownloaded: { library.isDownloaded($0) },
            trackIDs: { library.trackIDs(for: $0) }
        )

        // Online:
        // - playlistOK: onlineDup skipped (already there), localSong/secondLocal/smbSong skipped (incompatible),
        //   onlineNew & onlineFail added -> added: 2, skipped: 4, failed: 0
        // - playlistRefuses: localSong/secondLocal/smbSong skipped (incompatible), onlineDup/onlineNew/onlineFail
        //   failed on write -> added: 0, skipped: 3, failed: 3
        XCTAssertEqual(summary.online, QueueSelection.DestinationCounts(added: 2, skipped: 7, failed: 3))

        // Local:
        // - localTarget already had localSong -> skipped (1) + onlineDup/onlineNew/smbSong/onlineFail incompatible (4),
        //   secondLocal added -> added: 1, skipped: 5, failed: 0
        XCTAssertEqual(summary.local, QueueSelection.DestinationCounts(added: 1, skipped: 5, failed: 0))

        // Retained queue order in both destinations.
        XCTAssertEqual(service.added.first?.playlistId, "PLok")
        XCTAssertEqual(service.added.first?.videoIds, ["onlineNew", "onlineFail"])
        XCTAssertEqual(localPlaylists.playlist(id: localTarget.id)?.trackIDs, [localSong.videoId, secondLocal.videoId])
    }

    func testPartitionSeparatesCatalogueLocalDownloadedAddonAndNetworkTracks() {
        let online = CollectionsFixtures.song("ytOnline111", "Catalogue")
        let onlineDownloaded = CollectionsFixtures.song("ytDown11111", "Downloaded Catalogue")
        let downloadedFromDisk = Song(
            videoId: "ytDisk11111",
            title: "Disk Download",
            artist: "Artist",
            localUri: "file:///tmp/ytDisk11111.m4a"
        )
        let imported = Song(
            videoId: LocalMusicImporter.idPrefix + "hash1",
            title: "Imported",
            artist: "Artist",
            localUri: "file:///tmp/imported.m4a"
        )
        let addon = Song(videoId: "src:cfg-1::track-42", title: "Addon", artist: "Artist")
        let smb = Song(
            videoId: SmbConfig.idFor(host: "nas.local", share: "Music", path: "a.flac"),
            title: "SMB",
            artist: "Artist",
            localUri: "smb://nas.local/Music/a.flac"
        )

        let partition = QueueSelection.partition(
            [online, onlineDownloaded, downloadedFromDisk, imported, addon, smb],
            isDownloaded: { $0 == "ytDown11111" }
        )

        XCTAssertEqual(partition.online.map(\.videoId), ["ytOnline111", "ytDown11111"])
        XCTAssertEqual(partition.local.map(\.videoId), ["ytDown11111", "ytDisk11111", imported.videoId])
        XCTAssertEqual(partition.onlineIncompatibleCount, 4)
        XCTAssertEqual(partition.localIncompatibleCount, 3)
    }

    func testOccurrenceSelectionPreservesQueueOrderAcrossDuplicateVideoIds() {
        let now = Song(videoId: "now", title: "Now", artist: "A", queueTier: .context, queueEntryId: "e-now")
        let dupFirst = Song(
            videoId: "dup", title: "Dup", artist: "A", queueTier: .userQueue, queueEntryId: "e-dup-1")
        let mid = Song(videoId: "mid", title: "Mid", artist: "A", queueTier: .context, queueEntryId: "e-mid")
        let dupSecond = Song(
            videoId: "dup", title: "Dup", artist: "A", queueTier: .context, queueEntryId: "e-dup-2")

        let sections = QueueSections(queue: [now, dupFirst, mid, dupSecond], currentIndex: 0)
        let state = QueueSelectionState()
        state.enter()

        let userDup = sections.user[0]
        let contextDup = sections.context[1]
        // Toggle second duplicate before first duplicate.
        state.toggle(contextDup)
        state.toggle(userDup)

        let ordered = state.orderedRows(in: sections)
        XCTAssertEqual(ordered.map { $0.song.queueEntryId }, ["e-dup-1", "e-dup-2"])
        XCTAssertTrue(state.isSelected(userDup))
        XCTAssertTrue(state.isSelected(contextDup))

        // Unselected duplicate with the same videoId stays false.
        XCTAssertFalse(state.isSelected(sections.context[0]))

        // Reconciling drops entries no longer present in the queue.
        let narrowed = QueueSections(queue: [now, mid, dupSecond], currentIndex: 0)
        state.reconcile(with: narrowed)
        XCTAssertEqual(state.orderedRows(in: narrowed).map { $0.song.queueEntryId }, ["e-dup-2"])
    }

    func testCancellationLeavesOnlineAndLocalStoresUntouched() async throws {
        let library = makeTestDownloadLibrary(self)
        let dir = makeTemporaryDirectory(self)
        let file = try TestAudio.tone(seconds: 1.0, format: .m4a, in: dir, name: "Track")
        let imported = await LocalMusicImporter(library: library).importItems(at: [file])
        let localSong = try XCTUnwrap(imported.imported.first)
        let onlineSong = CollectionsFixtures.song("yt1", "Online")

        let service = FakeDownloadsService(library: library)
        let (model, context) = makeDownloadsTestModel(self, service: service)
        let targetLocal = try XCTUnwrap(service.localPlaylists.createPlaylist(title: "Offline Mix"))

        let fakeCollections = FakeCollectionsService()
        let targetOnline = UserPlaylist(playlistId: "PL1", title: "Online Mix", subtitle: "", thumbnailUrl: nil)
        fakeCollections.playlists = [targetOnline]
        let store = CollectionsStore(service: fakeCollections, likeState: model.likeState)
        CollectionsStore.install(store, for: model)

        // 1) Pre-cancelled save task writes nothing to either store.
        let gate = AppAsyncSignal()
        let cancelledTask = Task {
            await gate.wait()
            return await QueueSelection.save(
                songs: [onlineSong, localSong],
                toOnlinePlaylists: [targetOnline],
                localPlaylists: [targetLocal],
                collectionsStore: store,
                localPlaylistStore: service.localPlaylists,
                isDownloaded: { service.isDownloaded($0) },
                trackIDs: { service.trackIDs(for: $0) }
            )
        }
        cancelledTask.cancel()
        await gate.signal()
        _ = await cancelledTask.value

        XCTAssertTrue(fakeCollections.added.isEmpty)
        XCTAssertTrue(service.localPlaylists.playlist(id: targetLocal.id)?.trackIDs.isEmpty ?? false)

        // 2) Ticking rows in PlaylistPickerSheet and tapping Cancel writes nothing to either store.
        await enableAccessibilityTree()
        model.router.present(.queuePlaylistPicker([onlineSong, localSong]))
        let host = await host(
            PlaylistPickerSheet(songs: [onlineSong, localSong], showsLocalPlaylists: true),
            model: model, inNavigation: false, inScene: true, settle: 0.6
        )

        let localControl = await host.view.control(identifier: "picker.localPlaylist", label: "Offline Mix")
        let localRow = try XCTUnwrap(localControl, "offline playlist row missing: \(host.view.renderedLabels)")
        XCTAssertTrue(localRow.accessibilityActivate())
        let onlineControl = await host.view.control(identifier: "picker.playlist", label: "Online Mix")
        let onlineRow = try XCTUnwrap(onlineControl, "online playlist row missing: \(host.view.renderedLabels)")
        XCTAssertTrue(onlineRow.accessibilityActivate())

        // Nothing written before confirming.
        XCTAssertTrue(fakeCollections.added.isEmpty)
        XCTAssertTrue(context.service.localPlaylists.playlist(id: targetLocal.id)?.trackIDs.isEmpty ?? false)

        let cancelControl = await host.view.control(identifier: "picker.cancel", label: tr(.cancel))
        let cancelButton = try XCTUnwrap(cancelControl, "cancel button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(cancelButton.accessibilityActivate())
        await waitUntil("cancel closes sheet") { model.router.sheet == nil }
        XCTAssertTrue(fakeCollections.added.isEmpty)
        XCTAssertTrue(context.service.localPlaylists.playlist(id: targetLocal.id)?.trackIDs.isEmpty ?? false)
        XCTAssertEqual(store.queueSaveRevision, 0)
    }

    func testPlaylistPickerSheetMixedDestinationsReportsLocalAndOnlineCountsSeparately() async throws {
        await enableAccessibilityTree()
        let library = makeTestDownloadLibrary(self)
        let dir = makeTemporaryDirectory(self)
        let file = try TestAudio.tone(seconds: 1.0, format: .m4a, in: dir, name: "Local Tone")
        let imported = await LocalMusicImporter(library: library).importItems(at: [file])
        let localSong = try XCTUnwrap(imported.imported.first)
        let onlineA = CollectionsFixtures.song("ytA", "Online A")
        let onlineB = CollectionsFixtures.song("ytB", "Online B")
        let onlineC = CollectionsFixtures.song("ytC", "Online C")

        let downloadsService = FakeDownloadsService(library: library)
        let localMix = try XCTUnwrap(downloadsService.localPlaylists.createPlaylist(title: "Offline Mix"))
        let (model, _) = makeDownloadsTestModel(self, service: downloadsService)

        let fakeCollections = FakeCollectionsService()
        let onlineMix = UserPlaylist(playlistId: "PLmix", title: "Online Mix", subtitle: "", thumbnailUrl: nil)
        fakeCollections.playlists = [onlineMix]
        fakeCollections.allSongsById[onlineMix.browseId] = [onlineA]
        let store = CollectionsStore(service: fakeCollections, likeState: model.likeState)
        store.notify = { [weak model] message, symbol in
            model?.player.notice = QueueNotice(message: message, symbol: symbol)
        }
        CollectionsStore.install(store, for: model)

        let mixedSongs = [onlineA, localSong, onlineB, onlineC]
        model.router.present(.queuePlaylistPicker(mixedSongs))
        let host = await host(
            PlaylistPickerSheet(songs: mixedSongs, showsLocalPlaylists: true),
            model: model, inNavigation: false, inScene: true, settle: 0.6
        )

        let localControl = await host.view.control(identifier: "picker.localPlaylist", label: "Offline Mix")
        let localRow = try XCTUnwrap(localControl)
        XCTAssertTrue(localRow.accessibilityActivate())
        let onlineControl = await host.view.control(identifier: "picker.playlist", label: "Online Mix")
        let onlineRow = try XCTUnwrap(onlineControl)
        XCTAssertTrue(onlineRow.accessibilityActivate())

        let addControl = await host.view.control(identifier: "picker.add", label: tr(.addToPlaylistsCount(2)))
        let addButton = try XCTUnwrap(addControl, "add button missing: \(host.view.renderedLabels)")
        XCTAssertTrue(addButton.accessibilityActivate())

        let doneControl = await host.view.control(identifier: "picker.done", label: tr(.done))
        let doneButton = try XCTUnwrap(
            doneControl, "summary panel did not render: \(host.view.renderedLabels)")

        XCTAssertEqual(fakeCollections.added.first?.playlistId, "PLmix")
        XCTAssertEqual(fakeCollections.added.first?.videoIds, ["ytB", "ytC"])
        XCTAssertEqual(downloadsService.localPlaylists.playlist(id: localMix.id)?.trackIDs, [localSong.videoId])
        XCTAssertEqual(store.queueSaveRevision, 1)

        // Separate distinct counts: Local (1 added, 3 skipped, 0 failed) vs Online (2 added, 2 skipped, 0 failed).
        let labels = host.view.renderedLabels.joined(separator: " | ")
        XCTAssertTrue(labels.contains(tr(.offlinePlaylists)), "missing offline heading in \(labels)")
        XCTAssertTrue(labels.contains(tr(.onlinePlaylists)), "missing online heading in \(labels)")
        XCTAssertTrue(labels.contains(tr(.playlistSaveCounts(1, 3, 0))), "missing local counts in \(labels)")
        XCTAssertTrue(labels.contains(tr(.playlistSaveCounts(2, 2, 0))), "missing online counts in \(labels)")
        XCTAssertEqual(
            model.player.notice?.message,
            [
                tr(.playlistDestinationLocalSummary(1, 3, 0)),
                tr(.playlistDestinationOnlineSummary(2, 2, 0))
            ].joined(separator: "\n")
        )

        XCTAssertTrue(doneButton.accessibilityActivate())
        await waitUntil("done dismisses sheet") { model.router.sheet == nil }
    }

    func testSignedOutQueuePickerSavesToLocalFavoritesAndSkipsOnlineTracks() async throws {
        await enableAccessibilityTree()
        let library = makeTestDownloadLibrary(self)
        let dir = makeTemporaryDirectory(self)
        let file = try TestAudio.tone(seconds: 1.0, format: .m4a, in: dir, name: "Device Song")
        let imported = await LocalMusicImporter(library: library).importItems(at: [file])
        let localSong = try XCTUnwrap(imported.imported.first)
        let onlineSong = CollectionsFixtures.song("ytSignedOut", "Online Song")

        let downloadsService = FakeDownloadsService(library: library)
        let (model, _) = makeDownloadsTestModel(self, service: downloadsService)
        let fakeCollections = FakeCollectionsService()
        fakeCollections.isSignedIn = false
        let store = CollectionsStore(service: fakeCollections, likeState: model.likeState)
        CollectionsStore.install(store, for: model)

        let songs = [onlineSong, localSong]
        model.router.present(.queuePlaylistPicker(songs))
        let host = await host(
            PlaylistPickerSheet(songs: songs, showsLocalPlaylists: true),
            model: model, inNavigation: false, inScene: true, settle: 0.6
        )

        let favControl = await host.view.control(identifier: "picker.localPlaylist", label: tr(.localFavorites))
        let favRow = try XCTUnwrap(favControl, "Local Favorites missing: \(host.view.renderedLabels)")
        XCTAssertTrue(favRow.accessibilityActivate())

        let addControl = await host.view.control(identifier: "picker.add", label: tr(.addToPlaylistsCount(1)))
        let addButton = try XCTUnwrap(addControl)
        XCTAssertTrue(addButton.accessibilityActivate())

        let doneControl = await host.view.control(identifier: "picker.done", label: tr(.done))
        _ = try XCTUnwrap(doneControl, "summary did not render: \(host.view.renderedLabels)")

        XCTAssertEqual(downloadsService.localPlaylists.favorites.trackIDs, [localSong.videoId])
        XCTAssertTrue(fakeCollections.added.isEmpty)
        let labels = host.view.renderedLabels.joined(separator: " | ")
        XCTAssertTrue(labels.contains(tr(.playlistSaveCounts(1, 1, 0))), "missing signed-out counts in \(labels)")
        XCTAssertFalse(labels.contains(tr(.playlistSaveCounts(0, 0, 1))), "unexpected failure in \(labels)")
    }

    func testAddQueueSongsAndAddToPlaylistFetchAllSongsOnPartialPageAndFailOnTransientNetworkError() async throws {
        let service = FakeCollectionsService()
        let partial = UserPlaylist(playlistId: "PLpartial", title: "Partial", subtitle: "", thumbnailUrl: nil)
        let networkFail = UserPlaylist(playlistId: "PLnetfail", title: "Net Fail", subtitle: "", thumbnailUrl: nil)
        let page1Song = CollectionsFixtures.song("ytPage1", "Page 1")
        let page2Song = CollectionsFixtures.song("ytPage2", "Page 2")
        let freshSong = CollectionsFixtures.song("ytFresh", "Fresh")
        let localSong = Song(
            videoId: LocalMusicImporter.idPrefix + "local1",
            title: "Local",
            artist: "Artist",
            localUri: "file:///tmp/local1.m4a"
        )

        let enteredContinuation = expectation(description: "page 2 continuation in flight")
        service.songPages[partial.browseId] = .init(songs: [page1Song], continuation: "p2", owned: true)
        service.continuations["p2"] = .init(songs: [page2Song], continuation: nil)
        service.holdContinuationToken = "p2"
        service.continuationEntered = enteredContinuation
        service.allSongsById[partial.browseId] = [page1Song, page2Song]
        service.allSongsFailures = [networkFail.browseId]

        let (_, store, _) = makeCollectionsTestModel(self, service: service)

        // Open partial playlist so page 1 is loaded while fillIn is paused on page 2.
        let openTask = Task { await store.openPage(partial.browseId, seed: nil, type: .playlist) }
        await fulfillment(of: [enteredContinuation], timeout: 3)
        XCTAssertFalse(store.areAllPlaylistPagesLoaded(partial.browseId))

        let partialCounts = await store.addQueueSongs([page1Song, page2Song, freshSong], to: [partial])
        XCTAssertEqual(partialCounts, QueueSelection.DestinationCounts(added: 1, skipped: 2, failed: 0))
        XCTAssertTrue(service.calls.contains("all:\(partial.browseId)"))
        XCTAssertEqual(service.added.last?.playlistId, "PLpartial")
        XCTAssertEqual(service.added.last?.videoIds, ["ytFresh"], "page 2 song must be filtered out via allSongs")

        let addPartialDup = await store.addToPlaylist(partial, songs: [page2Song])
        XCTAssertEqual(addPartialDup, true)

        service.releaseContinuation()
        await openTask.value

        // Transient allSongs error must fail the playlist rather than blindly posting without duplicate filtering.
        let addsBeforeFail = service.added.count
        let failedCounts = await store.addQueueSongs([page1Song, localSong, freshSong], to: [networkFail])
        XCTAssertEqual(failedCounts, QueueSelection.DestinationCounts(added: 0, skipped: 1, failed: 2))
        XCTAssertEqual(service.added.count, addsBeforeFail)

        let addFailResult = await store.addToPlaylist(networkFail, songs: [page1Song])
        XCTAssertNil(addFailResult)
        XCTAssertEqual(service.added.count, addsBeforeFail)
    }
}
