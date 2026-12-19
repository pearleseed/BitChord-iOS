# BitChord 1.3 Upgrade Validation

19 December 2026 · Branch `codex/phased-upgrade` from `a83d5aa` · Audit: [UPGRADE-AUDIT-1.3.md](UPGRADE-AUDIT-1.3.md)

## Commits by phase

| Phase | Commit | Summary |
| --- | --- | --- |
| Audit & plan | `62c3b39` | Audit findings and phased validation plan |
| Phase 1 · Downloads | `a1f483b` | Protect download indexes, recover failed commits and preserve shared files |
| Phase 1 · Replay | `1a6b8c1` | Require complete Replay snapshots and recover interrupted restores |
| Phase 1 · Lint baseline | `11c3f37` | Refresh existing lint locations and retire resolved findings (1,019 → 1,007) |
| Phase 2a · Batch & SQLite | `4370e24` | Batch download queue snapshots and persist only changed library rows |
| Phase 2a · Verification | `b87620e` | Verify large library edits (100/1,000/10,000) and paused batch restart behavior |
| Phase 2b · Read-ahead | `4c761e6` | Stop permanent/terminal read-ahead retries (`noCopy`, `notProgressive`), scope speculative refusals, align `copyKey`, and observe `readAheadScope` settings |
| Phase 2c · Home/Art/Offline | `0454a89` | Gate hidden Home weekly highlights with `NSCalendarDayChanged` rollover, drop synchronous `diskImage` decode in favor of retained mini-player thumbnail, and load `OfflineBackup` asynchronously with upstream source/size metadata |
| Phase 3 · Home consistency | `7bb2769` | Keep mixed Home shelves visible, skip hidden mix preview fetches, and unify Recents classifier across all four labels |
| Phase 4 · L10n & Widgets | `4919796` | Complete 42 `Browse.xcstrings` keys across 16 locales, localize weekly chart axis labels, add 4 Control Center keys to `Localizable.xcstrings` across 16 locales, update `PlaybackControls.swift` with `SharedStrings.resource(...)` |

Diff scope across `a83d5aa..4919796`: 64 files changed (+6,734 / -629 lines; primarily `.xcstrings` translations).

## Final verification results

| Suite | Command | Result |
| --- | --- | --- |
| Host XCTest (18 bundles) | `scripts/kit-test.sh` | **3,205 passed**, 63 skipped, 0 unexpected failures (3,268 executed; +19 vs baseline 3,186) |
| Host Swift Testing | `scripts/kit-test.sh` | **131 passed** across 18 bundle runs (+4 vs baseline 127) |
| Expected assertion failure | `SourcesTests.DashPlaybackTests` line 79 | 1 expected failure (`AVFoundation now plays a local playlist over remote segments`) — unchanged from baseline |
| Simulator app suite | `BITCHORD_SIM_NAME="BitChord QA" scripts/sim-test.sh -only-testing:BitChordTests` | **1,136 passed**, 0 failed, 1 skipped (`LiveWiringTests.testTheAppsResolverYieldsAPlayableStreamForSongsAndVideos()`) |
| Python script & catalog tests | `python3 -m unittest discover -s scripts/tests` | **32 passed**, 0 failed (+1 catalog parity check) |
| Repository lint | `bash scripts/lint.sh` | **Passed** (`.swiftlint-baseline.json` at **1,007** entries, down from **1,019** at `a83d5aa`) |

### Host XCTest breakdown (`scripts/kit-test.sh`)

| Bundle | Executed | Skipped | Failures |
| --- | ---: | ---: | ---: |
| `AudioCacheTests` | 146 | 2 | 0 |
| `AudioDSPTests` | 111 | 0 | 0 |
| `AutomixTests` | 173 | 3 | 0 |
| `BitChordCoreTests` | 172 | 0 | 0 |
| `CanvasTests` | 99 | 7 | 0 |
| `DownloadsTests` | 207 | 2 | 0 |
| `InnerTubeTests` | 319 | 11 | 0 |
| `IntegrationsTests` | 83 | 0 | 0 |
| `ListenTogetherTests` | 132 | 1 | 0 |
| `LyricsTests` | 308 | 19 | 0 |
| `NetworkLibraryTests` | 113 | 2 | 0 |
| `PlaybackPolicyTests` | 194 | 2 | 0 |
| `PlaybackQueueTests` | 294 | 0 | 0 |
| `PlaybackTests` | 204 | 1 | 0 |
| `ReplayTests` | 136 | 0 | 0 |
| `SourcesTests` | 257 | 2 | 0 (1 expected) |
| `StreamResolutionTests` | 189 | 8 | 0 |
| `ThemingTests` | 131 | 3 | 0 |

