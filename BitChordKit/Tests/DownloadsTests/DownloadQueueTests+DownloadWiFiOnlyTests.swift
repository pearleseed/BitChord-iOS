import BitChordCore
import BitChordTestSupport
import Foundation
import Observation
import XCTest

@testable import Downloads

/// The Wi-Fi-only setting: PORTING.md's "with Wi-Fi only on, downloads wait while on cellular".
@MainActor
final class DownloadWiFiOnlyTests: XCTestCase {
    /// Android's `wifi-only refuses metered connections and nothing else`, including the case that
    /// is easiest to get backwards: offline is not this setting's business.
    func testWifiOnlyRefusesMeteredConnectionsAndNothingElse() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), network: .cellular)
        harness.settings.wifiOnlyDownloads = true
        XCTAssertFalse(harness.manager.downloadsAllowed)

        harness.network.send(.wifi)
        await waitUntil { harness.manager.networkStatus == .wifi }
        XCTAssertTrue(harness.manager.downloadsAllowed)

        harness.network.send(.offline)
        await waitUntil { harness.manager.networkStatus == .offline }
        XCTAssertTrue(harness.manager.downloadsAllowed, "refusing offline would blame a Wi-Fi setting for an outage")

        let hotspot = NetworkStatus(interface: .wifi, isExpensive: true, isConstrained: false)
        harness.network.send(hotspot)
        await waitUntil { harness.manager.networkStatus == hotspot }
        XCTAssertFalse(harness.manager.downloadsAllowed, "a phone's hotspot is metered however it arrives")

        harness.settings.wifiOnlyDownloads = false
        harness.network.send(.cellular)
        await waitUntil { harness.manager.networkStatus == .cellular }
        XCTAssertTrue(harness.manager.downloadsAllowed)
    }

    /// A playlist that lists a track twice queues it once, and the notice counts it once.
    func testATrackListedTwiceIsCountedOnce() throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), network: .cellular)
        let outcome = harness.manager.download([song("twice"), song("twice")])
        XCTAssertEqual(outcome, DownloadRequestOutcome(queued: 1, waitingForWiFi: true))
    }

    /// Queued on cellular: it waits (not fails), says why, and starts itself on Wi-Fi.
    func testADownloadWaitsOnCellularAndStartsOnWifi() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), network: .cellular)
        harness.serveYouTube(pattern(1_500))
        let outcome = harness.manager.download([song("wait")])
        XCTAssertEqual(outcome, DownloadRequestOutcome(queued: 1, waitingForWiFi: true))

        for _ in 0..<16 { await Task.yield() }
        XCTAssertTrue(harness.stub.requests.isEmpty, "not a byte on cellular")
        XCTAssertTrue(harness.resolver.requests.isEmpty, "not even the lookup")
        XCTAssertEqual(harness.manager.active["wait"], .queued)
        XCTAssertTrue(harness.manager.isWaitingForWiFi)

        harness.network.send(.wifi)
        await waitUntil("the file") { harness.library.isDownloaded("wait") }
        await harness.manager.waitUntilIdle()
        XCTAssertFalse(harness.manager.isWaitingForWiFi)
        XCTAssertNotNil(harness.library.savedFileURL(for: "wait"))
    }

    /// Switching the setting off lets a waiting queue go on the connection in hand.
    func testTurningWifiOnlyOffReleasesAWaitingQueue() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), network: .cellular)
        harness.serveYouTube(pattern(1_500))
        harness.manager.enqueue(song("released"))
        for _ in 0..<16 { await Task.yield() }
        XCTAssertTrue(harness.manager.isWaitingForWiFi)

        harness.settings.wifiOnlyDownloads = false
        await waitUntil("the file") { harness.library.isDownloaded("released") }
        await harness.manager.waitUntilIdle()
        let request = try XCTUnwrap(harness.stub.requests.first { $0.url?.host() == youTubeHost })
        XCTAssertTrue(request.allowsExpensiveNetworkAccess)
    }

    /// Wi-Fi lost halfway: the transfer holds at its next range rather than failing, and carries on
    /// from there when Wi-Fi is back.
    func testLosingWifiMidDownloadPausesAtTheNextRangeInsteadOfFailing() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=0-999" { gate.wait() }
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("roam"))
        await waitUntil("the first range") { ranges(harness.stub).count == 1 }

        harness.network.send(.cellular)
        await waitUntil("the gate to see cellular") { !harness.manager.downloadsAllowed }
        gate.open()
        await waitUntil("the first range to land") { (fraction(harness.manager, "roam") ?? 0) > 0.3 }
        for _ in 0..<16 { await Task.yield() }

        XCTAssertEqual(ranges(harness.stub), ["bytes=0-999"], "nothing more on cellular")
        XCTAssertNotNil(fraction(harness.manager, "roam"), "still running, not failed")
        XCTAssertTrue(harness.manager.isWaitingForWiFi)
        XCTAssertEqual(
            harness.stub.requests.first?.allowsExpensiveNetworkAccess, false,
            "under Wi-Fi only every request is kept off expensive networks, even one the system runs on its own")

        harness.network.send(.wifi)
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(ranges(harness.stub), ["bytes=0-999", "bytes=1000-1999", "bytes=2000-2999"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(harness.library.savedFileURL(for: "roam"))), body)
    }
}

