# Phase 16 · Backup and Replay sync

[Previous](15-highlights-and-annual-replay.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](17-files-and-formats.md)

## Before starting

Start with a mock Drive adapter and disposable JSON. Live compatibility requires project and app-folder access.

## First update

Validate a backup, cancel a restore and prove the original store remains unchanged.

## Follow-up changes

Add device selection and scheduling. Once T45 snapshots are stable, merge independent Replay contributions by device.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T45 · Back up to Google Drive](../2026-12-12-replay-and-backup.md#t45)

`scripts/kit-test.sh --filter BackupRestorePolicyTests`

### [T46 · Merge Replay across devices](../2026-12-12-replay-and-backup.md#t46)

`scripts/kit-test.sh --filter DeviceListeningTests`

## Phase acceptance

Sync two installations twice, restore as a previously owned device and reconnect the previous owner. Confirm totals remain stable and secrets never export. Run V6.

**If blocked** — Preserve manual JSON import and export. Do not overwrite local data on invalid or revoked access.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
