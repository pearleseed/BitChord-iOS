import BitChordCore
import BitChordTestSupport
import Darwin
import XCTest

@testable import PlaybackQueue

/// Tests for `QueueWindowPlan`, repeat-cycle occurrence identity, legacy snapshot migration,
/// second-duplicate restart restoration, and the 10,000-entry release benchmark.
@MainActor
final class QueueWindowPlanTests: XCTestCase {

    private static let entryCount = 10_000
    private static let distinctVideoCount = 2_500
    private static let selectedIndex = 5_000
    private static let benchmarkRuns = 10

    // MARK: - Window Planning & Repeat Cycles

    func testMiddleOfLargeAlbum() {
        XCTAssertEqual(QueueWindowPlan.contextRange(count: 10000, selected: 5000), 4975..<5026)
        XCTAssertEqual(QueueWindowPlan.contextRange(count: 0, selected: 0), 0..<0)
        XCTAssertEqual(QueueWindowPlan.contextRange(count: 100, selected: -3), 0..<26)
        XCTAssertEqual(QueueWindowPlan.contextRange(count: 100, selected: 99), 74..<100)
        XCTAssertEqual(QueueWindowPlan.contextRange(count: 10, selected: 4), 0..<10)
    }

    func testRepeatCycleKeepsDuplicateOccurrencesDistinct() {
        let canonical = [
            testSong("dup", entryId: "e-dup-1"),
            testSong("mid", entryId: "e-mid"),
            testSong("dup", entryId: "e-dup-2"),
            testSong("end", entryId: "e-end")
        ]
        let window = QueueWindowPlan.makeWindow(canonical: canonical, selected: 2, repeatAll: true)
        let entryIds = window.activeEntries.compactMap(\.queueEntryId)
        XCTAssertEqual(entryIds.count, window.activeEntries.count)
        XCTAssertEqual(Set(entryIds).count, entryIds.count, "all entries across repeat cycles have distinct ids")

        // Cycle 0 second duplicate vs Cycle 0 first duplicate vs Cycle 1 occurrences.
        XCTAssertEqual(window.activeEntries[2].videoId, "dup")
        XCTAssertEqual(window.activeEntries[2].queueEntryId, "e-dup-2")
        XCTAssertEqual(window.activeEntries[4].videoId, "dup")
        XCTAssertEqual(window.activeEntries[4].queueEntryId, "e-dup-1#cycle-1")
        XCTAssertEqual(window.activeEntries[6].videoId, "dup")
        XCTAssertEqual(window.activeEntries[6].queueEntryId, "e-dup-2#cycle-1")

        // Live controller rotation under repeat-all preserves distinct duplicate ids as well.
        let controller = PlaybackQueueController(settings: makeSettings())
        let source = QueueSource(title: "Dupes", type: .browse, id: "VL_DUP")
        let songs = (0..<30).map { index in
            testSong(index == 0 || index == 2 ? "dup" : "t-\(index)")
        }
        controller.playFrom(songs, index: 0, source: source)
        let firstDupId = controller.state.songs[0].queueEntryId
        let secondDupId = controller.state.songs[2].queueEntryId
        XCTAssertNotNil(firstDupId)
        XCTAssertNotEqual(firstDupId, secondDupId)

        controller.setRepeatMode(.all)
        for _ in 0..<28 {
            controller.trackDidFinish()
        }
        let rotatedIds = controller.state.songs.compactMap(\.queueEntryId)
        XCTAssertEqual(Set(rotatedIds).count, controller.state.songs.count)
        XCTAssertTrue(rotatedIds.contains(try XCTUnwrap(firstDupId)))
        XCTAssertTrue(rotatedIds.contains(try XCTUnwrap(secondDupId)))
    }

