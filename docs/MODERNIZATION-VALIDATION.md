# Modernization validation, 18 December 2026

This pre-release record covers phases 4–7 of the [modernization plan](MODERNIZATION-PLAN.md). Checkboxes in the plan represent acceptance criteria. A local passing test cannot establish performance on physical devices or the outcome of a hosted CI job.

## Local evidence

| Area | Observed result |
| --- | --- |
| Full simulator plan | Three consecutive randomized runs on BitChord QA, two parallel workers, no retries. Each recorded 4,386 passing test IDs, 66 skipped and zero failures. Parameterized rows count once per parent. The runs started at 14:11, 14:20 and 14:29 local time. |
| BitChordKit | Three consecutive host passes during stabilization. After the Discord fix the full normal and Thread Sanitizer runs each recorded 3,307 passing test IDs, 62 skipped and zero failures. No race reports. The final test-only PCM change was checked separately and with another full normal host run. |
| PCM measurement | Cold startup had recorded one allocation in the simulator. The steady-state check now warms each of four formats once and measures eight decode/encode pairs per format with iteration overhead outside the measured section. All 32 pairs recorded zero allocations on the host. Cold-start allocation is outside this measurement. |
| Architecture | Four coordinators now compose the app. The main AppModel files have 319 and 331 lines. No direct AppModel.current reads remain in feature views. |
| Replay | A new test reproduced data loss when the SQLite path was blocked. Reopening the store now preserves imported history in both storage modes. Cleanup retains unrelated JSON and directories. A missing SQL table propagates a read error. |
| Playback and widgets | 14 focused simulator checks passed, including pausing during a crossfade, swapping quality, reporting first audio, switching lyric providers, login resume and artwork sizes. |
| Offline UI | Six tests passed on BitChord QA. Coverage includes Settings search, export and import controls, import confirmation, both device folders and Search. The catalogue uses a debug-only offline session. The import test stops before file selection. |
| Accessibility | The four primary tabs passed XCTest accessibility audits at default and AX3 sizes. The system keyboard is dismissed before auditing Search. Now Playing and a separate dark appearance run remain unverified. |
| Localization | All 1,314 keys in the main string catalogue contain 16 locales. The count does not assess translation quality. |
| Regression tests | 48 XCTest cases and four Swift Testing tests passed across Replay, backup, localization and performance. All 30 Python tests passed, including parameterized Swift Testing, parallel Xcode output and ambiguous suite names. |
| Settings | The settings test verifies that initialization makes no credential-store reads or writes and that IDs containing commas and equals signs survive reloading. It passed on macOS and iOS. Legacy Android import still has its own fixture. |
| Audio cache | A reader now checks again for newly committed bytes before opening a fetch. The simulator cache suite ran 141 tests with 2 skips and no failures. The two-reader disconnect test checks both returned data and upstream requests. |
| Discord | A cancelled clear or song update could advance the client generation after a newer task had started. The regression test reproduced a generation increase from 1 to 3 before the fix and no change afterward. The original pause, reconnect and skip scenario passed on the simulator. |
| App sanitizer | The initial run detected a DSP reset during rendering. A per-deck atomic gate defers teardown and never blocks the audio callback. A buffer bypasses DSP if another callback holds the gate. After the DSP change and before the Discord update, 1,079 app tests passed and one was skipped with TSan and Main Thread Checker enabled. No race or main-thread violations were reported. |
| Test isolation | The three test directories contain 57 Task.sleep references, down from 296. There are no Thread.sleep calls in Swift or direct FileManager.default.temporaryDirectory references in the three test directories. The Spotify cookie-switch test now waits for an explicit signal and checks that late results cannot displace a newer token. |
| Release | `scripts/make-ipa.sh` and a separate `scripts/verify-ipa.sh` invocation passed for `build/modernization/BitChord-1.1.2-12.ipa`. SHA-256 is `4420f548f2b34c363db007237484d4b6d169ea39f2d4655c3e50f22d5f6c5c8e`. Debug simulator linking reported duplicate run paths, and Xcode skipped metadata extraction for a target without AppIntents. |
| Lint | The repository lint script passes against 1,033 inherited SwiftLint findings, down from 1,035. No new file, rule and source-line combination was added to the baseline. Unbaselined lint is still outstanding. |

## Simulator performance sample

XCTest clock means across three measured iterations on BitChord QA. Timing includes the work named in each row. These are local observations without a matching pre-change trace.

| Work | Mean |
| --- | ---: |
| Audio DSP, 200 blocks of 4,096 frames | 24 ms |
| Artwork, 20 three-pass blurs at 128 × 128 | 38 ms |
| Replay, 100 records plus flush and summary | 5 ms |
| Automix, 20 SQLite save and load pairs | 3 ms |

The three-second M4A fixture completed below the displayed millisecond resolution. XCTest reports whole-process peak memory. Measuring the 60 MB tagging budget requires an allocation trace with a full-size fixture.

## Open acceptance criteria

The archived QA checksum above belongs to the earlier 1.1.2 test build. Use the [GitHub release](https://github.com/pearleseed/BitChord-iOS/releases/tag/v1.2) for the distributed 1.2 checksum.

The checked items cover MOD-017, MOD-018, MOD-030 and MOD-031. The remaining items have partial evidence. In particular, manual backup file reading and export run off the main actor, but applying a restore with rollback is still synchronous. The performance targets need device traces, CI results and a comparison baseline before the performance and release criteria can be signed off.

## Remaining device and service checks

| Dependency | Impact and verification |
| --- | --- |
| Provisioning | The QA IPA used ad hoc signatures. Inspect a provisioned build and its embedded profiles for app groups and the required CarPlay and Siri capabilities. Exercise playback commands through Siri and the CarPlay dashboard. |
| Universal links | The QA build does not establish domain association. Verify the signed associated domains, the deployed AASA file and cold and warm launches from an HTTPS link. |
| OAuth accounts | Offline fixtures cannot establish provider acceptance. Use test credentials to exercise sign-in, token renewal, Drive upload and restore, and revocation. |
| Device profiling | Record Instruments traces for launch, playback, scrolling, idle energy, allocations and audio callbacks on the same device and workload across revisions. Check accessibility with VoiceOver, increased contrast, reduced motion and reduced transparency. |
