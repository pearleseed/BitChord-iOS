# Porting BitChord to iOS

For the current iOS release, see the [1.2 changes](../CHANGELOG.md), [feature map](FEATURES.md) and [local validation](MODERNIZATION-VALIDATION.md). The dated evidence below describes each phase at the time it was tested.

**64 of 71 baseline features are checked.** Seven have working code but still need device, account, or signing checks. The [December audit](#7-december-2026-parity-audit) adds 43 follow-ups against Android 1.10.1.

[Feature checklist](#2-feature-checklist) · [Open integrations](#open-integrations) · [Prioritized backlog](#backlog) · [Phase roadmap](superpowers/plans/2026-12-12-feature-checklist.md#phase-roadmap) · [Verification](#verification) · [Platform decisions](#4-platform-gaps)

## 1. App summary

BitChord is a native SwiftUI music player for iOS 17+. It supports signed-out YouTube Music playback, personal libraries, offline listening, alternative sources, lyrics, Automix, Replay and social listening. The portable modules also target macOS 14 for testing.

**Snapshot · December 12, 2026** — iOS `139aa403` compared with [upstream `06b6585`](https://github.com/kushagrasinghx/BitChord/tree/06b658585891248bb7dafa117000b22540a96673). The original checklist started with [Android 1.7](https://github.com/kushagrasinghx/BitChord/tree/v1.7). A checkmark records the baseline implementation and its documented coverage. Some checks still require live services or hardware. The counts come from the existing records. No tests were rerun for this snapshot.

### Backlog

The [21 phase plans](superpowers/plans/2026-12-12-feature-checklist.md#phase-roadmap) group the 50 tasks into updates of two or three tasks each. Phases 01–09, 11–15, 17, T29 and T46 have implementation and automated test evidence below; T30 and T45 have offline verification evidence pending live OAuth credentials; Phases 18–20 (T01–T07) have offline/simulator verification evidence pending physical hardware, remote observation, or domain/signing grants; Phase 21 (T49–T50) closed with two independent NO-GO / DEFER feasibility decisions. **9 tasks remain open.** Continue closing the remaining hardware, account, domain, and signing checks in [Open integrations](#open-integrations), T30, and T45 when equipment, credentials, and grants are available. Run `python3 scripts/porting-progress.py` to count the boxes below by phase.

| Work | Open | What to do |
| --- | ---: | --- |
| [Existing integrations](#open-integrations) | 7 | Verify T01–T07 on the relevant device or account. Coordinate domain and signing changes early. |
| [P0 · Privacy and source restrictions](#p0) | 0 | Party and provider policy tests passed. See the release checks below. |
| [P1 · Reliability and large libraries](#p1-reliability) | 0 | Automated unit and simulator checks passed for T13–T22; live network/hardware checks remain in V1–V4. |
| [P1 · Queue, library and discovery](#p1-library) | 1 | Complete live Spotify OAuth verification for T30. |
| [P2 · Playback, artwork and sharing](#p2-player) | 0 | Automated unit and simulator checks passed for T32–T44; live service, hardware and interactive checks remain in V2, V4 and V6. |
| [P2 · Backup, files and devices](#p2-devices) | 1 | Complete live Google Drive OAuth verification for T45 (T49–T50 closed as NO-GO / DEFER investigations). |

Use the [execution order and dependencies](superpowers/plans/2026-12-12-feature-checklist.md#execution-order) to pick a task. The IDs follow checklist order. An unchecked item records remaining work without implying that development has started.

### Open integrations

| Plan | Already implemented | Remaining acceptance check |
| --- | --- | --- |
| [T01](superpowers/plans/2026-12-12-system-surfaces.md#t01) · Background playback | Audio session, remote commands and now-playing metadata | Lock an iPhone, interrupt playback and verify Control Center and headset commands. |
| [T02](superpowers/plans/2026-12-12-system-surfaces.md#t02) · Audio output | System picker and volume controls | Switch AirPods and AirPlay routes, then disconnect while paused. |
| [T03](superpowers/plans/2026-12-12-system-surfaces.md#t03) · Discord | Login, gateway client and presence preview | Observe a real status from a second client. Check reconnect, disable and logout. |
| [T04](superpowers/plans/2026-12-12-system-surfaces.md#t04) · Links and sharing | Custom scheme, parser and share inbox | Test cold and warm sharing. HTTPS party invites need host association and a signed entitlement. |
| [T05](superpowers/plans/2026-12-12-system-surfaces.md#t05) · Widgets | Small and medium views, snapshot and intent handlers | Verify timeline refresh and button delivery with a suspended app. |
| [T06](superpowers/plans/2026-12-12-system-surfaces.md#t06) · CarPlay | Browse templates and transport controls | Verify the audio entitlement, simulator and signed head-unit behavior. |
| [T07](superpowers/plans/2026-12-12-system-surfaces.md#t07) · Siri | Media intent handler, search and resume | Verify the signed capability and spoken requests on a device. |

### Developer map

| Need | Start here |
| --- | --- |
| Find the Swift implementation | [Module map](../BitChordKit/Package.swift) · [SwiftUI screens](../App/BitChord/Features) · [App services](../App/BitChord/Services) |
| Check integration wiring | [App configuration](../App/Config) · [Shared core](../App/SharedCore) · [Widget code](../App/SharedWidget) · [CarPlay](../App/BitChord/CarPlay) · [Intents](../App/BitChord/Intents) |
| Find test coverage | [Package tests](../BitChordKit/Tests) · [App tests](../App/BitChordTests) · [UI tests](../App/BitChordUITests) |
| Understand platform choices | [Exclusions](#3-out-of-scope) · [Platform equivalents](#4-platform-gaps) · [Dependencies](#5-dependencies) · [Risks and Q1–Q15](#6-risks-and-open-questions) |

### Verification

Run the affected tests first. For example, use `scripts/kit-test.sh --filter ListenTogetherTests` for party logic or `scripts/sim-test.sh -only-testing:BitChordTests/HomeScreenWidgetTests` for widget wiring. Follow the [build and test guide](../CONTRIBUTING.md#build-and-test) for the full regression run.

The [six additional acceptance checks](superpowers/plans/2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) cover search startup, gestures, profiles, media and network playback, social sessions, and sharing. They supplement the baseline evidence and are excluded from the 50 tracked tasks.

**Phases 01–03 · December 12, 2026** — Local branch `feature/phases-01-03` on macOS 27.2.1. Each §7 result names the suite for `scripts/kit-test.sh --filter <suite>` or `BITCHORD_SIM_NAME="iPhone 18 Pro" scripts/sim-test.sh -only-testing:BitChordTests/<suite>` on iOS 27.2. `QuickPreferenceTests` verified all three preferences across reload, old backups and export/import. The final full Mac package run had 3,009 passes, 64 skips and no failures.

The first full iOS simulator run had 3,843 passes, 68 skips and three failures. After the fixes, all 133 tests in the 20 affected suites passed on the iPhone 18 Pro simulator, including the Settings cache slider, provider URL replacement and disabling Spotify during cookie lookup. The full simulator suite was not repeated. The app build and lint checks passed.

- **V5 partly verified** — `BITCHORD_LIVE_TESTS=1 BITCHORD_PARTY_SERVER=<local-binary> scripts/kit-test.sh --filter PartyLiveE2ETests` passed with two Mac clients and the Go server built from `06b6585`. Physical iPhone/Android pairing, QR handoff and queue restoration remain release checks.
- **V6 partly verified** — Preference backup tests use disposable settings and files. Manual Files picker cancellation and confirmation, physical audio routes and on-device listening remain unverified.

**Phase 04 · December 13, 2026** — Local branch `codex/phase-04`. The final `scripts/kit-test.sh` run passed 3,031 tests with 64 skips. `scripts/app-build.sh` and `scripts/lint.sh` passed. The full `BITCHORD_SIM_NAME="iPhone 18 Pro" scripts/sim-test.sh` run had 3,874 passes, 68 skips and one failure in the cached FLAC diagnostic assertion. After the review fixes, two overlapping focused simulator runs passed all 75 and 81 selected tests, including `QualityUpgradeWiringTests.testAFullyCachedLosslessTrackGetsNoSecondLook`. The full simulator run was not repeated.

- **Profile boundary** · `c67a5d8`, `7734b81` · `SessionScopeTests` and `PlaybackHistoryTrackerTests` verified delayed authentication cannot move a play across profiles. `ScrobbleOutboxTests` verified temporary Keychain read failures preserve pending listens. `ScrobblingWiringTests` switched profiles with a pending deletion and an offline listen. The new profile kept its own history and only the original profile submitted the listen on return. The last track in a queue submitted once.
- **V3 partly verified** · Offline `HomeFeedTests`, `LibraryTests`, `PlaylistManagementTests` and `AccountWriteTests` covered listener changes, the five-pin limit and Private, Unlisted and Public request bodies. Live Google sign-in, rename and server ordering still need authorized test accounts.
- **V5 partly verified** · `BITCHORD_LIVE_TESTS=1 BITCHORD_PARTY_SERVER=<local-binary> scripts/kit-test.sh --filter PartyLiveE2ETests` passed with the local Go fixture. Simulator tests covered party wiring, opt-in scrobbling and the Discord screen. Physical iPhone/Android pairing, QR handoff and live Discord presence remain device or account checks.

**Phase 05 · December 13, 2026** — Local branch `codex/phase-05`. `scripts/lint.sh`, `scripts/app-build.sh`, `scripts/kit-test.sh` (3,043 passes, 64 skips, 0 failures across 3,107 tests) and `BITCHORD_SIM_NAME="iPhone 18 Pro" scripts/sim-test.sh` (3,894 passes, 68 skips, 0 failures across 3,962 tests on iOS 27.2) all passed.

- **V1 failed (cold tail > 3 s)** · `7c8e91d` · Signed out on `iPhone 18 Pro` (iOS 27.2, live Wi-Fi), `SearchAndPlayE2ETests` passed (2/2). `PlaybackStartupUITests` ran a seeded sample of 20 tracks with 0 timeouts (`warm` median 0.646 s, p95 0.664 s, max 0.674 s; `cold` median 1.609 s, p95 4.268 s, max 4.535 s, failing the `<= 3 s` target on 4 cold tracks): `LxgnIhjQFuE` (4.535 s / 0.640 s), `eXkHvT--DBU` (2.790 s / 0.646 s), `ricvj03PHSU` (2.319 s / 0.641 s), `EpZYI2xYwM8` (4.093 s / 0.637 s), `H64a2ggVIWc` (1.638 s / 0.648 s), `ZYVQAsQ6QmI` (1.338 s / 0.637 s), `cb1xI8Uk-lI` (3.986 s / 0.645 s), `aPnqx56V8-0` (2.775 s / 0.659 s), `cAdpRw_xU_c` (1.407 s / 0.638 s), `-FbWXK1CL80` (1.546 s / 0.639 s), `FPohMBj0aKE` (4.268 s / 0.664 s), `e-9ZwGk9FDk` (1.608 s / 0.674 s), `peLRPSCeppI` (1.436 s / 0.640 s), `T5quSUmWt1Y` (1.329 s / 0.646 s), `OdzHOsuuoRU` (1.170 s / 0.644 s), `asPohQE-tB4` (2.629 s / 0.657 s), `T0pYq_Saf7g` (1.388 s / 0.639 s), `3YgtjHZyCIQ` (1.281 s / 0.653 s), `ZBFZHOyFMO4` (1.609 s / 0.653 s), `D_3nlLlPMxA` (1.246 s / 0.652 s).

**Phase 06 · December 13, 2026** — Local branch `codex/phases-06-10`. Focused runs for T22 and T21 passed (`AddonQualityChoiceTests` 7/7, `SourceSearchOrderTests` 5/5, `SourcesTests` 288 passes / 2 live skips, simulator `SourcesScreenModelTests` 16/16, simulator `SearchTests` 23/23), alongside `scripts/app-build.sh` and `scripts/lint.sh`. Live `V1` E2E was not repeated in Phase 06.

**Phase 07 · December 13, 2026** — Local branch `codex/phases-06-10`. Focused runs for T20 and T19 passed (`DownloadRestartTests` 11/11, `SavedListSyncTests` 17/17, `DownloadsTests` 186 passes / 2 live skips, `BitChordCoreTests` 157/157, simulator `BitChordTests` 64/64 and `BitChordCoreTests/QuickPreferenceTests` 43/43), alongside `scripts/app-build.sh` and `scripts/lint.sh`.

- **V4 partly verified** · `0b44bd7` · `DownloadRestartTests` verified offline `AVURLAsset` + `AVAssetReader` full decoding, mid-track `timeRange` seeking, embedded metadata tags and zero-network `LyricsSession` on recovered single-file and segmented downloads. Live motion artwork with cellular off, Spotify login cancellation, provider timeout, translation/romanization, Automix ear comparison, and live SMB/WebDAV fixtures remain pending.

**Phase 08 · December 13, 2026** — Local branch `codex/phases-06-10`. Focused runs for T15, T16 and T23 passed (`QueueWindowPlanTests` 6/6, `QueueContinuationTests` 9/9, `QueueUndoTests` 10/10, `PlaybackQueueTests` 292/292, release 10-run 10,000-entry benchmark in 0.890 s, `InnerTubeTests` 272 passes / 11 live skips, simulator `AlbumPlaylistPageTests` 11/11, `PlaylistManagementTests` 8/8, `QueuePanelTests` 7/7, `LocalizationTests` 8/8), alongside `scripts/app-build.sh` and `scripts/lint.sh`. `V2` UI gestures remain unverified.

**Phase 09 · December 13, 2026** — Local branch `codex/phases-06-10`. Focused runs for T26, T25 and T24 passed (`LocalPlaylistIndexTests` 6/6, `DownloadsTests` 190 passes / 2 live skips, `PlaylistMovesTests` 7/7, `InnerTubeTests` 291 passes / 11 live skips, simulator `QueueSelectionTests` 7/7, `QueuePanelTests` 9/9, `PlaylistManagementTests` 12/12, `AlbumPlaylistPageTests` 11/11, `MultiPlaylistAddTests` 4/4, `DownloadsScreenTests` 13/13, `BrowseActionsMenuTests` 3/3, `ProfileSwitchingTests` 9/9, `LocalizationTests` 8/8), alongside `scripts/app-build.sh` and `scripts/lint.sh`. `V2` UI gestures and live `V3` account writes remain unverified.

**Phase 10 · December 13, 2026** — Local branch `codex/phases-06-10`. Focused runs for T29 and T30 passed (`SpotifyImportTests` 13/13, `InnerTubeTests` 304 passes / 11 live skips, `BitChordCoreTests` 157/157, `SpotifyLibraryClientTests` 3/3, simulator `SpotifyLibrarySessionTests` 10/10, `SpotifyImportFlowTests` 5/5, and 119 targeted `BitChordTests`), alongside `scripts/app-build.sh` and `scripts/lint.sh`. Live `open.spotify.com` HTML scraping, live YouTube playlist writes (`V3`) and live Spotify OAuth (`SPOTIFY_CLIENT_ID` unconfigured pending approved provider credentials) remain unverified.

**Phases 06–10 full regression · December 13, 2026** — On `codex/phases-06-10` at `4f9b95f` after all Phase 06–10 commits and fix rounds: `scripts/lint.sh` passed (exit 0), `scripts/kit-test.sh` passed (3,138 passes, 64 skips, 0 failures across 3,202 executed tests), `scripts/app-build.sh` passed (exit 0), and `BITCHORD_SIM_NAME="iPhone 18 Pro" scripts/sim-test.sh` passed on iOS 27.2 (4,040 passes, 68 skips, 0 failures across 4,108 executed tests). After the final whole-branch review fix wave (`596f8ad`), `scripts/lint.sh`, `scripts/kit-build-ios.sh`, `scripts/app-build.sh`, `SourcesTests` (289 passes / 2 live skips), `DownloadsTests` (192 passes / 2 live skips), `PlaybackQueueTests` (294/294) and the 7 affected `BitChordTests` simulator suites (81/81) all passed.

**Phase 11 · December 14, 2026** — Local branch `feature/phases-11-12` on iOS 27.2 (`iPhone 18 Pro`). Focused runs for T44 (`41fd2d5`, `a9cb699`) and T31 (`4a93523`, `d25b780`) passed (`QuickPreferenceTests` 1/1, `SearchHistoryTests` 9/9, `InnerTubeTests` 307 passes / 11 live skips, simulator `FirstLaunchPolicyTests` 11/11, `HomeVisibilityTests` 10/10, `HomeFeedTests` 22/22, `SearchTests` 25/25, `ProfileSwitchingTests` 9/9, `DeepLinkRoutingTests` 7/7, `SettingsSearchTests` 15/15, `LocalizationTests` 8/8), alongside `scripts/lint.sh`. Live `V2` swipe/tap UI gestures and signed-in Google switching remain release checks.

**Phase 12 · December 14, 2026** — Local branch `feature/phases-11-12` on iOS 27.2 (`iPhone 18 Pro`). Focused runs for T32 (`dd2b488`), T43 (`f8b2b83`, `582d91d`) and T41 (`77816c4`) passed (`SongFactsTests` 5/5, `InnerTubeTests` 312 passes / 11 live skips, `QuickPreferenceTests` 1/1, `SettingsBackupTests` 11/11, simulator `SongInfoLoaderTests` 4/4, `SongActionsMenuTests` 4/4, `DownloadsScreenTests` 14/14, `ArtistHeaderChoiceTests` 10/10, `ArtistPageTests` 5/5, `PlayerPreferencesTests` / `NowPlayingScreenTests` / `LandscapeLayoutTests` / `SettingsSearchTests` / `SettingsThemeTests` / `AlbumPlaylistPageTests` / `LocalizationTests` 79/79), alongside `scripts/lint.sh`.

**Phases 11–12 full regression · December 14, 2026** — On `feature/phases-11-12` at `77816c4` before the app-only Settings fix (`2ea9213`), `scripts/lint.sh`, `scripts/kit-test.sh` (3,150 passes, 65 skips, 0 failures across 3,215 executed tests in 18 targets), `scripts/kit-build-ios.sh` and `scripts/app-build.sh` all passed. After `2ea9213` (`Fix Settings search keyword overlap and review test height`), `BITCHORD_SIM_NAME="iPhone 18 Pro" scripts/sim-test.sh` passed on iOS 27.2 (4,110 passes, 66 skips, 0 failures across 4,176 executed tests in 19 targets) and `BitChordE2E` offline `SearchTypingUITests` passed (2/2). After the final whole-branch review fix wave (`73e7e72`), `scripts/lint.sh`, `scripts/kit-test.sh --filter "InnerTubeTests|SongFactsTests"` (305 passes, 11 live skips, 0 failures across 316 executed tests), `scripts/kit-build-ios.sh`, `scripts/app-build.sh` and the 6 affected `BitChordTests` simulator suites (`HomeVisibilityTests`, `HomeFeedTests`, `AlbumPlaylistPageTests`, `ArtistHeaderChoiceTests`, `PlayerPreferencesTests`, `FirstLaunchPolicyTests`: 79/79) all passed. Interactive `V2` playback gestures and hardware `V6` blur/haptics checks remain release checks.

**Phase 13 · December 14, 2026** — On `phase-13-lyrics-and-sharing`, T36 passed both LyricsCoverageTests. The BiniLyrics request redirected (307) to lrc.red/api/v1 and both live searches returned identical results for Get Lucky. The fixtures resolve to the same recording and document URL. T35 passed all four LyricClipTimelineTests and 120 focused app tests on BitChord QA (iOS 27.2), including five-second nonadjacent MP4 export with imported audio, missing artwork and audio, restricted lyrics and cancellation cleanup. The review fix preserves the last word when enhanced LRC omits a closing stamp. Lint and the generic app build passed. The final host package run passed 3,165 tests with 62 skips and zero failures. The full simulator run at `5c0edc3` passed 4,140 tests with 66 skips across 19 targets. After `f5931e7`, all 39 affected simulator tests passed (LyricsCoverageTests, LyricClipTimelineTests, LyricsShareTests and LyricsShareSheetTests). V4 and V6 have automated coverage for provider timeout, translation, romanization, artwork, Replay and backup. Live services, hardware, real Photos permissions and external share destinations still need interactive checks.

**Phase 14 · December 15, 2026** — On `phase-14-automix-improvements` (`dffee93..20d8a11`):

- **T38 · NO-GO on live beat-loop rendering (retain ordinary Automix crossfade)** — Measured on Apple M3 / 16 GiB / macOS 27.3 (`26C62`, Built-in 2-ch output) across 7 deterministic 48 s stereo `.m4a` tracks and `SoundHelix` 1 & 2 fixtures. DSP-only vs bundled Core ML baseline: warm Core ML averaged 3,615 ms wall / 3,091 ms CPU vs DSP 1,466 ms wall / 1,515 ms CPU (~2.47x wall, ~2.04x CPU); Core ML recovered true half-time (`62.17` vs DSP `123.98` BPM) and eliminated drum vocal false positives, but scored `spoken-pod` at `beatConfidence = 0.565 > 0.55`, proving explicit spoken/live gating mandatory. Comparing ordinary crossfade vs beat-loop on the same tracks: live `AVPlayer` zero-tolerance bar-wrap seeks stalled 40.9–52.0 ms (avg 44.6 ms) on every wrap; custom PCM loop rendering would require 30.28 MiB/pair plus a pitch-preserving time-stretcher and `AVPlayer`↔PCM handover; and `TrackAnalyzer`'s 22.24 s `VocalTracker` window leaves the final 7.52 s unmeasured (`0.50` neutral). Ordinary dual-deck crossfade completed with zero underruns, 0.02 MiB streaming overhead, 280.3 ms compensated start latency, and clickless 149.9 ms seek bail. Shipped `BeatLoopPolicy` (`BeatLoopPolicyTests` 14/14, `CrossfadeInterruptionTests` 12/12) and kept existing `djBlend`/`djFilter` playback unchanged.
- **T39 · Automix transition presentation & controls** — Shipped monotonic `TransitionHandoff` progress, `MixWaveform`, `MixPresentation` (`MixCoverState`, `MixPresentationPolicy`, `MixPreviewWaveformStrip`), independent `automix_art_transition` and `automix_mini_art_transition` toggles in Settings, Settings search, localization, and backup round-trips. Verified Reduce Motion, Low Power Mode, scoped 33 Hz observation, memoized preview waveform builds, art-less placeholder opacity, and immediate skip/seek invalidation (`MixWaveformTests` 3/3, `MixPresentationTests` 11/11, `AutomixPlannerWiringTests` 6/6, `SettingsBackupTests` 12/12, `SettingsSearchTests` 16/16, `LocalizationTests` 9/9).
- **T40 · KEEP BUNDLED (`BeatThisFinal0.mlmodelc` + `VocalsUmxhq.mlmodelc`)** — Measured exact bundled sizes: `BeatThisFinal0.mlmodelc` 15,614,611 B (14.89 MiB, 5 files) + `VocalsUmxhq.mlmodelc` 9,531,674 B (9.09 MiB, 8 files) = 25,146,285 B (23.98 MiB). Cold end-to-end `TrackAnalyzer` (40 s stereo `.m4a`): 2,258.97 ms Core ML vs 1,064.92 ms DSP (+1,194.05 ms; `BeatThisFinal0` cold open 83.99 ms + first pred 528.32 ms; `VocalsUmxhq` cold open 90.99 ms + first pred 696.49 ms; lazy-loaded and released on idle). Local staging + streaming SHA-256 + atomic move took 25.99 ms (18.56 ms SHA-256), atomic `replaceItemAt` upgrade 17.23 ms, and peak upgrade disk 38.87–47.96 MiB (1.62–2.00x). Kept models bundled to preserve offline readiness and avoid ~2–40 s first-use download delay and CDN maintenance under the 200 MB cellular limit, while shipping `AnalysisModelPolicy`, `AnalysisModelStore`, cached session failure handling, and plain-crossfade fallback (`AnalysisModelPolicyTests` 10/10).
- **Full Phase 14 regression (`20d8a11`)** — `scripts/lint.sh` (exit 0), `scripts/kit-test.sh` (3,197 passes, 62 skips, 0 failures across 3,259 executed tests in 18 targets), `scripts/app-build.sh` (exit 0), and `BITCHORD_WARM_SIM_UDID=05AF8F18-DC44-44E3-8EB4-0C96D0E839E5 scripts/sim-test.sh` on `BitChord QA` (iOS 27.2: 4,190 passes, 66 skips, 0 failures across 4,256 executed tests in 19 targets) all passed. Remaining manual/hardware V4 items: Automix ear comparison on physical speakers/headphones, on-device thermal/Low Power Mode/Reduce Motion behavior, live motion artwork with cellular off, and live SMB/WebDAV fixtures.

**Phase 15 · December 15, 2026** — On `phase-15-highlights-and-annual-replay` (`d2db201..d505cce`):

- **T33 · Jump to the highlight** — Implemented `HighlightLocator` (pure `Replay` heatmap peak smoothing/rise+lift scoring, `peakIndex(samples:)`, synced-lyric chorus detection and snap, fallback, and seek clamping), `InnerTubeClient.webNext(videoId:)`, app-layer `ReplayHighlights` disk/memory cache with `PlaybackSourceFactory.localFileURL` support, `show_best_part` preference across `AppSettings`/`AppSettingsKeys`/Settings/search/backup/localization, and the artwork Best Part pill in portrait and landscape Now Playing with duplicate-queue-safe `Song.id` keying and stale-lookup cancellation (`HighlightLocatorTests` 14/14, `HighlightJumpTests` 11/11, `NowPlayingScreenTests` 20/20, `LandscapeLayoutTests` 3/3, `SettingsBackupTests` 13/13 + 4/4, `SettingsSearchTests` 17/17, `LocalizationTests` 11/11).
- **T34 · Annual Replay experience** — Implemented fixed-year `YearHighlights` / `ReplayYearData` / `ReplayYearModel` aggregation (local midnight boundary, busiest day, 12-month bar/heatmap counts, listening hours, `ListeningPersonality`, up to 15-second clips via `clipLengthMs`, sparse-year card pruning, and `YearStoryPlaybackGuard`), isolated dual-deck `YearClipPlayer` (with signed stream headers/HLS loader, audio interruption remaining-time snapshots, and `AVAsset` duration clamping), `ReplayYearStories`, `ReplayYearSlides`, `ReplayYearPoster` (all 12 months + card/story share layouts), Home/Replay entry cards, and takeover tracking across `PlayerController` and `ListenTogetherBridge` (`YearHighlightsTests` 20/20, `ReplayYearTests` 18/18, `ReplayStoriesTests` 11/11, `ReplayPosterShareTests` 7/7, `ReplayStatsPageTests` 6/6, `PlayYourReplayTests` 1/1, `ListenTogetherWiringTests` 5/5).
- **Full Phase 15 regression (`d505cce`)** — `scripts/lint.sh` (exit 0), `scripts/app-build.sh` (exit 0), `scripts/kit-test.sh` (3,233 passes, 62 skips, 0 failures across 3,295 executed tests in 18 targets; `PlaybackTests` had 1 timing miss in untouched `HLSAndResolvedAssetTests` during concurrent `xcodebuild` and passed 202/202 with 1 skip standalone), and `BITCHORD_WARM_SIM_UDID=05AF8F18-DC44-44E3-8EB4-0C96D0E839E5 scripts/sim-test.sh` on `BitChord QA` (iOS 27.2: 4,259 passes, 66 skips, 0 failures across 4,325 executed tests in 19 targets) all passed. Automated V6 checks cover Replay stats, annual story/poster rendering, clip hold/interruption, and queue restoration; physical device haptics, live Photos save permissions, live YouTube heatmap/audio clip playback, and external share sheets remain manual checks.

**Phase 16 · December 15, 2026** — On `phase-16-backup-and-replay-sync` (`80876bb..b546e09`):

- **T45 · Back up to Google Drive (offline verified; live OAuth pending credentials)** — Shipped `BackupRestorePolicy` (`mayReplace(validated:confirmed:)`, rollback-safe staging for manual and Drive restores), Keychain-only `google_drive_token` credential storage (`AppSettings.CredentialKey.googleDriveToken`) excluded from exports and manifests, dedicated `bitchord_drive_backup` `UserDefaults` suite isolated from `AppSettings.exportPrefs()`/`importPrefs(_:)`, Android-compatible `appDataFolder` wire types (`DriveAPIClient`, `DriveGzip` via Apple SDK `zlib` with 64 MB cap), `Info.plist`-backed OAuth PKCE (`GOOGLE_DRIVE_CLIENT_ID` / `GOOGLE_DRIVE_REDIRECT_URI`), `DriveBackupCoordinator`, `DriveBackupSession`, `BGAppRefreshTask` scheduling, `DriveBackupScreen` / `DriveDevicesScreen`, Settings search, and 63 localized `drive_*` strings while preserving manual JSON import/export (`BackupRestorePolicyTests` 6/6, `DriveBackupTests` 22/22, `SettingsBackupTests` 13/13, `BitChordCoreTests` 160/160, simulator `DriveBackupScreenTests` 7/7, `SettingsBackupTests` 6/6, `SettingsSearchTests` 18/18, `LocalizationTests` 12/12). Live Google Drive OAuth (`GOOGLE_DRIVE_CLIENT_ID` unconfigured pending approved upstream Google Cloud credentials) and live Android cross-platform `appDataFolder` restore remain unverified.
- **T46 · Merge Replay across devices** — Shipped `DeviceListening` (`mergedMinutes(local:oldPeer:latestPeer:)`), `ReplayBucketMath` (`plus`/`minus`/`isEmpty`/`canonicalBytes`/`decode`/`hash`, preserving `dayTracks`), atomic path-safe `PeerListeningStore` (separate directory, corrupt/orphan directory isolation and pruning), read-time peer merging in `ReplayListeningStats` (`allMonths()`, `summary(for:today:)`, `year(_:)`, `peersChanged()`) while keeping `months()`/`exportAll()`/`record()`/`noteMetadata()`/`importAll()` strictly local-only, and `ReplaySyncPlanner` + `ReplaySyncEngine` wired into `DriveBackupCoordinator` and `AppModel` (`DeviceListeningTests` 18/18, `ReplayTests` 151/151). Verified two-device double sync idempotency, restore without double counting (`keepLocal` counter-max), supersession fork with pre-upload identity persistence, peer deletion without resurrection, interrupted-sync resume, device rename propagation, duplicate Drive file resolution/cleanup, and zero secret leakage.
- **Full Phase 16 regression (`e32cd89`, `b546e09`)** — `scripts/lint.sh` (exit 0), `scripts/app-build.sh` (exit 0), `scripts/kit-test.sh` (3,279 passes, 62 skips, 0 failures across 3,341 executed tests in 18 targets: 17 targets passed on `e32cd89` and `BitChordCoreTests` passed 160/160 on `b546e09` after adding `google_drive_token` to `AppSettingsTests.testCredentialsGoToTheCredentialStoreNotUserDefaults`), and `BITCHORD_WARM_SIM_UDID=05AF8F18-DC44-44E3-8EB4-0C96D0E839E5 scripts/sim-test.sh` on `BitChord QA` (iOS 27.2: 4,316 passes, 66 skips, 0 failures across 4,382 executed tests in 19 targets) all passed. Live Google Drive OAuth sign-in, live Android `appDataFolder` cross-restore, and on-device `BGAppRefreshTask` scheduling remain manual/credential-gated checks.

**Phase 17 · December 17, 2026** — On `phase-17-files-and-formats` (`c1cd492..5153bc7`):

- **T47 · Improve file import and export** — Shipped `AppSettings.filterNonMusicAudio` (`filter_non_music_audio`, default `true`) wired across `AppSettings`/`AppSettingsKeys`, Settings UI, Settings search, `Downloads.xcstrings`, backup round-trips/legacy defaults, `LocalMediaFilter.isEligibleLocalMusic(..., filterNonMusicAudio:)`, and `LocalMusicImporter` while preserving unfiltered individual Files picks (including 29 s / 30 s boundary and recordings/Voice Memos paths) and adding an explicit Local Music import `+` button. Shipped `FileTransferPolicy` (`exportable(singleFile:permitted:)`, provenance evaluation, collision-safe naming, and chunked atomic staging/rename with cancel cleanup), lenient `SavedTrackRecord` provenance fields (`isSegmented`, `isProtected`, `sourceOrigin`, `sourceConfigId`), fail-closed T10/protected/segmented enforcement in `LiveDownloadsService`, `ExportedAudioDocument`, and `SongActionsSheet` single-file `.fileExporter` UI (`FileTransferPolicyTests` 9/9, `LocalLibraryTests` + `LocalMusicImportTests`, `QuickPreferenceTests`, `AppSettingsTests`, simulator `DownloadsScreenTests` 18/18, `SettingsSearchTests`, `SettingsQualityTests`, `SettingsBackupTests`, `LocalizationTests` 13/13).
- **T48 · Evaluate additional audio formats (KEEP FILTERS CLOSED)** — Evaluated spec-valid redistributable fixtures (`sample.dsf`, `sample.dff`, `sample.webm`, plus truncated `.dsf`/`.dff`/`.webm`/`.m4a`/`.wav`/`.flac` and tagged `.m4a`/`.flac` positive controls) natively via `FormatEligibility.probe(url:)` (`AVURLAsset` + `AVAssetReader` PCM decode/seek + `EmbeddedTags.read`) on both macOS host (`MacOSX27.3.sdk`) and iOS Simulator (`BitChord QA`, iOS 27.2). All three additional formats returned `isPlayable=false`, `decodes=false`, `seeks=false`, `readsTags=false` on both platforms while tagged `.m4a`/`.flac` controls passed all three; kept `LocalMediaFilter` and `MediaTagger.taggable` closed without adding third-party dependencies, documented `"DSD → PCM"` / `"Opus → PCM"` conversion labeling in `FormatEligibility`, and wired O(1) symlink-aware, transient-error-safe container preflight and pre-import/pre-queue rejection across `LocalMusicImporter`, `PlaybackSourceFactory`, and `PlayerController` (`FormatEligibilityTests` 13/13 on macOS + iOS Sim, simulator `LocalFormatQueueRejectionTests` 4/4, `PlayerControllerWiringTests` 11/11).
- **Full Phase 17 regression (`5153bc7`)** — `scripts/lint.sh` (exit 0), `scripts/app-build.sh` (exit 0), `scripts/kit-test.sh` (3,303 passes, 62 skips, 0 failures across 3,365 executed tests in 18 targets, including `DownloadsTests` 216/218 with 2 live skips and `BitChordCoreTests` 160/160), and `BITCHORD_WARM_SIM_UDID=05AF8F18-DC44-44E3-8EB4-0C96D0E839E5 scripts/sim-test.sh` on `BitChord QA` (iOS 27.2: 4,349 passes, 66 skips, 0 failures across 4,415 executed tests in 19 targets, including `BitChordTests` 1,046/1,047 with 1 skip and `DownloadsTests` 216/218 with 2 skips) all passed. Interactive iOS Files `.fileExporter` picker cancel/overwrite UX, physical-device codec confirmation, and remaining live V4 checks remain manual/hardware checks.

**Phase 18 · December 17, 2026** — On `phase-18-19-system-surfaces` (`d149b1f..883dfa3`, kept `[ ]` open pending physical hardware):

- **T01 · Background playback and lock-screen controls (partially verified offline / simulator)** — Fixed `AudioPlayerEngine.stop()` clearing `resumeAfterInterruption = false` and duplicate `.interruptionBegan` preserving `resumeAfterInterruption` without overwriting it to `false` (`d149b1f`). Verified single remote-command registration per engine (`SystemRemoteCommandCenter.activate` / `AudioPlayerEngine.init`) and `UIBackgroundModes` `audio` in `App/Config/BitChord-Info.plist`. `LockedTransportTests`, `RemoteCommandTests`, `AudioSessionEventTests`, and `NowPlayingInfoTests` passed on macOS host (`PlaybackTests` 21/21 standalone, 201/202 with 1 skip in full kit run) and `BitChord QA` simulator (`BitChordTests/LockedTransportTests` 2/2, `PlaybackTests` 204/210 with 6 skips in full sim run). Blocked hardware checks: physical iPhone (`pearle` offline) locked-screen playback, Control Center, real AirPods headset clicks, and OS call interruption.
- **T02 · Audio output picker (partially verified offline / simulator)** — Characterized paused route loss (`.outputDeviceUnavailable` followed by `.interruptionEnded(shouldResume: true)` preserving pause and playhead position) and live `AudioOutputSheet` updates across speaker → AirPods → AirPlay → speaker transitions without replacing the queue (`4a9be8b`, `RouteContinuityTests` 2/2 + `AudioOutputPickerTests` 2/2). Blocked hardware checks: real `AVRoutePickerView` handoff to physical AirPods/AirPlay receivers and receiver audio verification.
- **T05 · Home-screen widgets (partially verified offline / simulator)** — Fixed `WidgetSnapshotObserver` stale-artwork race by cancelling superseded `artworkTask`s, bumping `artworkGeneration`, gating writes on `(!Task.isCancelled, artworkGeneration, videoId, artworkURL)`, and adding container/image-loader injection (`NowPlayingSnapshot.artworkFileURL(in:)`, `WidgetArt.load(for:in:)`), while confirming matching `group.com.music.bitchord` entitlements across `BitChord` and `BitChordWidget` (`883dfa3`, `HomeScreenWidgetTests` 9/9, `WidgetSnapshotTests` 3/3, `WidgetDeliveryTests` 3/3, `scripts/app-build.sh` exit 0). Blocked hardware checks: live SpringBoard widget pinning, cross-process WidgetKit timeline refresh, and button wakeup with a suspended host app.

**Phase 19 · December 17, 2026** — On `phase-18-19-system-surfaces` (`11141b7..bdeff80`, kept `[ ]` open pending live account and domain/signing grants):

- **T03 · Discord Rich Presence (partially verified offline / simulator)** — Fixed stale `READY`/artwork/disable/logout/token-swap races across `DiscordGatewaySocket` (`presenceGeneration` + `latestClientGeneration` fencing and `invalidateDisconnectedPresence`), `DiscordPresenceClient` (`OSAllocatedUnfairLock` generation + synchronous `beginTeardown()`), and `DiscordPresenceObserver` (`SettingsSnapshot` `ChangeTracker`, `tearDownClient()`, and `reconcileForeground()` wired into `AppModel.scenePhaseChanged(.active)` without keeping the app awake in background) (`11141b7`, `bdeff80`; `IntegrationsTests` 83/83 on macOS & iOS Sim including `DiscordPresenceStaleCallbackTests` 6/6, `DiscordGatewayPayloadTests`, `DiscordGatewayBackoffTests`, plus `DiscordPresenceScreenTests` 7/7 and `PresenceResumeTests` 7/7). Blocked live checks: authorized Discord test account, live gateway connection, and remote observer verification.
- **T04 · Deep links and sharing into the app (partially verified offline / simulator)** — Extracted `SharedLinkHandoff.deliver(_:open:to:now:)` for `ShareViewController` and added deterministic `now:` clock injection to `SharedLinkInbox.drain(defaults:model:now:)` while keeping `applinks:` omitted from `App/Config/BitChord.entitlements` (`ad33917`, `bdeff80`; `DeepLinkShareTests` 5/5, `DeepLinkRoutingTests` 7/7, `InviteDeliveryTests` 3/3 verifying direct open vs refused-open 599 s consume-once / 601 s expiry, invalid hosts/codes, and party-switch confirmation). Blocked live/signing checks: `https://bitchord.kushagrasingh.in/invite/*` Universal Links with/without the app installed (requires hosted `apple-app-site-association` + `applinks:` provisioning grant) and physical Share Sheet extension UI.
- **Phases 18–19 full regression (`bdeff80`)** — `scripts/lint.sh` (exit 0), `scripts/app-build.sh` (exit 0), `scripts/kit-test.sh` (3,309 passes, 62 skips, 0 failures across 3,371 executed tests in 18 targets, including `ListenTogetherTests` 137/138 with 1 live skip, `IntegrationsTests` 83/83, `PlaybackTests` 201/202 with 1 skip), and `BITCHORD_WARM_SIM_UDID=05AF8F18-DC44-44E3-8EB4-0C96D0E839E5 scripts/sim-test.sh` on `BitChord QA` (iOS 27.2: 4,372 passes, 66 skips, 0 failures across 4,438 executed tests in 19 targets, including `BitChordTests` 1,063/1,064 with 1 skip, `IntegrationsTests` 83/83, `ListenTogetherTests` 137/137, `PlaybackTests` 204/210 with 6 skips) all passed. `BITCHORD_PARTY_SERVER` was unset in this shell, so live `V5` `PartyLiveE2ETests` was not rerun alongside offline `ListenTogetherTests` / `ListenTogetherWiringTests`.

**Phase 20 · December 17, 2026** — On `phase-20-21-siri-carplay-devices` (`682dc5b`, `ca894c9`, `b1feaf8`, kept `[ ]` open pending signed capabilities and physical/head-unit checks):

- **T07 · Voice "play X" (partially verified offline / simulator)** — Fixed whitespace/newline/duplicate-artist normalization in `PlayMediaIntentHandler.query(of:)`, separated explicit `SystemPlayOutcome.searchFailed` across `SystemIntents`, `VoicePlayback`, and `PlayMusicIntents` so search failures return `.failure` / `NothingPlayedError` instead of falling back to `.showedSearch` or resuming paused audio, and awaited `model.ensureListenerRestored()` inside `SystemIntentHandler.play(request:)` (with `restoreListener()` running `installListener()` inside the shared restore task) so cold-start voice intents restore saved queues and never get overwritten by delayed startup listener restoration (`682dc5b`, `b1feaf8`; `VoicePlayTests` 6/6, `VoiceDeliveryTests` 5/5 covering cold/warm bare resume, unmatched non-resume, HTTP 500 `.searchFailed`, `AppDelegate` `INPlayMediaIntent` delivery, unavailable bridge, and signed-out `SystemIntentHandler.play`). Blocked live/signing checks: local provisioning lacks `com.apple.developer.siri` (kept absent from `App/Config/BitChord.entitlements`), and live Siri spoken delivery requires a provisioned device.
- **T06 · Car integration (partially verified offline / simulator)** — Added `CarLibrary` generation/task cancellation and full cache clearing (`recentsCache`, `quickPicksCache`, `likedCache`, `playlistsCache`, `searchCache`, `songCache`) with entry account checks, guarded `LiveCarLibrarySource.likedSongs()` against stale cross-account `browseSongs` and `seedLiked`, added session/task fencing, popped-template `openLists` pruning, `.folder` handler completion fix, observable `accountKey` `ChangeTracker`, and constrained `maximumTabCount` support in `CarPlayCoordinator`, and verified `CarNowPlayingButtons` across route changes plus T07 voice-search reuse (`ca894c9`, `b1feaf8`; `CarIntegrationTests` 15/15, `CarSessionTests` 8/8). Blocked live/signing checks: local provisioning lacks `com.apple.developer.carplay-audio` (kept absent from `App/Config/BitChord.entitlements`), and live `CPInterfaceController` navigation, CarPlay Simulator display, and stationary head-unit verification require the granted capability and hardware.

**Phase 21 · December 17, 2026** — On `phase-20-21-siri-carplay-devices` (`4052778`, `bfd7235`, `b1feaf8`):

- **T49 · Evaluate Google Cast alongside AirPlay — Decision: NO-GO on integrating Google Cast SDK (retain AirPlay via `AVRoutePickerView`).** Prototyped disabled-by-default `ReceiverEligibility` (`featureEnabled = false`) and `CastPrototypeSession` with `FakeCastReceiverTransport` and `PlayerHarness` using T02 (`AudioOutputPickerTests` 2/2, `RouteContinuityTests` 2/2) as the control (`4052778`, `b1feaf8`; `ReceiverEligibilityTests` 10/10). Verified deterministic rejection of local files, SMB/WebDAV network shares, private uploads, `SourcePlaylistLoader` (`bitchord-hls://`), header/URL-credentialed streams, expired URLs, and unsupported `.dsf`/`.mpd`/`dsd*` media; discovery cancellation preserving T02 `AudioOutputStatus` and queue; single-deck local pause on handoff; and idempotent receiver disconnect resume/pause. **NO-GO rationale:** the proprietary Google Cast iOS SDK is incompatible with GPL-3.0 (`CONTRIBUTING.md`) and increases app footprint; requires `NSLocalNetworkUsageDescription` and `NSBonjourServices` prompts; cannot transport local files, downloads, SMB/WebDAV shares, private uploads, or header-gated/DASH streams off-device; and no physical Google Cast receiver hardware is available. Kept `AudioOutputSheet.swift`, dependencies, and entitlements untouched.
- **T50 · Explore a watchOS companion — Decision: NO-GO / DEFER adding a watchOS target or `WatchConnectivity` feature.** Prototyped isolated `CompanionSnapshot`, `CompanionWatchState`, `CompanionCommandDeduplicator`, and `SimulatedCompanionBridge` driven by T05 `NowPlayingSnapshot` and `WidgetTransport` (`bfd7235`, `b1feaf8`; `CompanionSnapshotTests` 6/6 alongside T05 control `HomeScreenWidgetTests` 12/12 + `WidgetDeliveryTests` 3/3). Measured `1200×1200` high-detail gradient JPEG encoded via `CompanionSnapshot.encodeArtwork` at `11,287` bytes (`<= 240` px longest side, strictly under the `48 KiB` budget); verified monotonic sequence gating (`trackStartSequence` + `lastAppliedSequence`), credential/URL omission, idempotent duplicate transport commands, and independent phone playback across simulated disconnects. **NO-GO / DEFER rationale:** no watchOS simulator runtime or physical Apple Watch hardware is available locally; adding a WatchKit extension requires a 4th App ID exceeding the 3-App-ID free sideloading cap alongside `BitChord`, `BitChordWidget`, and `BitChordShare`; and watchOS already exposes system Now Playing controls automatically via `MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`. Kept shipping widget/app code and `BitChord.xcodeproj` targets untouched.
- **Phases 20–21 full regression (`b1feaf8`)** — `scripts/lint.sh` (exit 0), `scripts/app-build.sh` (exit 0), `scripts/kit-test.sh` (3,309 passes, 62 skips, 0 failures across 3,371 executed tests in 18 targets), and `BITCHORD_WARM_SIM_UDID=05AF8F18-DC44-44E3-8EB4-0C96D0E839E5 scripts/sim-test.sh` on `BitChord QA` (iOS 27.2: 4,401 passes, 66 skips, 0 failures across 4,467 executed tests in 19 targets, including `BitChordTests` 1,092/1,093 with 1 skip, `VoicePlayTests` 6/6, `VoiceDeliveryTests` 5/5, `CarIntegrationTests` 15/15, `CarSessionTests` 8/8, `ReceiverEligibilityTests` 10/10, `AudioOutputPickerTests` 2/2, `RouteContinuityTests` 2/2, `CompanionSnapshotTests` 6/6, `HomeScreenWidgetTests` 12/12, and `WidgetDeliveryTests` 3/3) all passed.

**Updating this document**

1. Use the checkbox in §2 for T01–T07 or §7 for T08–T50. Track implementation steps in the linked plan. When starting work, add the owner or PR beside the checkbox if available.
2. Record the build, command or manual steps, device or OS, and observed result with the item. If blocked, name the missing prerequisite. Keep the box open for skipped checks.
3. Check the item when its acceptance criteria pass. For an investigation, record the decision and any deferred implementation separately. Update the summary counts and remove closed items from the open integrations table.
4. Preserve section numbers and Q1–Q15 when editing. Swift comments refer to them.

## 2. Feature checklist

The lists show the original scope. The **Checked** column counts baseline checkmarks, so an area can be fully checked and still have related audit tasks. Expand a section for behavior, Android files, acceptance criteria, Swift test names and known coverage gaps. Follow the task links for later improvements.

Android filenames in this section start at the [1.7 source directory](https://github.com/kushagrasinghx/BitChord/tree/v1.7/app/src/main/java/com/music/bitchord) unless the path starts with `app/`, `backend/`, `native/` or `docs/`. The prefix `res/` means `app/src/main/res/`. Swift files and test names refer to this repository.

| Area | Checked | Awaiting acceptance |
| --- | ---: | --- |
| [2.1 Core streaming engine](#area-1) | 7 / 8 | [T01](superpowers/plans/2026-12-12-system-surfaces.md#t01) |
| [2.2 Navigation and main screens](#area-2) | 11 / 11 | — |
| [2.3 Now Playing](#area-3) | 5 / 5 | — |
| [2.4 Lyrics](#area-4) | 4 / 4 | — |
| [2.5 Account and library](#area-5) | 6 / 6 | — |
| [2.6 Downloads and offline](#area-6) | 3 / 3 | — |
| [2.7 Playback extras](#area-7) | 10 / 11 | [T02](superpowers/plans/2026-12-12-system-surfaces.md#t02) |
| [2.8 Sources](#area-8) | 5 / 5 | — |
| [2.9 Social and integrations](#area-9) | 2 / 3 | [T03](superpowers/plans/2026-12-12-system-surfaces.md#t03) |
| [2.10 Replay (listening recap)](#area-10) | 4 / 4 | — |
| [2.11 Settings and app-level](#area-11) | 7 / 8 | [T04](superpowers/plans/2026-12-12-system-surfaces.md#t04) |
| [2.12 System surfaces](#area-12) | 0 / 3 | [T05](superpowers/plans/2026-12-12-system-surfaces.md#t05) · [T06](superpowers/plans/2026-12-12-system-surfaces.md#t06) · [T07](superpowers/plans/2026-12-12-system-surfaces.md#t07) |

<a id="area-1"></a>

### 2.1 Core streaming engine

- [x] **YouTube Music API client (Innertube)**
- [x] **Stream resolving (signature, `n` throttling, PoToken)**
- [ ] **Background playback and lock-screen controls** · [T01](superpowers/plans/2026-12-12-system-surfaces.md#t01) · Device
- [x] **Queue**
- [x] **Shuffle and repeat**
- [x] **Autoplay and radio**
- [x] **Audio quality per network**
- [x] **Audio cache**

**Related audit tasks** · [T13](superpowers/plans/2026-12-12-accounts-and-listening.md#t13) · [T15](superpowers/plans/2026-12-12-queue-and-playlists.md#t15) · [T16](superpowers/plans/2026-12-12-queue-and-playlists.md#t16) · [T17](superpowers/plans/2026-12-12-accounts-and-listening.md#t17) · [T18](superpowers/plans/2026-12-12-accounts-and-listening.md#t18) · [T21](superpowers/plans/2026-12-12-identity-and-sources.md#t21)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**YouTube Music API client (Innertube)**

- User can load feeds, search, and resolve playable streams without signing in.
- Source — `data/innertube/*`, `data/YtMusicRepository.kt`, `data/Http.kt`
- Acceptance — a signed-out user searches "Daft Punk" and a song plays.
- Tests
  - `InnerTubeTests/InnerTubeRequestTests.testSignedOutBrowseIsAPlainWebRemixRequest`
  - `InnerTubeTests/YTMusicRepositoryTests.testEachFilterSendsItsParamsAndVideosOnlyAppearUnderVideos`
  - `BitChordTests/HomeFeedTests.testSupplementsJoinTheFeedWithoutRepeatingATitle`
- Coverage note — The live search-and-play run (`BitChordUITests/SearchAndPlayE2ETests.testSearchingDaftPunkAndTappingTheFirstSongPlaysIt`) is in `BitChordE2E.xctestplan`, which the default test plan does not include; the offline tests above carry the coverage.

**Stream resolving (signature, `n` throttling, PoToken)**

- The app gets a playable audio URL for any track.
- Source — `data/innertube/StreamResolver.kt`, `PlayerClient.kt`, `InnerTubeXResolver.kt`, `potoken/*`, `app/src/main/assets/po_token.html`
- Acceptance — 20 random tracks all start playing within 3 s.
- Tests
  - `StreamResolutionTests/ClientCatalogWalkTests.testVisionOSAnswersFirstWithDirectAAC`
  - `StreamResolutionTests/StreamResolverTests.testCipherTierResolvesWhenTheDirectClientsCannot`
  - `StreamResolutionTests/ClientCatalogWalkTests.testPoTokensAreAttachedToWebIdentitiesOnly`
  - `StreamResolutionTests/StreamCipherSolverTests.testRecordedWebRemixFormatDeciphersToTheGoldenURL`
- Coverage note — No test asserts "20 tracks start within 3 s": `StreamResolutionLiveTests.testResolvesTenLiveSearchResultsToWholeMP4Streams` resolves 10 tracks, only prints the timing, and runs only with `BITCHORD_LIVE_TESTS=1`.

**Background playback and lock-screen controls**

- User can lock the phone and keep listening, and control playback from the lock screen, Control Center and headphones.
- Source — `playback/PlaybackService.kt`, `playback/PlayerConnection.kt`
- Acceptance — music keeps playing with the screen locked, and play/pause/next work from the lock screen and AirPods.
- Tests
  - `PlaybackTests/RemoteCommandTests.testTheDefaultActionsDriveTheEngine`
  - `PlaybackTests/NowPlayingInfoTests.testTheInfoDescribesTheItemAndItsProgress`
  - `PlaybackTests/AudioSessionEventTests.testPullingTheHeadphonesPausesForGood`
  - `BitChordTests/LockedTransportTests.testOneAdvancePerCommand`
  - `BitChordTests/LockedTransportTests.testInterruptionResumeNoResumeAndManualPauseDuringInterruption`
- Remaining check — **Partially verified (offline / simulator)** (`d149b1f`, `bdeff80`): single remote registration, `audio` background mode, single-advance command handling, interruption resume/no-resume, manual pause during interruption, disconnect pause, and `stop()` clearing Now Playing and `resumeAfterInterruption` are tested. Playing with the screen locked and real lock-screen, Control Center, AirPods, and OS call interruptions remain blocked on physical device hardware (`pearle` offline).

**Queue**

- User can play next, add to queue, jump to a row, drag to reorder, remove and clear. The queue survives an app restart.
- Source — `playback/QueueCoordinator.kt`, `QueueBuilder.kt`, `QueueHistory.kt`, `LastPlayed.kt`, `ui/player/PlayerQueue.kt`
- Acceptance — user adds 3 songs, reorders them, kills the app, reopens it and sees the same queue.
- Tests
  - `PlaybackQueueTests/QueueRestartTests.testAQueueBuiltAndReorderedSurvivesARestart`
  - `PlaybackQueueTests/QueueCoordinatorTests.testPlayNextInsertsRightAfterTheCurrentEntry`
  - `PlaybackQueueTests/PlaybackQueueControllerTests.testDraggingMovesRowsWithinTheirOwnSectionOnly`
  - `BitChordTests/QueuePanelTests.testTheUserJumpsReordersRemovesAndClearsTheirQueue`

**Shuffle and repeat**

- Shuffle reorders the queue and restores the old order when turned off. Repeat is off, all or one.
- Source — `playback/QueueShuffle.kt`, `ui/player/PlayerControls.kt`
- Acceptance — turning shuffle on then off puts the queue back in its original order.
- Tests
  - `PlaybackQueueTests/QueueShuffleToggleTests.testTurningShuffleOnThenOffPutsTheQueueBackInItsOriginalOrder`
  - `PlaybackQueueTests/QueueShuffleTests.testShufflingThenRestoringReturnsTheOriginalRunningOrder`
  - `PlaybackQueueTests/PlaybackQueueControllerTests.testRepeatCyclesOffAllOneAndPersists`
  - `BitChordTests/QualityUpgradeWiringTests.testARepeatOnePlayKeepsItsResolvedStream`

**Autoplay and radio**

- When the queue ends, the app keeps playing related songs. "Start radio" works from any song.
- Source — `playback/Autoplay.kt`, `playback/PlayerConnection.kt`
- Acceptance — the last song in a playlist ends and a related song starts on its own.
- Tests
  - `PlaybackQueueTests/AutoplayQueueTests.testTheLastSongOfAPlaylistIsFollowedByRelatedSongs`
  - `BitChordTests/PlayerControllerWiringTests.testWhenTheLastSongEndsAutoplayFetchesRelatedSongsAndPlaysOn`
  - `PlaybackQueueTests/RadioTests.testRadioFromAnotherSongReplacesTheQueueAndNamesTheStation`
- Coverage note — No test drives `PlayerController.startRadio` or the song sheet's radio row; the radio queue logic itself is covered by `RadioTests`.

**Audio quality per network**

- User sets separate quality limits for Wi-Fi and mobile data (Low, Medium, High, Lossless).
- Source — `data/settings/AppSettings.kt`, `data/sources/SourceResolver.kt`, `ui/screens/SettingsSheet.kt`
- Acceptance — on cellular with "Low" set, stats for nerds shows about 64 kbps.
- Tests
  - `PlaybackPolicyTests/QualityCeilingTests.testOnCellularWithLowSetStatsShowAbout64Kbps`
  - `BitChordCoreTests/AudioQualityTests.testLowOnCellularAsksYouTubeForAbout64Kbps`
  - `BitChordTests/PlayerControllerWiringTests.testTheResolverIsAskedUnderThePerNetworkCeiling`

**Audio cache**

- Played audio is cached on disk. The next track is fetched ahead. User sets the cache size (up to 10 GB) and can clear it.
- Source — `playback/AudioCache.kt`, `DynamicLruCacheEvictor.kt`, `ChunkedDataSource.kt`
- Acceptance — replaying a cached song in airplane mode works.
- Tests
  - `AudioCacheTests/ResourceLoaderPlaybackTests.testFullyCachedTrackDecodesCompletelyInAirplaneMode`
  - `AudioCacheTests/ReadAheadTests.testNextTrackIsCachedWholeAndTheOneAfterOnlyWarmed`
  - `AudioCacheTests/CacheStorageControlTests.testClearFreesTheSpaceItReports`
  - `BitChordTests/SongCacheLimitTests.testTheSliderRunsFrom512MBTo10GBIn512MBNotches`

</details>

<a id="area-2"></a>

### 2.2 Navigation and main screens

- [x] **Tab bar**
- [x] **Mini player**
- [x] **Home feed**
- [x] **Explore**
- [x] **Search**
- [x] **Album and playlist pages**
- [x] **Artist pages**
- [x] **Song actions menu**
- [x] **Album and playlist actions menu**
- [x] **Swipe to queue**
- [x] **Sort options**

**Related audit tasks** · [T21](superpowers/plans/2026-12-12-identity-and-sources.md#t21) · [T31](superpowers/plans/2026-12-12-discovery.md#t31) · [T44](superpowers/plans/2026-12-12-discovery.md#t44)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Tab bar**

- Four tabs: Home, Explore, Library, Search. A mini player sits above the tabs.
- Source — `MainActivity.kt`, `ui/MainViewModel.kt`, `ui/components/FloatingBottomBar.kt`, `MiniPlayer.kt`
- Acceptance — user switches tabs, and tapping the mini player opens Now Playing.
- Tests
  - `BitChordTests/TabNavigationTests.testTabsKeepTheirOwnPagesAndReselectingPopsToTheRoot`
  - `BitChordTests/MiniPlayerTests.testTappingTheMiniPlayerOpensNowPlaying`
  - `BitChordTests/MiniPlayerTests.testTheMiniPlayerSitsAboveTheTabBar`
- Coverage note — a SwiftUI tap gesture can't be sent from a test, so `MiniPlayerTests.testTappingTheMiniPlayerOpensNowPlaying` fires the mini player's "Now playing" accessibility action, which `MiniPlayer` wires to the same request as the tap.

**Mini player**

- User can play/pause, skip, and swipe left or right to change track.
- Source — `ui/components/MiniPlayer.kt`
- Acceptance — swiping the mini player left plays the next song.
- Tests
  - `BitChordTests/MiniPlayerTests.testSwipingTheMiniPlayerLeftPlaysTheNextSong`
  - `BitChordTests/MiniPlayerTests.testTheSwipeDecidesOnReleasePastTheThreshold`
- Coverage note — Swipe right and the play/pause button are tested only as the swipe-to-action mapping, not by driving the view.

**Home feed**

- User sees YouTube Music shelves (Quick picks, Listen again, Mixed for you, Charts, New releases and so on). "Recently played" comes first when signed in. Scrolling loads more. Pull to refresh.
- Source — `ui/screens/HomeScreen.kt`, `ui/MainViewModel.kt`
- Acceptance — Home loads shelves; tapping a song starts a radio; tapping an album opens it.
- Tests
  - `BitChordTests/HomeFeedTests.testHomeRendersItsShelvesFromAStubbedInnerTube`
  - `BitChordTests/HomeFeedTests.testRecentsLeadWhenSignedInAndReplaceAStaleCopyFromTheFeed`
  - `BitChordTests/HomeFeedTests.testMoreShelvesAreAppendedFromTheContinuation`
  - `BitChordTests/HomeFeedTests.testPullToRefreshKeepsTheFeedOnScreenAndSwapsItInPlace`
- Coverage note — Tapping a song card is tested through `player.playSong`, not through the card's tap handler. Album taps: `HomeFeedTests.testTappingAnAlbumCardOpensItAndHoldingItOpensItsMenu`.

**Explore**

- User browses a Moods and Genres grid and opens a category's playlists.
- Source — `ui/screens/ExploreScreen.kt`, `ui/MainViewModel.kt`
- Acceptance — tapping "Chill" shows a list of playlists.
- Tests
  - `BitChordTests/ExploreTests.testMoodsAndGenresLoadFromAStubbedInnerTubeAndBorrowTheirCovers`
  - `BitChordTests/ExploreTests.testACategoryOpensItsPlaylistShelves`

**Search**

- Suggestions while typing; filters for All, Songs, Videos, Albums, Artists and Playlists; a top-result card; paging; up to 20 recent searches that can be removed.
- Source — `ui/screens/SearchScreen.kt`, `data/settings/SearchHistory.kt`, `data/model/Models.kt`
- Acceptance — user filters by Albums, opens one, and sees it in recent searches afterwards.
- Tests
  - `BitChordTests/SearchTests.testTypingShowsTheTypedTextThenCompletions`
  - `BitChordTests/SearchTests.testSubmittingASearchShowsTheTopResultAndGroupedSectionsFromAStubbedInnerTube`
  - `BitChordTests/SearchTests.testTheNextPageIsFetchedAtTheEndAndMergedWithoutRepeats`
  - `BitChordTests/SearchTests.testFilteringByAlbumsOpeningOneAndFindingItInRecentSearches`

**Album and playlist pages**

- User can play, shuffle, save to library, filter tracks, sort, and expand the description.
- Source — `ui/screens/DetailScreen.kt`
- Acceptance — user opens an album, taps Shuffle, and the queue is that album shuffled.
- Tests
  - `BitChordTests/AlbumPlaylistPageTests.testOpeningAnAlbumAndTappingShuffleQueuesThatAlbumShuffled`
  - `BitChordTests/AlbumPlaylistPageTests.testSavingToTheLibraryIsOptimisticAndRolledBackOnRefusal`
  - `BitChordTests/DetailPageLogicTests.testFilteringKeepsTheReleasesOwnTrackNumbers`
  - `BitChordTests/SortOptionsTests.testSortingAPlaylistByTitleAToZReordersIt`
- Coverage note — "Expand the description" is a view-local toggle with no test, and the shuffle test calls `player.shufflePlay` rather than tapping the button.

**Artist pages**

- User sees top songs and releases, and can subscribe.
- Source — `ui/screens/DetailScreen.kt`
- Acceptance — user opens an artist, sees top songs, and subscribing survives a refresh.
- Tests
  - `BitChordTests/ArtistPageTests.testSubscribingToAnArtistSurvivesARefresh`
  - `BitChordTests/ArtistPageTests.testTopSongsAndReleaseShelvesAreCapped`
  - `InnerTubeTests/YTMusicRepositoryTests.testArtistPageFillsTopSongsAndEveryShelfWithAMoreLink`

**Song actions menu**

- Like, dislike, add to or remove from playlist, download, start radio, play next, add to queue, open album, open artist, sleep timer, lyrics offset, share.
- Source — `ui/components/SongActionsSheet.kt`
- Acceptance — every row works on a song from Search.
- Tests
  - `BitChordTests/SongActionsMenuTests.testEveryRowWorksOnASongFromSearch`
  - `BitChordTests/SongActionsMenuTests.testTheSleepTimerPickerArmsAndCancels`
  - `BitChordTests/SongActionsMenuTests.testRemoveFromPlaylistIsOfferedOnlyOnTheAccountsOwnPlaylist`
  - `BitChordTests/LikesAndDislikesTests.testDislikingThePlayingSongFromTheMenuSkipsIt`
- Coverage note — The tests host the sheet but call the underlying player, store and router actions instead of tapping rows. Radio, add-to-playlist and lyrics offset are covered only at their own level (`RadioTests`, `PlaylistManagementTests`, `LyricsOffsetUITests`).

**Album and playlist actions menu**

- Play, shuffle, play next, add to queue, download all, share, pin, rename, delete.
- Source — `ui/components/BrowseActionsSheet.kt`
- Acceptance — "Download all" on an album saves every track.
- Tests
  - `BitChordTests/BrowseActionsMenuTests.testDownloadAllOnAnAlbumCardQueuesEveryTrack`
  - `BitChordTests/BrowseActionsMenuTests.testQueueRowsFetchTheListingForACard`
  - `BitChordTests/PlaylistManagementTests.testPinningIsCappedAtFive`
  - `BitChordTests/PlaylistManagementTests.testRemovingASongAndDeletingAPlaylist`
- Coverage note — Rename is covered by `PlaylistManagementTests.testCreatingAddingTwoSongsAndRenamingShowsEverywhere`. The sheet's Play, Shuffle and Share rows are not driven individually; the sheet is only rendered (`BrowseActionsMenuTests.testTheSheetFromThePageUsesThePagesRows`).

**Swipe to queue**

- Swiping a song row runs "play next" or "add to queue", depending on a setting.
- Source — `ui/screens/SearchScreen.kt`, `MainActivity.kt`
- Acceptance — swiping a search result adds it to the queue.
- Tests
  - `BitChordTests/SearchTests.testSwipingASearchHitQueuesItNextOrLastPerTheSetting`
- Coverage note — The test calls `PlayerController.queueFromSwipe` directly rather than performing the row gesture.

**Sort options**

- Library grids can be sorted by title. Album and playlist pages can be sorted by title or by date added.
- Source — `data/settings/AppSettings.kt` (`LibrarySort`, `SongSort`), `MainActivity.kt`
- Acceptance — sorting a playlist by Title A–Z reorders it.
- Tests
  - `BitChordTests/SortOptionsTests.testSortingAPlaylistByTitleAToZReordersIt`
  - `BitChordTests/SortOptionsTests.testDateAddedUsesTheRunningOrderUnlessRowsAreDated`
  - `BitChordTests/SortOptionsTests.testALibraryGridSortsByTitleAndAnExplicitSortOutranksPins`
  - `BitChordTests/SortOptionsTests.testTheSortIsRememberedPerPageAndTheDateRowFlips`
- Coverage note — Description corrected: on Android `LibrarySort` is only DEFAULT, TITLE_ASC and TITLE_DESC (`data/settings/AppSettings.kt:161`); date added exists only in `SongSort`, for album and playlist pages. iOS matches.

</details>

<a id="area-3"></a>

### 2.3 Now Playing

- [x] **Now Playing screen**
- [x] **Artwork-driven background**
- [x] **Landscape layout**
- [x] **Stats for nerds**
- [x] **Animated cover art (Canvas)**

**Related audit tasks** · [T32](superpowers/plans/2026-12-12-discovery.md#t32) · [T33](superpowers/plans/2026-12-12-replay-and-backup.md#t33) · [T41](superpowers/plans/2026-12-12-discovery.md#t41) · [T42](superpowers/plans/2026-12-12-discovery.md#t42)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Now Playing screen**

- Artwork, seek bar, controls, quality badge, "Playing from", and a drawer that holds the lyrics and queue panels.
- Source — `ui/player/NowPlayingScreen.kt`, `PlayerControls.kt`, `PlayerDrawer.kt`, `ThinSlider.kt`
- Acceptance — user can scrub, skip and open the lyrics and queue panels.
- Tests
  - `BitChordTests/NowPlayingScreenTests.testTheUserCanScrubSkipAndOpenTheLyricsAndQueuePanels`
  - `BitChordTests/NowPlayingScreenTests.testAReleasedScrubHoldsTheDropPointUntilThePlayerCatchesUp`
  - `BitChordTests/NowPlayingScreenTests.testThePlayerRendersOnEverySurface`
  - `BitChordTests/StatsForNerdsTests.testDolbyAtmosAndLossyTiersGetTheirBadges`
- Coverage note — "Playing from" is asserted on `PlayerController.playingFrom`, not on the drawn label.

**Artwork-driven background**

- A colour mesh taken from the album art, which crossfades when the track changes.
- Source — `ui/player/MeshGradient.kt`, `ArtworkMeshBackdrop.kt`, `ui/theme/ArtworkPalette.kt`
- Acceptance — the background colours change with each new song.
- Tests
  - `BitChordTests/ArtworkBackgroundTests.testTheBackgroundColoursChangeWithEachNewSong`
  - `BitChordTests/CanvasBackdropTests.testTheCrossfadeKeepsTheOldMeshOpaqueUnderTheNewOne`
  - `BitChordTests/CanvasBackdropTests.testAChangeMidFadeStartsFromWhatIsOnScreen`
  - `ThemingTests/ArtworkMeshCrossfadeTests.testNewMeshFadesInOverTheOldOne`

**Landscape layout**

- Artwork and lyrics side by side.
- Source — `ui/player/LandscapePlayer.kt`
- Acceptance — rotating the iPhone shows artwork and lyrics side by side.
- Tests
  - `BitChordTests/LandscapeLayoutTests.testRotatingShowsTheArtworkBesideTheLyrics`
  - `BitChordTests/LandscapeLayoutTests.testASidewaysPhoneGetsTheTwoColumnPlayerAndAnUprightTabletDoesNot`
- Coverage note — The rotation test checks that the two-column view lays out, not where artwork and lyrics sit; the portrait/landscape choice is asserted in the second test.
- Coverage note — A deliberate departure from Android: the left column's artwork is the full-bleed banner (`ArtworkShape(dissolves: true)`), cropped to cover and blended into the actions row under it, not Android's square card. `BitChordTests/LandscapeAndStatsTests.testTheArtworkStaysInsideItsColumnAndTheNerdStatsAndActionsSitWhereAndroidPutsThem` checks the new shape (fills the column's width, most of the window's height) in place of the square assertion it had.

**Stats for nerds**

- Shows codec, bitrate, sample rate and bit depth, plus Lossless and Hi-Res badges.
- Source — `data/NerdStats.kt`, `ui/player/PlayerControls.kt`
- Acceptance — turning on the toggle shows real stream stats.
- Tests
  - `BitChordTests/StatsForNerdsTests.testTurningOnTheToggleShowsRealStreamStatsOnTheSleeve`
  - `BitChordTests/StatsForNerdsTests.testAHiResFlacReadsAsHiResLosslessWithItsFigures`
  - `PlaybackPolicyTests/NerdStatsTests.testALosslessMeasurementReportsItsPCMRate`

**Animated cover art (Canvas)**

- A looping video over the cover, from Spotify, Apple Music, Tidal or a community index. It can be turned off, or allowed on Wi-Fi only.
- Source — `data/canvas/*`, `ui/player/CanvasArtworkPlayer.kt`, `ui/screens/SpotifyCanvasAuthScreen.kt`
- Acceptance — a popular track shows motion artwork on Wi-Fi.
- Tests
  - `BitChordTests/AnimatedCoverArtTests.testAPopularTrackShowsItsClipOnWiFiAndNothingOnceItIsNotAllowed`
  - `BitChordTests/AnimatedCoverArtTests.testTheClipIsOffWhenSwitchedOffAndWiFiOnlyKeepsItOffCellular`
  - `CanvasTests/CanvasRepositoryTests.testFirstHitWinsAndHitsAreCached`
  - `CanvasTests/CanvasPolicyTests.testCellularNeedsTheOptIn`
- Coverage note — Real clips need the network and the Spotify web login screen has no UI test; the provider logic is tested per provider in `CanvasTests`.

</details>

<a id="area-4"></a>

### 2.4 Lyrics

- [x] **Synced lyrics**
- [x] **Lyrics providers**
- [x] **Lyrics offset**
- [x] **Lyrics translation and romanization**

**Related audit tasks** · [T35](superpowers/plans/2026-12-12-playback-and-lyrics.md#t35) · [T36](superpowers/plans/2026-12-12-playback-and-lyrics.md#t36)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Synced lyrics**

- Line and word-level highlighting, duet sides, backing vocals, instrumental gaps, and blur on lines that aren't focused.
- Source — `data/lyrics/*`, `ui/player/PlayerLyrics.kt`, `LyricClock.kt`, `LyricFocus.kt`
- Acceptance — a known track shows word-by-word highlighting in time with the music.
- Tests
  - `BitChordTests/SyncedLyricsPanelTests.testAKnownTrackHighlightsWordByWordInTimeWithTheMusic`
  - `BitChordTests/SyncedLyricsPanelTests.testInstrumentalBreaksDuetSidesAndBackingVocals`
  - `BitChordTests/SyncedLyricsPanelTests.testUnfocusedLinesFallAwayAndBlurUnlessBrowsingOrSwitchedOff`
  - `LyricsTests/WordSyncTests.testLaysADuetOutOnAlternatingSides`

**Lyrics providers**

- 16 providers that the user can turn on or off and reorder, plus a picker to choose a provider for the current track.
- Source — `data/lyrics/LyricsSource.kt`, `LyricsRepository.kt`, `ui/components/LyricsSourcesDialog.kt`, `ui/player/LyricsProviderSheet.kt`
- Acceptance — turning off the top provider makes lyrics load from the next one.
- Tests
  - `BitChordTests/LyricsProviderUITests.testTurningOffTheTopProviderLoadsFromTheNextOne`
  - `BitChordTests/LyricsProviderUITests.testTheLastSourceStandingCantBeUntickedAndOrderIsIndependent`
  - `BitChordTests/LyricsProviderUITests.testPickingAFoundProviderSwitchesTheLyrics`
  - `LyricsTests/LyricsProviderPriorityTests.testTurningOffTheTopProviderLoadsFromTheNextOne`
- Coverage note — Providers are tested with recorded answers; the live provider tests are opt-in.

**Lyrics offset**

- User shifts lyric timing.
- Source — `ui/player/LyricsOffsetSheet.kt`
- Acceptance — +500 ms moves the highlight later.
- Tests
  - `BitChordTests/LyricsOffsetUITests.testPlusFiveHundredMillisecondsMovesTheHighlightLater`
  - `BitChordTests/LyricsOffsetUITests.testTheButtonsClampAndTheSliderSnapsToTheStep`
  - `LyricsTests/LyricsOffsetTests.testPlusFiveHundredMillisecondsMovesTheHighlightLater`

**Lyrics translation and romanization**

- Translate into the app's language, or into a chosen one from about 130 languages.
- Source — `data/lyrics/LyricsTranslation.kt`, `TranslationLanguages.kt`, `ui/components/TranslationLanguageDialog.kt`, [`docs/LYRICS_TRANSLATION.md`](https://github.com/kushagrasinghx/BitChord/blob/v1.7/docs/LYRICS_TRANSLATION.md)
- Acceptance — Japanese lyrics become English, and the timing still matches.
- Tests
  - `BitChordTests/LyricsTranslationUITests.testJapaneseLyricsBecomeEnglishAndTheTimingStillMatches`
  - `BitChordTests/LyricsTranslationUITests.testTheLanguagePickerListsAboutOneHundredThirtyAndFiltersInEitherLanguage`
  - `LyricsTests/LyricsTranslationTests.testRomanizationKeepsTheTimingToo`
- Coverage note — Translation is tested against recorded answers; a live translation needs the network.

</details>

<a id="area-5"></a>

### 2.5 Account and library

- [x] **Google sign-in**
- [x] **Multiple accounts and profiles**
- [x] **Library**
- [x] **Likes and dislikes**
- [x] **Playlist management**
- [x] **History**

**Related audit tasks** · [T14](superpowers/plans/2026-12-12-accounts-and-listening.md#t14) · [T25](superpowers/plans/2026-12-12-queue-and-playlists.md#t25) · [T27](superpowers/plans/2026-12-12-accounts-and-listening.md#t27) · [T29](superpowers/plans/2026-12-12-discovery.md#t29) · [T30](superpowers/plans/2026-12-12-discovery.md#t30) · [T43](superpowers/plans/2026-12-12-discovery.md#t43)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Google sign-in**

- User signs in on Google's real web page and picks a Personal or Brand profile.
- Source — `auth/YtMusicLoginScreen.kt`, `auth/WebSession.kt`, `auth/AuthStore.kt`
- Acceptance — user logs in and sees their own "Recently played" on Home.
- Tests
  - `BitChordTests/GoogleSignInTests.testTheSignInPageIsGooglesOwnAndReturnsToYouTubeMusic`
  - `BitChordTests/GoogleSignInTests.testAnAcceptedSignInLandsOnLibraryWithTheAccountPagesClosed`
  - `InnerTubeTests/YouTubeAccountManagerTests.testAValidatedSignInIsStoredAndActsAsTheCapturedIdentity`
  - `BitChordTests/HomeFeedTests.testRecentsLeadWhenSignedInAndReplaceAStaleCopyFromTheFeed`
- Coverage note — Signing in on Google's real page with a real account can't run in an automated test (network and a real account).

**Multiple accounts and profiles**

- Add accounts, switch profile, remove an account, sign out. Swiping on the avatar changes profile.
- Source — `auth/AccountSessions.kt`, `ui/components/AccountProfileSelector.kt`, `ui/screens/AccountAndScrobblingScreen.kt`
- Acceptance — switching profile reloads Home and Library with the other profile's content.
- Tests
  - `BitChordTests/ProfileSwitchingTests.testSwitchingProfileChangesTheListenerHomeAndLibraryReloadFor`
  - `BitChordTests/ProfileSwitchingTests.testSwipingTheAvatarStepsThroughProfilesAndStopsAtTheEnds`
  - `BitChordTests/ProfileSwitchingTests.testRemovingAnAccountFallsBackToTheOtherAndSigningOutTheLastSignsOut`
  - `BitChordTests/LibraryTests.testAStaleOrSomeoneElsesLibraryIsFetchedAgain`
- Coverage note — The view-level `.task(id:)` that starts the Home/Library reload is not exercised; tests cover the listener-key change and the reload rules.
- Beyond Android: switching back to a listener paints their Home from the shelves they had when we left (Android blanks Home to Loading on every switch); the fresh first page merges into it shelf by shelf, and signing out drops the snapshots. Tests: BitChordTests/HomeFeedTests.testSwitchingBackPaintsTheListenersHomeFromTheirSnapshot, BitChordTests/HomeFeedTests.testOverASnapshotTheShelvesThatLandBeforeTheCoreFeedStay, BitChordTests/HomeFeedTests.testOverASnapshotTheCoreFeedLandingFirstLeavesRoomForTheRest, BitChordTests/HomeFeedTests.testSigningOutDropsTheHomeSnapshots

**Library**

- Playlists, Albums, Artists and Subscriptions shelves, each with "Show all". Liked Music appears as a playlist. Signed-out users see a sign-in prompt.
- Source — `ui/screens/LibraryScreen.kt`, `ui/MainViewModel.kt`
- Acceptance — a signed-in user sees the same playlists as in the official app.
- Tests
  - `BitChordTests/LibraryTests.testASignedInListenerSeesTheirShelvesWithLikedMusicAsAPlaylist`
  - `BitChordTests/LibraryTests.testSignedOutTheLibraryIsNotFetched`
  - `BitChordTests/LibraryTests.testShowAllRendersTheWholeShelf`
  - `BitChordTests/LibraryShelfLogicTests.testAShelfRowStopsAtFiveCardsWithShowAllBeyond`

**Likes and dislikes**

- Like and dislike sync with the account. Disliking the song that's playing skips it.
- Source — `data/LikeState.kt`, `ui/MainViewModel.kt`
- Acceptance — a song liked in the app shows as liked on music.youtube.com.
- Tests
  - `InnerTubeTests/AccountWriteTests.testRatingsUseTheLikeEndpointsWithAVideoTarget`
  - `BitChordTests/LikesAndDislikesTests.testDislikingThePlayingSongFromTheMenuSkipsIt`
  - `PlaybackQueueTests/DislikeSkipPolicyTests.testDislikingThePlayingSongMovesTheQueueOn`
  - `BitChordTests/RatingsReachTheAccountTests.testLikingAndDislikingASongSendsTheRatingToYouTubeMusic`

**Playlist management**

- Create (Private, Unlisted or Public), rename, delete, pin, add or remove songs, add from the suggested songs.
- Source — `ui/components/PlaylistPickerSheet.kt`, `BrowseActionsSheet.kt`, `ui/MainViewModel.kt`
- Acceptance — user creates a playlist, adds 2 songs, renames it, and the changes appear on the web.
- Tests
  - `BitChordTests/PlaylistManagementTests.testCreatingAddingTwoSongsAndRenamingShowsEverywhere`
  - `BitChordTests/PlaylistManagementTests.testRemovingASongAndDeletingAPlaylist`
  - `BitChordTests/PlaylistManagementTests.testAddingASuggestedSongMovesItIntoThePlaylist`
  - `InnerTubeTests/AccountWriteTests.testCreatingAPlaylistSendsPrivacyAndSeedsAndReadsTheId`
- Coverage note — Only an Unlisted create is tested end to end; Private and Public use the same code path. Pinning: `PlaylistManagementTests.testPinningIsCappedAtFive`.

**History**

- The account's listening history. Tapping a row plays from that point.
- Source — `ui/screens/HistoryScreen.kt`
- Acceptance — the last song played appears at the top.
- Tests
  - `BitChordTests/HistoryTests.testTheHistoryLoadsAndTappingARowPlaysFromThere`
  - `BitChordTests/HistoryTests.testSignedOutOrEmptyHistorySaysSo`

</details>

<a id="area-6"></a>

### 2.6 Downloads and offline

- [x] **Download songs, albums and playlists**
- [x] **Downloads screen**
- [x] **Download settings**

**Related audit tasks** · [T19](superpowers/plans/2026-12-12-offline-library.md#t19) · [T20](superpowers/plans/2026-12-12-offline-library.md#t20) · [T26](superpowers/plans/2026-12-12-offline-library.md#t26) · [T28](superpowers/plans/2026-12-12-offline-library.md#t28) · [T47](superpowers/plans/2026-12-12-offline-library.md#t47) · [T48](superpowers/plans/2026-12-12-offline-library.md#t48)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Download songs, albums and playlists**

- A download queue with progress, cancel and retry. Metadata, cover art and lyrics are embedded in the files.
- Source — `download/*`, `ui/components/DownloadManagerSheet.kt`
- Acceptance — user downloads an album, turns on airplane mode, and plays it with lyrics.
- Tests
  - `DownloadsTests/DownloadTransferTests.testARangedDownloadReportsProgressAndSavesEveryByte`
  - `DownloadsTests/DownloadTransferTests.testCancellingARunningDownloadDeletesItsPartFileAndItsRow`
  - `DownloadsTests/DownloadTransferTests.testRetryingAFailedTrackReplacesItsRowAndFinishes`
  - `DownloadsTests/DownloadEmbeddingTests.testAYouTubeShapedDownloadReadsAtItsTrueLengthWithItsTags`
- Coverage note — No test plays a download in airplane mode end to end; offline lyrics (`LyricsTests/LyricsProviderPickerTests.testADownloadedFilesOwnLyricsComeFirstAndWorkOffline`) and the embedded tags are covered.

**Downloads screen**

- Songs, Artists and Albums tabs; search; sort; multi-select delete.
- Source — `ui/screens/LocalMusicScreen.kt`, `download/DownloadStore.kt`
- Acceptance — user selects 3 downloads, deletes them, and the storage is freed.
- Tests
  - `BitChordTests/DownloadsScreenTests.testSelectingThreeDownloadsAndDeletingThemFreesTheirStorage`
  - `BitChordTests/DownloadsScreenTests.testTheTabsGroupSortAndFilterTheFolder`
  - `DownloadsTests/DownloadLibraryStorageTests.testMultiSelectDeleteFreesTheStorageItReports`

**Download settings**

- Download quality (Standard, High, Lossless) and Wi-Fi only.
- Source — `ui/screens/SettingsSheet.kt`, `data/settings/AppSettings.kt`
- Acceptance — with Wi-Fi only on, downloads wait while on cellular.
- Tests
  - `DownloadsTests/DownloadQualityRequestTests.testEachRungAsksTheResolverForTheMatchingRequest`
  - `DownloadsTests/DownloadWiFiOnlyTests.testADownloadWaitsOnCellularAndStartsOnWifi`
  - `DownloadsTests/DownloadWiFiOnlyTests.testWifiOnlyRefusesMeteredConnectionsAndNothingElse`

</details>

<a id="area-7"></a>

### 2.7 Playback extras

- [x] **Crossfade (0–12 s)**
- [x] **Automix (beta)**
- [x] **Equalizer**
- [x] **Spatial audio (stereo widen)**
- [x] **Loudness normalization**
- [x] **Skip silence**
- [x] **Sleep timer**
- [x] **Quality upgrade and revert to original**
- [x] **Switch between song and music video**
- [ ] **Audio output picker** · [T02](superpowers/plans/2026-12-12-system-surfaces.md#t02) · Device
- [x] **Audio pipeline dialog**

**Related audit tasks** · [T23](superpowers/plans/2026-12-12-queue-and-playlists.md#t23) · [T24](superpowers/plans/2026-12-12-queue-and-playlists.md#t24) · [T37](superpowers/plans/2026-12-12-playback-and-lyrics.md#t37) · [T38](superpowers/plans/2026-12-12-playback-and-lyrics.md#t38) · [T39](superpowers/plans/2026-12-12-playback-and-lyrics.md#t39) · [T40](superpowers/plans/2026-12-12-playback-and-lyrics.md#t40) · [T49](superpowers/plans/2026-12-12-connected-devices.md#t49)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Crossfade (0–12 s)**

- Two tracks overlap during the transition.
- Source — `playback/CrossfadeController.kt`
- Acceptance — with a 6 s crossfade, the songs audibly overlap.
- Tests
  - `PlaybackTests/CrossfadePlaybackTests.testBothTracksOverlapWithEqualPowerGains`
  - `PlaybackTests/CrossfadeCurveTests.testEqualPowerGainsHoldConstantPowerAcrossTheFade`
  - `BitChordCoreTests/AppSettingsTests.testRangesAreClamped`
- Coverage note — Overlap is asserted on the gains of two real decks; hearing it is a device check.

**Automix (beta)**

- DJ-style transitions chosen by beat, tempo and vocal analysis.
- Source — `playback/smart/*`, `playback/TransitionFilterProcessor.kt`, `native/analyzer/*`, `app/src/main/assets/*.onnx`
- Acceptance — two songs in a row blend on the beat, without two vocals clashing.
- Tests
  - `AutomixTests/TransitionPlannerTests.testBeatMatchedPairGetsAPhraseSwitchThatRespectsThePolicy`
  - `AutomixTests/TransitionPlannerTests.testBothSidesSingingShrinksTheOverlapAndReportsTheClash`
  - `AutomixTests/VocalTrackerTests.testTheShippedModelHearsWhenTheVoiceIsThere`
  - `PlaybackTests/CrossfadePlaybackTests.testAnAutomixSpecIsExecutedWithItsCueRateAndFilters`
- Coverage note — Blending on the beat is asserted on the planner's output and the executed transition spec; hearing it is a device check.

**Equalizer**

- Dynamic tone pad, or 7 manual bands with 16 presets; balance; automatic preamp.
- Source — `playback/EqualizerProcessor.kt`, `EqualizerPreset.kt`, `EqualizerCurve.kt`, `ui/screens/EqualizerScreen.kt`
- Acceptance — the "Bass Boost" preset audibly boosts the low end.
- Tests
  - `AudioDSPTests/EqualizerFrequencyResponseTests.testBassBoostRaisesTheLowEndAgainstA4kHzSine`
  - `AudioDSPTests/EqualizerFrequencyResponseTests.testBalanceTrimsOneSideOnly`
  - `AudioDSPTests/EqualizerPresetTests.testThereAreSixteenPresetsPlusCustom`
  - `BitChordTests/EqualizerScreenTests.testTheAutomaticPreampTakesBackBoost`

**Spatial audio (stereo widen)**

- The app's own stereo widening, turned on with a toggle.
- Source — `playback/SpatialAudioProcessor.kt`
- Acceptance — the toggle audibly widens the stereo image.
- Tests
  - `AudioDSPTests/StereoWidenTests.testTheSideSignalGrowsAndTheMidSignalDoesNot`
  - `AudioDSPTests/StereoWidenTests.testTogglingTakesEffectAtTheNextBlock`

**Loudness normalization**

- Source — `playback/PlaybackService.kt`
- Acceptance — quiet and loud tracks play at a similar volume.
- Tests
  - `AudioDSPTests/LoudnessNormalizationTests.testQuietAndLoudTracksPlayAtASimilarVolume`
  - `AudioDSPTests/LoudnessNormalizationTests.testGainIsHeldBetweenMinusFifteenAndPlusThreeDecibels`

**Skip silence**

- Source — `ui/screens/SettingsSheet.kt`, `playback/PlaybackService.kt`
- Acceptance — silent intros and outros are skipped.
- Tests
  - `PlaybackTests/SkipSilenceEngineTests.testAFileWithATwoSecondSilentIntroStartsAtAboutTwoSeconds`
  - `PlaybackTests/SkipSilenceEngineTests.testAGapInTheMiddleIsJumped`
  - `PlaybackTests/SkipSilenceEngineTests.testASilentOutroEndsTheTrackEarlyAndTheNextFollows`

**Sleep timer**

- 15, 30, 45 or 60 minutes, or "end of this track".
- Source — `playback/SleepTimer.kt`, `ui/components/SongActionsSheet.kt`
- Acceptance — playback pauses when the 15 min timer runs out.
- Tests
  - `PlaybackQueueTests/SleepTimerTests.testThePresetsAreTheFourTheMenuOffers`
  - `PlaybackTests/SleepTimerEngineTests.testTheTimerPausesAtItsDeadline`
  - `PlaybackTests/SleepTimerEngineTests.testEndOfTrackPausesOnTheNextTrackWithoutPlayingIt`
  - `BitChordTests/SleepTimerTests.testPlaybackPausesWhenTheTimerRunsOut`

**Quality upgrade and revert to original**

- The app switches to a better copy of the same track while it plays. User can pin a track back to the YouTube original.
- Source — `playback/QualityUpgrade.kt`, `OriginalVersion.kt`, `StreamChoice.kt`, `PlaybackFallback.kt`
- Acceptance — "Revert to original" plays YouTube's own upload, and stays that way after a relaunch.
- Tests
  - `BitChordTests/QualityUpgradeWiringTests.testABelowRequestStreamIsSwappedForTheBetterCopyOnce`
  - `BitChordTests/RevertToOriginalTests.testRevertToOriginalPinsTheTrackAndTheMenuThenOffersTheWayBack`
  - `PlaybackPolicyTests/OriginalVersionPinTests.testAPinSurvivesARelaunch`

**Switch between song and music video**

- Changes version and lines up the playback position across the two.
- Source — `playback/smart/VersionAudioAligner.kt`, `playback/PlayerConnection.kt`
- Acceptance — switching versions carries on from about the same spot in the song.
- Tests
  - `BitChordTests/VersionSwitchWiringTests.testSwitchingVersionsLandsAtTheAlignedPosition`
  - `BitChordTests/VersionSwitchTests.testConvertingToVideoCarriesOnFromAboutTheSameSpot`
  - `AutomixTests/VersionAudioAlignerTests.testAMusicVideoWithAnIntroSkitLinesUpWithTheSong`

**Audio output picker**

- Lists outputs with a volume control.
- Source — `ui/player/AudioOutputSheet.kt`, `ui/player/AudioOutput.kt`, `playback/AudioRouting.kt`
- Acceptance — the system route picker opens and switches to AirPods.
- Tests
  - `BitChordTests/AudioOutputPickerTests.testTheSheetCarriesTheSystemRoutePickerAndTheVolume`
  - `BitChordTests/RouteContinuityTests.testRouteLossWhilePaused`
  - `BitChordTests/RouteContinuityTests.testRouteSwitchesRefreshDisplayedOutputWithoutReplacingQueue`
  - `PlaybackPolicyTests/AudioRoutingTests.testOneRowPerDeviceWithTheMediaProfilePreferred`
- Remaining check — **Partially verified (offline / simulator)** (`4a9be8b`, `bdeff80`): the `AVRoutePickerView` sheet, volume control, output listing, paused route loss, and live route-change sheet updates without replacing the queue are tested. Switching to physical AirPods or AirPlay receivers through the system route picker remains blocked on hardware.

**Audio pipeline dialog**

- Shows the chain from source to output, and whether the audio is changed along the way.
- Source — `ui/components/AudioPipelineDialog.kt`, `playback/AudioOutputStatus.kt`
- Acceptance — the Resampler stage compares the source with the rate the app hands iOS, so a 44.1 kHz
  track on a 48 kHz route reads "Passthrough"; the route's own rate and its conversion sit on
  Output Device's "System" row, and the verdict names iOS as the converter. With EQ on, the
  dialog shows the signal as altered. A tap-less item's DSP rows read "Bypassed" / "—".
- Tests
  - `PlaybackPolicyTests/AudioPipelineTests.testTheResamplerStageSeparatesTheAppStageFromTheRoute`
  - `BitChordTests/AudioPipelineDialogTests.testWithTheEqualizerOnTheSignalReadsAsAltered`
  - `BitChordTests/AudioPipelineDialogTests.testTheDialogRendersAndMarksAnAlteredSignal`
  - `PlaybackPolicyTests/AudioSignalAlterationTests.testTheEqualizerAltersTheSignal`

</details>

<a id="area-8"></a>

### 2.8 Sources

- [x] **Add-on sources (lossless)**
- [x] **JioSaavn source**
- [x] **Legacy JS module sources**
- [x] **SMB network library**
- [x] **WebDAV network library**

**Related audit tasks** · [T10](superpowers/plans/2026-12-12-identity-and-sources.md#t10) · [T11](superpowers/plans/2026-12-12-identity-and-sources.md#t11) · [T12](superpowers/plans/2026-12-12-identity-and-sources.md#t12) · [T22](superpowers/plans/2026-12-12-identity-and-sources.md#t22)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Add-on sources (lossless)**

- User adds HTTP add-on URLs, tests them, and drags to reorder.
- Source — `data/sources/AddonSource.kt`, `data/sources/addon/*`, `ui/screens/SourcesScreen.kt`
- Acceptance — with a working add-on, stats for nerds shows FLAC.
- Tests
  - `BitChordTests/SourcesScreenModelTests.testAddingAnAddonTestsItThenSavesItUnderItsOwnName`
  - `SourcesTests/AddonSourceTests.testCheckIdentifiesProbesAndSavesAnAddon`
  - `SourcesTests/AddonSourceTests.testTheRoutingFieldsBecomeTheFormatThePlayerIsToldAbout`
  - `SourcesTests/AddonOrderTests.testReorderingPutsTheAddonsInTheOrderGiven`

**JioSaavn source**

- Optional source for AAC up to 320 kbps.
- Source — `data/jiosaavn/JioSaavnService.kt`, `data/sources/JioSaavnSource.kt`
- Acceptance — with the toggle on and quality set to "High", some tracks play at 320 kbps.
- Tests
  - `SourcesTests/JioSaavnTests.testStreamDecryptsTheDetailsAnswerIntoA320AacStream`
  - `SourcesTests/JioSaavnTests.testDecryptsTheRecordedMediaURLAndPicksThe320Rendition`
  - `SourcesTests/SourceRegistryTests.testThePlaybackListFollowsTheConnectionsCeiling`
  - `BitChordTests/SourcesScreenModelTests.testTurningJioSaavnOnAsksFirstThenEnablesIt`

**Legacy JS module sources**

- Existing module configs still run, in JavaScriptCore on iOS (QuickJS on Android). New ones can't be added.
- Source — `data/sources/ModuleSource.kt`, `data/sources/module/*`
- Acceptance — see open question Q4.
- Tests
  - `SourcesTests/ModuleSourceTests.testTheEngineKeepsModuleStateBetweenCallsAndPassesArgumentsAsValues`
  - `SourcesTests/ModuleSourceTests.testSearchFansOutToEveryModuleAndInterleavesTheirAnswers`
  - `SourcesTests/SourceFormatDetectionTests.testTheRegistryRefusesToAddANewModuleIndexButKeepsEditingAnExistingOne`
  - `BitChordTests/SourcesScreenModelTests.testAStoredLegacyModuleIsListedEditableAndRemovable`
- Coverage note — Description corrected: the iOS engine runs module configs in JavaScriptCore (`ModuleScriptEngine.swift`), not QuickJS (see section 4). Q4 recommended dropping them, but they were ported.

**SMB network library**

- Browse and stream from an SMB share.
- Source — `data/smb/*`, `playback/SmbDataSource.kt`
- Acceptance — user connects to a NAS and plays a FLAC file.
- Tests
  - `NetworkLibraryTests/RemoteAudioSourceTests.testSmbSourceReadsRanges`
  - `BitChordTests/NetworkLibraryScreenTests.testAnSmbShareListsItsFlacFilesAsAlbums`
  - `AudioCacheTests/ResourceLoaderPlaybackTests.testCustomDataSourcePlugsIn`
  - `BitChordTests/NetworkSourceWiringTests.testAnSmbRowGetsASourceOnlyWhileAShareIsSaved`
- Coverage note — the SMB test stops at the source, because a share can't be stood up in a test; reading from a real server is only in the opt-in `NetworkLibraryLiveTests` (macOS, `BITCHORD_LIVE_TESTS=1`).

**WebDAV network library**

- Browse and stream from a WebDAV server, and upload local tracks to it.
- Source — `data/webdav/*`
- Acceptance — user connects, plays a track, and uploads a download.
- Tests
  - `NetworkLibraryTests/RemoteAudioSourceTests.testWebDavSourceReadsRanges`
  - `NetworkLibraryTests/WebDavUploadsTests.testBatchUploadsNewFiles`
  - `BitChordTests/NetworkLibraryScreenTests.testUploadingADownloadAsksAboutAClashAndReportsTheSummary`
  - `BitChordTests/NetworkSourceWiringTests.testAWebDavRowIsReadFromItsServerWithTheSavedLogin`

</details>

<a id="area-9"></a>

### 2.9 Social and integrations

- [x] **Listen Together**
- [x] **Scrobbling**
- [ ] **Discord Rich Presence** · [T03](superpowers/plans/2026-12-12-system-surfaces.md#t03) · Live account

**Related audit tasks** · [T08](superpowers/plans/2026-12-12-identity-and-sources.md#t08) · [T09](superpowers/plans/2026-12-12-identity-and-sources.md#t09) · [T13](superpowers/plans/2026-12-12-accounts-and-listening.md#t13)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Listen Together**

- Create or join a party with a 6-character code, a QR code or a link. The default party size is five devices. The host can lock controls, kick members and set the party size. Custom server supported.
- Source — `data/listentogether/*`, `playback/PartySync.kt`, `PartyPersonalQueueStash.kt`, `ui/screens/ListenTogetherScreen.kt`, `ListenTogetherSheets.kt`, `PartyServerEditor.kt`, `ui/player/ListenTogetherMembersSheet.kt`, `ui/components/QrCode.kt`, `backend/`
- Acceptance — an iPhone and an Android phone join the same party, and play, pause and skip stay in sync.
- Tests
  - `BitChordTests/ListenTogetherFlowTests.testTheHostSetsTheSizeWithinItsBoundsLocksControlsAndRemovesPeople`
  - `BitChordTests/ListenTogetherFlowTests.testATypedCodeIsLettersAndDigitsUpperCasedAndSixLong`
  - `ListenTogetherTests/PartySyncCoordinatorTests.testFollowsHostPause`
  - `ListenTogetherTests/JamInviteLinkTests.testSchemeRoundTrip`
- Coverage note — The QR code and custom server are covered by `ListenTogetherFlowTests.testTheInviteQRCodeDrawsOneDotPerDarkModule` and `PartyServerEditorTests.testTestSaysWhetherTheServerAnswersAndSaveStoresIt`. An iPhone and an Android phone in one party is a manual check; the only live end-to-end test (`ListenTogetherTests/PartyLiveE2ETests.testHostAndGuestStayInSync`) is opt-in and macOS-only.

**Scrobbling**

- Last.fm uses username and password. A custom endpoint supports Libre.fm. ListenBrainz uses a token. Users can adjust scrobble timing.
- Source — `data/scrobbling/*`, `ui/screens/AccountAndScrobblingScreen.kt`
- Acceptance — a played track appears on the user's Last.fm profile.
- Tests
  - `IntegrationsTests/ScrobbleTimingTests.testHalfDurationBelowTheCap`
  - `IntegrationsTests/LastFMRequestTests.testScrobbleEncodingUsesIndexedKeys`
  - `IntegrationsTests/ListenBrainzPayloadTests.testSubmitSendsTokenHeader`
  - `BitChordTests/ScrobblingSettingsTests.testTheTimingOptionsStepLikeAndroid`
  - `BitChordTests/ScrobblingWiringTests.testThePasswordLoginSendsASignedMobileSessionRequestAndReturnsTheSession`
  - `BitChordTests/ScrobblingWiringTests.testAPlayedTrackIsSentToLastfmAsNowPlayingThenScrobbled`
  - `BitChordTests/ScrobblingWiringTests.testPlayingNowAndTheFinishedListenReachListenBrainzWithTheToken`
- Coverage note — "Browser login" is not in the Android UI either (`LastFM.kt` defines `getToken`/`getSession`/`getAuthUrl` but nothing calls them), and Libre.fm works only through the `lastfmEndpoint` setting on both platforms (`LastFMRequestTests.testLibreFmAuthURL`).

**Discord Rich Presence**

- Shows the current song as a Discord status.
- Source — `data/discord/*`, `com/my/kizzy/*`, `auth/DiscordLoginScreen.kt`, `ui/screens/DiscordScreen.kt`
- Acceptance — see open question Q3.
- Tests
  - `IntegrationsTests/DiscordGatewayHandshakeTests.testHelloIdentifyHeartbeatPresence`
  - `IntegrationsTests/DiscordGatewayCloseCodeTests.testRejectedTokenStopsTheGatewayForGood`
  - `IntegrationsTests/DiscordGatewayCloseCodeTests.testANewSessionPublishesThePresenceOnce`
  - `IntegrationsTests/DiscordPresenceBuildingTests.testButtonsResolveVariablesAndCarryURLs`
  - `IntegrationsTests/DiscordPresenceStaleCallbackTests.testStaleSendActivityWaitingForReadyNeverOverwritesLaterClearAndTrackB`
  - `BitChordTests/DiscordPresenceScreenTests.testAPastedTokenIsVerifiedBeforeItIsSaved`
  - `BitChordTests/PresenceResumeTests.testLatestPresenceOnly`
- Remaining check — **Partially verified (offline / simulator)** (`11141b7`, `bdeff80`): the gateway handshake, `DiscordPresenceObserver`, foreground reconciliation, stale callback/artwork cancellation, and disable/logout clearing are verified against local fake transports and HTTP stubs. A real status observed from a second Discord client remains blocked without an authorized live Discord test account (and iOS suspends sockets in the background; Q3 recommends not shipping this in v1, though it is built).

</details>

<a id="area-10"></a>

### 2.10 Replay (listening recap)

- [x] **Replay stats**
- [x] **Replay stories**
- [x] **Share Replay poster**
- [x] **"Play your Replay"**

**Related audit tasks** · [T34](superpowers/plans/2026-12-12-replay-and-backup.md#t34) · [T46](superpowers/plans/2026-12-12-replay-and-backup.md#t46)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Replay stats**

- Top songs, artists, albums and genres, plus listening habits, for this month, this year or all time.
- Source — `ui/replay/ReplayScreen.kt`, `ReplayModel.kt`, `ReplayCard.kt`, `data/stats/*`
- Acceptance — after an hour of listening, Replay shows the right top artist.
- Tests
  - `ReplayTests/ReplayAggregationTests.testPeriodsFilterMonths`
  - `ReplayTests/ReplayAggregationTests.testRanksByMinutesThenPlays`
  - `ReplayTests/ReplayRecorderThresholdTests.testPlayCountedOnceAtThreshold`
  - `BitChordTests/ReplayStatsPageTests.testThePageOpensOnThisYearAndSwitchingPeriodReadsThatPeriod`

**Replay stories**

- 8 full-screen cards. Tap to move, hold to pause.
- Source — `ui/replay/ReplayStories.kt`
- Acceptance — user taps through all 8 cards.
- Tests
  - `BitChordTests/ReplayStoriesTests.testTappingOnTheRightWalksThroughAllEightCardsAndTheLeftGoesBack`
  - `BitChordTests/ReplayStoriesTests.testHoldingStopsTheClockAndACardMovesOnAfterFourteenSeconds`

**Share Replay poster**

- Share the poster as an image, or save it to Photos.
- Source — `ui/replay/ReplayPoster.kt`, `ReplayShareSheet.kt`
- Acceptance — the poster opens in the iOS share sheet and saves to Photos.
- Tests
  - `BitChordTests/ReplayPosterShareTests.testThePosterIsNineBySixteenAtTenEightyByNineteenTwenty`
  - `BitChordTests/ReplayPosterShareTests.testSaveDrawsThePosterAndSavesItOnceToPhotos`
  - `BitChordTests/ReplayPosterShareTests.testARefusedSaveCanBeTriedAgain`
- Coverage note — The photo saver is injected and the system share sheet is only render-tested; the real Photos write and share sheet are a device check.

**"Play your Replay"**

- Source — `ui/replay/ReplayScreen.kt`
- Acceptance — tapping it opens the Replay stories at the first card.
- Tests
  - `BitChordTests/PlayYourReplayTests.testPlayYourReplayOpensTheStoriesAtTheIntro`
  - `BitChordTests/ReplayStatsPageTests.testAPeriodWithNothingPlayedShowsTheEmptyState`
- Coverage note — Done line corrected: on Android the button runs `onOpenStory(ReplayStoryPage.INTRO)` (`ui/replay/ReplayScreen.kt:183-185`), so it opens the stories at the first card and queues nothing. iOS matches. `replayQueueSongs` exists and is tested (`ReplayTests/ReplayStoryContentTests.testReplayQueueIsRankedSongs`) but nothing calls it.

</details>

<a id="area-11"></a>

### 2.11 Settings and app-level

- [x] **Settings screen with search**
- [x] **Theme**
- [x] **App icon** (Android 1.8.2)
- [x] **App language**
- [x] **Backup and restore**
- [x] **Storage controls**
- [ ] **Deep links and sharing into the app** · [T04](superpowers/plans/2026-12-12-system-surfaces.md#t04) · Host and signing
- [x] **Haptics**

**Related audit tasks** · [T45](superpowers/plans/2026-12-12-replay-and-backup.md#t45)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Settings screen with search**

- Search covers Audio quality, Downloads, Playback, Appearance, Storage, Your data, Miscellaneous, Language and Advanced.
- Source — `ui/screens/SettingsSheet.kt`, `data/settings/AppSettings.kt`
- Acceptance — searching "crossfade" finds the setting.
- Tests
  - `BitChordTests/SettingsSearchTests.testSearchingCrossfadeFindsTheSetting`
  - `BitChordTests/SettingsSearchTests.testABlankQueryShowsEveryGroupInAndroidsOrder`
  - `BitChordTests/SettingsSearchTests.testAHiddenRowsKeywordFindsTheSwitchThatShowsIt`
- Coverage note — iOS has no Performance or Local music groups, by design (section 3: the system handles ProMotion, and MediaStore scanning is out of scope); `SettingsSearchTests.testAndroidOnlyRowsAreNotListed` pins that.

**Theme**

- System, Light or Dark. Reduce animation, reduce blur, full-screen cover art.
- Source — `ui/theme/Theme.kt`, `ui/screens/SettingsSheet.kt`
- Acceptance — switching to Light changes every screen.
- Tests
  - `BitChordTests/SettingsThemeTests.testTheThemeRowOffersSystemLightAndDarkAndLightForcesLight`
  - `BitChordTests/ThemeModeTests.testThemeModesMapOntoTheColorScheme`
  - `BitChordTests/CanvasBackdropTests.testReducedMotionCuts`
  - `BitChordTests/ThemeWiringTests.testLightAndDarkAreForcedOnEveryScreenWhateverTheDeviceUses`
  - `BitChordTests/ThemeWiringTests.testReduceBlurTakesTheBlurOffTheLyricsLikeSwitchingTheLyricsBlurOff`
- Coverage note — Reduce blur is checked on the lyrics panel. The other places that read the setting (the mini player, the sheet and alert backgrounds, the player backdrop) are not each asserted.

**App icon** (Android 1.8.2)

- Settings → Advanced → App icon: Default, Monochrome, Liquid Glass Dark, Liquid Glass Clear, Liquid Glass Clear Dark.
- Source — `AppIcon.kt`, `ui/screens/SettingsSheet.kt`, `AndroidManifest.xml` (activity-aliases)
- Acceptance — picking a tile changes the home-screen icon after the system's confirmation.
- Tests
  - `BitChordTests/AppIconPickerTests.testEveryChoiceShipsAsAnAlternateIcon`
  - `BitChordTests/AppIconPickerTests.testEveryChoiceHasItsPreviewTileInLightAndDark`
  - `BitChordTests/AppIconPickerTests.testTheRowSitsInAdvancedAndAnswersAndroidsKeywords`
- Coverage note — Android's Liquid Glass (light) is the iOS default icon, and its light, dark and clear forms are also the home screen's own Dark, Clear and Tinted styles. The Samsung and Pixel variants differ only in their mask, and iOS draws one shape, so they aren't ported, and the three Neon icons are left out on size (each icon is about 6 MB of pre-rendered images in the IPA). Mac Catalyst has no row (`supportsAlternateIcons` is false). Device-only: the icon change itself and the system alert can't be driven from tests.

**App language**

- English plus 15 languages: de, es, fr, he (right-to-left), hi, id, it, ja, pl, pt, ru, th, tr, vi, zh.
- Source — `res/values-*/strings.xml`, `ui/components/AppLanguageDialog.kt`
- Acceptance — switching to Hebrew mirrors the layout right to left.
- Tests
  - `BitChordTests/AppLanguageTests.testTheSixteenLanguagesInAndroidsOrderAllShip`
  - `BitChordTests/AppLanguageTests.testChoosingHebrewMirrorsTheLayoutAndRebuildsTheUI`
  - `BitChordTests/LocalizationTests.testEveryShippedLanguageHasALocalizationBundle`

**Backup and restore**

- Export or import settings and listening stats as JSON. Credentials are not included.
- Source — `data/stats/Backup.kt`
- Acceptance — a file exported on one iPhone restores stats on another.
- Tests
  - `BitChordTests/SettingsBackupTests.testAFileExportedOnOnePhoneRestoresStatsAndSettingsOnAnother`
  - `BitChordCoreTests/SettingsBackupTests.testCredentialsAndDeviceLocalKeysAreNeverExported`
  - `BitChordCoreTests/SettingsBackupTests.testRestoresABackupWrittenByAndroid`
  - `ReplayTests/ReplayBackupTests.testRoundTrip`
- Coverage note — The `.fileExporter`/`.fileImporter` UI is not driven; the export and restore logic is.

**Storage controls**

- Song cache limit, clear song cache, clear image cache.
- Source — `ui/screens/SettingsSheet.kt`, `playback/AudioCache.kt`
- Acceptance — "Clear song cache" frees the space it reports.
- Tests
  - `BitChordTests/SettingsStorageTests.testClearSongCacheFreesTheSpaceItReports`
  - `BitChordTests/SettingsStorageTests.testClearImageCacheEmptiesTheDiskCache`
  - `BitChordTests/SongCacheLimitTests.testTheSliderRunsFrom512MBTo10GBIn512MBNotches`

**Deep links and sharing into the app**

- Opens `music.youtube.com`, `youtube.com` and `youtu.be` links, shared text, and party invites.
- Source — `playback/MusicLink.kt`, `data/listentogether/JamInviteLink.kt`, `MainActivity.kt`
- Acceptance — sharing a YouTube Music album from Messages opens the album in BitChord. A supported HTTPS party invite opens the join screen.
- Tests
  - `BitChordTests/DeepLinkRoutingTests.testAYouTubeMusicAlbumLinkOpensThatAlbum`
  - `BitChordTests/DeepLinkRoutingTests.testAPartyInviteOpensListenTogetherWithTheCodeWaiting`
  - `BitChordTests/DeepLinkShareTests.testSharedTextWithALinkInItOpensTheSong`
  - `BitChordTests/InviteDeliveryTests.testConsumeOnce`
  - `BitChordTests/InviteDeliveryTests.testPartyInviteRequiresConfirmationBeforeChangingParties`
  - `InnerTubeTests/MusicLinkTests.testWatchLinksOnEveryYouTubeHostPlayTheVideo`
- Remaining check — **Partially verified (offline / simulator)** (`ad33917`, `bdeff80`): `SharedLinkHandoff.deliver`, 600-second inbox consume-once / expiry, `bitchord://` deep links, `JamInviteLink` host/code validation, and party-switch confirmation are verified offline. Universal Links remain blocked (`App/Config/BitChord.entitlements` omits `applinks:` without hosted `apple-app-site-association` on `bitchord.kushagrasingh.in` and a matching provisioning grant; Q13), and physical Share Sheet invocation remains a device check.

**Haptics**

- Named haptic patterns that respect the system setting.
- Source — `ui/haptics/Haptics.kt`
- Acceptance — liking a song gives a light tap.
- Tests
  - `BitChordTests/HapticPatternTests.testLikingASongIsALightTap`
  - `BitChordTests/HapticNamedPatternTests.testOppositePatternsMirrorEachOther`
- Coverage note — The like button's call into `Haptics` isn't tested; respecting the system haptics setting is left to the system feedback generators and can't be tested.

</details>

<a id="area-12"></a>

### 2.12 System surfaces

- [ ] **Home-screen widgets** · [T05](superpowers/plans/2026-12-12-system-surfaces.md#t05) · Widget session
- [ ] **Car integration** · [T06](superpowers/plans/2026-12-12-system-surfaces.md#t06) · Entitlement and device
- [ ] **Voice "play X"** · [T07](superpowers/plans/2026-12-12-system-surfaces.md#t07) · Capability and device

**Related audit tasks** · [T50](superpowers/plans/2026-12-12-connected-devices.md#t50)

<details>
<summary>Behavior, source files, tests and gaps</summary>

**Home-screen widgets**

- Android has 3 sizes (2×2, 4×2, 4×1) with play/pause, previous, next, like and shuffle.
- Source — `widget/*`, `res/xml/widget_media_*.xml`
- Acceptance — the small and medium widgets show the current song, and play/pause works.
- Tests
  - `BitChordTests/HomeScreenWidgetTests.testTheWidgetsButtonsDriveThePlayer`
  - `BitChordTests/HomeScreenWidgetTests.testEachWidgetIntentReachesTheAppsHandler`
  - `BitChordTests/HomeScreenWidgetTests.testTheWidgetShowsTheCurrentSongAndTheToggleFollowsPlayWhenReady`
  - `BitChordTests/WidgetSnapshotTests.testPlayingWritesWhatTheWidgetShows`
  - `BitChordTests/WidgetDeliveryTests.testStaleArtworkDoesNotWin`
  - `BitChordTests/WidgetDeliveryTests.testWidgetIntentActionsAndQueueBoundaries`
- Remaining check — **Partially verified (offline / simulator)** (`883dfa3`, `bdeff80`): app-group container selection, stale-artwork cancellation, `SystemIntentHandler` / `WidgetTransport`, queue-boundary dimming, unreadable-group fallback, render smoke tests, and `BitChordWidget` compilation are verified. Live SpringBoard widget timelines and suspended-app extension intent delivery remain blocked on a signed widget-capable device session.

**Car integration**

- Android Auto has a browse tree (Recents, Quick picks, Playlists, Liked, Downloads, Local), search, and Radio and Revert buttons.
- Source — `playback/PlaybackService.kt`, `res/xml/automotive_app_desc.xml`, `app/src/androidTest/.../AndroidAutoMediaLibraryTest.kt`
- Acceptance — a signed CarPlay build opens every library folder, plays a selection and responds to transport controls after reconnecting (Q7).
- Tests
  - `BitChordTests/CarIntegrationTests.testTheRootHasTheAndroidAutoFoldersInOrder`
  - `BitChordTests/CarIntegrationTests.testSearchListsSongsThenPagesOnceEachAndIsCached`
  - `BitChordTests/CarIntegrationTests.testNowPlayingCarriesFavoriteShuffleRadioAndRevert`
  - `BitChordTests/CarIntegrationTests.testTheTemplatesAreBuiltForEveryFolder`
  - `BitChordTests/CarSessionTests.testAccountSwitchInMore`
  - `BitChordTests/CarSessionTests.testDisconnectCancelsStaleRequestsAndReconnectRebuildsCleanly`
  - `BitChordTests/CarSessionTests.testNowPlayingButtonsPreserveControlStateAcrossRouteChanges`
  - `BitChordTests/CarSessionTests.testInCarVoiceSearchReusesT07VoicePathAndClearsSearchCacheOnAccountSwitch`
  - `BitChordTests/CarSessionTests.testPoppedNestedListPrunedOnTemplateDidDisappearAndByActiveTemplates`
- Remaining check — **Partially verified (offline / simulator)** (`ca894c9`, `b1feaf8`): constrained tab overflow across all six folders, account-switch cache/nested-list invalidation (including signed-out browsing), disconnect/pop cancellation, route-change `CarNowPlayingButtons`, T07 voice-search reuse, and `CarPlaySceneDelegate` scene registration are verified in simulator unit tests. Live `CPInterfaceController` display, CarPlay Simulator scene connection, and stationary head-unit testing remain blocked because `BitChord.entitlements` omits `com.apple.developer.carplay-audio` (absent from local provisioning; Q7).

**Voice "play X"**

- A spoken request plays the best match. A bare "play music" resumes.
- Source — `playback/MusicLink.kt`
- Acceptance — "Hey Siri, play Daft Punk in BitChord" plays a Daft Punk song.
- Tests
  - `BitChordTests/VoicePlayTests.testPlayDaftPunkPlaysTheBestMatch`
  - `BitChordTests/VoicePlayTests.testABarePlayMusicResumesWhatWasPlaying`
  - `BitChordTests/VoicePlayTests.testSirisMediaSearchBecomesTheQuery`
  - `BitChordTests/VoiceDeliveryTests.testEmptyVersusUnmatched`
  - `BitChordTests/VoiceDeliveryTests.testColdStartVoiceIntentsRestoreSavedQueueAndPreserveNamedPlayback`
  - `BitChordTests/VoiceDeliveryTests.testSearchFailureMapsToExplicitOutcome`
  - `InnerTubeTests/MusicLinkTests.testAVoiceRequestPlaysItsBestMatchAndAnEmptyOneResumes`
- Remaining check — **Partially verified (offline / simulator)** (`682dc5b`, `b1feaf8`): `INPlayMediaIntent` query whitespace/duplicate-artist normalization, explicit `.searchFailed` separation, cold/warm bare resume via `ensureListenerRestored()`, unmatched non-resume, AppDelegate handler registration, Info.plist media keys, and signed-out `SystemIntentHandler.play` are verified in simulator unit tests. Real Siri spoken delivery on a device remains blocked because `BitChord.entitlements` and local provisioning lack `com.apple.developer.siri`.

</details>

## 3. Out of scope

These exclusions apply to the iOS phone app. Revisit them only when a linked investigation changes the decision.

| Android feature | iOS decision |
| --- | --- |
| APK updates, build variants and installation tooling | Use the repository’s [iOS build and installation instructions](../README.md). |
| Exclusive USB transport, PCM precision, Bluetooth codec reporting and AAudio | Use system routing. Only report observable output properties. [T48](superpowers/plans/2026-12-12-offline-library.md#t48) evaluates additional file formats separately. |
| MediaStore scanning and shared `Music/BitChord` exports | Use Files import and app-owned storage. [T47](superpowers/plans/2026-12-12-offline-library.md#t47) covers user-selected exports. |
| OEM launcher hooks, forced refresh rates and custom glass shaders | Use native playback surfaces, display scheduling and SwiftUI materials. |
| Android-only or unused controls | Keep the unused channel dialog out. Playback speed has engine support. A picker remains optional under Q10. |
| Wear OS installation, TV and desktop shells | Keep them outside the phone target. [T50](superpowers/plans/2026-12-12-connected-devices.md#t50) evaluates a companion separately. |

## 4. Platform gaps

| Area | Current implementation | Limit or follow-up |
| --- | --- | --- |
| Media3 player and foreground service | AVPlayer, audio background mode, `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` | Verify interruptions and remote delivery in [T01](superpowers/plans/2026-12-12-system-surfaces.md#t01). |
| Audio processing | Two playback decks, audio processing taps and the AudioDSP module | Verify crossfades by ear and measure advanced transitions in [T38](superpowers/plans/2026-12-12-playback-and-lyrics.md#t38). |
| Stream containers | Prefer playable AAC/MP4 and HLS. Convert compatible add-on DASH playlists to HLS. | Check actual decode support before offering Premium or additional formats in [T18](superpowers/plans/2026-12-12-accounts-and-listening.md#t18) and [T48](superpowers/plans/2026-12-12-offline-library.md#t48). |
| Audio routing | `AVRoutePickerView` and observed audio-session routes | Hardware switching needs [T02](superpowers/plans/2026-12-12-system-surfaces.md#t02). [T11](superpowers/plans/2026-12-12-identity-and-sources.md#t11) covers providers that restrict output. |
| Downloads and uploads | Background URLSession download tasks, checkpoints and in-app progress | Exercise process termination and recovery in [T20](superpowers/plans/2026-12-12-offline-library.md#t20). |
| Local files and backups | Files import, app-managed downloads, manual JSON backup and restore | Keep permanent downloads separate from evictable Offline Backup. See [T28](superpowers/plans/2026-12-12-offline-library.md#t28) and [T45](superpowers/plans/2026-12-12-replay-and-backup.md#t45). |
| Sign-in and stream resolution | Web views for login and PoToken, Swift request logic and JavaScriptCore where needed | External login and stream behavior require live checks. Verify profile changes in [T14](superpowers/plans/2026-12-12-accounts-and-listening.md#t14). |
| Sharing and system services | Share extension, custom URLs, WidgetKit, CarPlay templates and `INPlayMediaIntent` | See [open integrations](#open-integrations) for delivery and signing requirements. |
| Social playback | WebSocket clients for parties and Discord | Test reconnect after suspension. The party server has a 45-second default disconnect grace period. |

## 5. Dependencies

Use the [package manifest](../BitChordKit/Package.swift) for the current dependency graph and [third-party notices](../THIRD-PARTY-NOTICES.md) for attribution.

| Component | Current choice |
| --- | --- |
| App and state | SwiftUI, Observation and native navigation |
| HTTP, JSON and sockets | URLSession, Codable and URLSessionWebSocketTask |
| Settings, data and secrets | UserDefaults, app-owned files and Keychain. [T09](superpowers/plans/2026-12-12-identity-and-sources.md#t09) records the party-token migration. |
| Remote libraries | AMSMB2 for SMB and a URLSession WebDAV client |
| Party invites | Core Image `CIQRCodeGenerator` for QR codes |
| Audio analysis | Native C++ analyzer and bundled Core ML models ([Automix models](AUTOMIX-MODELS.md)) |
| Download metadata | MP4 and FLAC taggers in [Downloads](../BitChordKit/Sources/Downloads) |

**Automix runtime** — Core ML is linked by default (`BeatThisFinal0.mlmodelc` and `VocalsUmxhq.mlmodelc`, schema version `2`) using `.cpuAndNeuralEngine` for safe background execution; see [Automix models](AUTOMIX-MODELS.md).

<details>
<summary>Original Android references and alternatives considered (§§3–5)</summary>

These early notes preserve upstream filenames and alternatives considered during planning. Use the current decisions above when choosing dependencies.

**Original notes — 3. Out of scope**

- **In-app APK updates** (`data/AppUpdateChecker.kt`, `UpdateAvailableDialog.kt`): iOS can't sideload APKs. See the README for current distribution options.
- **USB DAC direct / bit-perfect** (`playback/audio/usb/*`): the original exclusion applied to 1.7. Android now implements exclusive output. Keep the system route on iOS and evaluate format support separately (§7).
- **Bluetooth codec readout** (`playback/audio/bluetooth/*`): iOS doesn't expose the codec, sample rate or bit depth.
- **16-bit vs float output precision and "Prefer USB DAC"** (`AudioOutputPolicy.kt`, `OutputNegotiator.kt`): these are Android output rules. iOS doesn't expose this choice.
- **AAudio evaluation** (`playback/audio/AAudioEvaluation.kt`): design note only, not wired up.
- **Device music scanning via MediaStore** (`data/LocalMediaRepository.kt`): iOS has no open file system. See Platform gaps for the replacement.
- **Export downloads to `Music/BitChord`**: iOS has no shared Music folder.
- **High performance mode and refresh-rate setting** (`ui/performance/DisplayRefreshRates.kt`): ProMotion is handled by the system.
- **Samsung Now Bar metadata** and **`APP_MUSIC` / `MUSIC_PLAYER` intents**: Android launcher and OEM hooks.
- **Liquid Glass custom bar, and the Haze blur backdrop** (`ui/components/backdrop/*`, `LiquidGlass.kt`, `GlassNavBar.kt`): rebuild with SwiftUI materials instead of porting the shaders.
- **`AccountChannelDialog.kt`**: nothing calls it (dead code).
- **Dev/prod/benchmark build variants and the `verifyDevInstall` task**: Android build tooling.
- **Playback speed**: the setting exists (`AppSettings.setPlaybackSpeed`) but has no UI, even though the README advertises 0.5×–2×. Don't port unless you decide to add it (Q10).

---

**Original notes — 4. Platform gaps**

| Android piece | Problem on iOS | iOS equivalent |
|---|---|---|
| Media3 ExoPlayer and `MediaLibraryService` | Not available | `AVPlayer` / `AVQueuePlayer`, `MPNowPlayingInfoCenter`, `MPRemoteCommandCenter` |
| Two-player crossfade and custom audio processors (EQ, spatial, transition filter, `PrecisionAudioSink`) | ExoPlayer audio processors don't exist | `AVAudioEngine` with `AVAudioUnitEQ`, custom `AVAudioUnit`s, or `MTAudioProcessingTap` on `AVPlayerItem` |
| Opus/WebM streams from YouTube | `AVPlayer` can't play WebM/Opus in a streaming container | Request the AAC/M4A (itag 140) formats, or decode Opus with a library into `AVAudioEngine` |
| DASH `.mpd` from add-ons | `AVPlayer` has no DASH support | Prefer HLS or progressive from add-ons, or convert DASH to HLS in the app |
| FLAC in a progressive stream | Supported by `AVPlayer` on iOS 11+ | Check high-res FLAC and ALAC on real devices |
| `LoudnessEnhancer` (normalization) | Android-only | Use a gain from track loudness metadata, or `AVAudioUnitEffect` dynamics |
| Skip silence | No built-in on iOS | Silence detection in an audio tap or `AVAudioEngine` |
| Foreground service for playback | No foreground services | "Audio" background mode with `AVAudioSession` `.playback` |
| Foreground service for downloads | Can't run long jobs in the background | Background `URLSession` download tasks |
| WebView login (Google, Discord, Spotify cookie) | Cookie access works differently | `WKWebView` plus `WKHTTPCookieStore`. Google may block embedded sign-in; `ASWebAuthenticationSession` doesn't give cookies |
| PoToken via WebView BotGuard (`po_token.html`) | Needs a hidden WebView running JS | Hidden `WKWebView` with `evaluateJavaScript`; check it runs while the app is in the background |
| NewPipe and Rhino signature solving | Java-only libraries | `JavaScriptCore` running the player JS, or a Swift port of the solver |
| QuickJS module sources | Android library | `JavaScriptCore` (built into iOS) |
| EncryptedSharedPreferences and Keystore | Android-only | Keychain for secrets, `UserDefaults` for settings |
| JNI and C++ analyzer (`native/analyzer`) | JNI glue is Android-only | Keep the C++17, bridge through Swift C++ interop or an Objective-C++ wrapper |
| ONNX models (Beat This!, open-unmix) | `onnxruntime-android` | [Bundled Core ML models](AUTOMIX-MODELS.md) |
| Automix analysis in the background | iOS limits background CPU | Analyse only while playing (the audio background mode helps), or use a `BGProcessingTask` |
| MediaStore local music | No file system access | `MPMediaQuery` (non-DRM Apple Music library items only) and/or Files import with `UIDocumentPickerViewController` |
| `READ_MEDIA_AUDIO` permission | Different model | `NSAppleMusicUsageDescription` for the media library; no permission needed for Files import |
| SAF pickers (backup, folder choice) | Not available | `.fileExporter` / `.fileImporter` in SwiftUI |
| FileProvider share of the Replay poster | Not available | `ShareLink` or `UIActivityViewController` with an image; `PHPhotoLibrary` to save (needs `NSPhotoLibraryAddUsageDescription`) |
| RemoteViews widgets | Not available | WidgetKit with App Intents buttons (iOS 17 interactive widgets) |
| Android Auto | Not available | CarPlay audio app (needs an Apple CarPlay entitlement) |
| Intent filters for links | Not available | Universal Links (`apple-app-site-association` on `bitchord.kushagrasingh.in`) and a `bitchord://` URL scheme |
| YouTube link "Open with" | iOS doesn't let apps claim someone else's domain | Share Extension that accepts URLs and text |
| `MEDIA_PLAY_FROM_SEARCH` voice intent | Not available | App Intents / SiriKit `INPlayMediaIntent` |
| Audio output picker (`setPreferredAudioDevice`) | Apps can't list or pick outputs directly | `AVRoutePickerView` |
| Network type (Wi-Fi vs cellular) | Different API | `NWPathMonitor` (`isExpensive`, `usesInterfaceType(.cellular)`) |
| Haptics | Different API | `UIImpactFeedbackGenerator`, `.sensoryFeedback`, Core Haptics |
| Dolby Atmos check (E-AC-3 decoder) | Different API | `AVAudioSession` spatial and multichannel output checks |
| Per-app language | Handled differently | Localizable String Catalog; iOS Settings holds the per-app language |
| POST_NOTIFICATIONS (download and upload progress) | No ongoing notifications | Progress shown in the app; optional local notification when done; Live Activity if wanted |
| Discord gateway WebSocket, kept open in the background | iOS suspends sockets | Update the presence only while playing audio in the background; expect drops |
| Listen Together socket in the background | Same | Keep it alive while audio plays; reconnect on resume (the server's 45 s grace period helps) |

---

**Original notes — 5. Dependencies**

| Android library | Used for | iOS replacement |
|---|---|---|
| Jetpack Compose, Material 3, Navigation Compose | UI | SwiftUI, `NavigationStack` |
| Lifecycle, ViewModel | State | `@Observable` (Observation framework) |
| Media3 ExoPlayer, session, HLS, DASH, OkHttp datasource | Playback | AVFoundation, MediaPlayer framework |
| Coil 3 | Image loading and cache | Nuke (`kean/Nuke`) or `AsyncImage` plus `URLCache` |
| AndroidX Palette | Artwork colours | Custom Core Image code, or a Swift package such as `DominantColors` |
| Haze | Blur bars | SwiftUI `Material` / `.ultraThinMaterial` |
| ZXing core | Invite QR code | Core Image `CIQRCodeGenerator` |
| compose-richtext (Markdown) | Release notes in the update dialog | Not needed (the update dialog is out of scope). If ever needed: `AttributedString(markdown:)` |
| Ktor client, OkHttp, content negotiation | HTTP | `URLSession` with async/await |
| kotlinx.serialization | JSON | `Codable` |
| Ktor WebSockets | Discord gateway, party socket | `URLSessionWebSocketTask` |
| InnerTubeX (Metrolist) | YouTube stream client catalogue and ciphers | No Swift version. Port the needed parts, or use `YouTubeKit` (`alexeichhorn/YouTubeKit`) as a starting point |
| NewPipeExtractor, nanojson, jsoup | Signature and `n` solving, parsing | `JavaScriptCore` plus custom code; SwiftSoup if HTML parsing is needed |
| Rhino | JS for NewPipe | `JavaScriptCore` |
| protobuf-javalite | Innertube protobuf fields | `apple/swift-protobuf` |
| QuickJS (quickjs-kt) | Module sources | `JavaScriptCore` |
| AndroidX security-crypto | Encrypted prefs | Keychain (directly, or `kishikawakatsumi/KeychainAccess`) |
| SMBJ and BouncyCastle | SMB shares | `AMSMB2` (`amosavian/AMSMB2`, LGPL) |
| (hand-written) WebDAV client | WebDAV | Keep hand-written on `URLSession`; the logic ports directly |
| ONNX Runtime Android | Automix models | Core ML |
| Kizzy (vendored in `com/my/kizzy`) | Discord RPC | Port by hand on `URLSessionWebSocketTask` |
| (hand-written) MP4, WebM and FLAC taggers | Tags in downloads | Port the MP4 tagger, or use `AVAssetExportSession` metadata; FLAC/WebM need custom code (see Q9) |
| Go backend (`gorilla/websocket`) | Listen Together server | No change needed |

</details>

## 6. Risks and open questions

Use §2 for implemented behavior and §7 for follow-up work. The original recommendations below explain references in source comments. They predate several implementation decisions.

| Questions | Current position |
| --- | --- |
| Q1, Q11, Q12 · Distribution, licensing and releases | Review distribution and licensing before release. Use the [execution plan](superpowers/plans/2026-12-12-feature-checklist.md) for sequencing. |
| Q2, Q4, Q5 · Streaming and sources | Swift resolution and legacy JavaScriptCore modules are implemented. Recheck client compatibility and supported formats when upstream changes. |
| Q3, Q7, Q13 · Discord, car and invites | Integration code exists. Follow [T03](superpowers/plans/2026-12-12-system-surfaces.md#t03), [T06](superpowers/plans/2026-12-12-system-surfaces.md#t06) and [T04](superpowers/plans/2026-12-12-system-surfaces.md#t04) for acceptance. |
| Q6, Q8, Q9, Q15 · Media features | Automix, Files import, embedded download tags and Spotify Canvas are implemented. See §5 for the model runtime. |
| Q10, Q14 · Speed and Last.fm | Speed controls remain optional. Check the [README](../README.md) for Last.fm build settings. |

<details>
<summary>Original risk assessment and Q1–Q15 with rationale</summary>

### Risks

- **App Store review.** An unofficial YouTube client that downloads streams breaks YouTube's terms of service and App Store guideline 5.2.3. Rejection is likely.
- **Unofficial APIs break often.** Innertube, PoToken, signature ciphers, Spotify, Apple amp-api, Tidal, JioSaavn and the scraped lyrics sites can change without notice. The Android app leans on libraries (InnerTubeX, NewPipe) that have no Swift versions.
- **The Discord user-token login breaks Discord's terms of service.** The account can be banned.
- **Opus streams.** `AVPlayer` can't play YouTube's Opus/WebM, so quality on iOS may top out at AAC around 128 kbps unless you add a decoder.
- **Google sign-in inside a `WKWebView`** may be blocked as an "insecure browser".
- **Licences.** The app is GPLv3 and the analyzer C++ is AGPLv3. GPL and App Store terms are widely seen as conflicting.
- **Background limits.** Automix analysis, the party socket and the Discord socket all need to keep running in the background, which iOS restricts.
- **Size.** `MainActivity.kt` and `PlaybackService.kt` are several thousand lines each, so estimates are uncertain.

### Open questions and recommendations

These were the questions and recommendations recorded before the port. Code comments cite them by number as Q1 to Q15. Several were later decided differently, as the checklist notes in section 2 say: Discord presence (Q3), legacy module sources (Q4), Automix (Q6) and downloads with embedded tags (Q9) were all ported.

Treat service policies, release assumptions and platform limitations here as historical context. Recheck them before relying on them.

1. **Distribution: App Store, TestFlight only, or sideload / AltStore?**
   - Recommendation: don't target the App Store. Use TestFlight internal testing for development (up to 100 internal testers, no review). Distribute through sideloading (AltStore, or AltStore PAL in the EU).
   - Why: an unofficial YouTube client with downloads will very likely be rejected under guideline 5.2.3. Sideloading also avoids the GPL conflict (Q11).

2. **Stream extraction: Swift port, JavaScriptCore, or a server-side resolver?**
   - Recommendation: write the Innertube client in Swift. Use the `IOS` player client first (already modelled in `data/innertube/PlayerClient.kt`). Fall back to running the player JS in `JavaScriptCore` for signature and `n` solving. No server.
   - Why: iOS client formats are usually AAC/HLS that `AVPlayer` plays natively and often need no cipher. A server adds cost, rate limits and a single point of failure. Look at `YouTubeKit` before writing the JS fallback from scratch.

3. **Discord Rich Presence: port it?**
   - Recommendation: not in v1. Look again after launch.
   - Why: the user-token login risks Discord bans, and iOS suspends the gateway socket in the background, so presence would be unreliable.

4. **Legacy JS module sources: port them?**
   - Recommendation: drop them and support HTTP add-ons only.
   - Why: the Android app already blocks new modules and keeps them only for old configs. Add-ons run no code on the device.

5. **AAC vs an Opus decoder?**
   - Recommendation: AAC in v1 (itag 140 or the `IOS` client's HLS). Use add-ons for lossless. Add Opus only if users ask.
   - Why: AAC plays in `AVPlayer` with lock screen and AirPlay for free. Opus needs an `AVAudioEngine` player plus a decoder library, which is a large chunk of work.

6. **How does Automix run on iOS?**
   - Version 1.1.0 combines the C++ analyzer with bundled Beat This! and Open-Unmix [Core ML models](AUTOMIX-MODELS.md). If a model cannot load, the analyzer keeps its DSP estimate.
   - The conversion script uses the original float checkpoints and compares predictions against Android's quantized ONNX models.

7. **CarPlay in v1?**
   - Recommendation: request the CarPlay audio entitlement now. Build it in v1.1, once playback and library (2.1–2.5) are stable.
   - Why: approval takes time. The CarPlay browse tree can mirror the Android Auto one in `PlaybackService.kt`. Note that the entitlement may be harder to get for a sideloaded app.

8. **Local music on iOS?**
   - Recommendation: v1 has Files import only, feeding the same library screen as downloads. Skip `MPMediaQuery`.
   - Why: Apple Music library items are often DRM-protected and can't be played through `AVPlayer`. Files import covers people with their own FLAC/MP3 files. SMB and WebDAV cover NAS users later.

9. **Downloads: embedded tags or in-app storage?**
   - Recommendation: store audio in the app container and keep metadata, artwork and lyrics in SwiftData. No custom taggers in v1.
   - Why: iOS has no shared Music folder to export to, so embedded tags help nobody in v1. Add MP4 tagging later only if you add "export to Files".

10. **Playback speed: add the UI or drop it?**
    - Recommendation: add it, as a small menu in Now Playing (0.5×–2×).
    - Why: the README already promises it, and on iOS it's cheap (`AVPlayer.rate`, or `AVAudioUnitTimePitch` if you move to `AVAudioEngine`).

11. **Licence: keep GPLv3 or relicense?**
    - Recommendation: keep GPLv3 and publish the iOS source.
    - Why: relicensing needs every contributor's consent, and the analyzer C++ is AGPLv3 code ported from another project. With sideloading (Q1) the App Store conflict doesn't apply.

12. **What goes in v1?**
    - Recommendation:
      - v1: 2.1–2.6, plus sleep timer, crossfade, playback speed, deep links, theme and language.
      - v1.1: Listen Together, scrobbling, widgets, CarPlay, add-on sources.
      - v2: Automix, EQ and spatial, Replay, Canvas, SMB and WebDAV.
    - Why: v1 then needs only `AVPlayer`, not a custom audio engine. EQ, spatial and Automix all need `AVAudioEngine`, so they can move together.

13. **Can you host `apple-app-site-association` on `bitchord.kushagrasingh.in`?**
    - Recommendation: ask the maintainer who owns the domain to host it. Also support `bitchord://party/...` as a fallback.
    - Why: it's one static JSON file. The custom scheme works even without it, and already exists for custom servers (`JamInviteLink.kt`).

14. **Last.fm keys for iOS?**
    - Recommendation: register a separate Last.fm API app for iOS. Load the key from an `.xcconfig` that is gitignored, the same way `local.properties` works on Android.
    - Current state: the app reads `LASTFM_API_KEY` and `LASTFM_API_SECRET` build settings into its `Info.plist`, but no `.xcconfig` is attached to the project yet. The README explains how to pass them.
    - Why: separate keys can be revoked or rate-limited without affecting Android users.

15. **Canvas sources: all four or only no-login ones?**
    - Recommendation: when Canvas comes (v2), ship Apple Music and the community index only. Leave out Spotify.
    - Why: the Spotify source needs users to paste their `sp_dc` cookie, and a hidden WebView to harvest a token. That is the most fragile and most privacy-sensitive path.

</details>

## 7. December 2026 parity audit

Each task ID opens its implementation plan. **Fix** addresses an identified gap. **Feature** adds or extends behavior. **Verify** calls for reproduction before making changes. **Investigate** calls for measurements or a feasibility decision before committing to implementation.

Compared on 2026-12-12 against [upstream `06b6585`](https://github.com/kushagrasinghx/BitChord/tree/06b658585891248bb7dafa117000b22540a96673) (version name **1.10.1**, December 7) and iOS `139aa403`. This is a source review of the phone experience, including shared code, server contracts and a check of the web player. It does not establish live service availability, device behavior or measured speed. Priorities and acceptance checks below are recommendations.

Use the Kotlin filenames below in the pinned [Android app](https://github.com/kushagrasinghx/BitChord/tree/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord), [shared logic](https://github.com/kushagrasinghx/BitChord/tree/06b658585891248bb7dafa117000b22540a96673/shared/src) and [shared UI](https://github.com/kushagrasinghx/BitChord/tree/06b658585891248bb7dafa117000b22540a96673/sharedUi/src). Swift filenames refer to `App/BitChord` or `BitChordKit/Sources`.

<a id="p0"></a>

### 7.1 P0 — Protect identities and respect source restrictions

- [x] [T08](superpowers/plans/2026-12-12-identity-and-sources.md#t08) · **Scope Listen Together identities to the destination** · Fix
  - **Verified** · `412f7f0`, `a1d949f`, `eee3336` · `PartyPseudonymTests` matched the upstream vector. Captured create, fallback, rejoin and both invite outcomes used stable, server-specific identifiers. Key failure sent no request. Names and avatars remain visible.
- [x] [T09](superpowers/plans/2026-12-12-identity-and-sources.md#t09) · **Protect party credentials** · Fix
  - **Verified** · `da33242`, `a1d949f`, `eee3336` · `PartyMembershipVaultTests` verified migration with read-back, failed writes, leave, deferred deletion and release to the issuing host after a preference change. Ambiguous legacy slots expire locally.
- [x] [T10](superpowers/plans/2026-12-12-identity-and-sources.md#t10) · **Enforce add-on download permissions** · Fix
  - **Verified** · `acef85d`, `2419f8e` · `AddonPermissionsTests` and `DownloadRecoveryTests` kept streaming available, skipped prohibited playlist and retry requests and invalidated old URLs after a provider edit.
- [x] [T11](superpowers/plans/2026-12-12-identity-and-sources.md#t11) · **Respect output restrictions** · Fix
  - **Verified** · `acef85d`, `2419f8e` · `AddonRoutePolicyTests` and `AudioRoutingTests` saw no gated requests on unknown output. A simulated compatible connection allowed requests and removal blocked them again. Bluetooth alone remains unverified.
- [x] [T12](superpowers/plans/2026-12-12-identity-and-sources.md#t12) · **Detect add-ons requiring authentication** · Fix
  - **Verified** · `acef85d` · `AddonAccessTests` verified public access with advertised authentication, denial at manifest, search and stream endpoints, suppression of repeat attempts and public fallback. Protected access remains unavailable pending an approved iOS flow.

<details>
<summary>Source comparison and acceptance criteria</summary>

**T08 · Scope Listen Together identities to the destination**

`ListenTogetherBridge.swift` sends `listenerKey` (account and profile IDs) and a persistent device ID to custom servers. Follow `PartyPseudonyms.kt` and `ListenTogether.kt` for create, join, invite switches and fallback. Derive separate IDs per canonical server using a protected installation secret. Verify that rejoining the same server keeps both IDs stable, a second server sees different IDs, and neither request contains the raw keys. Explain separately that a name and avatar can still identify someone.

**T09 · Protect party credentials**

`PartyServerStore+PartyServerStore.swift` saves the bearer token alongside preferences in `party-server.json`. Use Keychain for secrets as the iOS counterpart of `PartySecretStore.kt`. Migrate existing membership safely, bind it to its server and clear it on leave. Test restart, failed migration and switching servers without sending the old token to the new host.

**T10 · Enforce add-on download permissions**

Android's `SourceRegistry.kt` remembers manifest `allowDownloads` and excludes streaming-only providers. Carry the flag through iOS `Sources`, `SourcesScreen.swift` and `DownloadManager`, including direct selections, retries and whole playlists. With `allowDownloads: 0`, playback should work, download requests should skip that source and the UI should explain why. Recheck after a manifest refresh.

**T11 · Respect output restrictions**

Read and persist `checkValidLossless` from `SourceRegistry.kt` in `AddonModels.swift`. When eligibility is unknown or the output is incompatible, skip gated sources for search, playback, downloads and background probes. Test a route change and show the reason for fallback without guessing the Bluetooth codec.

**T12 · Detect add-ons requiring authentication**

Android's `AddonAuth.kt` relies on Android app identity. Show compatibility in `SourcesScreen.swift` from the manifest's `bitchordAuth` field and actual authorization response. Keep supported public sources usable. For protected sources, require a provider-approved iOS flow. Verify denial gives an actionable message and playback falls back.

</details>

<a id="p1-reliability"></a>

### 7.2 P1 — Reliability and large libraries

- [x] [T13](superpowers/plans/2026-12-12-accounts-and-listening.md#t13) · **Retry completed scrobbles** · Fix
  - **Verified** · `59779ad` · `ScrobbleOutboxTests` verified both providers across offline enqueue, restart, retry, acknowledgement and another restart. Profile changes pause delivery. Credential replacement retires pending listens. Only finished submissions persist, with the original start time.
- [x] [T14](superpowers/plans/2026-12-12-accounts-and-listening.md#t14) · **Verify interrupted account changes** · Verify
  - **Verified** · `47aff7f`, `03a41ae`, `9e1b803` · `ProfileRecoveryTests` reopened snapshots from each account write and activation. The session and active account recover together without a journal. `ProfileSwitchingTests`, `PartyPersonalQueueStashTests`, `LikedMusicSyncTests` and `PlaybackHistoryTrackerTests` cover queue restoration, profile changes during a party, delayed likes and final watch-time reports. Old queue files with no owner remain untouched and are skipped on restore.
- [x] [T15](superpowers/plans/2026-12-12-queue-and-playlists.md#t15) · **Bound the active queue** · Investigate
  - **Verified** · `ddaba2a` · Release 10-run 10,000-entry benchmark (2,500 IDs × 4, deterministic shuffle) showed existing `AVQueuePlayer` (2 items), `AudioStreamCache` (4 items) and `LastPlayedStore` (76-track persistence, 0.940 ms flush) already keep queue operations fast (BEFORE medians: `playFrom5000` 10.33 ms, `shuffle0` 7.92 ms, `editSec0` 13.31 ms, peak RSS 61.11 MB; AFTER medians: 10.65 ms / 8.30 ms / 13.99 ms, 62.70 MB). Decided to retain the live `state.songs` model (preserving `LastPlayedStoreTests` 50-ahead and `QueueHistoryTests` `.all` rotation), ship `QueueWindowPlan` (`contextRange`, `12 -> 25` refill, cycle-scoped occurrence helpers), and harden `LastPlayedStore` with `currentEntryId` occurrence resolution, `repeatMode == .all` ID preservation and legacy snapshot migration (`QueueWindowPlanTests` 6/6, `PlaybackQueueTests` 273/273).
- [x] [T16](superpowers/plans/2026-12-12-queue-and-playlists.md#t16) · **Verify playlist continuation during playback** · Verify
  - **Verified** · `5e04f73`, `61db99f` · `QueueContinuationTests` (9/9), `PlaybackQueueTests` (282/282), `InnerTubeTests` (272 passes, 11 live skips) and simulator `AlbumPlaylistPageTests` (11/11) verified `QueueContinuation.mayStartRadio`, Play Next winning while page 2 is delayed, coalesced 3-page continuation without premature exhaustion, token cycle/stale-generation rejection, retry without duplicates, and `repeatMode == .all` boundary behavior.
- [x] [T17](superpowers/plans/2026-12-12-accounts-and-listening.md#t17) · **Respect private uploads** · Fix
  - **Verified** · `46e954e` · `PrivateUploadIndexTests`, `PrivateUploadResolutionTests` and `ReadAheadWiringTests` verified upload identification via delete-upload menu commands and `MUSIC_VIDEO_TYPE_PRIVATELY_OWNED_TRACK`, owner-scoped resolution, session-change cache clearing, and bypassing public substitutes, shared disk cache, read-ahead, quality upgrades, version swaps, downloads and Offline Backup even with same-title catalogue copies.
- [x] [T18](superpowers/plans/2026-12-12-accounts-and-listening.md#t18) · **Make Premium audio an explicit choice** · Feature
  - **Verified** · `46e954e` · `PremiumAudioPolicyTests`, `AudioQualityTests`, `ReadAheadWiringTests` and `StatsForNerdsTests` verified per-profile opt-in (off by default, excluded from backups), SAPISID-signed entitlement and AAC-in-MP4 (`itag == 141`) filtering under the network ceiling, one-shot fallback on probe or playback refusal, `#premium` cache key isolation, and Stats bitrate reporting.
- [x] [T19](superpowers/plans/2026-12-12-offline-library.md#t19) · **Keep downloaded playlists and likes current** · Feature
  - **Verified** · `518a5ba`, `a1e20d5` · `SavedListSyncTests` (17/17), `DownloadsTests` (186 passes, 2 live skips), `BitChordCoreTests` (157/157) and simulator `BitChordTests` (64/64) + `QuickPreferenceTests` (43/43) verified independent liked-songs and saved-playlist opt-ins across settings/backup/search/16 locales, per-profile reconciliation, continuation cycle breaking, non-pruning on failed/partial pages, overlapping-playlist deduplication, Wi-Fi/add-on exclusions, post-like/foreground/manual refresh, and iOS `BGAppRefreshTask` registration.
- [x] [T20](superpowers/plans/2026-12-12-offline-library.md#t20) · **Verify recovery through real offline playback** · Verify
  - **Verified** · `0b44bd7` · `DownloadRestartTests` (11/11) and `DownloadsTests` verified kill-between-write-and-checkpoint recovery for single-file M4A and segmented CMAF/fMP4 packages, `ETag`/`Last-Modified` validator reset on changed remote entities, expired URL re-resolve, `ENOSPC`/network-loss handling, orphan reclaim in `Tracks/`, and offline `AVURLAsset`/`AVAssetReader` decode, mid-track seek, metadata tags and zero-network lyrics.
- [x] [T21](superpowers/plans/2026-12-12-identity-and-sources.md#t21) · **Search enabled sources directly** · Feature
  - **Verified** · `b8d7eeb`, `758278c` · `SourceSearchOrderTests` (5/5), `SourcesTests` (288 passes, 2 live skips) and simulator `SearchTests` (23/23) verified direct Songs fan-out across eligible ranked sources with 4 s per-provider deadlines, 12-item caps, provenance headers, independent YouTube paging, stale-generation cancellation on query/quality/network/route changes, `hadIncomplete` retry on fast-failing offline/5xx providers, and `src:` key preservation into playback. Live `V1` E2E was not repeated.
- [x] [T22](superpowers/plans/2026-12-12-identity-and-sources.md#t22) · **Choose quality per add-on** · Feature
  - **Verified** · `7cdb8e9` · `AddonQualityChoiceTests` (7/7), `SourcesTests` and simulator `SourcesScreenModelTests` (16/16) verified per-server persisted manifest options and labels, fallback when a saved option disappears, legacy manifest omission, post-selection clamping under global/cellular limits, and zero-request editor refresh on gated sources.

<details>
<summary>Source comparison and acceptance criteria</summary>

**T13 · Retry completed scrobbles**

`PlaybackObservers.swift` suppresses Last.fm errors and discards the ListenBrainz result. Model a persistent pending list on `ScrobbleOutbox.kt` and `ScrobbleRetry.kt`. Retain the original timestamp and account, back off on transient errors and discard stale now-playing events. Finish a track offline, restart and reconnect. Check one successful submission per provider and no replay after sign-out.

**T14 · Verify interrupted account changes**

Compare `AccountTransitionJournal.kt` with `YouTubeAccountManager.swift` and `YouTubeAuthStore.swift`. Interrupt a profile change between persistence, cookie replacement and feed refresh. On relaunch, the profile, queue, likes and history must agree. Add recovery only for transitions that leave mixed state.

**T15 · Bound the active queue**

iOS edits a song array in `PlaybackQueueController+SetItems.swift`. Benchmark 10,000 entries before adopting `BoundedQueuePlanner.kt` and `BoundedContextPersistence.kt`. Keep the full logical order separate from recent history and upcoming player entries. Compare peak memory, time to first audio and reorder latency. Restore the exact duplicate occurrence after relaunch.

**T16 · Verify playlist continuation during playback**

Compare `BoundedContextRequests.kt` with `YTMusicRepository+Account.swift` and `AlbumPlaylistScreen.swift`. Start at the end of page one with page two delayed. Play Next must win, then the next page, with radio starting only after genuine exhaustion. Retry a failed page without duplicates and ignore a late response after changing albums.

**T17 · Respect private uploads**

`UploadedTracks.kt`, `InnertubeParser.kt` and `StreamResolver.kt` distinguish personal uploads. Carry that identity through iOS parsing and resolution, prefer the owner's authenticated stream and clear account-specific results on switch. Test an upload with a same-title public release and confirm another profile cannot reuse its cached URL.

**T18 · Make Premium audio an explicit choice**

Compare `AccountAndScrobblingScreen.kt` and `AndroidStreamHooks.kt` with `StreamResolution` and `AccountScreen.swift`. Request eligible higher-quality audio only for an opted-in account and a decodable format within the network ceiling. Test eligible, signed-out and unsupported-codec cases. Show the actual selected bitrate in Stats.

**T19 · Keep downloaded playlists and likes current**

`PlaylistSync.kt` adds new songs to saved playlists and separately supports Liked Music. Extend `DownloadsService.swift` with independent opt-ins, initial sync, refresh on like and opportunistic background or foreground refresh. Reconcile twice on Wi-Fi after editing two overlapping playlists. Fetch each new track once, respect cellular limits and preserve manually saved files.

**T20 · Verify recovery through real offline playback**

iOS already checkpoints transfers in `DownloadManager+Route.swift`. Compare `DownloadRecoveryWorker.kt` and exercise app termination, network changes, low disk space and expired URLs. Resume a file and a segmented download, then play, seek and open lyrics in airplane mode. Check for orphaned parts and false completion.

**T21 · Search enabled sources directly**

`MainViewModel.kt` runs `sourceResults` for Songs. Extend `SearchModel.swift` beyond catalogue search with source labels, ordering and timeouts. Preserve the chosen provider when playing a result. A slow add-on must leave YouTube results usable, a new query must cancel stale rows and changing quality must exclude ineligible sources.

**T22 · Choose quality per add-on**

Expose manifest quality options from `SourceRegistry.kt` in the iOS source editor. Persist the selection per server and apply it within global playback and download policy. Test a server removing the selected option, a network switch and a legacy manifest with no choices.

</details>

<a id="p1-library"></a>

### 7.3 P1 — Queue, library and discovery

- [x] [T23](superpowers/plans/2026-12-12-queue-and-playlists.md#t23) · **Undo queue edits** · Feature
  - **Verified** · `43d8949` · `QueueUndoTests` (10/10), `PlaybackQueueTests` (292/292) and simulator `QueuePanelTests` (7/7) + `LocalizationTests` (8/8) verified occurrence-keyed latest-action undo across single remove, bulk remove and Clear without restarting the active deck, single-use/replacement/party-takeover expiration, and `QueuePanel` accessible Undo bar across 16 locales.
- [x] [T24](superpowers/plans/2026-12-12-queue-and-playlists.md#t24) · **Select and save queued tracks** · Feature
  - **Verified** · `6e1285b` · `QueueSelectionTests` (7/7), `QueuePanelTests` (9/9), `MultiPlaylistAddTests` (4/4), `PlaylistManagementTests` (12/12), `DownloadsScreenTests` (13/13) and `LocalizationTests` (8/8) verified occurrence-keyed queue multi-selection preserving playback order, compatible destination partitioning across online YouTube and T26 offline lists, separate added/skipped/failed counts, atomic cancellation, and unchanged single-song picker flows.
- [x] [T25](superpowers/plans/2026-12-12-queue-and-playlists.md#t25) · **Save playlist order to YouTube Music** · Feature
  - **Verified** · `50b5ca5` · `PlaylistMovesTests` (7/7), `InnerTubeTests` (291 passes, 11 live skips) and simulator `PlaylistManagementTests` (12/12) + `AlbumPlaylistPageTests` (11/11) verified LIS minimal `ACTION_MOVE_VIDEO_BEFORE` planning keyed by `setVideoId` (including move-to-end and reversed duplicates), owner/completeness/revision checks separate from `SongSort`, and authoritative multi-page refetch on partial failure.
- [x] [T26](superpowers/plans/2026-12-12-offline-library.md#t26) · **Add offline playlists and local favorites** · Feature
  - **Verified** · `bc8e895` · `LocalPlaylistIndexTests` (6/6), `DownloadsTests` (190 passes, 2 live skips) and simulator UI/store tests (33/33) verified account-independent offline playlists with Local Favorites pinned first (newest-first), missing-file slot retention and restoration, audio preservation on list deletion, and offline-only `SongActionsSheet` wiring.
- [x] [T27](superpowers/plans/2026-12-12-accounts-and-listening.md#t27) · **Remove an item from listening history** · Feature
  - **Verified** · `87816da` · `HistoryRemovalTests` and simulator `HistoryTests` verified per-play removal, duplicate taps, profile changes during a write, failed requests, refresh and unchanged Replay and search recents. The row stays in place until acknowledgement.
- [x] [T28](superpowers/plans/2026-12-12-offline-library.md#t28) · **Make Offline Backup visibility configurable** · Feature
  - **Verified** · `332b669` · Simulator `OfflineBackupVisibilityTests` and `OfflineBackupTests` verified the visible default, hide without eviction, restore after eviction and exclusion of partial and downloaded tracks.
- [x] [T29](superpowers/plans/2026-12-12-discovery.md#t29) · **Import public Spotify playlists** · Feature
  - **Verified** · `f3886fd`, `ea6370b` · `SpotifyImportTests` (13/13), `InnerTubeTests` (304 passes, 11 live skips) and simulator `SpotifyImportFlowTests` (5/5) verified cookie-free public Spotify URL validation and paginated fetching (with partial-page resilience), order-preserving concurrent YouTube matching (preserving unparenthesized `"with"` titles), `.matched`/`.ambiguous`/`.unmatched` preview, atomic cancel, separate `ImportedCataloguePlaylistStore` persistence isolated from T26 offline files and Canvas cookies, and signed-in YouTube playlist saving.
- [ ] [T30](superpowers/plans/2026-12-12-discovery.md#t30) · **Browse a connected Spotify library** · Feature
  - **Partially verified (offline)** · `208517d`, `4f9b95f` · `SpotifyLibraryClientTests` (3/3), `BitChordCoreTests` (157/157) and simulator `SpotifyLibrarySessionTests` (10/10) + 77/77 regression checks verified PKCE/token parsing, single-flight rotating refresh coalescing, `ASWebAuthenticationSession` lifetime/one-shot cancellation, separate per-profile Keychain storage (`spotifyLibraryToken`) isolated from Canvas `spotifySpdcToken`, Liked Songs/playlist pagination mapped through T29, disconnect/profile-switch purge keeping T29 imports and Canvas token intact, and `AccountScreen`/`LibraryScreen` wiring. Live Spotify OAuth remains gated behind unconfigured/approved `SPOTIFY_CLIENT_ID` provider credentials.
- [x] [T31](superpowers/plans/2026-12-12-discovery.md#t31) · **Add a Mixes destination and personalized Home controls** · Feature
  - **Verified** · `4a93523`, `d25b780` · `QuickPreferenceTests` (1/1) and simulator `HomeVisibilityTests` (10/10), `HomeFeedTests` (22/22), `SearchTests` (25/25) and `SettingsSearchTests` (15/15) verified independent recents, top picks, moods and Home video toggles (preserving defaults on legacy backups and keeping Search video results intact), empty-shelf removal, `MixesScreen` named/personal/mood grouping with signed-out fallback, and `listenerKey` profile-switch resets.

<details>
<summary>Source comparison and acceptance criteria</summary>

**T23 · Undo queue edits**

Add latest-action undo to `QueuePanel.swift` using the behavior in `QueueScreenUndo.kt` and `PlaybackService.kt`. Remove the second of two identical songs, undo a bulk removal and undo Clear. Restore the right occurrences without restarting playback. Expire undo when the queue is replaced or a party takes over.

**T24 · Select and save queued tracks**

Follow `QueuePlaylistPicker.kt`. Connect queue selection to the playlist picker, retain playback order and report skipped or incompatible entries. Test mixed local and catalogue rows, partial success and cancelling without changes.

**T25 · Save playlist order to YouTube Music**

Existing `SortMenus.swift` controls presentation. Add an owner-only editing mode from `ReorderPlaylistPage.kt` and `YtMusicRepository.kt`. Use playlist entry identifiers, handle a failed save and confirm order after refetching a multi-page list with duplicates.

**T26 · Add offline playlists and local favorites**

Adapt `OfflinePlaylists.kt` to `LocalMusicState.swift` and Files imports. Support create, rename, add, remove and delete while signed out. Use stable file identities. Reopen in airplane mode with a missing file and verify the other songs remain playable and deleting the list preserves audio.

**T27 · Remove an item from listening history**

Wire `HistoryScreen.swift` and `SongActionsSheet.swift` to the remote action in `SongActionsMenu.kt` and `MainActivity.kt`. Verify removal survives refresh, failure restores the row and search history and Replay are unaffected.

**T28 · Make Offline Backup visibility configurable**

`OfflineBackupScreen.swift` already lists whole cached songs in Library. Mirror Android's `showCacheFolder` preference in `LibraryScreen.swift`. Hiding it must preserve the cache. Verify partial prefetches stay hidden and eviction removes stale rows.

**T29 · Import public Spotify playlists**

iOS Spotify support currently focuses on Canvas. Use `SpotifyImporter.kt`, `SpotifyMatch.kt` and `LocalPlaylistStore.kt` to preview a link, match title, artist, duration and album, then save locally or to the selected account. Preserve order, show unmatched or ambiguous songs and allow cancellation before writing.

**T30 · Browse a connected Spotify library**

Follow `SpotifyLibraryScreen.kt` and `SpotifyLibrary.kt` for Liked Songs and playlist browsing. Keep authorization separate from artwork access. Match to playable catalogue tracks, surface unavailable rows and verify disconnect clears private lists without deleting imports.

**T31 · Add a Mixes destination and personalized Home controls**

`MixesScreen.kt` groups named, personal and mood mixes. Extend `HomeFeedModel.swift` and `HomeScreen.swift` with that destination, Top Picks (`TopPicks.kt`) and independent visibility controls for recents, videos, picks and moods. Verify empty shelves disappear, signed-out browsing works and hiding Home videos leaves Search intact.

</details>

<a id="p2-player"></a>

### 7.4 P2 — Playback, artwork and sharing

- [x] [T32](superpowers/plans/2026-12-12-discovery.md#t32) · **Add song information and credits** · Feature
  - **Verified** · `dd2b488` · `SongFactsTests` (5/5), `InnerTubeTests` (312 passes, 11 live skips) and simulator `SongInfoLoaderTests` (4/4), `SongActionsMenuTests` (4/4) and `DownloadsScreenTests` (14/14) verified on-demand video-ID song facts and grouped credits parsing, missing vs. zero metric labels (`"—"` vs. `"0"`), retry without queue mutation, stale-reply cancellation on item change, and keeping `NerdStats` separate.
- [x] [T33](superpowers/plans/2026-12-12-replay-and-backup.md#t33) · **Jump to the highlight** · Feature
  - **Verified** · `d2db201`, `4d12212`, `3d68bf4`, `d505cce` · `HighlightLocatorTests` (14/14), `SettingsBackupTests` (13/13 in `BitChordCoreTests`, 4/4 in `BitChordTests`), `InnerTubeTests` (317 executed, 11 live skips), and simulator `HighlightJumpTests` (11/11), `NowPlayingScreenTests` (20/20), `LandscapeLayoutTests` (3/3), `SettingsSearchTests` (17/17) and `LocalizationTests` (11/11) verified heatmap peak/chorus detection, flat-curve hiding, stale-lookup cancellation across track switches and consecutive duplicate queue entries, seek clamping (including zero-duration tracks), and `show_best_part` preference/backup/search wiring.
- [x] [T34](superpowers/plans/2026-12-12-replay-and-backup.md#t34) · **Add the annual Replay experience** · Feature
  - **Verified** · `04d61aa`, `da4812e`, `d505cce` · `YearHighlightsTests` (20/20) and simulator `ReplayYearTests` (18/18), `ReplayStoriesTests` (11/11), `ReplayPosterShareTests` (7/7), `ReplayStatsPageTests` (6/6), `PlayYourReplayTests` (1/1), `ListenTogetherWiringTests` (5/5) and `LocalizationTests` (11/11) verified fixed-year local-midnight aggregation, busiest day, 12-month heatmap/bars, listening hours, personality tags, up to 15 s highlight clips with missing-clip skipping, sparse-year cards, card-1 build gate, audio interruption/VoiceOver hold handling, annual poster sharing, and queue/playback restoration unless superseded by a user or Listen Together playback command.
- [x] [T35](superpowers/plans/2026-12-12-playback-and-lyrics.md#t35) · **Export synced lyric videos** · Feature
- [x] [T36](superpowers/plans/2026-12-12-playback-and-lyrics.md#t36) · **Improve lyrics coverage** · Investigate
- [x] [T37](superpowers/plans/2026-12-12-playback-and-lyrics.md#t37) · **Offer a timed sleep fade** · Feature
  - **Verified** · `a0c48a8` · `TimedFadeTests` and `SleepTimerEngineTests` verified the final 30 seconds, both decks, interruption, cancellation, restart and expiry with normal gain restored. End-of-track behavior is unchanged.
- [x] [T38](superpowers/plans/2026-12-12-playback-and-lyrics.md#t38) · **Evaluate beat-loop transitions** · Investigate
  - **Verified** · `dffee93`, `2bc9125` · **Decision: NO-GO on live beat-loop rendering; retain existing Automix crossfade (`djBlend`/`djFilter`).** Recorded DSP-only vs bundled Core ML baseline and crossfade vs beat-loop measurements on M3 / macOS 27.3 (`AVPlayer` bar-wrap seeks stalled 40.9–52.0 ms; custom PCM looping needs 30.28 MiB/pair + pitch-preserving stretcher). `BeatLoopPolicyTests` (14/14) and `CrossfadeInterruptionTests` (12/12) verified spoken/live refusal, downbeat alignment, vocal/quiet-fade avoidance, tempo folding, and clickless seek bail.
- [x] [T39](superpowers/plans/2026-12-12-playback-and-lyrics.md#t39) · **Show and control Automix transitions** · Feature
  - **Verified** · `6961c87`, `790d013`, `20d8a11` · `MixWaveformTests` (3/3), `CrossfadeInterruptionTests` (12/12), `SettingsBackupTests` (12/12), simulator `MixPresentationTests` (11/11), `AutomixPlannerWiringTests` (6/6), `NowPlayingScreenTests` (20/20), `MiniPlayerTests` (6/6), `SettingsSearchTests` (16/16) and `LocalizationTests` (9/9) verified monotonic transition handoffs, memoized preview waveforms, independent Now Playing and mini-player cover blending toggles across backups, Reduce Motion/Low Power Mode scoping, and immediate skip/seek invalidation.
- [x] [T40](superpowers/plans/2026-12-12-playback-and-lyrics.md#t40) · **Evaluate on-demand analysis models** · Investigate
  - **Verified** · `6056fbc`, `472ddf7` · **Decision: KEEP BUNDLED (`BeatThisFinal0.mlmodelc` 14.89 MiB + `VocalsUmxhq.mlmodelc` 9.09 MiB = 23.98 MiB).** Measured cold startup (+1,194.05 ms over DSP, released on idle), local staging/SHA-256 (25.99 ms), and peak upgrade disk (38.87–47.96 MiB). `AnalysisModelPolicyTests` (10/10) and `AutomixPlannerWiringTests` (6/6) verified SHA-256 integrity gating, atomic install/upgrade, retry/cancellation, idle-only deletion, interrupted-staging cleanup, and plain-crossfade fallback.
- [x] [T41](superpowers/plans/2026-12-12-discovery.md#t41) · **Add player presentation choices** · Feature
  - **Verified** · `77816c4`, `2ea9213` · `QuickPreferenceTests` (1/1), `SettingsBackupTests` (11/11) and simulator `PlayerPreferencesTests`, `NowPlayingScreenTests`, `LandscapeLayoutTests`, `SettingsSearchTests`, `SettingsReviewTests` and `AlbumPlaylistPageTests` verified all 8 presentation preferences (total vs. remaining time, lyrics preview, status bar, party shortcut with active-party preservation, simple layout, square video thumbnails, detail artwork, `AppFontChoice`) across backup round-trips, small screens, landscape rotation and largest supported text.
- [x] [T42](superpowers/plans/2026-12-12-discovery.md#t42) · **Separate Spotify Canvas availability from priority** · Feature
  - **Verified** · `68ed508` · `CanvasEligibilityTests` and `CanvasPolicyTests` verified disabled Spotify never requested credentials or sent a request, preserved public artwork, and respected mobile data policy. Disabling during a cookie read prevented a web sign-in and a stale cache entry.
- [x] [T43](superpowers/plans/2026-12-12-discovery.md#t43) · **Enhance artist pages** · Feature
  - **Verified** · `f8b2b83`, `582d91d`, `2ea9213` · `QuickPreferenceTests` (1/1) and simulator `ArtistHeaderChoiceTests` (10/10), `ArtistPageTests` (5/5) and `AppIconPickerTests` (5/5) verified catalogue photo and title-logo precedence, strictly opt-in HTTPS signature API lookup with RFC 3986 query encoding, stale-load cancellation across artist switches, and readable `detail.title` text fallback in offline, error and `.accessibility3` modes.
- [x] [T44](superpowers/plans/2026-12-12-discovery.md#t44) · **Improve first launch and recent searches** · Feature
  - **Verified** · `41fd2d5`, `a9cb699` · `QuickPreferenceTests` (1/1), `SearchHistoryTests` (9/9), simulator `FirstLaunchPolicyTests` (11/11), `SearchTests` (25/25), `ProfileSwitchingTests` (9/9), `DeepLinkRoutingTests` (7/7) and `SearchTypingUITests` (2/2) verified upgrade session retention, skippable onboarding with optional display name, pending link deferral and replay, and recent text search Edit focusing/populating without submitting or altering history until Search.

<details>
<summary>Source comparison and acceptance criteria</summary>

**T32 · Add song information and credits**

Use `SongInfoRepository.kt` and `SongInfoDialog.kt` from the song menu. Show album, release date, available engagement counts and credits by role. Test missing fields and a failed fetch with Retry. Keep technical stream stats separate.

**T33 · Jump to the highlight**

Implemented `HighlightLocator` (`HighlightLocatorTests`, 14 passed) in `BitChordKit/Sources/Replay/`, `InnerTubeClient.webNext(videoId:)`, app-layer `ReplayHighlights` lookup/cache, `show_best_part` preference across Settings/search/backup/localization, and the portrait/landscape Now Playing artwork Best Part button with `Song.id` keying and stale-lookup cancellation.

Follow `BestPart.kt` and `AndroidPlayerHost.kt` for an optional artwork button using replay peaks and lyric cues. Hide it without reliable timing and ensure a late result cannot seek the next song.

**T34 · Add the annual Replay experience**

Implemented fixed-year `YearHighlights` / `ReplayYearData` / `ReplayYearModel` (`YearHighlightsTests`, 20 passed), dual-deck `YearClipPlayer`, `ReplayYearStories`, `ReplayYearSlides`, `ReplayYearPoster` (all 12 months + card/story share), Home/Replay entry cards, and playback-takeover guards across `PlayerController` and `ListenTogetherBridge` (`ReplayYearTests`, 18 passed).

Build on `ReplayStories.swift` and `ReplayPoster.swift` using `ReplayYearModel.kt`, `ReplayYearAudio.kt` and `ReplayYearShareSheet.kt`. Add busiest-day and time-of-day slides, representative song clips and a shareable year summary. Check sparse years, unavailable clips, interruption and restoration of the original queue.

**T35 · Export synced lyric videos**

Implemented MP4 sharing with line highlights, card and story layouts, a gradient, optional logo and opt-in audio from local imports. Untimed lyrics retain image sharing. Spicy Lyrics remains display-only.

`LyricsShareSheet.swift` already exports images and portrait stories. Adapt `LyricsShareVideo.kt` and `AndroidLyricsShareSheet.kt` for timed MP4, motion artwork or gradient, and a logo toggle. Test nonadjacent lines, missing artwork, silent fallback and cancellation. Preserve existing provider restrictions on sharing and keep image export for untimed lyrics.

**T36 · Improve lyrics coverage**

Verified with LyricsCoverageTests (2 passed). The Get Lucky BiniLyrics hit points to the same lrc.red ISRC document as LrcRed.kt. It added no text or timing on this fixture. Kept the existing sources and order. A synthetic syllable upgrade was detected, and the saved result retained word timing offline.

Compare `LrcRed.kt` against `AppleCatalogueProviders.swift` before adding a separate provider. Check whether redirected BiniLyrics requests yield the same results. Test provider ordering, enhanced timing and offline fallback with saved fixtures. Add a distinct option only if it improves coverage.

**T37 · Offer a timed sleep fade**

iOS already fades at track end. Add the optional final 30-second ramp from `SleepTimer.kt` and `AppSettings.kt` to minute timers. Test cancel, restart, interruption and crossfade overlap. Playback must resume at normal gain.

**T38 · Evaluate beat-loop transitions**

Decision: **NO-GO on live beat-loop rendering on iOS; retain ordinary Automix crossfade (`djBlend`/`djFilter`)**. Shipped `BeatLoopPolicy` (`BeatLoopPolicyTests`, 14 passed) with spoken/live gating, downbeat-locked bar selection, half/double tempo folding, quiet-fade avoidance, and vocal-mask coverage checks after empirical host benchmarks showed 40.9–52.0 ms `AVPlayer` bar-wrap stalls and 30.28 MiB/pair PCM overhead.

Compare `LoopMix.kt`, `LoopMixRenderer.kt` and `TransitionPlanner.kt` with `AutomixTransitions.swift` and the Swift planner. Gate loop handoffs on confident beat and phrase data. Test mismatched tempos, vocals, spoken material, seeking and cancellation. Compare audible discontinuities, CPU and underruns against ordinary crossfade.

**T39 · Show and control Automix transitions**

Implemented `TransitionHandoff`, `MixWaveform`, `MixPresentation` (`MixCoverState`, `MixPresentationPolicy`, `MixPreviewWaveformStrip`), and independent `automix_art_transition` / `automix_mini_art_transition` settings wired across Now Playing, `MiniPlayer`, Settings search, localization, and backup compatibility with Reduce Motion, Low Power Mode, scoped 33 Hz observation, and immediate skip/seek invalidation.

Adapt `AutoMixVisualFeed.kt` and `MixWaveform.kt` for a mix preview, transition progress and independent cover blending in Now Playing and the mini player. Verify Reduce Motion, low-power behavior and accurate handoff when the user skips.

**T40 · Evaluate on-demand analysis models**

Decision: **KEEP BUNDLED** (`BeatThisFinal0.mlmodelc` 14.89 MiB + `VocalsUmxhq.mlmodelc` 9.09 MiB = 23.98 MiB untouched). Shipped `AnalysisModelPolicy` and `AnalysisModelStore` (`AnalysisModelPolicyTests`, 10 passed) for SHA-256 verification, atomic staging/upgrade, retry/cancellation, idle-only deletion, interrupted-staging cleanup, cached session failures, and plain-crossfade fallback.

Android's `AutomixModels.kt` supports model lifecycle management. iOS bundles two pre-compiled Core ML models (`BeatThisFinal0.mlmodelc` and `VocalsUmxhq.mlmodelc`, totaling 23.98 MB) under `Automix/Models`. Measure app size and first-use delay before changing distribution. If worthwhile, provide progress, integrity checks, retry and removal, keeping plain crossfade usable offline.

**T41 · Add player presentation choices**

Compare `AppSettings.kt` with `AppSettingsKeys.swift` and `SettingsSearch.swift`. Prioritize total versus remaining time, lyrics preview, status bar, party shortcut, simple versus detailed player, square video thumbnails, detail artwork and font selection. Persist each choice and test small screens, landscape and large text.

**T42 · Separate Spotify Canvas availability from priority**

Add the explicit disable switch from `AppSettings.kt` to `CanvasRepository.swift` and settings. Disabling Spotify should stop its requests while other artwork still loads and the cellular preference still applies.

**T43 · Enhance artist pages**

Compare `AppleArtistPhotos.kt`, `ArtistSignatures.kt` and `SignatureApiEditor.kt` with `ArtistScreen.swift`. Prefer catalogue art and title logos, optionally use a configured signature service and always preserve an accessible text fallback. Test offline and unconfigured states.

**T44 · Improve first launch and recent searches**

Adapt `OnboardingScreen.kt` for optional name entry and skippable sign-in. Add the edit action from `SearchScreen.kt` beside existing removal in `SearchScreen.swift`. Verify skipping goes straight to music, upgrades retain accounts and editing fills the field without immediately submitting.

</details>

<a id="p2-devices"></a>

### 7.5 P2 — Backup, files and connected devices

- [ ] [T45](superpowers/plans/2026-12-12-replay-and-backup.md#t45) · **Back up to Google Drive** · Feature
  - **Partially verified (offline)** · `80876bb`, `7a3734d`, `e32cd89`, `b546e09` · `BackupRestorePolicyTests` (6/6), `DriveBackupTests` (22/22), `BitChordCoreTests` (160/160), and simulator `DriveBackupScreenTests` (7/7), `SettingsBackupTests` (6/6), `SettingsSearchTests` (18/18), `LocalizationTests` (12/12) verified confirmed/rollback-safe manual and Drive restores, corrupt archive rejection, Keychain-only `google_drive_token` storage excluded from backups/manifests, dedicated `bitchord_drive_backup` defaults isolation, `DriveAPIClient` / `DriveGzip`, OAuth PKCE 401/5xx/revoked handling, frequency/cellular scheduling, `DriveBackupScreen`/`DriveDevicesScreen` flows, and disconnect/device removal. Live Google Drive OAuth (`GOOGLE_DRIVE_CLIENT_ID`) and live Android `appDataFolder` cross-restore remain gated behind approved upstream Google Cloud project credentials.
- [x] [T46](superpowers/plans/2026-12-12-replay-and-backup.md#t46) · **Merge Replay across devices** · Feature
  - **Verified** · `5a48529`, `57013c5`, `e32cd89` · `DeviceListeningTests` (18/18) and `ReplayTests` (151/151) verified idempotent `DeviceListening.mergedMinutes`, `ReplayBucketMath` (`plus`/`minus`/`isEmpty`/`canonicalBytes`/`hash`, including `dayTracks`), atomic path-safe `PeerListeningStore` with orphan/corrupt directory isolation and pruning, read-time merging in `ReplayListeningStats` while keeping `months()`/`exportAll()`/`record()`/`noteMetadata()`/`importAll()` strictly local-only, and `ReplaySyncEngine` multi-device double sync, `keepLocal` counter-max restore without double counting, supersession fork with pre-upload identity persistence, peer deletion without resurrection, interrupted-sync resume, device rename propagation, and duplicate Drive file cleanup.
- [x] [T47](superpowers/plans/2026-12-12-offline-library.md#t47) · **Improve file import and export** · Feature
  - **Verified** · `c1cd492`, `5153bc7` · `FileTransferPolicyTests` (9/9), `DownloadsTests` (216 passes, 2 live skips), `BitChordCoreTests` (160/160), and simulator `DownloadsScreenTests` (18/18), `SettingsSearchTests`, `SettingsQualityTests`, `SettingsBackupTests` and `LocalizationTests` (13/13) verified configurable `filter_non_music_audio` folder filtering (29 s / 30 s boundary, recordings/Voice Memos paths, unfiltered individual Files picks, backup/legacy-default round-trips), duplicate-filename preservation, embedded tag/artwork preservation on single-file Files export, collision-safe destination naming, atomic staging cleanup on task cancellation leaving no partial destination, `SongActionsSheet` export completion dismissal, and denial of protected, segmented, and T10-disallowed add-on downloads.
- [x] [T48](superpowers/plans/2026-12-12-offline-library.md#t48) · **Evaluate additional audio formats** · Investigate
  - **Verified** · `ec50478`, `9db3538`, `5153bc7` · **Decision: KEEP FILTERS CLOSED to DSF, DFF, and WebM/Opus (no third-party decoders added).** Empirical `FormatEligibility.probe(url:)` runs on macOS host (`MacOSX27.3.sdk`) and iOS 27.2 Simulator (`BitChord QA`) confirmed `decodes=false`, `seeks=false`, `readsTags=false` on redistributable `.dsf`, `.dff`, and `.webm` fixtures while tagged `.m4a`/`.flac` controls passed all three. `FormatEligibilityTests` (13/13 on host and iOS Sim), `LocalFormatQueueRejectionTests` (4/4), and `PlayerControllerWiringTests` (11/11) verified `"DSD → PCM"` / `"Opus → PCM"` conversion labeling, symlink-safe/O(1) container preflight without caching transient open errors, and pre-import + pre-queue rejection of unsupported, disguised, and truncated local files.
- [x] [T49](superpowers/plans/2026-12-12-connected-devices.md#t49) · **Evaluate Google Cast alongside AirPlay** · Investigate
  - **Verified** · `4052778`, `b1feaf8` · **Decision: NO-GO on integrating Google Cast SDK (retain AirPlay via `AVRoutePickerView`).** Shipped disabled-by-default `ReceiverEligibility` (`featureEnabled = false`) and `CastPrototypeSession` with `FakeCastReceiverTransport` (`ReceiverEligibilityTests` 10/10 alongside T02 control `AudioOutputPickerTests` 2/2 and `RouteContinuityTests` 2/2), verifying rejection of local files, SMB/WebDAV shares, private uploads, `bitchord-hls://`, header/URL-credentialed streams, expired URLs, and `.dsf`/`.mpd`/`dsd*` media; discovery cancellation preserving T02 route/queue; single-deck local pause and public-only payload handoff; and idempotent receiver disconnect resume/pause. Declined SDK integration due to proprietary GPL-3.0 license incompatibility, `NSLocalNetworkUsageDescription`/Bonjour overhead, stream-compatibility limits, and unavailable Cast receiver hardware.
- [x] [T50](superpowers/plans/2026-12-12-connected-devices.md#t50) · **Explore a watchOS companion** · Investigate
  - **Verified** · `bfd7235`, `b1feaf8` · **Decision: NO-GO / DEFER adding a watchOS target or `WatchConnectivity` feature.** Shipped isolated `CompanionSnapshot`, `CompanionWatchState`, `CompanionCommandDeduplicator`, and `SimulatedCompanionBridge` driven by T05 `NowPlayingSnapshot` and `WidgetTransport` (`CompanionSnapshotTests` 6/6 alongside T05 control `HomeScreenWidgetTests` 12/12 and `WidgetDeliveryTests` 3/3), measuring `1200×1200` gradient artwork JPEG at `11,287` bytes (`<= 240` px, `<= 48 KiB`) and verifying monotonic sequence/track-start gating, credential/URL omission, idempotent duplicate transport commands, and phone-only playback independence across simulated disconnects. Deferred target creation because no watchOS runtime or Apple Watch hardware is available locally, a 4th App ID exceeds the 3-App-ID free sideloading cap, and watchOS provides system Now Playing controls via `MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`.

<details>
<summary>Source comparison and acceptance criteria</summary>

**T45 · Back up to Google Drive**

Keep manual JSON import/export. Add the device list, explicit restore, frequency, cellular preference and disconnect flow from `DriveBackup.kt` and `DriveDevicesScreen.kt`. Confirm Drive project and app-folder access with upstream before promising Android compatibility. Test a cancelled restore, revoked access and a full round trip excluding credentials.

**T46 · Merge Replay across devices**

Use `ReplaySync.kt` and `PeerListening.kt` with `ReplayStore.swift`. Track each device's contribution independently. Sync two devices twice, restore as an existing device and handle the old install returning. Totals must remain stable and deleting a peer must remove only its contribution.

**T47 · Improve file import and export**

Make the folder filter in `LocalMusicImporter.swift` configurable like `LocalMediaRepository.kt`. Offer user-directed Files export for compatible, permitted single-file downloads as the counterpart of Android's `exportDownloads`. Verify short recordings, duplicate names, embedded tags, cancellation and unavailable export for protected or segmented items.

**T48 · Evaluate additional audio formats**

Compare `DsdExtractor.kt`, `DsdDecoders.kt` and `WebmTagger.kt` with `LocalMusicImporter.swift`, `MediaTagger.swift` and the playback engine. Inventory actual decode, seek and metadata support for DSF/DFF and WebM/Opus before widening file filters. Label conversion accurately and reject unsupported files before queuing them.

**T49 · Evaluate Google Cast alongside AirPlay**

`AudioOutputSheet.swift` offers system routing. Android's `CastController.kt` and `CastPlayback.kt` also manage receiver playback. Test discovery, supported URLs, seek, queue changes, receiver disconnect and local resume. Keep credentials and device-only files off receivers. Explain unavailable tracks.

**T50 · Explore a watchOS companion**

Use `WearBridge.kt` and `WatchOutputState.kt` as references. Start with controls, artwork and queue state. Verify reconnect and independent phone playback before considering audio transfer. Treat the upstream `tv/` client as a separate tvOS product decision.

</details>

### 7.6 Release checks and boundaries

Track T01–T07 in §2. These checks also cover integrations that already have Swift implementations.

| Area | Evidence needed before closing |
| --- | --- |
| Background playback and output (§§2.1, 2.7) | Lock a phone, use headset and Control Center commands, interrupt playback, change AirPlay or headphone route and disconnect. Check progress, audio continuity and pause behavior. |
| Streaming and parties (§§2.1, 2.9) | Record the 20-track startup distribution against the original 3-second target, separating cold and warm cache. Run iPhone and Android in one party, switch host controls, reconnect and restore the personal queue on leave. Verify live Discord foreground status and document suspension. |
| Links (§2.11) | Test a real share-extension handoff for YouTube links and custom-scheme invites. For HTTPS party invites, coordinate domain association with the host and test an installed app and browser fallback. |
| Widgets, car and voice (§2.12) | Check timeline refresh and commands with a suspended app. The reviewed entitlements file contains the app group only. Verify signed CarPlay and Siri capabilities before testing car browsing, free-text playback and signed-out fallback. |

[§3](#3-out-of-scope) lists platform exclusions. Upstream's `Presence.kt` reports open installs for a public counter. Leave it out unless a separate product and privacy decision justifies collection.
