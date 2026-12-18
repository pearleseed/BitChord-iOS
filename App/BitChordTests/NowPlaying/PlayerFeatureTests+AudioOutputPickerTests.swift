import AVKit
import BitChordCore
import Canvas
import MediaPlayer
import Playback
import PlaybackPolicy
import PlaybackQueue
import SwiftUI
import XCTest

@testable import BitChord

/// PORTING.md 2.7 "Audio output picker" — done on iOS: the system route picker opens and switches
/// to AirPods.
@MainActor
final class AudioOutputPickerTests: XCTestCase {
    func testOutputsAreNamedAsTheSheetShowsThem() {
        let phone = AudioRouting.Device(
            id: "p", portType: .builtInSpeaker, name: "Speaker", kind: .phone, isActive: false)
        let pods = AudioRouting.Device(
            id: "b", portType: .bluetoothA2DP, name: "Alex's AirPods Pro", kind: .bluetooth, isActive: true)
        XCTAssertEqual(
            PlayerOutputLabel.label(for: phone, accountName: "Kushagra Singh"), tr(.personalPhone("Kushagra")))
        XCTAssertEqual(PlayerOutputLabel.label(for: phone, accountName: nil), tr(.thisPhone))
        XCTAssertEqual(PlayerOutputLabel.label(for: pods, accountName: nil), "Alex's AirPods Pro")
        // The caption under the transport names the active one.
        XCTAssertEqual(PlayerOutputLabel.activeName(of: [phone, pods], accountName: nil), "Alex's AirPods Pro")
        XCTAssertEqual(PlayerOutputLabel.activeName(of: [], accountName: nil), tr(.thisPhone))
    }

    func testTheSheetCarriesTheSystemRoutePickerAndTheVolume() throws {
        let host = hostAndLayOut(
            AudioOutputSheet(
                accountName: nil,
                makePipeline: {
                    AudioPipeline.build(
                        stats: nil, output: AudioOutputStatus.Snapshot(), dsp: AudioPipeline.DSPSettings())
                }
            )
            .background(Color.black)
        )
        assertRendered(host)
        // Tapping a row is tapping AVRoutePickerView, which is what opens the system's picker.
        XCTAssertTrue(host.view.allSubviews.contains { $0 is AVRoutePickerView }, "no route picker in the sheet")
        XCTAssertTrue(host.view.allSubviews.contains { $0 is MPVolumeView }, "no volume slider in the sheet")
    }
}

/// PORTING.md 2.7 "Audio pipeline dialog" — done: with EQ on, the dialog shows the signal as
/// altered.
@MainActor
final class AudioPipelineDialogTests: XCTestCase {
    private func lossless() -> NerdStats.Snapshot? {
        PlayerNerdStatsText.snapshot(
            stats: PlaybackStats(itemID: "i", codec: "flac", sampleRateHz: 44_100, channels: 2, bitDepth: 16),
            stream: nil, itemID: "i"
        )
    }

    func testWithTheEqualizerOnTheSignalReadsAsAltered() {
        let settings = makeTestSettings()
        settings.loudnessNormalization = false
        settings.playbackSpeed = 1
        var output = AudioOutputStatus.Snapshot()
        output.hardwareSampleRateHz = 44_100

        settings.equalizerEnabled = false
        let clean = AudioPipeline.build(
            stats: lossless(), output: output,
            dsp: PlayerPipelineWording.dspSettings(settings, signalPath: .bitTransparent))
        XCTAssertFalse(clean.isSignalAltered, clean.bitExactVerdict)

        settings.equalizerEnabled = true
        let altered = AudioPipeline.build(
            stats: lossless(), output: output,
            dsp: PlayerPipelineWording.dspSettings(settings, signalPath: .processed))
        XCTAssertTrue(altered.isSignalAltered)
        XCTAssertTrue(altered.alterations.contains(.equalizer))
        XCTAssertEqual(altered.stages.map(\.kind), AudioPipeline.StageKind.allCases)
        // The rows are in the app's language where the catalog has them.
        XCTAssertEqual(PlayerPipelineWording.label("Bit-exact"), tr(.pipelineBitExact))
    }

