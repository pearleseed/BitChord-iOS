# BitChord test performance implementation plan

> **For agentic workers** — Use `superpowers:subagent-driven-development` or `superpowers:executing-plans` for implementation. Check off each step as its evidence is recorded.

**Goal** — Give developers a fast answer after an edit and shorten the time to a trustworthy release decision.

**Architecture** — Keep focused local checks and one full simulator job. Start simulator boot earlier, remove redundant work and optimize the slowest measured tests. Compare each change against an unchanged control before adopting it.

**Tech stack** — XCTest, SwiftPM, Xcode, GitHub Actions and the existing zsh scripts.

**Spec** — [Verification requirements](../../../CONTRIBUTING.md#build-and-test), [phase completion checklist](2026-12-12-feature-checklist.md#verification-and-completion) and the evidence and acceptance criteria below. This is a proposal. No test or workflow behavior has changed.

## What to do first

1. **During development**, run one relevant host filter or group simulator selectors into one invocation. Confirm the requested tests ran. Reserve full regression for the documented checkpoints.
2. **In CI**, measure startup separately and try booting the simulator during compilation. The combined audio and readiness step alone took almost as long as the build.
3. **In XCTest**, investigate the failed audio assertions and accelerate the three quality-upgrade deadline cases. Keep real playback coverage. Benchmark fixture reuse before applying it elsewhere.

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
- **Full simulator scope** — [PORTING.md](../../PORTING.md#verification) records 4,110 passes and 66 skips at `2ea9213`, then 79 focused passes after `73e7e72`. This analysis did not rerun the full simulator plan. CI results above predate local HEAD.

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

- [ ] Reproduce the two CI runs above from Actions step times and XCTest summaries. Check that the failed job still shows the initial failure of the case that passed on retry. A build failure has no test duration.
- [ ] Split the audio probe, fallback and boot wait in the timing output. Emit a short summary on success and failure. Keep raw results on failure for seven days. Preserve the original test exit status through formatting and reporting.
- [ ] Verify with the local bundle below while available. Expect 79 cases and six suites. On another checkout, supply its own result path and expected selection. Sum numeric `durationInSeconds` on test cases only. In CI, compare unique identifiers and attempts separately, including skipped tests.

```sh
result=.derived/Logs/Test/Test-BitChord-2026.12.14_09-37-59-+0700.xcresult
xcrun xcresulttool get test-results summary --path "$result"
xcrun xcresulttool get test-results tests --path "$result"
```

- [ ] Compare at least three matched control and candidate runs for each pilot, alternating order on equivalent runners and identical source inputs except the proposed change. Separate warm and rebuild samples, failed jobs and cancellations. Use medians for pilots and report p90 only after 20 comparable runs. Record runner minutes alongside elapsed time.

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

- [ ] Check the single case, a nonexistent selector and a live-only selection with live services disabled. Expect one actual pass, no matches and skips respectively. Count only the first as verification. Group related filters for a feature. For a bug, demonstrate the failure before the fix and rerun the affected suite afterward.
- [ ] Compare two separate app runs against the combined command. Expect the same union of test IDs, one build invocation and one simulator lock acquisition. Aim for at least 20% lower median wall time.
- [ ] Compare `scripts/app-build.sh` followed by `scripts/sim-test.sh` with `scripts/sim-test.sh` alone on the same source, including an incremental app edit. Verify app, widget, share extension, test bundles, architecture and destination requirements. Remove the extra invocation from the checklist only if equivalent for that checkpoint. Keep the generic command for generic compile coverage. Preserve `scripts/kit-test.sh` and `scripts/lint.sh` at full regression.

### Task 3 — Overlap simulator startup with the CI build

**File** — `.github/workflows/tests.yml`. Consume the stage timings from task 1 and keep the same `SIM_UDID` throughout.

- [ ] Establish the serial control. Check both the existing-output and missing-output paths with a stubbed probe. A failed fallback must produce a clear setup error before playback starts.
- [ ] Move the existing create-and-boot step before the generic build. Keep the audio probe, fallback and blocking `bootstatus` after the build. If fallback runs, verify that an output device is now present. Keep the same runtime and test command. This isolates the effect of boot overlap on the three-core runner.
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

- [ ] Check the ordering hypothesis. The engine can publish `isPlaying` before the item meets the extra readiness condition for logging. If confirmed, use the existing bounded `waitUntil` for this play's log entries and retain both assertions. Suppressing either event must still fail the test.
- [ ] Trace the first frame before changing the silence test. Preserve position ≥1.7s and <2.3s and first frame >1.4s. If audio really starts early, file a playback defect and fix it under a separate regression test. Do not discard early frames, widen tolerances or add retries.
- [ ] Require 20 consecutive first-attempt passes of each affected case plus a full simulator pass before calling the failure resolved. If unreproduced, leave it open and keep the attempts visible.

### Task 5 — Reduce real-time work in the highest-cost cases

**Files** — Under `App/BitChordTests/Shell/`, use `PlaybackIntegrationTests+TheSecondLookOf.swift`, `PlaybackIntegrationTests+WavAudioStart.swift` and `PlaybackIntegrationTests+FragmentedHLS.swift`. Read the production decision in `App/BitChord/Services/QualityUpgradeController+Log.swift` without changing production deadlines.

**Interface** — Reuse the existing `controller(..., proofClock:)`, `shortProof` and `answerWithSegmentedCopy(..., seconds:delay:)`. Separate fixture generation time from the proof interval.

- [ ] First assert that the fast-arrival proof is still pending past its deadline, then swaps to `#hifi` and plays. A fixture that finishes before the deadline must fail this added check. Preserve the slow case's automatic and manual refusals, search counts of one then two, stalled-copy refusal and absence of a swap.
- [ ] Pilot the fast case alone with the existing 6s short deadline, a 48s track and 4s segments delayed by 800ms each. Nominal transfer is 9.6s. Verify actual timing from the proving phase and retain the real cache, decoder and player. Reject the fixture if the swap occurs too early to exercise the deadline or approaches the 30s ceiling under load.
- [ ] The slow and stalled cases already use `shortProof`. Profile the two 120s encodes per case and cache reads before further changes. Preserve the distinction between the 4.5s segment interval and 5s stall threshold. Never substitute the injected `prove` closure here because that bypasses the arrival logic.
- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/QualityUpgradeWiringTests`. Require all original identifiers, the new boundary checks and 20 clean focused repetitions. Target a 25% median reduction across the three deadline cases. Revert any timing shortcut that loses branch coverage.

### Task 6 — Reuse audio fixtures only where measured

**Files** — `BitChordKit/Tests/PlaybackTests/ShortEndTests.swift` and `BitChordKit/Tests/PlaybackTests/Support/FragmentedAAC.swift`.

**Interface** — Within `ShortEndTests`, share only an immutable payload of `(data: Data, firstEnd: Int, firstSeconds: Double)` for the fixed 12s AAC file with 2s segments. Each `arrivingCopy(id:)` still creates a new gate, cache, directory and player item.

- [ ] Time `FragmentedAAC.make` separately from real playback. Proceed only if repeated encoding is material. Add `testArrivingCopiesHaveIndependentGates`. Open the first source and fail the second, then assert the first still reads its tail and the second reports the injected failure.
- [ ] Generate the immutable payload once per suite process with isolated initialization. Keep playback past the first-fragment boundary, buffering, recovery and preloading assertions. Confirm one encoding per process and no state leakage in reversed order.
- [ ] Run `scripts/kit-test.sh --filter ShortEndTests` and `scripts/sim-test.sh -only-testing:PlaybackTests/ShortEndTests`. Keep the change only with a 10% median suite gain and unchanged outcomes. Leave Automix model and DSP checks intact. Profile `BitChordKit/Tests/AutomixTests/TrackAnalyzerTests.swift` separately if it remains a top contributor.

## Rollout and release decision

| Decision | Proposed criterion |
| --- | --- |
| Fast local feedback | Keep the warm single-case median under 10s and Lyrics module median under 20s on this Mac. Report rebuilds separately. |
| Full CI | Aim for 15% lower median trigger-to-verdict time against matched successful controls. Report queue and runner time separately. |
| Efficiency | No increase in median runner minutes per comparable completed run. Track cancelled minutes and first-attempt failures separately. |
| Correctness | Same expected test IDs and targets, explained additions and skips, zero new failures, no worse retry rate. Revert an experiment independently if these regress. |

These are proposed acceptance thresholds. Two completed CI observations cannot establish expected savings. Avoid sharding until a measured split beats the extra runner, transfer, startup and audio contention costs. Keep selective execution local.

For a feature or fix, record the focused evidence in the PR and require the full plan for the candidate revision. Before distributing an IPA, match its commit to a successful full run, inspect first-attempt failures, and finish the applicable [device and live checks](../../PORTING.md). If the commit changed, reverify it. Make any automated publication gate a separate maintainer decision.
