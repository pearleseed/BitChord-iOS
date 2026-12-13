# Phase 17 · Files and formats

[Previous](16-backup-and-replay-sync.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](18-playback-and-widget-checks.md)

## Before starting

Use permitted local samples. Apply T10 before exporting add-on downloads.

## First update

Make folder filtering configurable. Preserve existing behavior for individual Files picks.

## Follow-up changes

Add explicit single-file export. Separately test DSF, DFF and WebM/Opus decoding, seeking and metadata.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T47 · Improve file import and export](../2026-12-12-offline-library.md#t47)

`scripts/kit-test.sh --filter FileTransferPolicyTests`

### [T48 · Evaluate additional audio formats](../2026-12-12-offline-library.md#t48)

`scripts/kit-test.sh --filter FormatEligibilityTests`

## Phase acceptance

Try short recordings, duplicate filenames, cancellation and truncated files. Check exported tags and that unsupported items never enter playback. Run V4.

**If blocked** — Keep existing import types and skip unsupported formats until device evidence supports them.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
