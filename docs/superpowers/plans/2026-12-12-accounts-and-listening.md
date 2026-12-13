# Accounts and listening Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Keep listening events and private media attached to the right profile.

**Architecture** — Keep authentication state in InnerTube and events in Integrations. Pass only eligibility and scoped identifiers to playback.

**Tech Stack** — Swift 5 language mode, SwiftUI, BitChordKit and XCTest.

**Spec** — [PORTING.md](../../PORTING.md) and the [execution order and evidence rules](2026-12-12-feature-checklist.md). Links below pin the upstream implementation and test cases.

## Global Constraints

- iOS 17+ and macOS 14 for BitChordKit. Follow [CONTRIBUTING.md](../../../CONTRIBUTING.md).
- XCTest only. Keep default tests offline, inject storage, clock and network dependencies, and keep credentials in Keychain.
- Preserve module boundaries. Put UI and platform adapters in the app. Localize new copy and port relevant Kotlin tests.
- The contracts below are proposed XCTest examples. For investigations, characterize the existing path first. Reuse equivalent APIs and skip new abstractions if evidence shows no change is needed.

## Review Focus

- T14 — A restart never mixes two profiles.
- T13 — A retried event preserves the start time.
- T17 — Same-title catalogue tracks never replace private media.
- T18 — A rejected format falls back once.
- T27 — Duplicate history rows survive unrelated removals.

---

<a id="t14"></a>

### T14 — Verify interrupted account changes

**Upstream** — [AccountTransitionJournalTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/AccountTransitionJournalTest.kt) · [AccountTransitionRulesTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/AccountTransitionRulesTest.kt)

**Files to inspect and update**

- `BitChordKit/Sources/InnerTube/YouTubeAccountManager.swift`
- `BitChordKit/Sources/InnerTube/YouTubeAuthStore.swift`
- `App/BitChord/Features/Account/ProfileSwitcher.swift`

**Proposed file** — `BitChordKit/Sources/InnerTube/ProfileRecovery.swift`

**Test** — `BitChordKit/Tests/InnerTubeTests/ProfileRecoveryTests.swift`

**Interface** — `ProfileRecovery.restoredProfile(previous: String, pending: String, committed: Bool) -> String`

- [x] Add the following case to `ProfileRecoveryTests`. Add a second case to verify the following behavior. A restart never mixes two profiles.

```swift
func testUncommittedSwitch() {
    XCTAssertEqual(ProfileRecovery.restoredProfile(previous: "A", pending: "B", committed: false), "A")
}
```

- [x] Run `scripts/kit-test.sh --filter ProfileRecoveryTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [x] Inject termination after each session write and cookie replacement.
- [x] Reopen the store and check the selected profile, likes, queue and Home/Library reload together.
- [x] Add a journal only if existing persistence cannot restore a coherent identity.
- [x] Rerun `scripts/kit-test.sh --filter ProfileRecoveryTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [x] Commit the reviewed implementation, fixtures and test together as `Verify interrupted account changes`. Record the outcome against T14 in the checklist.

<a id="t13"></a>

### T13 — Retry completed scrobbles

**Upstream** — [ScrobbleOutboxTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/ScrobbleOutboxTest.kt) · [ScrobbleRetry.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/scrobbling/ScrobbleRetry.kt)

**Files to inspect and update**

- `App/BitChord/Services/PlaybackObservers.swift`
- `BitChordKit/Sources/Integrations/ListenBrainzClient.swift`
- `BitChordKit/Sources/Integrations/LastFMClient.swift`

**Proposed file** — `BitChordKit/Sources/Integrations/ScrobbleOutbox.swift`

**Test** — `BitChordKit/Tests/IntegrationsTests/ScrobbleOutboxTests.swift`

**Interface** — `ScrobbleOutbox.pendingIDs(account: String, provider: String) throws -> [String]`

Use an injected clock. Check the upstream 30-second initial backoff, six-hour cap, eight-attempt limit and jitter up to 60 seconds. Repeat with ListenBrainz. A disabled account must not drain into another.

- [x] Add the following case to `ScrobbleOutboxTests`. Add a second case to verify the following behavior. A retried event preserves the start time.

```swift
func testRestartAfterAcknowledgement() throws {
    XCTAssertEqual(try sut.pendingIDs(account: "a", provider: "lastfm"), [])
}
```

- [x] Run `scripts/kit-test.sh --filter ScrobbleOutboxTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [x] Persist finished listens before dispatch using account, provider, track and original start.
- [x] Mirror the 500-entry cap and upstream retry schedule.
- [x] Remove acknowledged records, isolate terminal errors and skip ephemeral status.
- [x] Test offline enqueue, restart, transient failure, success and a second restart.
- [x] Rerun `scripts/kit-test.sh --filter ScrobbleOutboxTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [x] Commit the reviewed implementation, fixtures and test together as `Retry completed scrobbles`. Record the outcome against T13 in the checklist.

<a id="t17"></a>

### T17 — Respect private uploads