/// Background URLSession downloads outlive the process; the queue has to pick them back up.
@MainActor
final class DownloadRelaunchTests: XCTestCase {
    /// Under Wi-Fi only, a download resumed on cellular asks the lyric services nothing until
    /// Wi-Fi is back, the same as its bytes.
    func testAResumedDownloadLooksUpNoLyricsOnCellular() async throws {
        let body = pattern(3_000)
        let lookups = LookupCount()
        let harness = DownloadHarness(
            root: try makeTemporaryDirectory(), chunkBytes: 1_000,
            lyrics: { _ in
                lookups.add()
                return nil
            })
        harness.serveYouTube(body)
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=1000-1999" { gate.wait() }
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("lyrics"))
        await waitUntil("the second range to be in flight") { ranges(harness.stub).count == 2 }
        await waitUntil("the first lookup") { lookups.count == 1 }

        harness.terminate()
        harness.network.send(.cellular)
        harness.launch()
        for _ in 0..<16 { await Task.yield() }
        XCTAssertEqual(lookups.count, 1, "no lyric lookup on cellular")

        harness.network.send(.wifi)
        gate.open()
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(lookups.count, 2)
        XCTAssertNotNil(harness.library.savedFileURL(for: "lyrics"))
    }

    /// Killed mid-track: the next launch resumes at the last whole range, and a range that finished
    /// while nothing was running is collected from disk rather than fetched again.
    func testARelaunchResumesFromTheLastWholeRangeAndCollectsWhatLandedMeanwhile() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=1000-1999" { gate.wait() }
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("resume", title: "Resume"))
        await waitUntil("the second range to be in flight") { ranges(harness.stub).count == 2 }

        harness.terminate()
        // The transfer the dead process started finishes on its own.
        gate.open()
        let staging = harness.library.store.stagingDirectory
        await waitUntil("the orphaned range to be kept") {
            ((try? FileManager.default.contentsOfDirectory(atPath: staging.path(percentEncoded: false))) ?? []).contains
            { $0.hasSuffix(".json") }
        }
        XCTAssertEqual(harness.partFiles.count, 1, "the part file survives the process")

        harness.launch()
        XCTAssertEqual(harness.manager.active["resume"], .queued)
        XCTAssertEqual(harness.manager.session.item("resume")?.song.title, "Resume")
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(
            ranges(harness.stub), ["bytes=0-999", "bytes=1000-1999", "bytes=2000-2999"],
            "no range fetched twice, and none started over")
        XCTAssertEqual(harness.resolver.requests.count, 1, "the checkpoint carries the stream; no second lookup")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(harness.library.savedFileURL(for: "resume"))), body)
        XCTAssertTrue(harness.partFiles.isEmpty)
        let staged = try FileManager.default.contentsOfDirectory(atPath: staging.path(percentEncoded: false))
        XCTAssertTrue(staged.isEmpty, "\(staged)")
    }

    /// The part file is gone by the next launch (a restore from backup, a purge): the track is
    /// fetched again from the start, not saved with a hole where the lost bytes were.
    func testARelaunchWithoutThePartFileStartsTheTrackOver() async throws {
        let body = pattern(3_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=1000-1999" { gate.wait() }
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("lost", title: "Lost"))
        await waitUntil("the second range to be in flight") { ranges(harness.stub).count == 2 }

        harness.terminate()
        let tracks = harness.library.store.tracksDirectory
        for part in harness.partFiles {
            try FileManager.default.removeItem(at: tracks.appending(path: part, directoryHint: .notDirectory))
        }
        gate.open()
        let staging = harness.library.store.stagingDirectory
        await waitUntil("the orphaned range to be kept") {
            ((try? FileManager.default.contentsOfDirectory(atPath: staging.path(percentEncoded: false))) ?? []).contains
            { $0.hasSuffix(".json") }
        }

        harness.launch()
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(harness.library.savedFileURL(for: "lost"))), body)
    }

    /// Tracks that were still waiting their turn are queued again after a relaunch, in order.
    func testQueuedTracksSurviveARelaunch() async throws {
        let body = pattern(1_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), workers: 1)
        harness.serveYouTube(body)
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            gate.wait()
            return try rangeResponder(body)(request)
        }
        for id in ["q1", "q2", "q3"] { harness.manager.enqueue(song(id)) }
        await waitUntil("the first transfer") { !ranges(harness.stub).isEmpty }
        harness.terminate()
        gate.open()

        harness.launch()
        XCTAssertEqual(harness.manager.session.state.items.map(\.videoId), ["q1", "q2", "q3"])
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(harness.library.songs().map(\.videoId), ["q1", "q2", "q3"])
    }

    /// A cancelled job leaves nothing a relaunch would resume.
    func testACancelledDownloadIsNotResumedAfterARelaunch() async throws {
        let body = pattern(2_000)
        let harness = DownloadHarness(root: try makeTemporaryDirectory(), chunkBytes: 1_000)
        harness.serveYouTube(body)
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range") == "bytes=1000-1999" { gate.wait() }
            return try rangeResponder(body)(request)
        }
        harness.manager.enqueue(song("gone"))
        await waitUntil { ranges(harness.stub).count == 2 }
        harness.manager.cancel("gone")
        gate.open()
        await harness.manager.waitUntilIdle()
        await harness.manager.flushPersistence()

        harness.launch()
        await harness.manager.waitUntilIdle()
        XCTAssertNil(harness.manager.active["gone"])
        XCTAssertTrue(harness.manager.session.state.items.isEmpty)
        XCTAssertNil(harness.library.savedFileURL(for: "gone"))
    }
}

