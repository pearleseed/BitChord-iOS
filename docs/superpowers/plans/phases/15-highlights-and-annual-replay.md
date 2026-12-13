# Phase 15 · Highlights and annual Replay

[Previous](14-automix-improvements.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](16-backup-and-replay-sync.md)

## Before starting

Use fixed listening years with sparse entries and a local midnight boundary.

## First update

Show a highlight shortcut only when replay or lyric timing gives a reliable position.

## Follow-up changes

Reuse that position for short clips, added annual slides and a shareable year summary.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T33 · Jump to the highlight](../2026-12-12-replay-and-backup.md#t33)

`scripts/kit-test.sh --filter HighlightLocatorTests`

### [T34 · Add the annual Replay experience](../2026-12-12-replay-and-backup.md#t34)

`scripts/kit-test.sh --filter YearHighlightsTests`

## Phase acceptance

Play the last seconds of a short clip, interrupt a story and issue a new playback command. Ensure the old queue never replaces the new choice. Run V6.

**If blocked** — Fall back to existing silent cards and static posters for missing or ineligible clips.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
