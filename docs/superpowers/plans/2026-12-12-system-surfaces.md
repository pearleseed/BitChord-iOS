# System surfaces Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Close the seven original checklist gaps with signed-device evidence.

**Architecture** — Trace existing app, extension and system handoffs before changing production code. Keep signing changes isolated from the default build.

**Tech Stack** — Swift 5 language mode, SwiftUI, BitChordKit and XCTest.

**Spec** — [PORTING.md](../../PORTING.md) and the [execution order and evidence rules](2026-12-12-feature-checklist.md). Links below pin the upstream implementation and test cases.

## Global Constraints

- iOS 17+ and macOS 14 for BitChordKit. Follow [CONTRIBUTING.md](../../../CONTRIBUTING.md).
- XCTest only. Keep default tests offline, inject storage, clock and network dependencies, and keep credentials in Keychain.
- Preserve module boundaries. Put UI and platform adapters in the app. Localize new copy and port relevant Kotlin tests.
- Run existing suites first. A device check can pass without a code change. Record unavailable equipment or capabilities as blocked.

## Signing and evidence

Inspect `App/BitChord.xcodeproj/project.pbxproj` together with the app, widget and share entitlements in `App/Config`. Both app build configurations currently reference `Config/BitChord.entitlements`. Keep the existing app group in every supported variant. For T04, T06 and T07 compare requested capabilities, profile grants and the entitlements embedded in the signed app. If a grant is unavailable, continue testing routing and templates independently and leave the delivery item open.

Use an installed release-like build for suspension checks with the debugger detached. Record the phone model, OS version, build ID, connection state, route, timestamp and whether the app was foreground, suspended or relaunched. Reproduce on the oldest supported OS when available. Never attach a raw session token or provisioning profile.

## Review Focus

- T01 — Duplicate headset events advance only once.
- T02 — Paused audio stays silent during route changes.
- T03 — Old activity cannot return after logout.
- T04 — A delayed share is consumed once or expires.
- T05 — A late cover cannot replace the current song.

---

<a id="t01"></a>

### T01 — Background playback and lock-screen controls