    func testAnEqualizerTheEngineBypassedDoesNotAlterABitTransparentItem() {
        let settings = makeTestSettings()
        settings.equalizerEnabled = true
        let dsp = PlayerPipelineWording.dspSettings(settings, signalPath: .bitTransparent)
        XCTAssertFalse(dsp.equalizerEnabled)
    }

    func testTheDialogRendersAndMarksAnAlteredSignal() async {
        await enableAccessibilityTree()
        let settings = makeTestSettings()
        settings.loudnessNormalization = false
        settings.playbackSpeed = 1
        var output = AudioOutputStatus.Snapshot()
        output.hardwareSampleRateHz = 44_100

        settings.equalizerEnabled = true
        let altered = AudioPipeline.build(
            stats: lossless(), output: output,
            dsp: PlayerPipelineWording.dspSettings(settings, signalPath: .processed))
        XCTAssertTrue(altered.isSignalAltered)
        let alteredMarks = await sheetMarks(altered)
        XCTAssertTrue(alteredMarks.contains("nowPlaying.pipelineSheet.altered"), "\(alteredMarks)")

        settings.equalizerEnabled = false
        let clean = AudioPipeline.build(
            stats: lossless(), output: output,
            dsp: PlayerPipelineWording.dspSettings(settings, signalPath: .bitTransparent))
        XCTAssertFalse(clean.isSignalAltered, clean.bitExactVerdict)
        let cleanMarks = await sheetMarks(clean)
        XCTAssertTrue(cleanMarks.contains("nowPlaying.pipelineSheet"), "\(cleanMarks)")
        XCTAssertFalse(cleanMarks.contains("nowPlaying.pipelineSheet.altered"), "\(cleanMarks)")
    }

    /// The identifiers the sheet drew: it names itself altered or not, and the accessibility tree
    /// takes a few run-loop turns to report them.
    private func sheetMarks(_ pipeline: AudioPipeline) async -> Set<String> {
        let host = hostAndLayOut(AudioPipelineSheet(pipeline: pipeline, isPlaying: false).background(Color.black))
        defer { host.view.window?.isHidden = true }
        _ = await pollOnMain(timeout: 2, step: .milliseconds(50)) {
            host.view.renderedIdentifiers.contains(where: { $0.hasPrefix("nowPlaying.pipelineSheet") })
        }
        return host.view.renderedIdentifiers
    }
}

/// PORTING.md 2.7 "Sleep timer" — done: playback pauses when the 15 min timer runs out. On Android
/// the timer lives in the song menu opened from the player (MainActivity passes `showSleepTimer`
/// only then), and so it does here: these tests drive the shipped SongActionsSheet.
@MainActor
final class SleepTimerTests: XCTestCase {
    func testOnlyTheMenuOpenedFromThePlayerOffersTheSleepTimer() async throws {
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        harness.player.play([try harness.playerSong("sleep-menu")])
        await waitUntil("a song is current") { harness.player.currentSong != nil }
        let song = try XCTUnwrap(harness.player.currentSong)

        // From a list: no player rows.
        app.router.nowPlaying.close()
        let fromList = await songMenuLabels(song, app: app, harness: harness)
        XCTAssertTrue(fromList.contains(tr(.playNext)), "the menu drew its rows: \(fromList)")
        XCTAssertFalse(fromList.contains { $0.hasPrefix(tr(.sleepTimer)) })

        // From the player: the sleep timer, and once armed, what's armed.
        app.router.nowPlaying.open()
        let fromPlayer = await songMenuLabels(song, app: app, harness: harness)
        XCTAssertTrue(fromPlayer.contains { $0.hasPrefix(tr(.sleepTimer)) }, "\(fromPlayer)")
        harness.player.startSleepTimerAfterTrack()
        let armed = await songMenuLabels(song, app: app, harness: harness)
        XCTAssertTrue(armed.contains { $0.contains(tr(.afterThisSong)) }, "the row says what is armed: \(armed)")
    }

