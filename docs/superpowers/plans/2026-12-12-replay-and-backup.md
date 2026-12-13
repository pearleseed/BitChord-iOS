# Replay and backup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Build annual listening stories and recoverable multi-device backups.

**Architecture** — Derive highlights from selected-year records. Keep per-device snapshots separate from local writes and from manual JSON restore.

**Tech Stack** — Swift 5 language mode, SwiftUI, BitChordKit and XCTest.

**Spec** — [PORTING.md](../../PORTING.md) and the [execution order and evidence rules](2026-12-12-feature-checklist.md). Links below pin the upstream implementation and test cases.

## Global Constraints

- iOS 17+ and macOS 14 for BitChordKit. Follow [CONTRIBUTING.md](../../../CONTRIBUTING.md).
- XCTest only. Keep default tests offline, inject storage, clock and network dependencies, and keep credentials in Keychain.
- Preserve module boundaries. Put UI and platform adapters in the app. Localize new copy and port relevant Kotlin tests.
- The contracts below are proposed XCTest examples. For investigations, characterize the existing path first. Reuse equivalent APIs and skip new abstractions if evidence shows no change is needed.

## Review Focus

- T33 — A flat curve hides the shortcut.
- T34 — Late clips cannot override newer playback.
- T34 — Midnight near a year boundary counts once.
- T45 — Corrupt archives cannot replace local state.
- T46 — Restoring on another phone avoids double counting.

---

<a id="t33"></a>

### T33 — Jump to the highlight

**Upstream** — [ReplayBestPartTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/ReplayBestPartTest.kt) · [BestPart.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/replay/year/BestPart.kt)

**Files to inspect and update**

- `App/BitChord/Features/NowPlaying/PlayerArtwork.swift`
- `App/BitChord/Features/NowPlaying/NowPlayingModel.swift`
- `App/BitChord/Services/ReplayEnrichment.swift`

**Proposed file** — `BitChordKit/Sources/Replay/HighlightLocator.swift`

**Test** — `BitChordKit/Tests/ReplayTests/HighlightLocatorTests.swift`

**Interface** — `HighlightLocator.peakIndex(samples: [Double]) -> Int?`

- [ ] Add the following case to `HighlightLocatorTests`. Add a second case to verify the following behavior. A flat curve hides the shortcut.

```swift
func testFlatCurve() {
    XCTAssertEqual(HighlightLocator.peakIndex(samples: [0.5,0.5,0.5]), nil)
}
```

- [ ] Run `scripts/kit-test.sh --filter HighlightLocatorTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Port marker count and confidence checks plus chorus preference.
- [ ] Use timed lyric cues when available.
- [ ] Hide the button on unreliable input or disabled preference.
- [ ] Clamp seeking and reject results for the previous track.
- [ ] Rerun `scripts/kit-test.sh --filter HighlightLocatorTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Jump to the highlight`. Record the outcome against T33 in the checklist.

<a id="t34"></a>

### T34 — Add the annual Replay experience

**Upstream** — [ReplayYearModelTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/ReplayYearModelTest.kt) · [ReplayYearAudio.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/replay/year/ReplayYearAudio.kt) · [ReplayYearShareSheet.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/replay/year/ReplayYearShareSheet.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Replay/ReplayModel.swift`
- `App/BitChord/Features/Social/ReplayStories.swift`
- `App/BitChord/Features/Social/ReplayPoster.swift`
- `App/BitChord/Features/Social/ReplayShareSheet.swift`

**Proposed file** — `BitChordKit/Sources/Replay/YearHighlights.swift`

**Test** — `BitChordKit/Tests/ReplayTests/YearHighlightsTests.swift`

**Interface** — `YearHighlights.clipLengthMs(startMs: Int, durationMs: Int) -> Int`

Use T33. Test late completion after a newer playback request and an event on each side of local January 1.

- [ ] Add the following case to `YearHighlightsTests`. Add a second case to verify the following behavior. Late clips cannot override newer playback. Midnight near a year boundary counts once.