**Upstream** — [PlaybackService.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/PlaybackService.kt) · [StableSessionDispatchTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/androidTest/java/com/music/bitchord/playback/StableSessionDispatchTest.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Playback/System/AudioSessionEvents.swift`
- `BitChordKit/Sources/Playback/System/RemoteCommands.swift`
- `BitChordKit/Sources/Playback/System/NowPlaying.swift`
- `App/Config/BitChord-Info.plist`

**Existing boundary** — The audio background mode is already declared. Follow audio-session events into the engine and compare remote command effects with published progress.

- [ ] Run `scripts/sim-test.sh -only-testing:PlaybackTests/RemoteCommandTests -only-testing:PlaybackTests/AudioSessionEventTests -only-testing:PlaybackTests/NowPlayingInfoTests`. Require the named suites to execute with zero failures.
- [ ] Start A with B queued, lock for 3 min, pause and resume from Control Center, press Next once on headphones.
- [ ] Compare observed behavior with the acceptance check below. If it fails, add `testOneAdvancePerCommand()` in `App/BitChordTests/System/LockedTransportTests.swift` for the reproducible state transition. Confirm it fails before fixing the fault. Keep physical delivery as a separate check.
- [ ] Keep one remote command registration per engine. Trace interruption flags and clear obsolete now-playing state on stop. Correct only reproduced event ordering errors.
- [ ] Feed one next command followed by two now-playing refreshes. Assert queue index 1 and B metadata. Exercise call interruption with and without permission to resume, plus a manual pause during interruption.
- [ ] **Acceptance** — Playback moves from A to B exactly once, elapsed time follows playback, unplug pauses and a later interruption end never restarts a deliberate pause.
- [ ] Rerun the baseline and `scripts/sim-test.sh -only-testing:BitChordTests`. Require zero failures. Attach signed build, device and observed results to the §2 item. Commit evidence and any verified fix together as `Verify Background playback and lock-screen controls`.

<a id="t02"></a>

### T02 — Audio output picker

**Upstream** — [AudioRouting.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/AudioRouting.kt) · [AudioOutputPolicyTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/playback/AudioOutputPolicyTest.kt)

**Files to inspect and update**

- `App/BitChord/Features/NowPlaying/AudioOutputSheet.swift`
- `BitChordKit/Sources/Playback/System/AudioSessionEvents.swift`
- `App/BitChordTests/NowPlaying/PlayerFeatureTests+AudioOutputPickerTests.swift`

**Existing boundary** — The sheet hosts the system picker. A local UI tap alone cannot demonstrate a hardware route change.

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/AudioOutputPickerTests`. Require the named suites to execute with zero failures.
- [ ] With a downloaded track at 45 seconds open output, cancel, select AirPods, switch to AirPlay and disconnect while paused.
- [ ] Compare observed behavior with the acceptance check below. If it fails, add `testRouteLossWhilePaused()` in `App/BitChordTests/System/RouteContinuityTests.swift` for the reproducible state transition. Confirm it fails before fixing the fault. Keep physical delivery as a separate check.
- [ ] Keep the system route picker authoritative. Refresh displayed destination and volume from the active route on change and dismiss without replacing the queue.
- [ ] Inspect the selected output on the phone and listen at the receiver. Record position before and after handoff. Repeat speaker → headphones → speaker while playing and verify that reopening the sheet shows the current route.
- [ ] **Acceptance** — Cancel preserves position, actual output follows the selected device, disconnect does not leak sound to speaker.
- [ ] Rerun the baseline and `scripts/sim-test.sh -only-testing:BitChordTests`. Require zero failures. Attach signed build, device and observed results to the §2 item. Commit evidence and any verified fix together as `Verify Audio output picker`.

<a id="t03"></a>

### T03 — Discord Rich Presence

**Upstream** — [DiscordRPC.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/discord/DiscordRPC.kt) · [DiscordWebSocket.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmSharedMain/kotlin/com/my/kizzy/gateway/DiscordWebSocket.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Integrations/DiscordPresenceClient.swift`
- `BitChordKit/Sources/Integrations/DiscordGatewaySocket.swift`
- `App/BitChord/Features/Account/DiscordScreen.swift`
- `App/BitChordTests/Account/DiscordPresenceScreenTests.swift`

**Existing boundary** — Compare the settings preview, gateway payload and remote viewer. Do not collect tokens in evidence.

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/DiscordPresenceScreenTests -only-testing:IntegrationsTests/DiscordGatewayPayloadTests -only-testing:IntegrationsTests/DiscordGatewayBackoffTests`. Require the named suites to execute with zero failures.
- [ ] With a consented test account observe A from another client, pause, background, break connectivity, skip to B and return online.
- [ ] Compare observed behavior with the acceptance check below. If it fails, add `testLatestPresenceOnly()` in `App/BitChordTests/Account/PresenceResumeTests.swift` for the reproducible state transition. Confirm it fails before fixing the fault. Keep physical delivery as a separate check.
- [ ] Reconcile the current activity on foreground and gateway readiness. Invalidate queued updates on logout. Document suspension without keeping the app awake.
- [ ] Use a fake gateway with a suspended send and a delayed ready event. Call `DiscordPresenceClient.clear()` and `close()` on disable, then deliver the old callback. Assert no activity is republished. Compare foreground recovery via `wakeUp()` against a remote observer.
- [ ] **Acceptance** — Observer sees only B after reconnect, correct elapsed time and privacy choices, and no new updates after disable or logout.
- [ ] Rerun the baseline and `scripts/sim-test.sh -only-testing:BitChordTests`. Require zero failures. Attach signed build, device and observed results to the §2 item. Commit evidence and any verified fix together as `Verify Discord Rich Presence`.

<a id="t04"></a>

### T04 — Deep links and sharing into the app

**Upstream** — [MusicLink.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/MusicLink.kt) · [JamInviteLink.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/listentogether/JamInviteLink.kt)

**Files to inspect and update**

- `App/Shared/SharedLinkHandoff.swift`
- `App/BitChordShare/ShareViewController.swift`
- `App/BitChord/App/RootView.swift`
- `BitChordKit/Sources/ListenTogether/JamInviteLink.swift`
- `App/BitChordTests/System/DeepLinkShareTests.swift`
- `App/Config/BitChord.entitlements`

**Existing boundary** — SharedLinkHandoff.take(from:now:) and RootView receive links. The HTTPS invite path needs host cooperation.

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/DeepLinkShareTests -only-testing:BitChordTests/DeepLinkRoutingTests`. Require the named suites to execute with zero failures.
- [ ] Share a music.youtube.com album URL and text containing a youtu.be link from Safari into cold and warm installs. Replay pending inbox at 601 seconds.
- [ ] Compare observed behavior with the acceptance check below. If it fails, add `testConsumeOnce()` in `App/BitChordTests/System/InviteDeliveryTests.swift` for the reproducible state transition. Confirm it fails before fixing the fault. Keep physical delivery as a separate check.
- [ ] Keep the 600-second inbox and consume each handoff once. Coordinate host association for /invite/* on bitchord.kushagrasingh.in with the signed app ID. Enable applinks only in a compatible profile. Route web activity and scheme through the existing parser.
- [ ] Exercise both ShareViewController outcomes. After a successful open, the inbox must be empty. If launch is refused, foreground the app within 599 seconds and consume once. Check invalid hosts, malformed invite codes, expired items and browser fallback. Coordinate the apple-app-site-association file with the domain owner.
- [ ] **Acceptance** — Each share opens once, expired input does nothing. Test installed and absent HTTPS paths plus bitchord://party/ABC123. Require confirmation before changing parties. Third-party YouTube links use Share.
- [ ] Rerun the baseline and `scripts/sim-test.sh -only-testing:BitChordTests`. Require zero failures. Attach signed build, device and observed results to the §2 item. Commit evidence and any verified fix together as `Verify Deep links and sharing into the app`.

<a id="t05"></a>

### T05 — Home-screen widgets

**Upstream** — [MediaWidgetActions.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/widget/MediaWidgetActions.kt) · [WidgetEmptyStateTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/widget/WidgetEmptyStateTest.kt)

**Files to inspect and update**

- `App/Shared/SharedConstants.swift`
- `App/Shared/NowPlayingSnapshot.swift`
- `App/Shared/SystemIntents.swift`
- `App/BitChordWidget/NowPlayingProvider.swift`
- `App/Shared/WidgetFace.swift`
- `App/BitChordTests/System/HomeScreenWidgetTests.swift`

**Existing boundary** — NowPlayingProvider.getTimeline(in:completion:) reads the app-group snapshot. Test the extension process independently of the app handler.

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/HomeScreenWidgetTests -only-testing:BitChordTests/WidgetSnapshotTests`. Require the named suites to execute with zero failures.
- [ ] Install small and medium widgets. Test empty state, A → B with delayed A artwork, then suspend the host and press every exposed control.
- [ ] Compare observed behavior with the acceptance check below. If it fails, add `testStaleArtworkDoesNotWin()` in `App/BitChordTests/System/WidgetDeliveryTests.swift` for the reproducible state transition. Confirm it fails before fixing the fault. Keep physical delivery as a separate check.
- [ ] Verify matching group.com.music.bitchord containers or remapped groups in both signed targets. Publish the snapshot and art for the same track before requesting refresh. Trace the intent bridge on cold wake.
- [ ] Trace `App/BitChord/Intents/SystemIntentHandler.swift` from the extension through `WidgetTransport.perform`. Verify play/pause, previous, next, like and shuffle where shown. Include a first or last row with unavailable transport controls and inspect both native and re-signed app groups.
- [ ] **Acceptance** — Title and cover agree, each action changes playback once, tapping the body opens the player. Repeat without a readable group and verify safe placeholder.
- [ ] Rerun the baseline and `scripts/sim-test.sh -only-testing:BitChordTests`. Require zero failures. Attach signed build, device and observed results to the §2 item. Commit evidence and any verified fix together as `Verify Home-screen widgets`.

<a id="t06"></a>

### T06 — Car integration

**Upstream** — [AndroidAutoMediaLibraryTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/androidTest/java/com/music/bitchord/AndroidAutoMediaLibraryTest.kt) · [PlaybackService.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/PlaybackService.kt)

**Files to inspect and update**

- `App/BitChord/CarPlay/CarPlaySceneDelegate.swift`
- `App/BitChord/CarPlay/CarPlayCoordinator.swift`
- `App/BitChord/CarPlay/LiveCarLibrarySource.swift`
- `App/BitChordTests/System/CarIntegrationTests.swift`
- `App/Config/BitChord.entitlements`
- `App/Config/BitChord-Info.plist`

**Existing boundary** — CarPlayCoordinator.connect(_:) already builds templates. Test spoken search with T07 rather than adding a keyboard.

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/CarIntegrationTests`. Require the named suites to execute with zero failures.
- [ ] First exercise templates in simulator with the six folders and overflow. Change account on an open nested list, disconnect, reconnect and search.
- [ ] Compare observed behavior with the acceptance check below. If it fails, add `testAccountSwitchInMore()` in `App/BitChordTests/System/CarSessionTests.swift` for the reproducible state transition. Confirm it fails before fixing the fault. Keep physical delivery as a separate check.
- [ ] Keep the existing scene registration. Request com.apple.developer.carplay-audio for the target identity before enabling it in a supported signing configuration. Invalidate account lists and cancel stale requests on detach.
- [ ] Use `App/BitChord/CarPlay/CarNowPlayingButtons.swift` to verify control state after a route change. Exercise the More tab with a constrained tab count. Test the T07 voice path for in-car search. Record simulator and head-unit evidence separately.
- [ ] **Acceptance** — Recents, Quick picks, Playlists, Liked, Downloads and Local remain reachable. Check Favorite, Shuffle, Radio and Revert on a stationary signed test setup, including signed-out browsing.
- [ ] Rerun the baseline and `scripts/sim-test.sh -only-testing:BitChordTests`. Require zero failures. Attach signed build, device and observed results to the §2 item. Commit evidence and any verified fix together as `Verify Car integration`.

<a id="t07"></a>

### T07 — Voice "play X"

**Upstream** — [MusicLink.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/MusicLink.kt) · [PlaybackService.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/PlaybackService.kt)

**Files to inspect and update**

- `App/BitChord/Intents/PlayMediaIntentHandler.swift`
- `App/BitChord/Intents/VoicePlayback.swift`
- `App/BitChord/Intents/PlayMusicIntents.swift`
- `App/BitChordTests/System/VoicePlayTests.swift`
- `App/Config/BitChord.entitlements`
- `App/Config/BitChord-Info.plist`

**Existing boundary** — PlayMediaIntentHandler.query(of:) feeds the system bridge. Check the bare request separately from a nonempty query with zero matches.

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/VoicePlayTests`. Require the named suites to execute with zero failures.
- [ ] Run free-text Daft Punk, bare play music, unknown artist and empty queue requests in cold and warm states. Repeat signed out.
- [ ] Compare observed behavior with the acceptance check below. If it fails, add `testEmptyVersusUnmatched()` in `App/BitChordTests/System/VoiceDeliveryTests.swift` for the reproducible state transition. Confirm it fails before fixing the fault. Keep physical delivery as a separate check.
- [ ] Check the signed Siri capability and profile for com.apple.developer.siri before enabling it. Verify existing INPlayMediaIntent registration and app delegate delivery separately from shortcuts. Map search failures to an explicit outcome.
- [ ] Compare “play Daft Punk in BitChord” and “play Get Lucky by Daft Punk in BitChord”. Inspect the normalized query and response. Test media-name plus artist, duplicate artist, whitespace and unavailable bridge. Distinguish a continued search from playback success.
- [ ] **Acceptance** — Real Siri starts the best match once. Bare request resumes the saved position. No match never resumes unrelated music. Preserve builds without Siri provisioning.
- [ ] Rerun the baseline and `scripts/sim-test.sh -only-testing:BitChordTests`. Require zero failures. Attach signed build, device and observed results to the §2 item. Commit evidence and any verified fix together as `Verify Voice "play X"`.