    func testPickingFifteenMinutesArmsTheTimerAndTurnOffDisarmsIt() async throws {
        let harness = PlayerHarness(test: self)
        let player = harness.player
        player.play([try harness.song("sleep-a", seconds: 8)])
        await waitUntil("a song is current") { player.currentSong != nil }

        player.startSleepTimer(minutes: 15)
        XCTAssertEqual(player.sleepTimer?.presetMinutes, 15)
        XCTAssertEqual(try XCTUnwrap(player.sleepTimerRemaining), 900, accuracy: 2)
        XCTAssertEqual(SleepTimerRequest.presetMinutes, [15, 30, 45, 60])

        player.cancelSleepTimer()
        XCTAssertNil(player.sleepTimer)
        XCTAssertNil(player.sleepTimerRemaining)
    }

    func testPlaybackPausesWhenTheTimerRunsOut() async throws {
        let harness = PlayerHarness(test: self)
        let player = harness.player
        player.play([try harness.song("sleep-b", seconds: 8)])
        await waitUntil("it plays") { player.isPlaying }
        // The engine's deadline, shortened: a preset is `.minutes`, which the test above checks the
        // player forwards, and waiting out fifteen of them isn't an option.
        harness.engine.startSleepTimer(.duration(0.6))
        XCTAssertNotNil(player.sleepTimer, "the timer was armed")
        await waitUntil("the timer pauses playback") { !player.playWhenReady }
        XCTAssertNil(player.sleepTimer, "and spent once it fires")
    }

    func testThePickerRenders() async throws {
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        harness.player.startSleepTimerAfterTrack()
        await enableAccessibilityTree()
        let host = hostAndLayOut(
            SleepTimerPicker(accent: .white, divider: .gray, onBack: {})
                .nowPlayingEnvironment(app: app, harness: harness))
        assertRendered(host)
        let labels = await renderedLabelsSettling(host)
        XCTAssertTrue(labels.contains { $0.contains(tr(.afterThisSong)) }, "\(labels)")
        XCTAssertTrue(labels.contains { $0.contains(tr(.turnOffTimer)) }, "\(labels)")
    }
}

/// PORTING.md 2.7 "Quality upgrade and revert to original" — done: "Revert to original" plays
/// YouTube's own upload, and stays that way after a relaunch.
@MainActor
final class RevertToOriginalTests: XCTestCase {
    let song = Song(videoId: "rv-song", title: "Song", artist: "Artist")

    override func tearDown() {
        OriginalVersion.shared.unpin("rv-song")
        OriginalVersion.shared.unpin("rv-play")
        super.tearDown()
    }

    func testOnlyThePlayersCopyOfThePlayingTrackGetsAQualityRow() {
        OriginalVersion.$current.withValue(OriginalVersion(defaults: nil)) {
            let playing = PlayerQualityMenu.CurrentItem(mediaId: "rv-song", playbackURI: nil)
            XCTAssertEqual(
                PlayerQualityMenu.row(for: song, openedFromPlayer: true, currentItem: playing), .revertToOriginal)
            XCTAssertNil(PlayerQualityMenu.row(for: song, openedFromPlayer: false, currentItem: playing))
            OriginalVersion.shared.pin("rv-song")
            XCTAssertEqual(
                PlayerQualityMenu.row(for: song, openedFromPlayer: true, currentItem: playing),
                .upgradeQuality(enabled: true))
            var local = song
            local.localUri = "file:///a.m4a"
            OriginalVersion.shared.unpin("rv-song")
            XCTAssertNil(PlayerQualityMenu.row(for: local, openedFromPlayer: true, currentItem: playing))
        }
    }

    func testAnUpgradeLightsTheRevertCueOnlyForTheSameEntry() {
        let youtube = ResolvedStream(url: URL(string: "https://rr.googlevideo.test/a")!, origin: .youtube)
        let addon = ResolvedStream(url: URL(string: "https://addon.test/a.flac")!, origin: .addon)
        XCTAssertTrue(PlayerRevertCue.isUpgrade(from: youtube, to: addon, sameEntry: true))
        XCTAssertFalse(PlayerRevertCue.isUpgrade(from: youtube, to: addon, sameEntry: false))
        XCTAssertFalse(PlayerRevertCue.isUpgrade(from: addon, to: youtube, sameEntry: true))

        let model = NowPlayingModel()
        model.streamDidChange(youtube, entry: "e1")
        XCTAssertFalse(model.showsRevertCue)
        model.streamDidChange(addon, entry: "e1")
        XCTAssertTrue(model.showsRevertCue)
        // A skip: the next track was never upgraded.
        model.trackDidChange()
        XCTAssertFalse(model.showsRevertCue)
    }

