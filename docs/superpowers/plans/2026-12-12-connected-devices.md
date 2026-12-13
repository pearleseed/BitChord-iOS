# Connected devices Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Decide whether Cast and a watch companion justify separate shipping work.

**Architecture** — Use fake peers before committing to a library or target. Separate transferable metadata from actual media and credentials.

**Tech Stack** — Swift 5 language mode, SwiftUI, BitChordKit and XCTest.

**Spec** — [PORTING.md](../../PORTING.md) and the [execution order and evidence rules](2026-12-12-feature-checklist.md). Links below pin the upstream implementation and test cases.

## Global Constraints

- iOS 17+ and macOS 14 for BitChordKit. Follow [CONTRIBUTING.md](../../../CONTRIBUTING.md).
- XCTest only. Keep default tests offline, inject storage, clock and network dependencies, and keep credentials in Keychain.
- Preserve module boundaries. Put UI and platform adapters in the app. Localize new copy and port relevant Kotlin tests.
- The contracts below are proposed XCTest examples. For investigations, characterize the existing path first. Reuse equivalent APIs and skip new abstractions if evidence shows no change is needed.

## Review Focus

- T49 — Local URLs stay on the phone.
- T49 — Discovery cancellation preserves the current output.
- T49 — Receiver loss resumes one deck only.
- T50 — Late packets cannot replace newer artwork.
- T50 — A duplicate command cannot skip twice.

---

<a id="t49"></a>

### T49 — Evaluate Google Cast alongside AirPlay

**Upstream** — [CastController.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/cast/CastController.kt) · [CastPlayback.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/cast/CastPlayback.kt)

**Files to inspect and update**

- `App/BitChord/Features/NowPlaying/AudioOutputSheet.swift`
- `App/BitChord/Services/PlayerController.swift`
- `App/BitChord/Services/PlaybackSourceFactory.swift`

**Proposed file** — `App/BitChord/Features/NowPlaying/ReceiverEligibility.swift`

**Test** — `App/BitChordTests/NowPlaying/ReceiverEligibilityTests.swift`

**Interface** — `ReceiverEligibility.sendable(local: Bool, requiresHeaders: Bool) -> Bool`

Use T02 as the control. A fake receiver result can close the experiment only. Record hardware availability and any SDK decision separately.

- [ ] Add the following case to `ReceiverEligibilityTests`. Add a second case to verify the following behavior. Local URLs stay on the phone. Discovery cancellation preserves the current output. Receiver loss resumes one deck only.

```swift
func testLocalContent() {
    XCTAssertEqual(ReceiverEligibility.sendable(local: true, requiresHeaders: false), false)
}
```

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/ReceiverEligibilityTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Prototype behind a disabled option with a fake receiver first.
- [ ] Allow only explicitly compatible public streams.
- [ ] Reject local, credentialed and unsupported items.
- [ ] Verify discovery cancellation, seek, queue transition, disconnect and single-deck resume on a real receiver before adopting a dependency.
- [ ] Rerun `scripts/sim-test.sh -only-testing:BitChordTests/ReceiverEligibilityTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Evaluate Google Cast alongside AirPlay`. Record the outcome against T49 in the checklist.

<a id="t50"></a>

### T50 — Explore a watchOS companion

**Upstream** — [WearBridge.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/wear/WearBridge.kt) · [WatchOutputState.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/wear/WatchOutputState.kt)

**Files to inspect and update**

- `App/BitChord/Intents/SystemIntentHandler.swift`
- `App/Shared/NowPlayingSnapshot.swift`
- `App/Shared/WidgetArt.swift`

**Proposed file** — `App/BitChord/Intents/CompanionSnapshot.swift`

**Test** — `App/BitChordTests/System/CompanionSnapshotTests.swift`

**Interface** — `CompanionSnapshot.accept(sequence: Int, lastApplied: Int) -> Bool`

Use T05 snapshots as input. Deliver the same skip command twice and assert a single queue advance.

- [ ] Add the following case to `CompanionSnapshotTests`. Add a second case to verify the following behavior. Late packets cannot replace newer artwork. A duplicate command cannot skip twice.

```swift
func testStaleReconnect() {
    XCTAssertEqual(CompanionSnapshot.accept(sequence: 9, lastApplied: 10), false)
}
```

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/CompanionSnapshotTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Prototype a read-only paired snapshot and idempotent transport intents using a simulated peer, then validate artwork budget, stale reconnect and phone-only playback.
- [ ] Require a watch target and signing decision before distributing.
- [ ] Leave independent audio transfer outside this experiment.
- [ ] Rerun `scripts/sim-test.sh -only-testing:BitChordTests/CompanionSnapshotTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Explore a watchOS companion`. Record the outcome against T50 in the checklist.
