# Phase 07 · Durable downloads

[Previous](06-source-quality-and-search.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](08-queue-reliability.md)

## Before starting

Exercise T20 immediately. Enable T19 after T20, T10–T12 and T14.

## First update

Reproduce interruption and recovery for a file and segmented download before changing transfer code.

## Follow-up changes

Offer separate opt-ins for liked tracks and saved playlists. Start with manual reconciliation, then foreground and scheduled refresh.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T20 · Verify recovery through real offline playback](../2026-12-12-offline-library.md#t20)

`scripts/kit-test.sh --filter DownloadRestartTests`

### [T19 · Keep downloaded playlists and likes current](../2026-12-12-offline-library.md#t19)

`scripts/kit-test.sh --filter SavedListSyncTests`

## Phase acceptance

Kill and restart a transfer, refresh two overlapping playlists twice and play offline. Verify one job per new track and no deletion on a failed page. Run V4.

**If blocked** — Disable automatic sync independently. Preserve completed files and valid resume data.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