```swift
func testShortClip() {
    XCTAssertEqual(YearHighlights.clipLengthMs(startMs: 9000, durationMs: 12000), 3000)
}
```

- [ ] Run `scripts/kit-test.sh --filter YearHighlightsTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Derive busiest day and listening hours for the selected year and time zone.
- [ ] Reuse task 33 for up to 15-second clips.
- [ ] Skip missing clips.
- [ ] Restore prior queue, position and play state on exit unless a new user action took over.
- [ ] Verify sparse years and annual poster sharing.
- [ ] Rerun `scripts/kit-test.sh --filter YearHighlightsTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Add the annual Replay experience`. Record the outcome against T34 in the checklist.

<a id="t45"></a>

### T45 — Back up to Google Drive

**Upstream** — [DriveBackup.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/backup/DriveBackup.kt) · [DriveDevicesScreen.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/screens/DriveDevicesScreen.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Replay/ReplayBackup.swift`
- `App/BitChord/Features/Settings/SettingsScreen+StartExport.swift`
- `BitChordKit/Sources/BitChordCore/Infrastructure/KeychainStore.swift`

**Proposed file** — `BitChordKit/Sources/Replay/BackupRestorePolicy.swift`

**Test** — `BitChordKit/Tests/ReplayTests/BackupRestorePolicyTests.swift`

**Interface** — `BackupRestorePolicy.mayReplace(validated: Bool, confirmed: Bool) -> Bool`

Round-trip the manual JSON flow before introducing the remote adapter. Restore into a temporary store and compare exported contents after cancellation.

- [ ] Add the following case to `BackupRestorePolicyTests`. Add a second case to verify the following behavior. Corrupt archives cannot replace local state.

```swift
func testCancelBeforeReplace() {
    XCTAssertEqual(BackupRestorePolicy.mayReplace(validated: true, confirmed: false), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter BackupRestorePolicyTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Reuse the versioned JSON payload, exclude secrets and stage a validated rollback copy.
- [ ] Add consent, device selection, frequency, cellular rules, progress, disconnect and revoke handling.
- [ ] Test mock Drive and corrupt backups first.
- [ ] Require approved app-folder access before promising cross-platform restore.
- [ ] Rerun `scripts/kit-test.sh --filter BackupRestorePolicyTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Back up to Google Drive`. Record the outcome against T45 in the checklist.

<a id="t46"></a>

### T46 — Merge Replay across devices

**Upstream** — [ReplaySync.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/backup/ReplaySync.kt) · [PeerListening.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/stats/PeerListening.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Replay/ReplayStore.swift`
- `BitChordKit/Sources/Replay/ReplayListeningStats.swift`
- `BitChordKit/Sources/Replay/ReplayBackup.swift`

**Proposed file** — `BitChordKit/Sources/Replay/DeviceListening.swift`

**Test** — `BitChordKit/Tests/ReplayTests/DeviceListeningTests.swift`

**Interface** — `DeviceListening.mergedMinutes(local: Int, oldPeer: Int, latestPeer: Int) -> Int`

Depends on T45. Record original owner, restore as that device, then sync the previous owner. Verify independent partitions and no resurrection of a removed peer.

- [ ] Add the following case to `DeviceListeningTests`. Add a second case to verify the following behavior. Restoring on another phone avoids double counting.

```swift
func testSecondSyncIsIdempotent() {
    XCTAssertEqual(DeviceListening.mergedMinutes(local: 20, oldPeer: 10, latestPeer: 10), 30)
}
```

- [ ] Run `scripts/kit-test.sh --filter DeviceListeningTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] After task 45, keep per-device contributions and replace matching snapshots instead of adding deltas twice.
- [ ] Upload only local listening.
- [ ] Check owner change on restore, fork stale installs and test deletion, interrupted sync and device rename.
- [ ] Rerun `scripts/kit-test.sh --filter DeviceListeningTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Merge Replay across devices`. Record the outcome against T46 in the checklist.