    func testRefillThresholdHistoryLimitAndTierPreservation() {
        XCTAssertEqual(QueueWindowPlan.historyLimit, 25)
        XCTAssertEqual(QueueWindowPlan.aheadTarget, 25)
        XCTAssertEqual(QueueWindowPlan.refillThreshold, 12)
        XCTAssertEqual(QueueWindowPlan.refillCount(contextAheadCount: 12), 0)
        XCTAssertEqual(QueueWindowPlan.refillCount(contextAheadCount: 11), 14)

        let canonical = (0..<200).map { testSong("c-\($0)", entryId: "ec-\($0)") }
        let userQueue = [
            testSong("u-1", tier: .userQueue, entryId: "eu-1"),
            testSong("u-2", tier: .userQueue, entryId: "eu-2")
        ]
        let autoplay = [
            testSong("a-1", tier: .autoplay, entryId: "ea-1"),
            testSong("a-2", tier: .autoplay, entryId: "ea-2")
        ]

        var window = QueueWindowPlan.makeWindow(
            canonical: canonical,
            selected: 50,
            userQueue: userQueue,
            autoplay: autoplay,
            repeatAll: false
        )
        XCTAssertEqual(window.currentIndex, 25)
        XCTAssertEqual(window.activeEntries.filter { $0.queueTier == .userQueue }.map(\.videoId), ["u-1", "u-2"])
        XCTAssertEqual(window.activeEntries.filter { $0.queueTier == .autoplay }.map(\.videoId), ["a-1", "a-2"])
        XCTAssertEqual(window.activeEntries[25].videoId, "c-50")
        XCTAssertEqual(window.nextCanonicalIndex, 76)

        // Advance past userQueue (2) + 13 context entries -> 12 context tracks remain ahead (no refill yet).
        window.currentIndex += 15
        let beforeThreshold = QueueWindowPlan.refill(window, repeatAll: false)
        XCTAssertEqual(beforeThreshold.currentIndex, 25, "history remains capped at 25")
        XCTAssertEqual(beforeThreshold.nextCanonicalIndex, 76, "12 ahead does not trigger refill")

        // Advance 1 more -> 11 context tracks remain ahead (< 12) -> refills up to 25 ahead.
        var atThreshold = beforeThreshold
        atThreshold.currentIndex += 1
        let refilled = QueueWindowPlan.refill(atThreshold, repeatAll: false)
        XCTAssertEqual(refilled.currentIndex, 25, "history trimmed back to 25")
        XCTAssertEqual(refilled.nextCanonicalIndex, 90, "pulled 14 more context items (76..<90)")
        let upcoming = refilled.activeEntries[(refilled.currentIndex + 1)...]
        XCTAssertEqual(upcoming.filter { $0.queueTier == .context }.count, 25)
        XCTAssertEqual(upcoming.filter { $0.queueTier == .autoplay }.map(\.videoId), ["a-1", "a-2"])
        XCTAssertEqual(
            upcoming.prefix(25).last?.videoId, "c-89", "context refills ahead of autoplay without disturbing it"
        )
    }

    // MARK: - Duplicate Restart & Legacy Snapshot Migration