**Upstream** — [UploadedTracksTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmTest/kotlin/com/music/bitchord/data/innertube/UploadedTracksTest.kt) · [StreamResolver.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmSharedMain/kotlin/com/music/bitchord/data/innertube/StreamResolver.kt)

**Files to inspect and update**

- `BitChordKit/Sources/InnerTube/InnerTubeParser.swift`
- `BitChordKit/Sources/StreamResolution/StreamResolver.swift`
- `BitChordKit/Sources/InnerTube/YouTubeAccountManager.swift`

**Proposed file** — `BitChordKit/Sources/InnerTube/PrivateUploadIndex.swift`

**Test** — `BitChordKit/Tests/InnerTubeTests/PrivateUploadIndexTests.swift`

**Interface** — `PrivateUploadIndex.contains(videoID: String, account: String) -> Bool`

- [x] Add the following case to `PrivateUploadIndexTests`. Add a second case to verify the following behavior. Same-title catalogue tracks never replace private media.

```swift
func testAccountIsolation() {
    XCTAssertEqual(sut.contains(videoID: "private1", account: "B"), false)
}
```

- [x] Run `scripts/kit-test.sh --filter PrivateUploadIndexTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [x] Mark a private row for A from the upload-specific menu action.
- [x] Skip blank IDs.
- [x] Carry the marker to authenticated resolution before public matching.
- [x] Clear index and scoped URLs on profile changes and test a same-title public copy.
- [x] Rerun `scripts/kit-test.sh --filter PrivateUploadIndexTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [x] Commit the reviewed implementation, fixtures and test together as `Respect private uploads`. Record the outcome against T17 in the checklist.

<a id="t18"></a>

### T18 — Make Premium audio an explicit choice

**Upstream** — [AndroidStreamHooks.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/innertube/AndroidStreamHooks.kt) · [AccountAndScrobblingScreen.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/screens/AccountAndScrobblingScreen.kt)

**Files to inspect and update**

- `BitChordKit/Sources/StreamResolution/StreamClientProfile.swift`
- `BitChordKit/Sources/StreamResolution/InnerTubeStreamExtractor+RequestPlayer.swift`
- `App/BitChord/Features/Account/AccountScreen.swift`
- `BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift`

**Proposed file** — `BitChordKit/Sources/StreamResolution/PremiumAudioPolicy.swift`

**Test** — `BitChordKit/Tests/StreamResolutionTests/PremiumAudioPolicyTests.swift`

**Interface** — `PremiumAudioPolicy.shouldRequest(optedIn: Bool, signedIn: Bool, canDecode: Bool, ceilingKbps: Int) -> Bool`

- [x] Add the following case to `PremiumAudioPolicyTests`. Add a second case to verify the following behavior. A rejected format falls back once.

```swift
func testUndecodableOpus() {
    XCTAssertEqual(PremiumAudioPolicy.shouldRequest(optedIn: true, signedIn: true, canDecode: false, ceilingKbps: 320), false)
}
```

- [x] Run `scripts/kit-test.sh --filter PremiumAudioPolicyTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [x] Keep opt-in off by default.
- [x] Filter for entitlement response, supported container and network cap before preferring the higher bitrate.
- [x] Fall back once on rejection.
- [x] Verify Stats shows actual selected audio and preference does not leak across profiles.
- [x] Rerun `scripts/kit-test.sh --filter PremiumAudioPolicyTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [x] Commit the reviewed implementation, fixtures and test together as `Make Premium audio an explicit choice`. Record the outcome against T18 in the checklist.

<a id="t27"></a>

### T27 — Remove an item from listening history

**Upstream** — [SongActionsMenu.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/components/SongActionsMenu.kt) · [MainActivity.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/MainActivity.kt)

**Files to inspect and update**

- `App/BitChord/Features/Collections/HistoryScreen.swift`
- `App/BitChord/Features/Collections/SongActionsSheet.swift`
- `BitChordKit/Sources/InnerTube/YTMusicRepository+Account.swift`
- `BitChordKit/Sources/InnerTube/InnerTubeParser.swift`

**Proposed file** — `BitChordKit/Sources/InnerTube/HistoryRemoval.swift`

**Test** — `BitChordKit/Tests/InnerTubeTests/HistoryRemovalTests.swift`

**Interface** — `HistoryRemoval.remaining(entries: [String], target: String, acknowledged: Bool) -> [String]`

- [x] Add the following case to `HistoryRemovalTests`. Add a second case to verify the following behavior. Duplicate history rows survive unrelated removals.

```swift
func testFailedMutation() {
    XCTAssertEqual(HistoryRemoval.remaining(entries: ["a1","a2"], target: "a1", acknowledged: false), ["a1","a2"])
}
```

- [x] Run `scripts/kit-test.sh --filter HistoryRemovalTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [x] Parse the removal action from its specific history menu entry, bind to the current profile and row, suppress duplicate taps and restore position on error.
- [x] Refresh after success.
- [x] Confirm Replay and search recents remain unchanged.
- [x] Rerun `scripts/kit-test.sh --filter HistoryRemovalTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [x] Commit the reviewed implementation, fixtures and test together as `Remove an item from listening history`. Record the outcome against T27 in the checklist.
