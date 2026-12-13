# Phase 09 · Playlist editing

[Previous](08-queue-reliability.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](10-spotify-playlists.md)

## Before starting

T26 and T25 are independent. T24 requires T23 and T26.

## First update

Create a local favorites list and one named playlist that survive an offline restart.

## Follow-up changes

Implement owned online playlist reordering separately. Then select queued rows and save them to compatible destinations.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T26 · Add offline playlists and local favorites](../2026-12-12-offline-library.md#t26)

`scripts/kit-test.sh --filter LocalPlaylistIndexTests`

### [T25 · Save playlist order to YouTube Music](../2026-12-12-queue-and-playlists.md#t25)

`scripts/kit-test.sh --filter PlaylistMovesTests`

### [T24 · Select and save queued tracks](../2026-12-12-queue-and-playlists.md#t24)

`scripts/sim-test.sh -only-testing:BitChordTests/QueueSelectionTests`

## Phase acceptance

Test a missing local file, a failed server move and mixed queue selection. Refetch the saved order and verify partial counts. Run V2 and V3.

**If blocked** — Keep local files intact on deletion. Reload authoritative order after a partial remote save.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