    func testRestartAtSecondDuplicateOccurrenceRestoresExactOccurrenceAndPosition() throws {
        let directory = try makeTemporaryDirectory()
        let source = QueueSource(title: "Album", type: .browse, id: "MPRE_DUP")
        let tracks = [
            testSong("dup"),
            testSong("mid"),
            testSong("dup"),
            testSong("tail")
        ]

        let expectedEntryId: String
        do {
            let controller = PlaybackQueueController(
                settings: makeSettings(),
                lastPlayed: LastPlayedStore(store: JSONFileStore(directory: directory))
            )
            controller.playFrom(tracks, index: 2, source: source)
            XCTAssertEqual(controller.state.currentIndex, 2)
            XCTAssertEqual(controller.state.currentSong?.videoId, "dup")
            expectedEntryId = try XCTUnwrap(controller.state.currentSong?.queueEntryId)
            XCTAssertNotEqual(expectedEntryId, controller.state.songs[0].queueEntryId)

            controller.recordPlayhead(positionMs: 47_500, isPlaying: true)
            controller.flushPersistence()
        }

        // Verify relaunch restores the exact second occurrence and position.
        let relaunched = PlaybackQueueController(
            settings: makeSettings(),
            lastPlayed: LastPlayedStore(store: JSONFileStore(directory: directory))
        )
        let recorder = ItemChangeRecorder()
        recorder.attach(to: relaunched)
        XCTAssertTrue(relaunched.restore())
        XCTAssertEqual(relaunched.state.currentIndex, 2)
        XCTAssertEqual(relaunched.state.currentSong?.videoId, "dup")
        XCTAssertEqual(relaunched.state.currentSong?.queueEntryId, expectedEntryId)
        XCTAssertEqual(recorder.last?.index, 2)
        XCTAssertEqual(recorder.last?.song?.queueEntryId, expectedEntryId)
        XCTAssertEqual(recorder.last?.startPositionMs, 47_500)
        XCTAssertEqual(recorder.last?.reason, .restored)
        XCTAssertEqual(recorder.last?.playback, .pause)
    }

    func testLegacyLastPlayedSnapshotMigration() throws {
        // 1. Legacy inline index/positionMs in queue file, missing state file and missing queueEntryIds.
        do {
            let directory = try makeTemporaryDirectory()
            let inlineLegacyJSON = """
                {
                  "tracks": [
                    {"videoId":"dup","title":"Dup","artist":"Artist","queueTier":"CONTEXT"},
                    {"videoId":"mid","title":"Mid","artist":"Artist","queueTier":"CONTEXT"},
                    {"videoId":"dup","title":"Dup","artist":"Artist","queueTier":"CONTEXT"},
                    {"videoId":"queued","title":"Queued","artist":"Artist","queueTier":"USER_QUEUE"},
                    {"videoId":"end","title":"End","artist":"Artist","queueTier":"AUTOPLAY"}
                  ],
                  "index": 2,
                  "positionMs": 61500
                }
                """
            try Data(inlineLegacyJSON.utf8).write(to: directory.appending(path: LastPlayedStore.queueFile))

            let store = LastPlayedStore(store: JSONFileStore(directory: directory))
            let snapshot = try XCTUnwrap(store.load())
            XCTAssertEqual(snapshot.index, 2)
            XCTAssertEqual(snapshot.positionMs, 61_500)
            let ids = snapshot.songs.compactMap(\.queueEntryId)
            XCTAssertEqual(ids.count, 5)
            XCTAssertEqual(Set(ids).count, 5, "duplicates get distinct entry ids during migration")
            XCTAssertEqual(snapshot.currentEntryId, snapshot.songs[2].queueEntryId)
            XCTAssertEqual(snapshot.songs.map(\.queueTier), [.context, .context, .context, .userQueue, .autoplay])

            let controller = PlaybackQueueController(settings: makeSettings(), lastPlayed: store)
            controller.shuffler = { Array($0.reversed()) }
            XCTAssertTrue(controller.restore())
            XCTAssertEqual(controller.state.currentIndex, 2)
            XCTAssertEqual(controller.state.songs.map(\.queueEntryId), ids)

            // Migrated duplicate ids survive shuffle + unshuffle intact.
            controller.toggleShuffle()
            controller.toggleShuffle()
            XCTAssertEqual(controller.state.songs.map(\.queueEntryId), ids)
        }

        // 2. Legacy state file without currentEntryId + queue tracks without queueEntryIds.
        do {
            let directory = try makeTemporaryDirectory()
            let queueJSON = """
                {
                  "tracks": [
                    {"videoId":"dup","title":"Dup","artist":"Artist"},
                    {"videoId":"mid","title":"Mid","artist":"Artist"},
                    {"videoId":"dup","title":"Dup","artist":"Artist"}
                  ]
                }
                """
            let stateJSON = #"{"index":2,"positionMs":19250}"#
            try Data(queueJSON.utf8).write(to: directory.appending(path: LastPlayedStore.queueFile))
            try Data(stateJSON.utf8).write(to: directory.appending(path: LastPlayedStore.stateFile))

            let snapshot = try XCTUnwrap(LastPlayedStore(store: JSONFileStore(directory: directory)).load())
            XCTAssertEqual(snapshot.index, 2)
            XCTAssertEqual(snapshot.positionMs, 19_250)
            XCTAssertEqual(Set(snapshot.songs.compactMap(\.queueEntryId)).count, 3)
            XCTAssertEqual(snapshot.currentEntryId, snapshot.songs[2].queueEntryId)
        }

        // 3. currentEntryId resolves exact duplicate occurrence even when index points to an earlier duplicate.
        do {
            let directory = try makeTemporaryDirectory()
            let queueJSON = """
                {
                  "tracks": [
                    {"videoId":"dup","title":"Dup","artist":"Artist","queueEntryId":"entry-first"},
                    {"videoId":"mid","title":"Mid","artist":"Artist","queueEntryId":"entry-mid"},
                    {"videoId":"dup","title":"Dup","artist":"Artist","queueEntryId":"entry-second"}
                  ]
                }
                """
            let stateJSON = #"{"index":0,"positionMs":33000,"currentEntryId":"entry-second"}"#
            try Data(queueJSON.utf8).write(to: directory.appending(path: LastPlayedStore.queueFile))
            try Data(stateJSON.utf8).write(to: directory.appending(path: LastPlayedStore.stateFile))

            let snapshot = try XCTUnwrap(LastPlayedStore(store: JSONFileStore(directory: directory)).load())
            XCTAssertEqual(snapshot.index, 2)
            XCTAssertEqual(snapshot.positionMs, 33_000)
            XCTAssertEqual(snapshot.currentEntryId, "entry-second")
        }
    }

