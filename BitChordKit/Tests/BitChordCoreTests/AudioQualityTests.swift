import BitChordTestSupport
import XCTest

@testable import BitChordCore

/// Quality ceilings per network, what they let each source do, and the requests they turn into.
/// The download cases are ported from DownloadStoreTest.kt.
@MainActor
final class AudioQualityTests: XCTestCase {
    private func makeSettings() -> AppSettings {
        AppSettings(defaults: makeEphemeralDefaults(), credentials: InMemoryCredentialStore())
    }

    func testPremiumAudioPersistsOnlyForTheChosenListener() {
        let settings = makeSettings()
        XCTAssertFalse(settings.premiumAudioEnabled(for: "one:personal"))
        settings.setPremiumAudio(true, for: "one:personal")
        settings.reload()
        XCTAssertTrue(settings.premiumAudioEnabled(for: "one:personal"))
        XCTAssertFalse(settings.premiumAudioEnabled(for: "one:brand"))
        XCTAssertFalse(settings.premiumAudioEnabled(for: "two:personal"))
        XCTAssertFalse(settings.premiumAudioEnabled(for: nil))
        settings.setPremiumAudio(false, for: "one:personal")
        XCTAssertFalse(settings.premiumAudioEnabled(for: "one:personal"))
    }

    func testPremiumAudioStaysOutOfBackupsAndSurvivesOldRestore() {
        let settings = makeSettings()
        settings.setPremiumAudio(true, for: "one:personal")
        let exported = settings.exportPrefs()
        XCTAssertNil(exported["youtube_premium_audio_profiles"])

        let target = makeSettings()
        target.setPremiumAudio(true, for: "two:brand")
        _ = target.importPrefs(exported)
        XCTAssertTrue(target.premiumAudioEnabled(for: "two:brand"))
        XCTAssertFalse(target.premiumAudioEnabled(for: "one:personal"))
    }

    // MARK: Effective quality per network

    func testTheCellularCeilingAppliesOnlyOnAMeteredConnection() {
        let settings = makeSettings()
        settings.audioQualityWifi = .lossless
        settings.audioQualityCellular = .low
        XCTAssertEqual(settings.effectiveAudioQuality(for: .wifi), .lossless)
        XCTAssertEqual(settings.effectiveAudioQuality(for: .cellular), .low)
        XCTAssertEqual(
            settings.effectiveAudioQuality(for: NetworkStatus(interface: .wifi, isExpensive: true)), .low,
            "a hotspot is Wi-Fi that costs money")
        XCTAssertEqual(
            settings.effectiveAudioQuality(for: NetworkStatus(interface: .wifi, isConstrained: true)), .low,
            "Low Data Mode counts as metered")
        XCTAssertEqual(settings.effectiveAudioQuality(for: NetworkStatus(interface: .wired)), .lossless)
        XCTAssertEqual(settings.effectiveAudioQuality(for: .offline), .lossless)
    }

    /// PORTING 2.1 "Audio quality per network": on cellular with Low set, about 64 kbps.
    func testLowOnCellularAsksYouTubeForAbout64Kbps() {
        let settings = makeSettings()
        settings.audioQualityCellular = .low
        let request = settings.playbackStreamRequest(for: .cellular)
        XCTAssertEqual(request.tier, .capped(kbps: 64))
        XCTAssertEqual(request.maxKbps, 64)
        XCTAssertEqual(request.permittedSources, [.youtube])
        XCTAssertEqual(request.purpose, .playback)
    }

    /// Direct source stream reaches the request for playback only; a download never waits on sources.
    func testDirectSourceStreamMapsIntoThePlaybackRequestOnly() {
        let settings = makeSettings()
        XCTAssertFalse(settings.playbackStreamRequest(for: .cellular).waitsForSources)
        XCTAssertFalse(settings.playbackStreamRequest(for: .cellular).readsAheadFromSources)
        settings.directSourceStream = .always
        XCTAssertTrue(settings.playbackStreamRequest(for: .cellular).waitsForSources)
        XCTAssertTrue(settings.playbackStreamRequest(for: .offline).waitsForSources)
        XCTAssertFalse(settings.playbackStreamRequest(for: .cellular).readsAheadFromSources)
        XCTAssertFalse(settings.downloadStreamRequest.waitsForSources)
    }

    /// Queue only reads ahead from the sources and never holds a track's start for them.
    func testQueueOnlyReadsAheadFromTheSourcesWithoutWaiting() {
        let settings = makeSettings()
        settings.directSourceStream = .queueOnly
        XCTAssertTrue(settings.playbackStreamRequest(for: .cellular).readsAheadFromSources)
        XCTAssertFalse(settings.playbackStreamRequest(for: .cellular).waitsForSources)
        XCTAssertFalse(settings.downloadStreamRequest.readsAheadFromSources)
    }