## Targeted regressions & measurements

- **Phase 1 (Data integrity):** Strict throwing Replay snapshots abort pushes before remote mutations on unreadable/missing months; interrupted restores preserve recovery state; DownloadLibrary blocks destructive writes/cleanup on failed loads, retains edits across restart recovery, and checks all path aliases before pruning.
- **Phase 2a (Downloads):** 1,000-track paused batch enqueue emits 1 initial queue snapshot; SQLite triggers confirmed single-track edits leave unrelated rows untouched at 100, 1,000, and 10,000 rows (`DownloadBatchTests`).
- **Phase 2b (Read-ahead):** Permanent `StreamResolutionError` refusals stop speculative retries for 5 minutes or until `readAheadScope` changes; `AudioCacheError.noCopy` and `.notProgressive` stop on attempt 1 without poisoning `refusedAt`; transient (`noPlayableStream`, `URLError(.timedOut)`) and HTTP 403 errors still retry and recover; explicit playback is never blocked (`ReadAheadTests+Refusals`, `ReadAheadWiringTests` 36/36).
- **Phase 2c (Home, Artwork, Offline Backup):**
  - Hidden weekly highlights issue 0 queries; `WeeklyHighlightsRequest` refreshes on re-enable, `NSCalendarDayChanged` midnight/month rollover, listener switch, and manual refresh (`HomeIdentityTests`).
  - `HomePersonalization.compose` measured **22.74–26.24 ms** across 100 iterations on a 20×20 (400-item) feed (~0.23–0.26 ms/call), so memoization was intentionally omitted.
  - `PlayerArtworkLoader.standIn(for:)` uses only the track+URL-keyed retained mini-player thumbnail and in-memory cache; `diskImage(for:pixels:)` and `diskMisses` were removed (`PlayerArtworkWarmerTests`, `ArtworkImageCacheTests`).
  - `OfflineBackup` loads `offline-backup.json` off the main actor, merges early `note` calls (newer `seenAt` wins, 2,000-entry limit), awaits load before `songs`/`flush`, filters off-main, and formats source + summed complete byte sizes via `DownloadStorageUsage.formatted` (`OfflineBackupTests`).
- **Phase 3 (Home consistency):** Mixed `[playlist, song, unknown]` shelves preserve non-hidden and unknown items in both orders across every single-type toggle; `HomeMixPreview` skips `browseSongs` fetches when `.songs` is hidden while keeping playlist navigation and continuation `hideVideos` filtering; all 4 Recents labels (`Recents`, `Recently played`, `Gần đây`, `最近`) share `HomeVisibility.isRecentsShelf` (`HomeVisibilityTests+Consistency`, 51/51 Home suite).
- **Phase 4 (Localization & Control Center):** All 42 `Browse.xcstrings` keys (including `home_weekly_axis_day`, `home_weekly_axis_minutes`) and 4 Control Center keys (`widget_play_pause`, `widget_control_play_pause_description`, `widget_control_next_description`, `widget_control_like_description`) have verified non-empty translations and matching format specifiers in all 16 shipped locales. `SharedStrings.resource(...)` resolves `Localizable` directly from `BitChord.app` inside `BitChordWidgetExtension.appex` without adding duplicate catalogs to the extension target.

## Not checked / device-only items remaining before release

- Physical iPhone and iPad checks: background playback, Automix/crossfade, audio interruptions, offline transitions, and Low Data Mode / cellular read-ahead behavior.
- Signed Home Screen widgets, Live Activities, and Control Center toggles on a real iOS 18+ device across system language changes, VoiceOver, dark mode, RTL (`he`), and accessibility Dynamic Type sizes.
- Release-build 30-repetition cold/warm benchmark (median/p95 launch, Home interaction, player expansion, first audio, main-thread stalls, peak memory, network bytes, and energy) against `a83d5aa`.
- Live Google Drive sync/restore verification and YouTube/add-on network requests against disposable accounts (not executed; all sync/network checks used fakes/stubs).
- `BitChordUITests` end-to-end UI suite was not run in this pass.
- Review `SourcesTests.DashPlaybackTests` line 79 on all supported iOS versions (17+) before retiring its expected failure.
