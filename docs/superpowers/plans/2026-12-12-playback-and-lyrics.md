# Playback and lyrics Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Improve transitions, timer behavior, synchronized lyrics and video export.

**Architecture** — Keep planning deterministic and audio rendering independent of views. Let playback own transition timing and use the lyric model for export timing.

**Tech Stack** — Swift 5 language mode, SwiftUI, BitChordKit and XCTest.

**Spec** — [PORTING.md](../../PORTING.md) and the [execution order and evidence rules](2026-12-12-feature-checklist.md). Links below pin the upstream implementation and test cases.

## Global Constraints

- iOS 17+ and macOS 14 for BitChordKit. Follow [CONTRIBUTING.md](../../../CONTRIBUTING.md).
- XCTest only. Keep default tests offline, inject storage, clock and network dependencies, and keep credentials in Keychain.
- Preserve module boundaries. Put UI and platform adapters in the app. Localize new copy and port relevant Kotlin tests.
- The contracts below are proposed XCTest examples. For investigations, characterize the existing path first. Reuse equivalent APIs and skip new abstractions if evidence shows no change is needed.

## Review Focus

- T37 — Cancellation restores normal gain.
- T38 — Spoken content avoids looping.
- T39 — Skips invalidate obsolete artwork.
- T40 — Invalid assets preserve plain crossfade.
- T35 — Restricted lyrics never reach an output file.

---

<a id="t37"></a>

### T37 — Offer a timed sleep fade

