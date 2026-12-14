# BitChord test performance implementation plan

> **For agentic workers** — Use `superpowers:subagent-driven-development` or `superpowers:executing-plans` for implementation. Check off each step as its evidence is recorded.

**Goal** — Give developers a fast answer after an edit and shorten the time to a trustworthy release decision.

**Architecture** — Keep focused local checks and one full simulator job. Start simulator boot earlier, remove redundant work and optimize the slowest measured tests. Compare each change against an unchanged control before adopting it.

**Tech stack** — XCTest, SwiftPM, Xcode, GitHub Actions and the existing zsh scripts.

**Spec** — [Verification requirements](../../../CONTRIBUTING.md#build-and-test), [phase completion checklist](2026-12-12-feature-checklist.md#verification-and-completion) and the evidence and acceptance criteria below. Tasks 1–3 are implemented locally on `codex/test-performance`. Hosted trials remain pending. Tasks 4–6 have local results below. The historical silent-intro failure remains open.

## What to do first

1. **During development**, run one relevant host filter or group simulator selectors into one invocation. Confirm the requested tests ran. Reserve full regression for the documented checkpoints.
2. **In CI**, measure startup separately and try booting the simulator during compilation. The combined audio and readiness step alone took almost as long as the build.
3. **In XCTest**, investigate the failed audio assertions and accelerate the three quality-upgrade deadline cases. Keep real playback coverage. Benchmark fixture reuse before applying it elsewhere.

## Implementation results · December 14, 2026

The measured gain comes from sharing a build and test invocation across related selections. The full plan retains its original app and package coverage. Use the [focused commands and CI comparison instructions](../../../CONTRIBUTING.md#running-focused-tests) from the repository root.

| Local pilot | Separate runs, seconds per pair | Batched runs, seconds | Median change | Matched test IDs |
| --- | --- | --- | --- | ---: |
| Mac · LyricClockTests and LyricsOffsetTests | 14.85, 11.63, 11.65 | 7.21, 6.55, 5.81 | 11.65s → 6.55s (44% less time) | 18 |
| Simulator · HomeFeedTests and HomeVisibilityTests | 50.34, 36.76, 38.66 | 25.31, 25.13, 19.64 | 38.66s → 25.13s (35% less time) | 34 |

Each row compares three warm pairs on Xcode 27.2. The batched command ran second, first, then second. Each union of separate IDs and outcomes matched the corresponding combined run, with no skips or failures. Mac timing uses the focused runner’s elapsed time and shared the machine with the simulator regression. Simulator timing uses shell wall time for `sim-test.sh` with one or two selectors on iPhone 18 Pro, iOS 27.2. These samples measure local iteration only.

- **Selection checks** — A single Mac regression ran once and passed. A missing suite and 17 skipped live cases both returned exit 1 with live services disabled.
- **Generic build** — Retained. Xcode produced separate `arm64-x86_64` and `arm64` manifests containing the same 19 targets. The selected device built an arm64 app. The different architectures rule out dropping the generic checkpoint, so a further timing comparison with an app edit cannot establish equivalence.
- **Reporting** — The historical simulator report reproduced 79 IDs and 29.69s of case time. A read-only replay of the two archived Actions records yielded 1,805s and 2,459s runner time. The failed run’s formatted log includes an initial track-log assertion failure followed by a pass.
- **Hosted comparison** — No push or Actions dispatch. PRs and main retain serial startup until the full-run criteria in task 3 are met. The `compare` input schedules all six trials with separate failure artifacts.

### Local simulator startup experiment

Six fresh iPhone 16 simulators on iOS 27.2 ran the same 12 passing HomeVisibilityTests, each after a warm generic arm64 build with three compile jobs. The order was serial, overlap, overlap, serial, serial, overlap. Each trial used the CI boot and readiness scripts with a local audio probe and the same test selector. Device cleanup was outside the timer.

| Time in seconds | Serial samples | Overlap samples | Serial median | Overlap median |
| --- | --- | --- | ---: | ---: |
| Build | 4.92, 7.23, 8.23 | 15.97, 13.80, 20.36 | 7.23 | 15.97 |
| Remaining readiness wait | 46.62, 36.62, 34.65 | 16.68, 23.41, 18.09 | 36.62 | 18.09 |
| Start to first suite | 115.89, 96.00, 99.14 | 84.93, 91.04, 113.92 | 99.14 | 91.04 |
| Start through test command | 120.32, 98.91, 103.28 | 87.75, 94.17, 119.47 | 103.28 | 94.17 |

Overlap saved 8.09s (8.2%) to the first suite and 9.11s through test completion using unrounded medians. Build time increased with concurrent boot. The audio probe stayed below 1s and the post-readiness gap stayed below 74s. The sample ranges overlap. The local pilot uses a warm build and a focused suite, so only the hosted full-plan trials can support changing CI defaults.

### Full regression and coverage

| Local gate | Elapsed | Targets | Passed | Skipped | Failed |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mac · `scripts/kit-test.sh` | 306.40s | 18 | 3,157 | 62 | 0 |
| iPhone 18 Pro · `scripts/sim-test.sh` | 833.67s | 19 | 4,119 | 66 | 1 |

The full Mac selection and every outcome matched the earlier 3,219-case run. The two full runs above overlapped, so use them for correctness only. The simulator log and Xcode result matched on all 4,186 IDs and outcomes. Both playback cases flagged by historical CI passed. The original app, test sources, test plans and build scripts are unchanged from `b68d4bb`.

**Baseline failure, fixed below** — `SpotifyImportFlowTests.testPreviewAllowsAmbiguousSelectionAndCancellationWritesNothing` failed at `App/BitChordTests/Collections/SpotifyImportFlowTests.swift:111`. The preview loaded, but the second ambiguous candidate was absent from the accessibility lookup. All six cases passed on the same simulator when rerun via `scripts/focus_tests.py sim BitChordTests/SpotifyImportFlowTests`. The full invocation still exited 65. See the compact viewport reproduction below.

The new summary extracted all 19 targets, one failed attempt, zero retries and 778.09s of case time from the full simulator result. All-ID digest `1a10feeb91ab79912ff77ebec2b99d07c1732ea806b41fb9428e0a486b83529b`. Skipped-ID digest `3b86b64a9f3dafcbdeb49d612de4e4d443caf2138c47d82bed68ef005e183805`. Compare only on the same revision and platform.

### Local follow-up for tasks 4–6 and Spotify import

Xcode 27.2, iPhone 18 Pro on iOS 27.2, live tests disabled. The working tree was based on `ec19d54`. No hosted runs were dispatched.

| Full gate | Cases | Passed | Skipped | Failed | Baseline IDs lost |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mac · `scripts/kit-test.sh` | 3,221 | 3,159 | 62 | 0 | 0 |
| Simulator · `scripts/sim-test.sh` | 4,197 | 4,131 | 66 | 0 | 0 |

All 19 simulator targets ran. The raw log and result bundle agreed on every ID and outcome with no retries. The skipped-ID digest was unchanged on the simulator, and the Mac skip set also matched. The only changed outcome was the Spotify failure becoming a pass. Since the baseline the simulator gained 11 tests covering deadlines, navigation, artwork, quality, gate isolation and compact Spotify import. The Mac gained the quality and gate tests. This checks test inventory and outcomes, without measuring line coverage.

Summed simulator case time fell from 778.09s to 756.34s. Xcode’s test operation including startup rose from 822.27s to 835.94s. These single full runs differed in revision, population and concurrent load. They establish correctness only. Use the paired measurements below to judge the targeted optimization.

**Spotify and playback** — The compact 480-point viewport reproduced the missing candidate. The preview model was ready before the lazy row appeared in the accessibility tree. Scroll when needed, then activate the actual candidate. Both normal and compact tests verify the selected IDs, cancellation and absence of writes. The original track-log test also failed in the control with resolution present and first audio absent. A unique track ID and a bounded wait for its first-audio event keep both log assertions meaningful.

Both Spotify layouts, the track log, silent intro and three upgrade cases each passed 20 iterations without retries, then passed in the full run. The silent intro always started at 1.80s with a first frame at 1.614s. The historical early frame remains unreproduced. Keep its original bounds and first-frame diagnostics.

**Upgrade timing** — The proposed 48s file fit inside a single cache request. The six-second proof saw zero committed bytes despite segment reads, including in a second pilot with two immediate segments. The accepted 120s fixture completes the first MiB before the check, then slows delivery while staying faster than playback. At 6.5s the test requires a partially cached copy still proving with no swap requested. It then requires hi-fi playback inside the 30s budget. Production clocks, the real cache and decoder, both refusal paths and the stall timing are unchanged.

Three pairs of temporary XCTest wrappers ran the original and revised methods in one simulator process. Each group ran slow, stalled and fast in order. All 18 attempts passed. The wrappers were removed after measurement. These are summed XCTest seconds per group, excluding build and launch.

| Pair | Order | Original | Revised |
| --- | --- | ---: | ---: |
| 1 | Original first | 68.441 | 38.515 |
| 2 | Revised first | 56.956 | 38.170 |
| 3 | Original first | 56.645 | 38.395 |
| Median | | 56.956 | 38.395 |

The combined median fell 32.6%, beating the 25% goal. Fast delivery alone fell from 31.451s to 12.897s (59.0%). The first control spent 8.97s encoding and splitting the stalled copy. Across all six groups, median source and replacement preparation respectively took 1.11s and 1.18s for slow delivery and 1.10s and 1.17s for stalled delivery. Excluding both preparation intervals from each case, the group median fell from 50.17s to 31.53s.

The slow fixture still logged zero committed bytes at refusal on this simulator. Its automatic and manual refusal, search counts and absence of a swap are verified. That outcome alone cannot establish which refusal branch runs on every platform. The stalled fixture logged partial progress followed by a stall. Neither fixture was shortened.

The 20 focused repetitions gave medians of 12.85s for fast delivery, 16.82s for slow and 8.56s for stalled. The full 46-case quality suite took 149.70s compared with 170.55s in the earlier full run.

**Fixture reuse decision** — The four 12s AAC encodes took 0.131/0.102/0.072/0.089s on the simulator and 2.201/0.104/0.086/0.115s on Mac. Reuse still pays for the first encode. Even eliminating the remaining three would save only 0.264s of 60.38s and 0.305s of 62.22s respectively, below 0.5% on both. Stop at the profiling gate. Keep independent generation and the new gate-isolation test. The ten simulator cases passed in 60.20s. All 15 Mac analyzer checks passed in 12.49s, led by whole-file analysis with both models at 3.47s. No model, DSP or playback checks were removed.

### Local end-to-end follow-up

The previous 13.66s increase was concentrated before the first suite. Subtracting Xcode's elapsed interval from its completion timestamp puts the first suite 7.59s into the earlier operation and 54.62s into the later one. The simulator's installation log shows the placeholder install rose from 0.36s to 14.85s, including 12.53s of preflight and patch work on the later run. The time from the app process appearing to the first suite also rose from 6.42s to 19.70s. These intervals are parts of startup. The log does not isolate every cause of launch latency.

| Xcode operation phase | Earlier | Later | Change |
| --- | ---: | ---: | ---: |
| Before first suite | 7.59s | 54.62s | +47.03s |
| Sum of cases | 778.09s | 756.34s | −21.75s |
| Other time between first and last suite timestamps | 23.71s | 24.40s | +0.69s |
| After last suite | 12.88s | 0.58s | −12.30s |
| Total | 822.27s | 835.94s | +13.66s |

**Local changes** — The app tests repeatedly generate the same 44.1 kHz AAC sine. Reuse its immutable encoded bytes by frame count with an 8 MiB limit per test process. Each call writes its own file. WAV, patterned audio, the gated playback fixtures and production code are unchanged. A new test overwrites one file, reopens other copies and checks duration and codec. This differs from the four inexpensive fragmented encodes in task 6. In a local Swift probe, two tones each at 8, 10, 12, 20, 30 and 120 seconds took 8.04/4.58/5.13s originally and 2.20/0.006/0.005s with reuse. The last two batches reused the same process.

The fresh baseline caught a race in the cached-track test. A lossy upgrade under a lossless request triggers another search after the swap. Hold the manual answer, verify exactly two searches, release it, verify the swap and require the third search. This test and the fixture regression each passed 20 consecutive attempts. The attempt parser now also recognizes a complete XCTest result after a partial simulator diagnostic, observed in the cold run.

**Full local measurements** — On the same iPhone 18 Pro simulator with Xcode and iOS 27.2, run the default offline plan with an incremental build, no retries, three build jobs and a fresh result bundle. Time the entire command through exit. Use the build-to-lock boundary, first embedded XCTest timestamp, Xcode elapsed interval and summed result-bundle case durations for attribution. The Xcode operation includes startup and case time. The columns overlap.

| Local run | Build | Build end to first suite | Cases | Xcode operation | Command to exit |
| --- | ---: | ---: | ---: | ---: | ---: |
| Original at `fa7b00e`, shut down | 8.03s | 54.50s | 761.30s | 850.76s | 863.90s |
| Updated, shut down | 9.10s | 47.79s | 736.53s | 804.51s | 820.28s |
| Updated, already booted | 24.38s | 16.07s | 714.79s | 747.23s | 778.57s |

The updated runs took 43.62s (5.0%) and 85.33s (9.9%) less wall time than the fresh baseline. Its single failure added diagnostic work, with 15.33s after the last suite versus under a second in the passing operations. Against the prior **passing** operation of 835.94s, the updated operations saved 31.43s (3.8%) and 88.71s (10.6%). Only the fresh measurements include build and command teardown. Each row is one observation. Machine load changed across runs, especially during the warm build. The warm row excludes the initial boot, which a preceding single-test invocation paid for. Use [the local runner instructions](../../../CONTRIBUTING.md#reusing-a-local-simulator) for repeated checks.

Two additional runs of the same single fixture test with the device booted took 18.68s and 11.08s end to end, including 8.10s and 5.30s from build completion to first suite. After shutdown, the same selection took 46.96s and 41.83s, including 36.53s and 32.93s to first suite. These sequential probes measure startup sensitivity only.

Both updated full runs executed all 19 targets with 4,132 passes, 66 skips, zero failures and zero retries. The raw logs matched Xcode's results for all 4,198 tests. Every earlier passing-run test retained its outcome and the skip digest was unchanged. The only new ID was `BitChordTests/TestAudioTests/testRepeatedTonesHaveIndependentFilesAndRespectDurationAndFormat`. The separate UI plan was outside this benchmark and live-service checks remained disabled.

## Evidence from December 12–14, 2026

### GitHub Actions

Five recent `Tests` runs on main were available. Three were cancelled. The two that reached a verdict used the same [workflow](../../../.github/workflows/tests.yml) as local HEAD, Xcode 27.0, three CPUs and an iPhone 16 simulator. Both ran all 19 targets. The revisions and test populations differ. Use these observations to set priorities. The sample is too small to infer a trend.

| Elapsed time | [Passed · 139aa40](https://github.com/pearleseed/BitChord-iOS/actions/runs/48949721366) | [Failed · fa7956d](https://github.com/pearleseed/BitChord-iOS/actions/runs/49138674550) |
| --- | ---: | ---: |
| Trigger to verdict, including queue and cleanup | 30m 31s | 42m 41s |
| Runner job | 30m 05s | 40m 59s |
| Build for testing | 5m 20s | 6m 13s |
| Simulator creation and boot request | 11s | 19s |
| Audio check and remaining boot wait | 4m 44s | 5m 54s |
| Test step | 19m 05s | 27m 13s |
| Within Test, before first XCTest suite | ~2m 11s | ~2m 41s |
| Within Test, app target | 9m 09s | 12m 58s |
| Within Test, Playback / Automix / AudioCache | 3m 06s / 1m 04s / 57s | 3m 44s / 2m 51s / 1m 29s |

Job and step times come from Actions metadata. The first suite uses the timestamp embedded in XCTest output because the formatter buffers log lines. Target times use the elapsed figure in parentheses from each bundle's XCTest summary once. Nested rows overlap their parent.

- **Testing took 63–66% of job time.** The four listed targets accounted for 75–77% of the Test step. The workflow comment that building dominates deserves an update. The package checkout cache missed on the pass and hit on the failure. Neither run measures a compiled-product cache.
- **Startup matters.** Both logs say `output device present`. About 95s / 199s elapsed before that message and another 190s / 155s before the test command. The latter includes the boot wait. Installing BlackHole contributed no time on these runs. The first-suite gap is separate and needs profiling.
- **A small set of tests is expensive.** The 46 cases in `QualityUpgradeWiringTests` took 200.5s / 237.6s. Its fast-arrival, slow-arrival and stalled-copy deadline cases alone took 72.6s / 105.4s combined. Nine `ShortEndTests` took 63.9s / 81.4s. `TrackAnalyzerTests` varied from 25.6s to 68.5s. Only part of this time may be recoverable.
- **The failed job is a reliability signal.** The log contains a failure and subsequent pass for `testTheTrackLogTimesResolutionAndFirstAudio`, plus repeated first-frame failures in `testAFileWithATwoSecondSilentIntroStartsAtAboutTwoSeconds`. The job failed. Neither failure has been established as harmless or reproduced on the current simulator revision.

### Local checkout at `b68d4bb`

- **Full Mac run** — With a warm build, `scripts/kit-test.sh` took 298.95s wall time for 3,219 cases across 18 bundles. There were 3,157 passes, 62 skips and zero failures. Playback took 162.18s, AudioCache 34.37s and Automix 32.81s, together about 77% of wall time. Within Playback, the nine `ShortEndTests` took 59.81s and eight `CrossfadePlaybackTests` took 35.13s. The silent-intro case passed here on macOS.
- **One regression** — The single-case command in task 2 ran exactly one passing case in 8.23s wall time, including 1.18s of building and 0.001s in the test itself. All 18 bundles launched. For several related checks, batch selectors to pay that overhead once. Count XCTest cases across all bundles because the last bundle can report zero.
- **Mac, Xcode 27.2** — Three consecutive `scripts/kit-test.sh --filter LyricsTests` runs took 77.03s, 17.19s and 15.04s wall time. Reported builds took 52.67s, 1.23s and 1.09s. Each selected 301 tests with 19 skips and zero failures. The first used an existing build directory, rebuilt other modules and overlapped a separate 56-case simulator run. Treat it as a mixed-load sample. The second visited all 18 bundles, with 17 empty selections. Filtering reduces execution, but cannot guarantee a small build.
- **Existing focused simulator result** — The December 14 09:37:59 iPhone 18 Pro, iOS 27.2 result contains 79 passes across six app suites. The result spans 58.52s and test cases sum to 29.69s. The remainder needs attribution. The preceding Xcode build log records a separate 46.05s build for testing. This sample represents a focused run only.
- **Repeated builds** — [The phase checklist](2026-12-12-feature-checklist.md#verification-and-completion) runs `app-build.sh` then `sim-test.sh`. Both request `build-for-testing`, first generic, then device-specific. The latter applies selectors only to `test-without-building`. The build manifest records consecutive 157.16s and 46.05s testing builds. Different destinations and incremental work make the savings uncertain.
- **Full simulator scope** — [PORTING.md](../../PORTING.md#verification) records 4,110 passes and 66 skips at `2ea9213`, then 79 focused passes after `73e7e72`. These historical numbers predate the full implementation check above.

## Global constraints

- Preserve the default offline XCTest plan, `BitChordTests` and all 18 package targets, on pull requests and main. Keep the macOS regression check and iOS-specific coverage. Leave live services opt-in, E2E separate and device acceptance checks intact.
- Keep the simulator lock, three-job local default, `JOBS`, `DEVELOPER_DIR` and simulator overrides. Never reuse stale binaries after edits. Preserve the audio fallback and the current CI retry limit during measurement.
- Keep release builds, signing and publishing separate. [Build IPA](../../../.github/workflows/build-ipa.yml) is manual and does not depend on Tests. [AltStore](../../../.github/workflows/altstore.yml) reacts to publication or manual dispatch. Faster tests alone cannot enforce a release gate.
- Follow [CODEOWNERS](../../../.github/CODEOWNERS) for scripts and workflows. Use one reviewable commit per accepted experiment and attach its before-and-after measurements to the PR. Exclude logs, generated media and result bundles.

## Review focus

| Failure mode | Expected protection |
| --- | --- |
| Mistyped filter or only skipped tests | Mark the requested behavior unverified, even on exit zero. |
| Stale build or omitted extension | Require a fresh build after edits and compare built products before consolidating commands. |
| Boot contention or missing audio | Wait for the selected device, verify output and fall back to serial setup if needed. |
| Timing assertion passes only on retry | Surface both attempts and keep original playback guarantees. |
| Shared fixture leaks state or bypasses the deadline | Share immutable bytes only and prove the intended branch executed. |

## Delivery plan

### Task 1 — Make the baseline reproducible

**Files** — Modify `.github/workflows/tests.yml` and `CONTRIBUTING.md`. Use the existing result bundle at `$RUNNER_TEMP/BitChord.xcresult`.

**Interface** — Record commit, runner, toolchain, device, selection, cache state, queue seconds, build seconds, boot request, audio probe, fallback, readiness wait, first suite, test seconds, job seconds, target counts, skips, failures and retries. Keep missing measurements explicit.

- [x] Reproduce the two CI runs above from Actions step times and XCTest summaries. Check that the failed job still shows the initial failure of the case that passed on retry. A build failure has no test duration.
- [x] Split the audio probe, fallback and boot wait in the timing output. Emit a short summary on success and failure. Keep raw results on failure for seven days. Preserve the original test exit status through formatting and reporting.
- [x] Verify with the local bundle below while available. Expect 79 cases and six suites. On another checkout, supply its own result path and expected selection. Sum numeric `durationInSeconds` on test cases only. In CI, compare unique identifiers and attempts separately, including skipped tests.

```sh
result=.derived/Logs/Test/Test-BitChord-2026.12.14_09-37-59-+0700.xcresult
xcrun xcresulttool get test-results summary --path "$result"
xcrun xcresulttool get test-results tests --path "$result"
```

- [x] Compare at least three matched control and candidate runs for each local pilot, alternating order on equivalent runners and identical source inputs except the proposed change. Separate warm and rebuild samples, failed jobs and cancellations. Use medians for pilots and report p90 only after 20 comparable runs. Record runner minutes alongside elapsed time.

### Task 2 — Shorten the local edit loop

**Files** — Update `CONTRIBUTING.md`, `.github/pull_request_template.md` and the verification section of `docs/superpowers/plans/2026-12-12-feature-checklist.md`. Reuse `scripts/kit-test.sh` and `scripts/sim-test.sh`.

**Interface** — Each focused check records the selector, matching suite names, executed count, skips and failures. Examples from the repository root follow.

```sh
# Package logic, from one regression to its module
scripts/kit-test.sh --filter 'LyricClockTests/testASeekWaitsForThePlayerToMoveAgain'
scripts/kit-test.sh --filter LyricsTests

# Related app suites in one simulator invocation
BITCHORD_SIM_NAME="iPhone 18 Pro" scripts/sim-test.sh \
  -only-testing:BitChordTests/HomeFeedTests \
  -only-testing:BitChordTests/HomeVisibilityTests
```

- [x] Check the single case, a nonexistent selector and a live-only selection with live services disabled. Expect one actual pass, no matches and skips respectively. Count only the first as verification. Group related filters for a feature. For a bug, demonstrate the failure before the fix and rerun the affected suite afterward.
- [x] Compare two separate app runs against the combined command. Expect the same union of test IDs, one build invocation and one simulator lock acquisition. Aim for at least 20% lower median wall time.
- [x] Check whether the generic and selected-device builds provide equivalent coverage. They differ in architecture, so retain both build paths plus the Mac and lint gates. The planned incremental-edit timing comparison was dropped after finding this mismatch.

### Task 3 — Overlap simulator startup with the CI build

**File** — `.github/workflows/tests.yml`. Consume the stage timings from task 1 and keep the same `SIM_UDID` throughout.

- [x] Establish the serial control. Check both the existing-output and missing-output paths with a stubbed probe. A failed fallback must produce a clear setup error before playback starts.
- [x] Move the existing create-and-boot step before the generic build. Keep the audio probe, fallback and blocking `bootstatus` after the build. If fallback runs, verify that an output device is now present. Keep the same runtime and test command. This isolates the effect of boot overlap on the three-core runner.
- [ ] Run the full workflow on a trial branch. Compare total job time, build slowdown, residual wait, time to first suite and test outcomes. Adopt if median time to first suite improves by at least 90s with no job-time or reliability regression. Otherwise restore serial order.
- [ ] If the probe still exceeds 60s, benchmark it separately before changing it. If the first-suite gap remains over 90s, inspect install and launch timestamps in the Xcode test log. Attribute these costs independently before proposing runner or cache changes.

### Task 4 — Investigate the two playback failures

**Files** — `App/BitChordTests/Shell/PlayerControllerTests.swift`, `App/BitChordTests/Shell/ShellTestSupport.swift` and `BitChordKit/Tests/PlaybackTests/SkipSilenceEngineTests.swift`. Inspect `BitChordKit/Sources/Playback/Engine/AudioPlayerEngine+Stop.swift` at `updatePlayingState()`.

**Interface** — Capture a fresh track ID, resolution event, ready state, first-audio event, first processed frame and engine position for the relevant case. Keep diagnostic output test-local.

- [ ] Run both cases without automatic retries, alone and in their suites on the CI simulator. Reproduce under ordinary runner load. Record first-attempt outcomes. A host pass alone cannot clear a simulator failure.

```sh
scripts/sim-test.sh \
  -only-testing:BitChordTests/PlayerControllerWiringTests/testTheTrackLogTimesResolutionAndFirstAudio \
  -only-testing:PlaybackTests/SkipSilenceEngineTests/testAFileWithATwoSecondSilentIntroStartsAtAboutTwoSeconds
```

- [x] Check the ordering hypothesis. The engine can publish `isPlaying` before the item meets the extra readiness condition for logging. If confirmed, use the existing bounded `waitUntil` for this play's log entries and retain both assertions. Suppressing either event must still fail the test.
- [x] Trace the first frame before changing the silence test. Preserve position ≥1.7s and <2.3s and first frame >1.4s. If audio really starts early, file a playback defect and fix it under a separate regression test. Do not discard early frames, widen tolerances or add retries.
- [ ] Require 20 consecutive first-attempt passes of each affected case plus a full simulator pass before calling the failure resolved. If unreproduced, leave it open and keep the attempts visible.

### Task 5 — Reduce real-time work in the highest-cost cases

**Files** — Under `App/BitChordTests/Shell/`, use `PlaybackIntegrationTests+TheSecondLookOf.swift`, `PlaybackIntegrationTests+WavAudioStart.swift` and `PlaybackIntegrationTests+FragmentedHLS.swift`. Read the production decision in `App/BitChord/Services/QualityUpgradeController+Log.swift` without changing production deadlines.

**Interface** — Reuse the existing `controller(..., proofClock:)`, `shortProof` and `answerWithSegmentedCopy(..., seconds:delay:)`. Separate fixture generation time from the proof interval.

- [x] First assert that the fast-arrival proof is still pending past its deadline, then swaps to `#hifi` and plays. A fixture that finishes before the deadline must fail this added check. Preserve the slow case's automatic and manual refusals, search counts of one then two, stalled-copy refusal and absence of a swap.
- [x] Pilot the fast case alone with the existing 6s short deadline, a 48s track and 4s segments delayed by 800ms each. Nominal transfer is 9.6s. Verify actual timing from the proving phase and retain the real cache, decoder and player. Reject the fixture if the swap occurs too early to exercise the deadline or approaches the 30s ceiling under load.
- [x] The slow and stalled cases already use `shortProof`. Profile the two 120s encodes per case and cache reads before further changes. Preserve the distinction between the 4.5s segment interval and 5s stall threshold. Never substitute the injected `prove` closure here because that bypasses the arrival logic.
- [x] Run `scripts/sim-test.sh -only-testing:BitChordTests/QualityUpgradeWiringTests`. Require all original identifiers, the new boundary checks and 20 clean focused repetitions. Target a 25% median reduction across the three deadline cases. Revert any timing shortcut that loses branch coverage.

### Task 6 — Reuse audio fixtures only where measured

**Files** — `BitChordKit/Tests/PlaybackTests/ShortEndTests.swift` and `BitChordKit/Tests/PlaybackTests/Support/FragmentedAAC.swift`.

**Interface** — Within `ShortEndTests`, share only an immutable payload of `(data: Data, firstEnd: Int, firstSeconds: Double)` for the fixed 12s AAC file with 2s segments. Each `arrivingCopy(id:)` still creates a new gate, cache, directory and player item.

- [x] Time `FragmentedAAC.make` separately from real playback. Proceed only if repeated encoding is material. Add `testArrivingCopiesHaveIndependentGates`. Open the first source and fail the second, then assert the first still reads its tail and the second reports the injected failure.
- [ ] **Declined after profiling.** Generate the immutable payload once per suite process with isolated initialization. Keep playback past the first-fragment boundary, buffering, recovery and preloading assertions. Confirm one encoding per process and no state leakage in reversed order.
- [x] Run `scripts/kit-test.sh --filter ShortEndTests` and `scripts/sim-test.sh -only-testing:PlaybackTests/ShortEndTests`. Keep the change only with a 10% median suite gain and unchanged outcomes. Leave Automix model and DSP checks intact. Profile `BitChordKit/Tests/AutomixTests/TrackAnalyzerTests.swift` separately if it remains a top contributor.

## Rollout and release decision

| Decision | Proposed criterion |
| --- | --- |
| Fast local feedback | Keep the warm single-case median under 10s and Lyrics module median under 20s on this Mac. Report rebuilds separately. |
| Full CI | Aim for 15% lower median trigger-to-verdict time against matched successful controls. Report queue and runner time separately. |
| Efficiency | No increase in median runner minutes per comparable completed run. Track cancelled minutes and first-attempt failures separately. |
| Correctness | Same expected test IDs and targets, explained additions and skips, zero new failures, no worse retry rate. Revert an experiment independently if these regress. |

These are proposed acceptance thresholds. Two completed CI observations cannot establish expected savings. Avoid sharding until a measured split beats the extra runner, transfer, startup and audio contention costs. Keep selective execution local.

For a feature or fix, record the focused evidence in the PR and require the full plan for the candidate revision. Before distributing an IPA, match its commit to a successful full run, inspect first-attempt failures, and finish the applicable [device and live checks](../../PORTING.md). If the commit changed, reverify it. Make any automated publication gate a separate maintainer decision.
