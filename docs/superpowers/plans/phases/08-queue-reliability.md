# Phase 08 · Queue reliability

[Previous](07-durable-downloads.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](09-playlist-editing.md)

## Before starting

Use a 10,000-entry fixture with duplicates. Record timing and memory before changing the queue.

## First update

Measure T15 and decide whether to adopt a bounded player window. Document the occurrence identity either way.

## Follow-up changes

Exercise delayed pagination before autoplay. Add latest-action undo only after the occurrence and continuation behavior is stable.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T15 · Bound the active queue](../2026-12-12-queue-and-playlists.md#t15)

`scripts/kit-test.sh --filter QueueWindowPlanTests`

### [T16 · Verify playlist continuation during playback](../2026-12-12-queue-and-playlists.md#t16)

`scripts/kit-test.sh --filter QueueContinuationTests`

### [T23 · Undo queue edits](../2026-12-12-queue-and-playlists.md#t23)

`scripts/kit-test.sh --filter QueueUndoTests`

## Phase acceptance

Play Next across a page boundary, undo the second duplicate and restart. Confirm exact occurrence, queue tier and playback position. Run V2.

**If blocked** — If windowing regresses playback, retain the current queue and run T16 against it.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
