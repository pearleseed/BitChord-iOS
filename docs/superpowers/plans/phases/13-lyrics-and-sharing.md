# Phase 13 · Lyrics and sharing

[Previous](12-song-details-and-player-layout.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](14-automix-improvements.md)

## Before starting

Compare provider fixtures first. T35 can use existing timed lyrics even if T36 adds no provider.

## First update

Measure unique lyrics and timing coverage after redirects. Add a provider only if the comparison supports it.

## Follow-up changes

Build the selected-line timeline, render a silent clip, then enable permitted audio and optional artwork.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T36 · Improve lyrics coverage](../2026-12-12-playback-and-lyrics.md#t36)

`scripts/kit-test.sh --filter LyricsCoverageTests`

### [T35 · Export synced lyric videos](../2026-12-12-playback-and-lyrics.md#t35)

`scripts/kit-test.sh --filter LyricClipTimelineTests`

## Phase acceptance

Verify nonadjacent selections, untimed text, denied sharing and cancellation without leftover files. Run V4 and V6.

**If blocked** — Keep still-image sharing for eligible lyrics and deny all export for restricted content.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
