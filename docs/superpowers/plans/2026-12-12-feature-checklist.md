# Remaining feature checklist implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Close the seven original feature gaps, address the 43 later audit findings and verify the incomplete acceptance checks behind previously checked features.

**Architecture** — Keep portable logic in BitChordKit, platform delivery in the app and extensions, and test fixtures in their owning targets. Work from verified behavior toward features that depend on it. Keep experiments isolated until their acceptance criteria are met.

**Tech Stack** — Swift 5 language mode, SwiftUI, XCTest, Swift Package Manager and the BitChord workspace.

**Spec** — [PORTING.md §§2 and 7](../../PORTING.md). Compared iOS `139aa403` with [BitChord 1.10.1 at 06b6585](https://github.com/kushagrasinghx/BitChord/tree/06b658585891248bb7dafa117000b22540a96673) on December 12, 2026. The task links lead to file maps and pinned Kotlin implementation or test references. None of the proposed changes or device checks is reported as completed here.

## Global Constraints

- Support iOS 17+ and keep BitChordKit building on macOS 14. Follow [CONTRIBUTING.md](../../../CONTRIBUTING.md) for module boundaries, Swift concurrency, test placement and localization.
- Keep deterministic XCTest runs offline. Inject URLSession, a clock, temporary Application Support directories, a defaults suite and credential storage where needed. Keep real secrets out of fixtures, logs, exported backups and review artifacts.
- Treat each §7 acceptance sentence as part of its task. Preserve known iOS equivalents and keep optional playback-speed UI, Android tooling and desktop-only work outside this plan.
- Each proposed interface is a **test boundary**. Prefer existing implementations when they express the same behavior. Examples are XCTest method excerpts. For stateful tests, `sut` is the instance prepared by the fixture described alongside that test. Check the actual app path in addition to the focused assertion.
- For new settings, update `BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift` and `AppSettingsKeys.swift`, the owning screen, `SettingsSearch.swift`, localized strings and backup compatibility tests together. Check old backups missing the new key and round-trip the changed value.
- Complete each task with one reviewed change. For a verification-only pass, record evidence without adding a redundant implementation. Preserve unrelated changes when staging files.

## Review Focus

- T08–T09 — A failed migration or server switch never discloses identifiers or credentials to another host.
- T10–T12 — A policy change affects pending work as well as the source editor.
- T13–T14 — Offline events and in-flight reads cannot cross account boundaries.
- T15–T16 — The correct duplicate survives restoration and a delayed continuation never starts radio early.
- T19–T20 — A partial cloud response, restart or disk-full event cannot erase a saved file.

## Execution order

Start with [Phase 01](phases/01-party-privacy.md) and [Phase 02](phases/02-add-on-restrictions.md) for P0 work. [Phase 03](phases/03-quick-player-and-library-updates.md) offers three independent small updates. Start the device and signing checks in phases 18–20 whenever equipment or access is available. Phase 21 is exploratory.

### How to ship a small update

1. Choose one phase and read **Before starting**. The sequence is a recommendation. Only the stated dependencies block work.
2. Take the **First update** as a separate change. Use the linked task plan for detailed steps and test cases. A partial change can ship while the parent task remains open.
3. Record evidence beside the task in [PORTING.md](../../PORTING.md#verification). Keep unfinished steps in the task plan. Check the parent box only after all acceptance criteria pass.
4. Run `python3 scripts/porting-progress.py` from the repository root to see counts and remaining IDs by phase. A completed investigation records a decision. It does not mean the proposed feature shipped.

### Phase roadmap

| Phase plan | Task sequence | Additional checks |
| --- | --- | --- |
| [01 · Party privacy](phases/01-party-privacy.md) | T09 → T08 | V5 |
| [02 · Add-on restrictions](phases/02-add-on-restrictions.md) | T10 → T11 → T12 | Source policy |
| [03 · Quick player and library updates](phases/03-quick-player-and-library-updates.md) | T28 → T42 → T37 | V6 |
| [04 · Profile isolation and listening](phases/04-profile-isolation-and-listening.md) | T14 → T13 → T27 | V3, V5 |
| [05 · Account-aware playback](phases/05-account-aware-playback.md) | T17 → T18 | V1 |
| [06 · Source quality and search](phases/06-source-quality-and-search.md) | T22 → T21 | V1 |
| [07 · Durable downloads](phases/07-durable-downloads.md) | T20 → T19 | V4 |
| [08 · Queue reliability](phases/08-queue-reliability.md) | T15 → T16 → T23 | V2 |
| [09 · Playlist editing](phases/09-playlist-editing.md) | T26 → T25 → T24 | V2, V3 |
| [10 · Spotify playlists](phases/10-spotify-playlists.md) | T29 → T30 | Account isolation |
| [11 · Onboarding and discovery](phases/11-onboarding-and-discovery.md) | T44 → T31 | V2 |
| [12 · Song details and player layout](phases/12-song-details-and-player-layout.md) | T32 → T43 → T41 | V2, V6 |
| [13 · Lyrics and sharing](phases/13-lyrics-and-sharing.md) | T36 → T35 | V4, V6 |
| [14 · Automix improvements](phases/14-automix-improvements.md) | T38 → T39 → T40 | V4 |
| [15 · Highlights and annual Replay](phases/15-highlights-and-annual-replay.md) | T33 → T34 | V6 |
| [16 · Backup and Replay sync](phases/16-backup-and-replay-sync.md) | T45 → T46 | V6 |
| [17 · Files and formats](phases/17-files-and-formats.md) | T47 → T48 | V4 |
| [18 · Playback and widget checks](phases/18-playback-and-widget-checks.md) | T01 → T02 → T05 | Hardware |
| [19 · Discord and invite delivery](phases/19-discord-and-invite-delivery.md) | T03 → T04 | V5 |
| [20 · Siri and CarPlay](phases/20-siri-and-carplay.md) | T07 → T06 | Signing |
| [21 · Receiver and watch feasibility](phases/21-receiver-and-watch-feasibility.md) | T49 → T50 | Feasibility |

V1–V6 refer to the [additional acceptance checks](#additional-acceptance-work-for-checked-features). Use the phase plans to choose the next change and the subsystem plans below for implementation details.

### Subsystem reference

| Workstream | Recommended sequence | Exit criterion |
| --- | --- | --- |
| [System surfaces](2026-12-12-system-surfaces.md) | T01 → T02 → T03 → T04 → T05 → T06 → T07 | Record each signed-device result separately. |
| [Identity and sources](2026-12-12-identity-and-sources.md) | T09 → T08 → T10 → T11 → T12 → T22 → T21 | No cross-server identity reuse or forbidden requests. |
| [Accounts and listening](2026-12-12-accounts-and-listening.md) | T14 → T13 → T17 → T18 → T27 | Restart and profile-switch tests preserve isolation. |
| [Queue and playlists](2026-12-12-queue-and-playlists.md) | T15 → T16 → T23 → T25 → T24 | Queue and playlist order survive edits and reload. |
| [Offline library](2026-12-12-offline-library.md) | T20 → T19 → T26 → T28 → T47 → T48 | Playable files survive interrupted transfers and sync. |
| [Discovery and personalization](2026-12-12-discovery.md) | T44 → T31 → T32 → T43 → T29 → T30 → T41 → T42 | Navigation and preferences survive relaunch. |
| [Playback and lyrics](2026-12-12-playback-and-lyrics.md) | T37 → T38 → T39 → T40 → T36 → T35 | Transitions and export degrade gracefully. |
| [Replay and backup](2026-12-12-replay-and-backup.md) | T33 → T34 → T45 → T46 | Restore and sync do not double-count listening. |
| [Connected devices](2026-12-12-connected-devices.md) | T49 → T50 | Record go or no-go decisions with receiver and peer evidence. |

**Dependencies across workstreams**

- Apply T10 through T12 before T19 or T21 can use a provider. T22 supplies the quality selection for T21. Recheck direct, retry, playlist and prefetch paths after a manifest changes.
- Establish T14 account isolation before enabling T13, T17, T19, T27 or T30 in multiple profiles. T20 must preserve partial downloads before T19 adds scheduled jobs.
- Use T15 and T16 to settle occurrence identity and paging before T23. Combine T23 with T26 before completing T24. T25 may ship independently.
- T33 supplies clips to T34. T45 supplies snapshots to T46. Existing JSON and static card paths must remain usable if remote services or video encoding fail.
- T49 and T50 are experiments after T02 and T05. T38, T40 and T48 also require measurements or format evidence before changing defaults. A negative result can close an investigation without claiming a feature shipped.

## Checklist crosswalk

Each link points to a single task. Use the original box as the completion record. Record an investigation's decision separately if implementation remains deferred.

| Task | Phase | Source | Deliverable |
| --- | --- | --- | --- |
| [T01](2026-12-12-system-surfaces.md#t01) | [18](phases/18-playback-and-widget-checks.md) | §2.1 | Background playback and lock-screen controls |
| [T02](2026-12-12-system-surfaces.md#t02) | [18](phases/18-playback-and-widget-checks.md) | §2.7 | Audio output picker |
| [T03](2026-12-12-system-surfaces.md#t03) | [19](phases/19-discord-and-invite-delivery.md) | §2.9 | Discord Rich Presence |
| [T04](2026-12-12-system-surfaces.md#t04) | [19](phases/19-discord-and-invite-delivery.md) | §2.11 | Deep links and sharing into the app |
| [T05](2026-12-12-system-surfaces.md#t05) | [18](phases/18-playback-and-widget-checks.md) | §2.12 | Home-screen widgets |
| [T06](2026-12-12-system-surfaces.md#t06) | [20](phases/20-siri-and-carplay.md) | §2.12 | Car integration |
| [T07](2026-12-12-system-surfaces.md#t07) | [20](phases/20-siri-and-carplay.md) | §2.12 | Voice "play X" |
| [T08](2026-12-12-identity-and-sources.md#t08) | [01](phases/01-party-privacy.md) | §7.1 · P0 | Scope Listen Together identities to the destination |
| [T09](2026-12-12-identity-and-sources.md#t09) | [01](phases/01-party-privacy.md) | §7.1 · P0 | Protect party credentials |
| [T10](2026-12-12-identity-and-sources.md#t10) | [02](phases/02-add-on-restrictions.md) | §7.1 · P0 | Enforce add-on download permissions |
| [T11](2026-12-12-identity-and-sources.md#t11) | [02](phases/02-add-on-restrictions.md) | §7.1 · P0 | Respect output restrictions |
| [T12](2026-12-12-identity-and-sources.md#t12) | [02](phases/02-add-on-restrictions.md) | §7.1 · P0 | Detect add-ons requiring authentication |
| [T13](2026-12-12-accounts-and-listening.md#t13) | [04](phases/04-profile-isolation-and-listening.md) | §7.2 · P1 | Retry completed scrobbles |
| [T14](2026-12-12-accounts-and-listening.md#t14) | [04](phases/04-profile-isolation-and-listening.md) | §7.2 · P1 | Verify interrupted account changes |
| [T15](2026-12-12-queue-and-playlists.md#t15) | [08](phases/08-queue-reliability.md) | §7.2 · P1 | Bound the active queue |
| [T16](2026-12-12-queue-and-playlists.md#t16) | [08](phases/08-queue-reliability.md) | §7.2 · P1 | Verify playlist continuation during playback |
| [T17](2026-12-12-accounts-and-listening.md#t17) | [05](phases/05-account-aware-playback.md) | §7.2 · P1 | Respect private uploads |
| [T18](2026-12-12-accounts-and-listening.md#t18) | [05](phases/05-account-aware-playback.md) | §7.2 · P1 | Make Premium audio an explicit choice |
| [T19](2026-12-12-offline-library.md#t19) | [07](phases/07-durable-downloads.md) | §7.2 · P1 | Keep downloaded playlists and likes current |
| [T20](2026-12-12-offline-library.md#t20) | [07](phases/07-durable-downloads.md) | §7.2 · P1 | Verify recovery through real offline playback |
| [T21](2026-12-12-identity-and-sources.md#t21) | [06](phases/06-source-quality-and-search.md) | §7.2 · P1 | Search enabled sources directly |
| [T22](2026-12-12-identity-and-sources.md#t22) | [06](phases/06-source-quality-and-search.md) | §7.2 · P1 | Choose quality per add-on |
| [T23](2026-12-12-queue-and-playlists.md#t23) | [08](phases/08-queue-reliability.md) | §7.3 · P1 | Undo queue edits |
| [T24](2026-12-12-queue-and-playlists.md#t24) | [09](phases/09-playlist-editing.md) | §7.3 · P1 | Select and save queued tracks |
| [T25](2026-12-12-queue-and-playlists.md#t25) | [09](phases/09-playlist-editing.md) | §7.3 · P1 | Save playlist order to YouTube Music |
| [T26](2026-12-12-offline-library.md#t26) | [09](phases/09-playlist-editing.md) | §7.3 · P1 | Add offline playlists and local favorites |
| [T27](2026-12-12-accounts-and-listening.md#t27) | [04](phases/04-profile-isolation-and-listening.md) | §7.3 · P1 | Remove an item from listening history |
| [T28](2026-12-12-offline-library.md#t28) | [03](phases/03-quick-player-and-library-updates.md) | §7.3 · P1 | Make Offline Backup visibility configurable |
| [T29](2026-12-12-discovery.md#t29) | [10](phases/10-spotify-playlists.md) | §7.3 · P1 | Import public Spotify playlists |
| [T30](2026-12-12-discovery.md#t30) | [10](phases/10-spotify-playlists.md) | §7.3 · P1 | Browse a connected Spotify library |
| [T31](2026-12-12-discovery.md#t31) | [11](phases/11-onboarding-and-discovery.md) | §7.3 · P1 | Add a Mixes destination and personalized Home controls |
| [T32](2026-12-12-discovery.md#t32) | [12](phases/12-song-details-and-player-layout.md) | §7.4 · P2 | Add song information and credits |
| [T33](2026-12-12-replay-and-backup.md#t33) | [15](phases/15-highlights-and-annual-replay.md) | §7.4 · P2 | Jump to the highlight |
| [T34](2026-12-12-replay-and-backup.md#t34) | [15](phases/15-highlights-and-annual-replay.md) | §7.4 · P2 | Add the annual Replay experience |
| [T35](2026-12-12-playback-and-lyrics.md#t35) | [13](phases/13-lyrics-and-sharing.md) | §7.4 · P2 | Export synced lyric videos |
| [T36](2026-12-12-playback-and-lyrics.md#t36) | [13](phases/13-lyrics-and-sharing.md) | §7.4 · P2 | Improve lyrics coverage |
| [T37](2026-12-12-playback-and-lyrics.md#t37) | [03](phases/03-quick-player-and-library-updates.md) | §7.4 · P2 | Offer a timed sleep fade |
| [T38](2026-12-12-playback-and-lyrics.md#t38) | [14](phases/14-automix-improvements.md) | §7.4 · P2 | Evaluate beat-loop transitions |
| [T39](2026-12-12-playback-and-lyrics.md#t39) | [14](phases/14-automix-improvements.md) | §7.4 · P2 | Show and control Automix transitions |
| [T40](2026-12-12-playback-and-lyrics.md#t40) | [14](phases/14-automix-improvements.md) | §7.4 · P2 | Evaluate on-demand analysis models |
| [T41](2026-12-12-discovery.md#t41) | [12](phases/12-song-details-and-player-layout.md) | §7.4 · P2 | Add player presentation choices |
| [T42](2026-12-12-discovery.md#t42) | [03](phases/03-quick-player-and-library-updates.md) | §7.4 · P2 | Separate Spotify Canvas availability from priority |
| [T43](2026-12-12-discovery.md#t43) | [12](phases/12-song-details-and-player-layout.md) | §7.4 · P2 | Enhance artist pages |
| [T44](2026-12-12-discovery.md#t44) | [11](phases/11-onboarding-and-discovery.md) | §7.4 · P2 | Improve first launch and recent searches |
| [T45](2026-12-12-replay-and-backup.md#t45) | [16](phases/16-backup-and-replay-sync.md) | §7.5 · P2 | Back up to Google Drive |
| [T46](2026-12-12-replay-and-backup.md#t46) | [16](phases/16-backup-and-replay-sync.md) | §7.5 · P2 | Merge Replay across devices |
| [T47](2026-12-12-offline-library.md#t47) | [17](phases/17-files-and-formats.md) | §7.5 · P2 | Improve file import and export |
| [T48](2026-12-12-offline-library.md#t48) | [17](phases/17-files-and-formats.md) | §7.5 · P2 | Evaluate additional audio formats |
| [T49](2026-12-12-connected-devices.md#t49) | [21](phases/21-receiver-and-watch-feasibility.md) | §7.5 · P2 | Evaluate Google Cast alongside AirPlay |
| [T50](2026-12-12-connected-devices.md#t50) | [21](phases/21-receiver-and-watch-feasibility.md) | §7.5 · P2 | Explore a watchOS companion |

## Additional acceptance work for checked features

The notes in §2 identify tests that stop at a model, stub or renderer. Run these checks with the touched workstream. Add regression coverage for failures before changing behavior.

- [ ] **V1 · Search and startup (§2.1)** — Run the existing `App/BitChordUITests/SearchAndPlayE2ETests.swift` signed out. Add `App/BitChordUITests/PlaybackStartupUITests.swift` for a seeded random sample of 20 playable tracks. Save IDs and network conditions. Measure tap to first advancing playback position, including failures, with a cold cache and then warm. Report each sample, median, p95 and maximum. The original target requires all 20 within 3 seconds. Resolver timing alone cannot close it.
- [ ] **V2 · Real controls (§§2.1–2.3)** — Add `App/BitChordUITests/PlayerGesturesUITests.swift` using deterministic launch fixtures. Tap a Home song and mini player, swipe, pause, resume and queue a row. Check the actual queue and Playing From label. Expand details, shuffle, start radio from the song sheet, add to playlist, change lyric offset and exercise Play, Shuffle and Share in the collection sheet. Rotate both ways and verify artwork and lyrics occupy separate visible columns.
- [ ] **V3 · Accounts and playlists (§2.5)** — Use two authorized test profiles. Verify real Google sign-in and that Home and Library refresh on switch without stale rows. Exercise Private, Unlisted and Public request bodies offline in `App/BitChordTests/Collections`. Only verify live writes in an explicitly authorized disposable account. Reopen after rename and check the five-pin cap and server order.
- [ ] **V4 · Media and network (§§2.3–2.4, 2.6–2.8)** — Test real motion artwork with cellular off, Spotify login cancellation, provider timeout, translation and romanization. Pair T20 with airplane-mode playback. Compare plain crossfade and Automix by ear and record gaps or clicks. Test a real SMB and WebDAV listing, artwork, seek and reconnect with read-only fixtures.
- [ ] **V5 · Social (§2.9)** — Run the macOS party fixture, then repeat with iPhone and Android. Create, join by QR, change host-only control, reject a stale command, reconnect, leave and restore personal queues. Test custom-server fallback with T08. Check opt-in scrobbling and foreground Discord separately.
- [ ] **V6 · Sharing and preferences (§§2.10–2.11)** — Save a Replay poster to Photos with granted and denied access, cancel and complete sharing, and open the first story without changing the queue. Exercise real Files export, cancelled import and confirmed restore against a disposable data set. Verify reduced blur on player, mini player, alerts and sheets, plus like-button haptics on hardware.

## Verification and completion

Run from the repository root. Use the focused commands in each plan first. Batch related checks with the [focused runner](../../../CONTRIBUTING.md#running-focused-tests). Record matches, passes, skips and failures for each selection. A typo or skipped-only selection leaves that behavior unverified.

Run these individually for full regression and require successful exits with the expected tests actually executed. Keep the generic app build because it can compile additional simulator architectures beyond the selected device.

```sh
scripts/kit-test.sh
scripts/app-build.sh
scripts/sim-test.sh
scripts/lint.sh
```

For the party test, build the pinned upstream backend and export its executable path as `BITCHORD_PARTY_SERVER`. For network library tests, set `BITCHORD_TEST_VENV` to the Python environment described in [NetworkLibraryLiveTests.swift](../../../BitChordKit/Tests/NetworkLibraryTests/NetworkLibraryLiveTests.swift).

Use the separate UI plan for V1 and V2. Keep opt-in live runs outside the default test plan. Inspect fixture requirements in each suite before running. A skipped test is pending evidence.

```sh
xcodebuild test -workspace BitChord.xcworkspace -scheme BitChord -testPlan BitChordE2E -destination 'platform=iOS Simulator,name=iPhone 16'
BITCHORD_LIVE_TESTS=1 BITCHORD_PARTY_SERVER="${BITCHORD_PARTY_SERVER:?Set the absolute path to the built upstream Go server}" scripts/kit-test.sh --filter PartyLiveE2ETests
BITCHORD_LIVE_TESTS=1 BITCHORD_TEST_VENV="${BITCHORD_TEST_VENV:?Set the venv with impacket and WsgiDAV}" scripts/kit-test.sh --filter NetworkLibraryLiveTests
BITCHORD_LIVE_TESTS=1 scripts/kit-test.sh --filter StreamResolutionLiveTests
```

Record the task ID, commit, OS/device, test command or manual steps, expected and observed behavior, and sanitized evidence beside the relevant checklist entry. Use **verified**, **failed**, **blocked** or **deferred**. Check a box only after its full acceptance criteria pass. Keep signing, provider authorization and domain association work pending until the actual signed build or service is verified.