    // MARK: - 10,000-Entry Release Benchmark

    private struct MemorySample {
        var residentBytes: UInt64
        var residentMaxBytes: UInt64
    }

    private struct RunMetrics {
        var run: Int
        var playFrom5000Ms: Double
        var playSongs5000Ms: Double
        var setItems5000Ms: Double
        var shuffleToggle5000Ms: Double
        var shuffleToggle0Ms: Double
        var editReorderJumpSec5000Ms: Double
        var editReorderJumpSec0Ms: Double
        var repeatAllTrimStepMs: Double
        var saveQueueFlushMs: Double
        var activeCountAt5000: Int
        var activeCountAt0: Int
        var peakResidentBytes: UInt64
        var peakResidentDeltaBytes: Int64
        var taskResidentMaxBytes: UInt64
    }

    private static func memorySample() -> MemorySample {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPointer, &count)
            }
        }
        guard status == KERN_SUCCESS else { return MemorySample(residentBytes: 0, residentMaxBytes: 0) }
        return MemorySample(residentBytes: info.resident_size, residentMaxBytes: info.resident_size_max)
    }

    private static func elapsedMs(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let elapsed = start.duration(to: ContinuousClock.now)
        return Double(elapsed.components.seconds) * 1_000.0 + Double(elapsed.components.attoseconds) / 1e15
    }

    private func makeFixture() -> [Song] {
        (0..<Self.entryCount).map { index in
            let dupId = "vid-\(index % Self.distinctVideoCount)"
            return Song(
                videoId: dupId,
                title: "Song \(index)",
                artist: "Artist \(index % 250)",
                albumName: "Mega Playlist",
                queueTier: .context,
                playbackSource: "Mega Playlist",
                playbackSourceType: .browse,
                playbackSourceId: "VL_MEGA"
            )
        }
    }

    func testRelease10000EntryBenchmarkWithDuplicatesAndShuffle() throws {
        let fixture = makeFixture()
        let source = QueueSource(title: "Mega Playlist", type: .browse, id: "VL_MEGA")
        let rootDir = try makeTemporaryDirectory()
        var runs: [RunMetrics] = []
        runs.reserveCapacity(Self.benchmarkRuns)

        do {
            let warmup = PlaybackQueueController(settings: makeSettings())
            warmup.shuffler = { Array($0.reversed()) }
            warmup.playFrom(fixture, index: Self.selectedIndex, source: source)
            warmup.toggleShuffle()
            warmup.toggleShuffle()
            _ = warmup.state.sections
        }

        for run in 1...Self.benchmarkRuns {
            let baseline = Self.memorySample()
            var peakResident = baseline.residentBytes
            func recordPeak() {
                let sample = Self.memorySample()
                if sample.residentBytes > peakResident { peakResident = sample.residentBytes }
            }

            let runDir = rootDir.appending(path: "run-\(run)")
            try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
            let store = LastPlayedStore(store: JSONFileStore(directory: runDir))

            let playFromController = PlaybackQueueController(settings: makeSettings())
            let playFrom5000Ms = Self.elapsedMs {
                playFromController.playFrom(fixture, index: Self.selectedIndex, source: source)
            }
            recordPeak()
            XCTAssertEqual(playFromController.state.currentSong?.videoId, "vid-0")

            let playController = PlaybackQueueController(settings: makeSettings())
            let playSongs5000Ms = Self.elapsedMs {
                playController.playSongs(fixture, startIndex: Self.selectedIndex)
            }
            recordPeak()
            let activeCount5000 = playController.state.songs.count
            XCTAssertEqual(playController.state.currentSong?.videoId, "vid-0")

            let setController = PlaybackQueueController(settings: makeSettings(), lastPlayed: store)
            setController.shuffler = { Array($0.reversed()) }
            let setItems5000Ms = Self.elapsedMs {
                setController.setItems(fixture, startIndex: Self.selectedIndex)
            }
            recordPeak()

            let shuffle5000Ms = Self.elapsedMs {
                setController.toggleShuffle()
                setController.toggleShuffle()
            }
            recordPeak()

            let edit5000Ms = Self.elapsedMs {
                setController.playNext(testSong("manual-next"))
                let userIdx = setController.state.currentIndex + 1
                setController.moveInQueue(from: userIdx, to: userIdx + 1)
                let contextIdx = setController.state.currentIndex + 3
                setController.moveInQueue(from: contextIdx, to: contextIdx + 5)
                setController.removeFromQueue(at: contextIdx + 2)
                setController.jump(to: setController.state.currentIndex + 2)
                let sections = setController.state.sections
                XCTAssertFalse(sections.context.isEmpty)
            }
            recordPeak()

            let saveMs = Self.elapsedMs {
                setController.saveQueueSnapshot()
                store.flush()
            }
            recordPeak()

            let fullController = PlaybackQueueController(settings: makeSettings())
            fullController.shuffler = { Array($0.reversed()) }
            fullController.setItems(fixture, startIndex: 0)
            let activeCount0 = fullController.state.songs.count
            recordPeak()

            let shuffle0Ms = Self.elapsedMs {
                fullController.toggleShuffle()
                fullController.toggleShuffle()
            }
            recordPeak()

            let edit0Ms = Self.elapsedMs {
                fullController.playNext(testSong("manual-next-0"))
                let contextIdx = fullController.state.currentIndex + 3
                fullController.moveInQueue(from: contextIdx, to: contextIdx + 5)
                fullController.removeFromQueue(at: contextIdx + 2)
                fullController.jump(to: fullController.state.currentIndex + 2)
                let sections = fullController.state.sections
                XCTAssertFalse(sections.context.isEmpty)
            }
            recordPeak()

            let repeatController = PlaybackQueueController(settings: makeSettings())
            repeatController.setItems(fixture, startIndex: QueueHistory.maxEntries)
            repeatController.setRepeatMode(.all)
            let repeatAllTrimStepMs = Self.elapsedMs {
                repeatController.trackDidFinish()
                repeatController.trackDidFinish()
            }
            recordPeak()

            let endSample = Self.memorySample()
            if endSample.residentBytes > peakResident { peakResident = endSample.residentBytes }

            runs.append(
                RunMetrics(
                    run: run,
                    playFrom5000Ms: playFrom5000Ms,
                    playSongs5000Ms: playSongs5000Ms,
                    setItems5000Ms: setItems5000Ms,
                    shuffleToggle5000Ms: shuffle5000Ms,
                    shuffleToggle0Ms: shuffle0Ms,
                    editReorderJumpSec5000Ms: edit5000Ms,
                    editReorderJumpSec0Ms: edit0Ms,
                    repeatAllTrimStepMs: repeatAllTrimStepMs,
                    saveQueueFlushMs: saveMs,
                    activeCountAt5000: activeCount5000,
                    activeCountAt0: activeCount0,
                    peakResidentBytes: peakResident,
                    peakResidentDeltaBytes: Int64(peakResident) - Int64(baseline.residentBytes),
                    taskResidentMaxBytes: endSample.residentMaxBytes
                ))
        }

        func format(_ value: Double) -> String { String(format: "%.3f", value) }
        func mb(_ bytes: UInt64) -> String { String(format: "%.2f", Double(bytes) / (1024 * 1024)) }
        func deltaMb(_ bytes: Int64) -> String { String(format: "%+.2f", Double(bytes) / (1024 * 1024)) }

        print("BENCHMARK_RELEASE_START")
        print(
            "run | playFrom5000_ms | playSongs5000_ms | setItems5000_ms | shuffle5000_ms | shuffle0_ms | editSec5000_ms | editSec0_ms | repeatTrim_ms | saveFlush_ms | active5000 | active0 | peakRSS_MB | deltaRSS_MB | taskMaxRSS_MB"
        )
        for m in runs {
            print(
                "\(m.run) | \(format(m.playFrom5000Ms)) | \(format(m.playSongs5000Ms)) | \(format(m.setItems5000Ms)) | \(format(m.shuffleToggle5000Ms)) | \(format(m.shuffleToggle0Ms)) | \(format(m.editReorderJumpSec5000Ms)) | \(format(m.editReorderJumpSec0Ms)) | \(format(m.repeatAllTrimStepMs)) | \(format(m.saveQueueFlushMs)) | \(m.activeCountAt5000) | \(m.activeCountAt0) | \(mb(m.peakResidentBytes)) | \(deltaMb(m.peakResidentDeltaBytes)) | \(mb(m.taskResidentMaxBytes))"
            )
        }

        func summarize(_ name: String, _ values: [Double]) {
            let sorted = values.sorted()
            let mean = values.reduce(0, +) / Double(values.count)
            let median = sorted[sorted.count / 2]
            print(
                "SUMMARY \(name): min=\(format(sorted.first ?? 0)) median=\(format(median)) mean=\(format(mean)) max=\(format(sorted.last ?? 0))"
            )
        }
        summarize("playFrom5000_ms", runs.map(\.playFrom5000Ms))
        summarize("playSongs5000_ms", runs.map(\.playSongs5000Ms))
        summarize("setItems5000_ms", runs.map(\.setItems5000Ms))
        summarize("shuffle5000_ms", runs.map(\.shuffleToggle5000Ms))
        summarize("shuffle0_ms", runs.map(\.shuffleToggle0Ms))
        summarize("editSec5000_ms", runs.map(\.editReorderJumpSec5000Ms))
        summarize("editSec0_ms", runs.map(\.editReorderJumpSec0Ms))
        summarize("repeatTrim_ms", runs.map(\.repeatAllTrimStepMs))
        summarize("saveFlush_ms", runs.map(\.saveQueueFlushMs))
        summarize("peakRSS_MB", runs.map { Double($0.peakResidentBytes) / (1024 * 1024) })
        summarize("taskMaxRSS_MB", runs.map { Double($0.taskResidentMaxBytes) / (1024 * 1024) })
        print("BENCHMARK_RELEASE_END")
    }
}