**Upstream** — [SleepTimerTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/playback/SleepTimerTest.kt) · [SleepTimer.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/SleepTimer.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Playback/Engine/SleepTimerState.swift`
- `BitChordKit/Sources/Playback/Engine/AudioPlayerEngine+Stop.swift`
- `BitChordKit/Sources/Playback/Transitions/CrossfadeController.swift`
- `App/BitChord/Services/PlayerController+StartSleepTimer.swift`

**Proposed file** — `BitChordKit/Sources/Playback/TimedFade.swift`

**Test** — `BitChordKit/Tests/PlaybackTests/TimedFadeTests.swift`

**Interface** — `TimedFade.gain(remainingMs: Int, enabled: Bool) -> Double`

- [ ] Add the following case to `TimedFadeTests`. Add a second case to verify the following behavior. Cancellation restores normal gain.

```swift
func testHalfway() {
    XCTAssertEqual(TimedFade.gain(remainingMs: 15000, enabled: true), 0.5)
}
```

- [ ] Run `scripts/kit-test.sh --filter TimedFadeTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Apply a clamped linear gain over the final 30 seconds against the monotonic deadline.
- [ ] Multiply existing deck gains without changing system volume.
- [ ] Test 0, 30 seconds, disabled, cancellation and interruption.
- [ ] Restore unity on resume and preserve track-end fade.
- [ ] Rerun `scripts/kit-test.sh --filter TimedFadeTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Offer a timed sleep fade`. Record the outcome against T37 in the checklist.

<a id="t38"></a>

### T38 — Evaluate beat-loop transitions

**Upstream** — [LoopMixTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/commonTest/kotlin/com/music/bitchord/playback/smart/LoopMixTest.kt) · [PhraseBarAutomixTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/commonTest/kotlin/com/music/bitchord/playback/smart/PhraseBarAutomixTest.kt) · [LoopMixRenderer.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/loopmix/LoopMixRenderer.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Automix/TransitionPlanner.swift`
- `App/BitChord/Services/AutomixTransitions.swift`
- `BitChordKit/Sources/Playback/Transitions/CrossfadeController.swift`

**Proposed file** — `BitChordKit/Sources/Automix/BeatLoopPolicy.swift`

**Test** — `BitChordKit/Tests/AutomixTests/BeatLoopPolicyTests.swift`

**Interface** — `BeatLoopPolicy.eligible(beatConfidenceSufficient: Bool, spoken: Bool, completeBars: Int) -> Bool`

Measure with the same recordings and output route before and after. Include tempo drift, quiet fade, vocal overlap and a mid-loop seek.

- [ ] Add the following case to `BeatLoopPolicyTests`. Add a second case to verify the following behavior. Spoken content avoids looping.

```swift
func testSpokenFallback() {
    XCTAssertEqual(BeatLoopPolicy.eligible(beatConfidenceSufficient: true, spoken: true, completeBars: 4), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter BeatLoopPolicyTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Evaluate whole instrumental bars with actual downbeat boundaries, fold half and double tempo, and avoid silent tails.
- [ ] Compare ordinary crossfade against loop transitions on the same device for clicks, underruns, heat and CPU.
- [ ] Cancel on seek.
- [ ] Retain existing behavior when evidence is weak.
- [ ] Rerun `scripts/kit-test.sh --filter BeatLoopPolicyTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Evaluate beat-loop transitions`. Record the outcome against T38 in the checklist.

<a id="t39"></a>

### T39 — Show and control Automix transitions

**Upstream** — [AutoMixVisualFeed.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/AutoMixVisualFeed.kt) · [AutoMixCoverTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/sharedUi/src/jvmTest/kotlin/com/music/bitchord/ui/player/AutoMixCoverTest.kt) · [MixWaveform.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/smart/MixWaveform.kt)

**Files to inspect and update**

- `App/BitChord/Services/AutomixTransitions.swift`
- `App/BitChord/Features/NowPlaying/PlayerArtwork.swift`
- `App/BitChord/Components/MiniPlayer.swift`
- `App/BitChord/Features/NowPlaying/NowPlayingModel.swift`

**Proposed file** — `App/BitChord/Features/NowPlaying/MixPresentation.swift`

**Test** — `App/BitChordTests/NowPlaying/MixPresentationTests.swift`

**Interface** — `MixPresentation.progress(elapsedMs: Int, lengthMs: Int, cancelled: Bool) -> Double`

- [ ] Add the following case to `MixPresentationTests`. Add a second case to verify the following behavior. Skips invalidate obsolete artwork.

```swift
func testSkipDuringBlend() {
    XCTAssertEqual(MixPresentation.progress(elapsedMs: 500, lengthMs: 1000, cancelled: true), 0.0)
}
```

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/MixPresentationTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Publish a transition ID, preview waveform and bounded progress from the actual handoff.
- [ ] Respect independent player and mini artwork preferences, Reduce Motion and low power.
- [ ] Drop cancelled or obsolete frames and verify artwork on both decks.
- [ ] Rerun `scripts/sim-test.sh -only-testing:BitChordTests/MixPresentationTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Show and control Automix transitions`. Record the outcome against T39 in the checklist.

<a id="t40"></a>

### T40 — Evaluate on-demand analysis models

**Upstream** — [AutomixModels.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/smart/AutomixModels.kt) · [AutomixAnalysisSourceTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/AutomixAnalysisSourceTest.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Automix/AutomixModelSession.swift`
- `BitChordKit/Sources/Automix/TrackAnalyzer.swift`
- `App/BitChord/Services/AutomixTransitions.swift`

**Proposed file** — `BitChordKit/Sources/Automix/AnalysisModelPolicy.swift`

**Test** — `BitChordKit/Tests/AutomixTests/AnalysisModelPolicyTests.swift`

**Interface** — `AnalysisModelPolicy.canAnalyze(available: Bool, digestMatches: Bool) -> Bool`

Do not remove the bundled `BeatThisFinal0.mlmodelc` or `VocalsUmxhq.mlmodelc` during the experiment. Test offline launch after interrupted staging.

- [ ] Add the following case to `AnalysisModelPolicyTests`. Add a second case to verify the following behavior. Invalid assets preserve plain crossfade.

```swift
func testCorruptModel() {
    XCTAssertEqual(AnalysisModelPolicy.canAnalyze(available: true, digestMatches: false), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter AnalysisModelPolicyTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Record bundled size and offline cold startup before changing delivery.
- [ ] Prototype verified staging, atomic install, retry, progress and deletion while idle.
- [ ] Compare first-use delay and total storage.
- [ ] Keep bundled assets unless the measured tradeoff warrants migration.
- [ ] Fall back to ordinary crossfade.
- [ ] Rerun `scripts/kit-test.sh --filter AnalysisModelPolicyTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Evaluate on-demand analysis models`. Record the outcome against T40 in the checklist.

<a id="t36"></a>

### T36 — Improve lyrics coverage

**Upstream** — [LrcRed.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmSharedMain/kotlin/com/music/bitchord/data/lyrics/LrcRed.kt) · [LyricsPickTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmTest/kotlin/com/music/bitchord/data/lyrics/LyricsPickTest.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Lyrics/Providers/AppleCatalogueProviders.swift`
- `BitChordKit/Sources/Lyrics/Repository/LyricsRepository.swift`
- `BitChordKit/Sources/BitChordCore/Settings/LyricsSource.swift`

**Proposed file** — `BitChordKit/Sources/Lyrics/LyricsCoverage.swift`

**Test** — `BitChordKit/Tests/LyricsTests/LyricsCoverageTests.swift`

**Interface** — `LyricsCoverage.addsCoverage(existing: [String], candidate: [String]) -> Bool`

- [ ] Add the following case to `LyricsCoverageTests`. Cover the companion scenario below with a fixture.

```swift
func testIdenticalRedirect() {
    XCTAssertEqual(LyricsCoverage.addsCoverage(existing: ["id1"], candidate: ["id1"]), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter LyricsCoverageTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Replay identical, redirected and unique timed results through existing provider selection.
- [ ] Compare normalized text and syllable timing, offset and offline cache behavior.
- [ ] Add a provider only with demonstrated incremental coverage and preserve saved ordering.
- [ ] Rerun `scripts/kit-test.sh --filter LyricsCoverageTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Improve lyrics coverage`. Record the outcome against T36 in the checklist.

<a id="t35"></a>

### T35 — Export synced lyric videos

**Upstream** — [LyricsShareVideo.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/player/LyricsShareVideo.kt) · [LyricsShareCardTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/LyricsShareCardTest.kt)

**Files to inspect and update**

- `App/BitChord/Features/Lyrics/LyricsShare.swift`
- `App/BitChord/Features/Lyrics/LyricsShareSheet.swift`
- `App/BitChord/Features/Lyrics/LyricsShareCard.swift`
- `App/BitChord/Features/NowPlaying/CanvasArtworkPlayer.swift`

**Proposed file** — `BitChordKit/Sources/Lyrics/LyricClipTimeline.swift`

**Test** — `BitChordKit/Tests/LyricsTests/LyricClipTimelineTests.swift`

**Interface** — `LyricClipTimeline.trackTimeMs(outputMs: Int, ranges: [Range<Int>]) -> Int?`

Exercise export with a restricted Spicy Lyrics result. Verify that no temporary image, audio or movie is created.

- [ ] Add the following case to `LyricClipTimelineTests`. Add a second case to verify the following behavior. Restricted lyrics never reach an output file.

```swift
func testSkipMiddleVerse() {
    XCTAssertEqual(LyricClipTimeline.trackTimeMs(outputMs: 1200, ranges: [1000..<2000,5000..<6000]), 5200)
}
```

- [ ] Run `scripts/kit-test.sh --filter LyricClipTimelineTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Merge adjacent ranges, cut gaps and rebase highlight times.
- [ ] Gate export on provider permission before rendering.
- [ ] Compose portrait or card MP4 with optional logo and permitted motion background or gradient.
- [ ] Retry silent if audio unavailable, retain stills for untimed text and delete cancelled output.
- [ ] Rerun `scripts/kit-test.sh --filter LyricClipTimelineTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Export synced lyric videos`. Record the outcome against T35 in the checklist.