    func testPlaybackRequestsPerRung() {
        XCTAssertEqual(StreamRequest.playback(.lossless).tier, .lossless)
        XCTAssertEqual(StreamRequest.playback(.high).tier, .best)
        XCTAssertEqual(StreamRequest.playback(.medium).tier, .best, "Medium is uncapped, not capped very high")
        XCTAssertNil(StreamRequest.playback(.medium).maxKbps)
        XCTAssertEqual(StreamRequest.playback(.low).tier, .capped(kbps: 64))
    }

    func testEachRungPermitsTheRightSources() {
        XCTAssertEqual(StreamRequest.playback(.lossless).permittedSources, Set(SourceKind.allCases))
        XCTAssertEqual(
            StreamRequest.playback(.high).permittedSources, [.jioSaavn, .youtube], "the slow lossless half is skipped")
        XCTAssertEqual(StreamRequest.playback(.medium).permittedSources, [.youtube])
        XCTAssertEqual(StreamRequest.playback(.low).permittedSources, [.youtube])
        for quality in AudioQuality.allCases {
            XCTAssertTrue(quality.permits(.youtube), "YouTube answers on every rung")
        }
    }

    func testEveryRungIsDescribable() {
        for quality in AudioQuality.allCases {
            XCTAssertFalse(quality.label.isEmpty)
            XCTAssertFalse(quality.detail.isEmpty)
            XCTAssertFalse(quality.hourly.isEmpty)
        }
    }

    // MARK: Downloads (DownloadStoreTest.kt)

    func testOnlyLosslessAsksASourceForTheFileItHolds() {
        XCTAssertEqual(StreamRequest.download(.lossless).tier, .lossless)
        XCTAssertEqual(StreamRequest.download(.high).tier, .best)
        XCTAssertEqual(StreamRequest.download(.standard).tier, .capped(kbps: 128))
        XCTAssertEqual(StreamRequest.download(.lossless).purpose, .download)
    }

    func testHighIsUncappedRatherThanCappedVeryHigh() {
        XCTAssertNil(DownloadQuality.high.maxKbps)
        XCTAssertNil(StreamRequest.download(.high).maxKbps)
    }

    func testEveryDownloadRungIsDescribable() {
        for quality in DownloadQuality.allCases {
            XCTAssertFalse(quality.label.isEmpty)
            XCTAssertFalse(quality.detail.isEmpty)
            XCTAssertFalse(quality.perTrack.isEmpty)
        }
    }

    /// The Wi-Fi-only gate, including the case easiest to get backwards: offline is let through, to
    /// fail on the network and say so, rather than blaming a Wi-Fi setting for an outage.
    func testWifiOnlyRefusesMeteredConnectionsAndNothingElse() {
        let settings = makeSettings()
        settings.wifiOnlyDownloads = true
        XCTAssertFalse(settings.downloadsAllowed(on: .cellular))
        XCTAssertTrue(settings.downloadsAllowed(on: .wifi))
        XCTAssertTrue(settings.downloadsAllowed(on: .offline))
        settings.wifiOnlyDownloads = false
        XCTAssertTrue(settings.downloadsAllowed(on: .cellular))
    }

    /// A capped mobile-data *stream* must not quietly downgrade a *file*.
    func testACappedStreamingCeilingDoesNotDecideWhatADownloadKeeps() {
        let settings = makeSettings()
        settings.audioQualityCellular = .low
        settings.downloadQuality = .lossless
        XCTAssertEqual(settings.effectiveAudioQuality(for: .cellular), .low)
        XCTAssertEqual(settings.downloadStreamRequest.tier, .lossless)
        XCTAssertEqual(settings.downloadStreamRequest.permittedSources, Set(SourceKind.allCases))
    }

    // MARK: Canvas

    func testAnimatedCanvasStaysOffMeteredConnectionsUnlessAllowed() {
        let settings = makeSettings()
        XCTAssertTrue(settings.animatedCanvasAllowed(on: .wifi))
        XCTAssertFalse(settings.animatedCanvasAllowed(on: .cellular))
        settings.canvasOverCellular = true
        XCTAssertTrue(settings.animatedCanvasAllowed(on: .cellular))
        settings.animatedCanvas = false
        XCTAssertFalse(settings.animatedCanvasAllowed(on: .wifi))
    }

    // MARK: Source kinds

    func testSourceKindsRankUserAddedFirstAndYouTubeLast() {
        let ranked = SourceKind.allCases.sorted { $0.rank < $1.rank }
        XCTAssertEqual(ranked.last, .youtube)
        XCTAssertTrue(SourceKind.addon.isUserAdded)
        XCTAssertTrue(SourceKind.customModule.isUserAdded)
        XCTAssertFalse(SourceKind.jioSaavn.isUserAdded)
        XCTAssertEqual(SourceKind.allCases.filter(\.canServeLossless), [.addon, .customModule, .module])
        XCTAssertEqual(SourceKind.allCases.filter(\.worthPrefetching), [.jioSaavn])
        XCTAssertEqual(SourceKind.allCases.map(\.rawValue), ["ADDON", "CUSTOM_MODULE", "MODULE", "JIOSAAVN", "YOUTUBE"])
    }
}
