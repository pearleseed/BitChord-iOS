# Queue and playlists Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Keep long queues responsive and edits reversible.

**Architecture** — Preserve canonical occurrence identity across pagination, persistence and visible queue edits. Keep YouTube playlist edits independent of display sorting.

**Tech Stack** — Swift 5 language mode, SwiftUI, BitChordKit and XCTest.

**Spec** — [PORTING.md](../../PORTING.md) and the [execution order and evidence rules](2026-12-12-feature-checklist.md). Links below pin the upstream implementation and test cases.

## Global Constraints

- iOS 17+ and macOS 14 for BitChordKit. Follow [CONTRIBUTING.md](../../../CONTRIBUTING.md).
- XCTest only. Keep default tests offline, inject storage, clock and network dependencies, and keep credentials in Keychain.
- Preserve module boundaries. Put UI and platform adapters in the app. Localize new copy and port relevant Kotlin tests.
- The contracts below are proposed XCTest examples. For investigations, characterize the existing path first. Reuse equivalent APIs and skip new abstractions if evidence shows no change is needed.

## Review Focus

- T15 — A repeat cycle keeps duplicate occurrences distinct.
- T16 — Stale pages cannot replace a changed album.
- T23 — Undo expires when a party takes over.
- T25 — Partial server saves trigger refetch.
- T24 — Mixed destinations expose partial success.

---

<a id="t15"></a>

### T15 — Bound the active queue

**Upstream** — [BoundedQueuePlannerTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/playback/BoundedQueuePlannerTest.kt) · [QueueWindowTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmTest/kotlin/com/music/bitchord/playback/QueueWindowTest.kt) · [BoundedQueueEditsTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/playback/BoundedQueueEditsTest.kt)

**Files to inspect and update**

- `BitChordKit/Sources/PlaybackQueue/PlaybackQueueController+SetItems.swift`
- `BitChordKit/Sources/PlaybackQueue/PlaybackQueueState.swift`
- `BitChordKit/Sources/PlaybackQueue/LastPlayed.swift`
- `BitChordKit/Sources/PlaybackQueue/QueueHistory.swift`

**Proposed file** — `BitChordKit/Sources/PlaybackQueue/QueueWindowPlan.swift`

**Test** — `BitChordKit/Tests/PlaybackQueueTests/QueueWindowPlanTests.swift`

**Interface** — `QueueWindowPlan.contextRange(count: Int, selected: Int) -> Range<Int>`

Benchmark first. A bounded range alone is insufficient. Verify a restart at the second duplicate and compare the pre-change measurements before adopting the window.

- [ ] Add the following case to `QueueWindowPlanTests`. Add a second case to verify the following behavior. A repeat cycle keeps duplicate occurrences distinct.

```swift
func testMiddleOfLargeAlbum() {
    XCTAssertEqual(QueueWindowPlan.contextRange(count: 10000, selected: 5000), 4975..<5026)
}
```