    func testRevertToOriginalPinsTheTrackAndTheMenuThenOffersTheWayBack() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "bitchord.revert-original.\(UUID().uuidString)"))
        try await OriginalVersion.$current.withValue(OriginalVersion(defaults: defaults)) {
            let harness = PlayerHarness(test: self)
            let app = makeNowPlayingApp(settings: harness.settings)
            app.router.nowPlaying.open()
            let player = harness.player
            player.play([try harness.playerSong("rv-play")])
            await waitUntil("the substitute plays") { player.currentStream?.origin == .addon }
            let playing = try XCTUnwrap(player.currentSong)

            // The player's menu leads with "Revert to original".
            let before = await songMenuLabels(playing, app: app, harness: harness)
            XCTAssertTrue(before.contains(tr(.revertToOriginal)), "\(before)")
            XCTAssertFalse(before.contains(tr(.upgradeQuality)))

            player.revertToOriginal()
            XCTAssertTrue(OriginalVersion.shared.isPinned("rv-play"))
            // Stays that way after a relaunch: the pin is stored, not held in memory.
            OriginalVersion.shared.reload()
            XCTAssertTrue(OriginalVersion.shared.isPinned("rv-play"))

            // Now the menu offers the way back, and taking it lifts the pin.
            let after = await songMenuLabels(playing, app: app, harness: harness)
            XCTAssertFalse(after.contains(tr(.revertToOriginal)), "\(after)")
            XCTAssertTrue(after.contains(tr(.upgradeQuality)), "\(after)")
            player.upgradeQuality()
            XCTAssertFalse(OriginalVersion.shared.isPinned("rv-play"))
        }
    }
}

/// PORTING.md 2.7 "Switch between song and music video" — done: switching versions carries on
/// from about the same spot in the song.
@MainActor
final class VersionSwitchTests: XCTestCase {
    func testThePlayersMenuOffersTheOtherCut() async throws {
        let harness = PlayerHarness(test: self)
        let app = makeNowPlayingApp(settings: harness.settings)
        app.router.nowPlaying.open()
        harness.player.play([try harness.playerSong("vs-menu")])
        await waitUntil("a song is current") { harness.player.currentSong != nil }
        let audio = try XCTUnwrap(harness.player.currentSong)
        let labels = await songMenuLabels(audio, app: app, harness: harness)
        XCTAssertTrue(labels.contains(tr(.convertToVideo)), "\(labels)")
        XCTAssertFalse(labels.contains(tr(.convertToAudio)))
        // Opened from a list, the same song gets no version rows.
        app.router.nowPlaying.close()
        let fromList = await songMenuLabels(audio, app: app, harness: harness)
        XCTAssertFalse(fromList.contains(tr(.convertToVideo)), "\(fromList)")
    }

    func testConvertingToVideoCarriesOnFromAboutTheSameSpot() async throws {
        let harness = PlayerHarness(test: self)
        let player = harness.player
        harness.settings.smartVersionAlignment = false
        let audio = try harness.song("vs-song", seconds: 12)
        var video = try harness.song("vs-video", seconds: 12)
        video.isVideo = true
        player.versionFinder = { _ in video }
        player.play([audio])
        await waitUntil("the song plays") { player.isPlaying }
        player.seek(to: 5)
        await waitUntil("the playhead is at 5 s") { abs(player.position - 5) < 0.6 }

        // What the menu's "Convert to video" row does.
        await player.switchVersion()
        await waitUntil("the video is playing in the same slot") {
            player.currentSong?.videoId == "vs-video" && player.isPlaying
        }
        XCTAssertEqual(player.position, 5, accuracy: 1.5)
        XCTAssertEqual(player.songs.count, 1)
    }

    func testTheSeekBarShimmersWhileTheOtherCutIsFetched() {
        assertRendered(
            hostAndLayOut(
                PlayerThinSlider(value: 0.4, onChange: { _ in }, loading: true).padding().background(Color.black),
                size: CGSize(width: 393, height: 80)
            ))
    }
}
