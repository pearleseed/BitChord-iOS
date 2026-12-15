import XCTest

@testable import Automix

final class AnalysisModelPolicyTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = try SyntheticAudio.temporaryDirectory(for: self)
    }

    private func makeMockBundle(named name: String, weights: Data, metadata: String = "{\"v\":1}") throws -> URL {
        let root = directory.appendingPathComponent(name, isDirectory: true)
        let weightsDir = root.appendingPathComponent("weights", isDirectory: true)
        try FileManager.default.createDirectory(at: weightsDir, withIntermediateDirectories: true)
        try Data(metadata.utf8).write(to: root.appendingPathComponent("metadata.json"))
        try weights.write(to: weightsDir.appendingPathComponent("weight.bin"))
        return root
    }

    // MARK: - Policy & Plain Crossfade Fallback

    func testCorruptModel() {
        XCTAssertEqual(AnalysisModelPolicy.canAnalyze(available: true, digestMatches: false), false)
    }

    func testInvalidAssetsPreservePlainCrossfade() {
        XCTAssertFalse(AnalysisModelPolicy.canAnalyze(available: false, digestMatches: true))
        XCTAssertFalse(AnalysisModelPolicy.canAnalyze(available: false, digestMatches: false))
        XCTAssertTrue(AnalysisModelPolicy.canAnalyze(available: true, digestMatches: true))

        let outgoing = TransitionTrackInfo(id: "out", durationMs: 210_000, title: "Track A", artist: "Artist")
        let incoming = TransitionTrackInfo(id: "in", durationMs: 200_000, title: "Track B", artist: "Artist")
        let allowAnalysis = AnalysisModelPolicy.canAnalyze(available: true, digestMatches: false)
        let current = allowAnalysis ? AnalysisFixtures.track(id: "out") : TrackAnalysis(trackId: "out")
        let next = allowAnalysis ? AnalysisFixtures.track(id: "in") : TrackAnalysis(trackId: "in")

        let plan = TransitionPlanner.plan(
            analysis: current,
            nextAnalysis: next,
            currentTrack: outgoing,
            nextTrack: incoming,
            currentTime: 30,
            duration: 210,
            fadeSeconds: 6,
            mode: .smart
        )

        XCTAssertFalse(plan.blocked)
        XCTAssertEqual(plan.transitionStyle, .equalPower)
        XCTAssertFalse(plan.isRealMix)
        XCTAssertEqual(plan.fadeSeconds, 6, accuracy: 0.01)
        XCTAssertEqual(plan.transitionStart, 204, accuracy: 0.01)
        XCTAssertEqual(plan.incomingCueTime, 0)
        XCTAssertEqual(plan.incomingPlaybackRate, 1)
    }

    // MARK: - Digest Verification

    func testDeterministicBundleDigestDetectsCorruption() throws {
        let bundleA = try makeMockBundle(named: "ModelA.mlmodelc", weights: Data([1, 2, 3, 4, 5, 6]))
        let bundleB = try makeMockBundle(named: "ModelB.mlmodelc", weights: Data([1, 2, 3, 4, 5, 6]))

        let digestA = try AnalysisModelPolicy.sha256Hex(of: bundleA)
        let digestB = try AnalysisModelPolicy.sha256Hex(of: bundleB)
        XCTAssertEqual(digestA.count, 64)
        XCTAssertEqual(digestA, digestB, "identical bundle contents produce the same digest")
        XCTAssertTrue(AnalysisModelPolicy.verifyDigest(at: bundleA, expectedSHA256: digestA.uppercased()))
        XCTAssertFalse(AnalysisModelPolicy.verifyDigest(at: bundleA, expectedSHA256: ""))
        XCTAssertFalse(
            AnalysisModelPolicy.verifyDigest(
                at: directory.appendingPathComponent("missing.mlmodelc"), expectedSHA256: digestA))

        // Flip a single byte inside weight.bin -> digest must fail.
        let weightURL = bundleA.appendingPathComponent("weights/weight.bin")
        try Data([1, 2, 3, 9, 5, 6]).write(to: weightURL)
        XCTAssertFalse(AnalysisModelPolicy.verifyDigest(at: bundleA, expectedSHA256: digestA))

        // Empty directories are rejected as invalid bundles.
        let emptyDir = directory.appendingPathComponent("Empty.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        XCTAssertThrowsError(try AnalysisModelPolicy.sha256Hex(of: emptyDir))
    }

    // MARK: - Verified Staging, Atomic Install, Retry, Progress & Idle Deletion

    func testStagedInstallVerifiesDigestReportsProgressAndInstallsAtomically() async throws {
        let source = try makeMockBundle(named: "SourceBeat.mlmodelc", weights: Data(repeating: 0x2A, count: 4096))
        let digest = try AnalysisModelPolicy.sha256Hex(of: source)
        let descriptor = AnalysisModelDescriptor(
            asset: .beatThis,
            expectedSHA256: digest,
            expectedBytes: AnalysisModelPolicy.byteSize(of: source)
        )
        let store = AnalysisModelStore(storageDirectory: directory.appendingPathComponent("models", isDirectory: true))

        let progress = ProgressRecorder()

        let installedURL = try await store.install(
            descriptor,
            maxAttempts: 2,
            onProgress: { value in progress.record(value) },
            fetch: { stagingURL, reportProgress in
                reportProgress(0.25)
                try FileManager.default.copyItem(at: source, to: stagingURL)
                reportProgress(0.85)
            }
        )

        XCTAssertEqual(installedURL, store.installedURL(for: .beatThis))
        XCTAssertEqual(store.state(for: .beatThis), .installed(installedURL))
        XCTAssertTrue(AnalysisModelPolicy.verifyDigest(at: installedURL, expectedSHA256: digest))
        XCTAssertEqual(store.resolvedURL(for: descriptor, fallbackBundled: false), installedURL)

        let stagingLeftovers = try FileManager.default.contentsOfDirectory(
            at: store.stagingDirectory, includingPropertiesForKeys: nil)
        XCTAssertTrue(stagingLeftovers.isEmpty, "staging directory is clean after atomic move")

        let recordedProgress = progress.values
        XCTAssertEqual(recordedProgress.first, 0)
        XCTAssertEqual(recordedProgress.last, 1)
        XCTAssertTrue(recordedProgress.contains(0.25))
        XCTAssertTrue(recordedProgress.contains(0.85))
    }

    func testRetryRecoversAndFailedUpgradePreservesExistingInstall() async throws {
        let v1Source = try makeMockBundle(named: "VocalsV1.mlmodelc", weights: Data(repeating: 0x11, count: 2048))
        let v1Digest = try AnalysisModelPolicy.sha256Hex(of: v1Source)
        let v1Descriptor = AnalysisModelDescriptor(asset: .vocals, expectedSHA256: v1Digest)
        let store = AnalysisModelStore(storageDirectory: directory.appendingPathComponent("retry", isDirectory: true))

        let attempts = AttemptCounter()
        let installedURL = try await store.install(v1Descriptor, maxAttempts: 3) { stagingURL, reportProgress in
            let attempt = attempts.next()
            if attempt == 1 {
                throw URLError(.networkConnectionLost)
            }
            if attempt == 2 {
                // Corrupt payload on attempt 2 must fail digest check and trigger attempt 3.
                try FileManager.default.createDirectory(at: stagingURL, withIntermediateDirectories: true)
                try Data([0xFF, 0x00]).write(to: stagingURL.appendingPathComponent("weight.bin"))
                reportProgress(1.0)
                return
            }
            try FileManager.default.copyItem(at: v1Source, to: stagingURL)
            reportProgress(0.9)
        }

        XCTAssertEqual(attempts.value, 3)
        XCTAssertTrue(AnalysisModelPolicy.verifyDigest(at: installedURL, expectedSHA256: v1Digest))

        // Now attempt an upgrade whose staged payload fails digest verification.
        let v2Descriptor = AnalysisModelDescriptor(
            asset: .vocals, expectedSHA256: String(repeating: "a", count: 64))
        do {
            _ = try await store.install(v2Descriptor, maxAttempts: 2) { stagingURL, _ in
                try FileManager.default.createDirectory(at: stagingURL, withIntermediateDirectories: true)
                try Data([0xDE, 0xAD]).write(to: stagingURL.appendingPathComponent("weight.bin"))
            }
            XCTFail("Expected digestMismatch error")
        } catch AnalysisModelError.digestMismatch {
            // Expected.
        }

        // The previous valid v1 bundle must still be intact on disk.
        XCTAssertTrue(AnalysisModelPolicy.verifyDigest(at: installedURL, expectedSHA256: v1Digest))
        XCTAssertEqual(store.resolvedURL(for: v1Descriptor, fallbackBundled: false), installedURL)
        let leftovers = try FileManager.default.contentsOfDirectory(
            at: store.stagingDirectory, includingPropertiesForKeys: nil)
        XCTAssertTrue(leftovers.isEmpty, "failed staging artifacts must be cleaned up")
    }

    func testAtomicUpgradeReplacesInstalledBundleCleanly() async throws {
        let v1Source = try makeMockBundle(named: "BeatV1.mlmodelc", weights: Data(repeating: 0x10, count: 1024))
        let v2Source = try makeMockBundle(
            named: "BeatV2.mlmodelc", weights: Data(repeating: 0x20, count: 2048), metadata: "{\"v\":2}")
        let v1Digest = try AnalysisModelPolicy.sha256Hex(of: v1Source)
        let v2Digest = try AnalysisModelPolicy.sha256Hex(of: v2Source)
        XCTAssertNotEqual(v1Digest, v2Digest)

        let v1Descriptor = AnalysisModelDescriptor(asset: .beatThis, expectedSHA256: v1Digest)
        let v2Descriptor = AnalysisModelDescriptor(asset: .beatThis, expectedSHA256: v2Digest)
        let store = AnalysisModelStore(
            storageDirectory: directory.appendingPathComponent("atomic-upgrade", isDirectory: true))

        let firstURL = try await store.install(v1Descriptor) { stagingURL, _ in
            try FileManager.default.copyItem(at: v1Source, to: stagingURL)
        }
        XCTAssertTrue(AnalysisModelPolicy.verifyDigest(at: firstURL, expectedSHA256: v1Digest))

        // Install v2 over existing v1 -> exercises FileManager.replaceItemAt.
        let upgradedURL = try await store.install(v2Descriptor) { stagingURL, report in
            report(0.5)
            try FileManager.default.copyItem(at: v2Source, to: stagingURL)
            report(0.95)
        }

        XCTAssertEqual(upgradedURL, store.installedURL(for: .beatThis))
        XCTAssertEqual(store.state(for: .beatThis), .installed(upgradedURL))
        XCTAssertTrue(AnalysisModelPolicy.verifyDigest(at: upgradedURL, expectedSHA256: v2Digest))
        XCTAssertFalse(AnalysisModelPolicy.verifyDigest(at: upgradedURL, expectedSHA256: v1Digest))
        XCTAssertEqual(store.resolvedURL(for: v2Descriptor, fallbackBundled: false), upgradedURL)

        let stagingLeftovers = try FileManager.default.contentsOfDirectory(
            at: store.stagingDirectory, includingPropertiesForKeys: nil)
        XCTAssertTrue(stagingLeftovers.isEmpty, "staging directory is clean after atomic replace")
    }

    func testInstallCancellationPropagatesWithoutRetryAndRestoresPriorState() async throws {
        let v1Source = try makeMockBundle(named: "CancelV1.mlmodelc", weights: Data(repeating: 0x55, count: 1024))
        let v1Digest = try AnalysisModelPolicy.sha256Hex(of: v1Source)
        let v1Descriptor = AnalysisModelDescriptor(asset: .beatThis, expectedSHA256: v1Digest)
        let store = AnalysisModelStore(
            storageDirectory: directory.appendingPathComponent("cancel", isDirectory: true))

        // 1. Fresh install cancelled during fetch must not retry and must restore `.idle`.
        let freshAttempts = AttemptCounter()
        do {
            _ = try await store.install(v1Descriptor, maxAttempts: 3) { stagingURL, _ in
                _ = freshAttempts.next()
                try FileManager.default.createDirectory(at: stagingURL, withIntermediateDirectories: true)
                throw CancellationError()
            }
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected.
        }
        XCTAssertEqual(freshAttempts.value, 1, "CancellationError must not trigger retries")
        XCTAssertEqual(store.state(for: .beatThis), .idle)
        XCTAssertTrue(
            try FileManager.default.contentsOfDirectory(at: store.stagingDirectory, includingPropertiesForKeys: nil)
                .isEmpty)

        // 2. Upgrade cancelled over an existing valid install must restore `.installed(v1URL)` without retrying.
        let installedURL = try await store.install(v1Descriptor) { stagingURL, _ in
            try FileManager.default.copyItem(at: v1Source, to: stagingURL)
        }
        let upgradeAttempts = AttemptCounter()
        let v2Descriptor = AnalysisModelDescriptor(asset: .beatThis, expectedSHA256: String(repeating: "c", count: 64))
        do {
            _ = try await store.install(v2Descriptor, maxAttempts: 3) { _, _ in
                _ = upgradeAttempts.next()
                throw CancellationError()
            }
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected.
        }
        XCTAssertEqual(upgradeAttempts.value, 1, "cancelled upgrade must not retry")
        XCTAssertEqual(store.state(for: .beatThis), .installed(installedURL))
        XCTAssertTrue(AnalysisModelPolicy.verifyDigest(at: installedURL, expectedSHA256: v1Digest))
    }

    func testDeleteWhileIdleRespectsBusyGuard() async throws {
        let source = try makeMockBundle(named: "DeleteBeat.mlmodelc", weights: Data(repeating: 0x33, count: 1024))
        let digest = try AnalysisModelPolicy.sha256Hex(of: source)
        let descriptor = AnalysisModelDescriptor(asset: .beatThis, expectedSHA256: digest)

        let idleFlag = IdleFlag(false)
        let store = AnalysisModelStore(
            storageDirectory: directory.appendingPathComponent("idle-delete", isDirectory: true),
            isIdle: { idleFlag.value }
        )

        let installedURL = try await store.install(descriptor) { stagingURL, _ in
            try FileManager.default.copyItem(at: source, to: stagingURL)
        }

        XCTAssertThrowsError(try store.deleteIfIdle(.beatThis)) { error in
            XCTAssertEqual(error as? AnalysisModelError, .busy)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: installedURL.path), "busy analyzer must block deletion")

        idleFlag.set(true)
        XCTAssertTrue(try store.deleteIfIdle(.beatThis))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installedURL.path))
        XCTAssertEqual(store.state(for: .beatThis), .idle)
        XCTAssertFalse(try store.deleteIfIdle(.beatThis))
    }

    // MARK: - Offline Launch After Interrupted Staging

    func testOfflineLaunchAfterInterruptedStagingPreservesFallbackAndInstalledModels() throws {
        let storage = directory.appendingPathComponent("offline-launch", isDirectory: true)
        let store = AnalysisModelStore(storageDirectory: storage)
        try FileManager.default.createDirectory(at: store.stagingDirectory, withIntermediateDirectories: true)

        // Simulate a process killed mid-download leaving partial directories and files in staging/.
        let partialDir = store.stagingDirectory.appendingPathComponent(
            "BeatThisFinal0.mlmodelc.INTERRUPTED.tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: partialDir, withIntermediateDirectories: true)
        try Data([0x01, 0x02]).write(to: partialDir.appendingPathComponent("weight.bin"))
        let partialFile = store.stagingDirectory.appendingPathComponent("VocalsUmxhq.mlmodelc.part")
        try Data([0x03, 0x04]).write(to: partialFile)

        let beatDescriptor = AnalysisModelDescriptor(
            asset: .beatThis, expectedSHA256: String(repeating: "b", count: 64))

        // Before cleanup: staging leftovers are never exposed; offline fallback still works cleanly.
        XCTAssertNil(store.resolvedURL(for: beatDescriptor, fallbackBundled: false))
        XCTAssertEqual(
            store.resolvedURL(for: beatDescriptor, fallbackBundled: true), AnalysisModelAsset.beatThis.bundledURL)

        // Also place a valid installed vocal bundle alongside the interrupted staging leftovers.
        try FileManager.default.createDirectory(at: store.installedDirectory, withIntermediateDirectories: true)
        let validVocals = try makeMockBundle(
            named: "ValidVocalsSrc.mlmodelc", weights: Data(repeating: 0x44, count: 512))
        let vocalsDigest = try AnalysisModelPolicy.sha256Hex(of: validVocals)
        let installedVocals = store.installedURL(for: .vocals)
        try FileManager.default.copyItem(at: validVocals, to: installedVocals)
        let vocalsDescriptor = AnalysisModelDescriptor(asset: .vocals, expectedSHA256: vocalsDigest)

        let cleaned = store.cleanupInterruptedStaging()
        XCTAssertEqual(cleaned, 2)
        XCTAssertEqual(store.cleanupInterruptedStaging(), 0)
        XCTAssertEqual(store.resolvedURL(for: vocalsDescriptor, fallbackBundled: false), installedVocals)
        XCTAssertNotNil(AnalysisModelAsset.beatThis.bundledURL, "bundled BeatThisFinal0.mlmodelc remains intact")
        XCTAssertNotNil(AnalysisModelAsset.vocals.bundledURL, "bundled VocalsUmxhq.mlmodelc remains intact")
    }

    // MARK: - Model Session & TrackAnalyzer Integration

    func testCorruptAndDigestMismatchedModelsNeverCrashSessionsOrTrackAnalyzer() async throws {
        // 1. Corrupt .mlmodelc directory on disk.
        let corruptBeat = try makeMockBundle(
            named: "CorruptBeat.mlmodelc", weights: Data([0x00, 0xFF, 0x13]), metadata: "not-json")
        let corruptVocals = try makeMockBundle(
            named: "CorruptVocals.mlmodelc", weights: Data([0xAA, 0xBB]), metadata: "not-json")

        let corruptBeatTracker = BeatTracker(modelURL: corruptBeat, budget: { .efficient })
        let corruptVocalTracker = VocalTracker(modelURL: corruptVocals, budget: { .efficient })
        XCTAssertTrue(corruptBeatTracker.isConfigured)
        XCTAssertTrue(corruptVocalTracker.isConfigured)
        XCTAssertFalse(corruptBeatTracker.isAvailable)
        XCTAssertFalse(corruptVocalTracker.isAvailable)
        // Failed load is cached so subsequent calls skip resampling/spectrogram/hashing until release().
        XCTAssertFalse(corruptBeatTracker.isConfigured)
        XCTAssertFalse(corruptVocalTracker.isConfigured)
        let drumSamples = SyntheticAudio.drumTrack(bpm: 120, seconds: 12, sampleRate: MelSpectrogram.sampleRate)
        XCTAssertNil(corruptBeatTracker.track(drumSamples))
        let shortStereo = [Float](repeating: 0.01, count: Int(5 * 44_100))
        XCTAssertNil(corruptVocalTracker.track(left: shortStereo, right: shortStereo, sampleRate: 44_100))
        corruptBeatTracker.release()
        corruptVocalTracker.release()
        XCTAssertTrue(corruptBeatTracker.isConfigured, "release() clears cached unavailability")
        XCTAssertTrue(corruptVocalTracker.isConfigured)

        // 2. Real bundled model with wrong expected SHA-256 must be rejected before Core ML loads it.
        let wrongDigest = String(repeating: "0", count: 64)
        let mismatchedBeat = BeatTracker(
            modelURL: AnalysisModelAsset.beatThis.bundledURL, expectedSHA256: wrongDigest, budget: { .efficient })
        let mismatchedVocals = VocalTracker(
            modelURL: AnalysisModelAsset.vocals.bundledURL, expectedSHA256: wrongDigest, budget: { .efficient })
        XCTAssertTrue(mismatchedBeat.isConfigured)
        XCTAssertTrue(mismatchedVocals.isConfigured)
        XCTAssertFalse(mismatchedBeat.isAvailable)
        XCTAssertFalse(mismatchedVocals.isAvailable)
        XCTAssertFalse(mismatchedBeat.isConfigured, "digest failure short-circuits future spectrogram & hash work")
        XCTAssertFalse(mismatchedVocals.isConfigured)
        XCTAssertNil(mismatchedBeat.track(drumSamples))
        XCTAssertNil(mismatchedVocals.track(left: shortStereo, right: shortStereo, sampleRate: 44_100))
        mismatchedBeat.release()
        mismatchedVocals.release()
        XCTAssertTrue(mismatchedBeat.isConfigured)
        XCTAssertTrue(mismatchedVocals.isConfigured)

        // 3. TrackAnalyzer with corrupt models degrades safely without crashing or blocking, and
        // produces a valid TrackAnalysis that TransitionPlanner handles cleanly.
        let audioURL = directory.appendingPathComponent("degrade.wav")
        let samples = SyntheticAudio.drumTrack(bpm: 120, seconds: 50, sampleRate: 22_050)
        try SyntheticAudio.write([samples, samples], sampleRate: 22_050, to: audioURL)

        let analyzer = TrackAnalyzer(
            renditions: nil,
            store: nil,
            catalogMatcher: nil,
            isStopped: { false },
            budget: { .efficient },
            beatModelURL: corruptBeat,
            vocalModelURL: corruptVocals,
            expectedBeatSHA256: wrongDigest,
            expectedVocalSHA256: wrongDigest
        )
        analyzer.request(trackId: "corrupt-models-track", uri: audioURL, durationSeconds: 50)
        await analyzer.waitUntilIdle()
        XCTAssertEqual(analyzer.state(of: "corrupt-models-track"), .analysed)
        XCTAssertFalse(analyzer.isAnalysing("corrupt-models-track"))

        let degraded = analyzer.analysis(for: "corrupt-models-track")
        XCTAssertTrue(degraded.isUsable, "DSP pass still produces a valid analysis when Core ML models are rejected")
        XCTAssertEqual(degraded.bpm, 120, accuracy: 2.5)

        // Pairing the degraded analysis with an unanalysed incoming track yields a plain equal-power crossfade.
        let outgoingInfo = TransitionTrackInfo(id: "corrupt-models-track", durationMs: 50_000, title: "A", artist: "B")
        let incomingInfo = TransitionTrackInfo(id: "unanalysed-next", durationMs: 60_000, title: "C", artist: "D")
        let fallbackPlan = TransitionPlanner.plan(
            analysis: degraded,
            nextAnalysis: TrackAnalysis(trackId: "unanalysed-next"),
            currentTrack: outgoingInfo,
            nextTrack: incomingInfo,
            currentTime: 10,
            duration: 50,
            fadeSeconds: 6,
            mode: .smart
        )
        XCTAssertFalse(fallbackPlan.blocked)
        XCTAssertEqual(fallbackPlan.transitionStyle, .equalPower)
        XCTAssertFalse(fallbackPlan.isRealMix)
        XCTAssertEqual(fallbackPlan.incomingCueTime, 0)
        XCTAssertEqual(fallbackPlan.incomingPlaybackRate, 1)
        analyzer.release()
    }
}

private final class AttemptCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [Double] = []

    var values: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func record(_ value: Double) {
        lock.lock()
        recorded.append(value)
        lock.unlock()
    }
}

private final class IdleFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: Bool

    init(_ initial: Bool) { flag = initial }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func set(_ newValue: Bool) {
        lock.lock()
        flag = newValue
        lock.unlock()
    }
}