- [ ] Run `scripts/kit-test.sh --filter QueueWindowPlanTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Measure a release build with 10,000 rows, including duplicate IDs and shuffle.
- [ ] Compare 10 runs for peak memory, first audio and edit time.
- [ ] Retain canonical entries and repeat cycle separately.
- [ ] Refill below 12 to 25 ahead, keep 25 history, and preserve manual and autoplay tiers.
- [ ] Migrate old snapshots and compare again.
- [ ] Rerun `scripts/kit-test.sh --filter QueueWindowPlanTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Bound the active queue`. Record the outcome against T15 in the checklist.

<a id="t16"></a>

### T16 — Verify playlist continuation during playback

**Upstream** — [PlaylistContinuationTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmTest/kotlin/com/music/bitchord/data/innertube/PlaylistContinuationTest.kt) · [BoundedQueuePlannerTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/playback/BoundedQueuePlannerTest.kt)

**Files to inspect and update**

- `BitChordKit/Sources/InnerTube/YTMusicRepository+Account.swift`
- `App/BitChord/Features/Collections/AlbumPlaylistScreen.swift`
- `BitChordKit/Sources/PlaybackQueue/PlaybackQueueController+LoadAutoplayForCurrentTrack.swift`

**Proposed file** — `BitChordKit/Sources/PlaybackQueue/QueueContinuation.swift`

**Test** — `BitChordKit/Tests/PlaybackQueueTests/QueueContinuationTests.swift`

**Interface** — `QueueContinuation.mayStartRadio(hasManual: Bool, pendingPage: Bool, exhausted: Bool) -> Bool`

Run after T15 or against the current queue if windowing was deferred. Exercise failure and retry with a delayed fake page loader.

- [ ] Add the following case to `QueueContinuationTests`. Add a second case to verify the following behavior. Stale pages cannot replace a changed album.

```swift
func testPageBeforeRadio() {
    XCTAssertEqual(QueueContinuation.mayStartRadio(hasManual: false, pendingPage: true, exhausted: false), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter QueueContinuationTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Hold page two while inserting Play Next.
- [ ] Consume manual items first, append the page once and request radio only on confirmed exhaustion.
- [ ] Reject repeated tokens, stale album generations and failed-page exhaustion.
- [ ] Exercise repeat-all at the boundary.
- [ ] Rerun `scripts/kit-test.sh --filter QueueContinuationTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Verify playlist continuation during playback`. Record the outcome against T16 in the checklist.

<a id="t23"></a>

### T23 — Undo queue edits

**Upstream** — [QueueScreenUndo.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/QueueScreenUndo.kt) · [QueueKeyUniquenessTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/sharedUi/src/jvmTest/kotlin/com/music/bitchord/ui/player/QueueKeyUniquenessTest.kt)

**Files to inspect and update**

- `App/BitChord/Features/NowPlaying/QueuePanel.swift`
- `BitChordKit/Sources/PlaybackQueue/QueueCoordinator.swift`
- `BitChordKit/Sources/PlaybackQueue/PlaybackQueueController+SetItems.swift`

**Proposed file** — `BitChordKit/Sources/PlaybackQueue/QueueUndo.swift`

**Test** — `BitChordKit/Tests/PlaybackQueueTests/QueueUndoTests.swift`

**Interface** — `QueueUndo.restore(current: [String], removed: String, at: Int) -> [String]`

Test revisions as well as entry IDs. An undo token can be consumed once and must be scoped to the personal queue.

- [ ] Add the following case to `QueueUndoTests`. Add a second case to verify the following behavior. Undo expires when a party takes over.

```swift
func testDuplicateOccurrence() {
    XCTAssertEqual(QueueUndo.restore(current: ["a1","b"], removed: "a2", at: 1), ["a1","a2","b"])
}
```

- [ ] Run `scripts/kit-test.sh --filter QueueUndoTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Use occurrence IDs, not video IDs.
- [ ] Capture ordered pre-edit positions and tier for one latest token covering remove, bulk and Clear.
- [ ] Invalidate on replacement, party entry or reuse.
- [ ] Check that the active deck never restarts.
- [ ] Rerun `scripts/kit-test.sh --filter QueueUndoTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Undo queue edits`. Record the outcome against T23 in the checklist.

<a id="t25"></a>

### T25 — Save playlist order to YouTube Music

**Upstream** — [PlaylistOrderTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/commonTest/kotlin/com/music/bitchord/data/model/PlaylistOrderTest.kt) · [ReorderPlaylistPage.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/components/ReorderPlaylistPage.kt) · [YtMusicRepository.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmSharedMain/kotlin/com/music/bitchord/data/YtMusicRepository.kt)

**Files to inspect and update**

- `BitChordKit/Sources/InnerTube/YTMusicRepository+Account.swift`
- `BitChordKit/Sources/InnerTube/InnerTubeClient+Endpoints.swift`
- `App/BitChord/Features/Collections/AlbumPlaylistScreen.swift`
- `App/BitChord/Features/Collections/CollectionsStore.swift`

**Proposed file** — `BitChordKit/Sources/InnerTube/PlaylistMoves.swift`

**Test** — `BitChordKit/Tests/InnerTubeTests/PlaylistMovesTests.swift`

**Interface** — `PlaylistMoves.moveCount(original: [String], desired: [String]) -> Int`

- [ ] Add the following case to `PlaylistMovesTests`. Add a second case to verify the following behavior. Partial server saves trigger refetch.

```swift
func testSameOrder() {
    XCTAssertEqual(PlaylistMoves.moveCount(original: ["a1","b","a2"], desired: ["a1","b","a2"]), 0)
}
```

- [ ] Run `scripts/kit-test.sh --filter PlaylistMovesTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Load every owned entry with set ID before editing.
- [ ] Keep display sort separate.
- [ ] Compute moves around a longest stable subsequence, send sequentially and refetch on partial failure.
- [ ] Port move-to-end and reversed duplicate cases.
- [ ] Disable Save if owner or revision changed.
- [ ] Rerun `scripts/kit-test.sh --filter PlaylistMovesTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Save playlist order to YouTube Music`. Record the outcome against T25 in the checklist.

<a id="t24"></a>

### T24 — Select and save queued tracks

**Upstream** — [QueuePlaylistPicker.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/components/QueuePlaylistPicker.kt) · [QueueScreenUndo.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/QueueScreenUndo.kt)

**Files to inspect and update**

- `App/BitChord/Features/NowPlaying/QueuePanel.swift`
- `App/BitChord/Features/Collections/PlaylistPickerSheet.swift`
- `App/BitChord/Features/Collections/CollectionsStore+AddToPlaylists.swift`

**Proposed file** — `App/BitChord/Features/NowPlaying/QueueSelection.swift`

**Test** — `App/BitChordTests/Collections/QueueSelectionTests.swift`

**Interface** — `QueueSelection.orderedSelection(queue: [String], checked: [String]) -> [String]`

Use T23 occurrence identity and T26 local lists. Confirm that a partial save reports counts separately for local and online destinations.

- [ ] Add the following case to `QueueSelectionTests`. Add a second case to verify the following behavior. Mixed destinations expose partial success.

```swift
func testMixedDestinations() {
    XCTAssertEqual(QueueSelection.orderedSelection(queue: ["a","local","b"], checked: ["b","a"]), ["a","b"])
}
```

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/QueueSelectionTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Add selection mode with occurrence IDs.
- [ ] Partition by eligible destination, retain queue order and pass supported rows to the existing picker.
- [ ] Show added, skipped and failed counts.
- [ ] Cancellation leaves storage untouched.
- [ ] Add local destinations after task 26.
- [ ] Rerun `scripts/sim-test.sh -only-testing:BitChordTests/QueueSelectionTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Select and save queued tracks`. Record the outcome against T24 in the checklist.