/// "Download all" for an album or playlist.
@MainActor
final class DownloadAllTests: XCTestCase {
    func testDownloadAllSkipsWhatIsSavedOrQueuedAndRecordsTheRelease() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_200))
        harness.serveArtwork()
        harness.manager.enqueue(song("t1", title: "One"))
        await harness.manager.waitUntilIdle()

        let cover = "https://lh3.googleusercontent.com/album=w544-h544"
        let target = DownloadTarget(id: "MPREb_album", title: "The Album", subtitle: "Artist", thumbnailUrl: cover)
        // A track that is already waiting its turn when the release is asked for.
        harness.manager.enqueue(song("t4", title: "Four"))
        let tracks = [
            song("t1", title: "One"), song("t2", title: "Two"), song("t3", title: "Three"), song("t4", title: "Four")
        ]
        let outcome = harness.manager.download(tracks, as: target)
        XCTAssertEqual(outcome, DownloadRequestOutcome(queued: 2, alreadyDownloaded: 1, alreadyQueued: 1))
        XCTAssertEqual(harness.library.requested["MPREb_album"], ["t2", "t3"])
        XCTAssertEqual(harness.manager.session.item("t2")?.from, "The Album")
        await harness.manager.waitUntilIdle()

        XCTAssertEqual(harness.library.collectionSongs("MPREb_album").map(\.videoId), ["t1", "t2", "t3", "t4"])
        // An album page's rows carry no artwork; the release's cover is stamped on the way in.
        XCTAssertEqual(harness.library.records["t2"]?.thumbnailUrl, cover)
        XCTAssertNotNil(harness.library.records["t2"]?.artworkPath)
        await waitUntil("the release cover to be cached") {
            harness.library.collections["MPREb_album"]?.artworkPath != nil
        }
        let collection = try XCTUnwrap(harness.library.collectionsAmong(harness.library.songs()).first)
        XCTAssertEqual(collection.songs.count, 4)
        XCTAssertTrue(try XCTUnwrap(collection.thumbnailUrl).hasPrefix("file://"), "the release draws offline")

        let albums = LocalLibraryListing.albums(
            in: harness.library.songs(), collections: harness.library.collectionsAmong(harness.library.songs()))
        XCTAssertEqual(albums.map(\.title), ["The Album"])
        XCTAssertTrue(albums[0].asked)
    }

    /// A playlist downloaded whole gets its own card on the On Device shelf once a track lands.
    func testADownloadedPlaylistGetsACardOnceATrackIsSaved() async throws {
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_000))
        let target = DownloadTarget(id: "VLPL123", title: "Road Trip", playlist: true)
        harness.manager.download([song("p1"), song("p2")], as: target)
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(harness.library.savedPlaylists().map(\.id), ["VLPL123"])
        XCTAssertEqual(DownloadLibrary.recordId(of: DownloadLibrary.pageId(for: "VLPL123")), "VLPL123")
        XCTAssertEqual(harness.library.collectionSongs("VLPL123").map(\.videoId), ["p1", "p2"])
    }

    /// The Library page asks for the shelf on every pass of its body, so the answer is kept until the
    /// record changes. A change still shows up the next time it is asked, and a page drawing
    /// the kept answer still hears of it.
    func testTheOnDeviceShelfFollowsTheRecordOnceItHasBeenRead() async throws {
        final class Watch: @unchecked Sendable { var fired = false }
        let harness = DownloadHarness(root: try makeTemporaryDirectory())
        harness.serveYouTube(pattern(1_000))
        XCTAssertTrue(harness.library.savedPlaylists().isEmpty)
        harness.manager.download(
            [song("p1"), song("p2")], as: DownloadTarget(id: "VLPL123", title: "Road Trip", playlist: true))
        await harness.manager.waitUntilIdle()
        XCTAssertEqual(harness.library.savedPlaylists().map(\.id), ["VLPL123"])

        let watch = Watch()
        withObservationTracking {
            _ = harness.library.savedPlaylists()
        } onChange: {
            watch.fired = true
        }
        _ = harness.library.deleteCollection("VLPL123")
        XCTAssertTrue(watch.fired, "the kept answer still registers the record")
        XCTAssertTrue(harness.library.savedPlaylists().isEmpty)
    }
}
