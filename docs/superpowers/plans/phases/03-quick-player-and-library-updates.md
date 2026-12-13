# Phase 03 · Quick player and library updates

[Previous](02-add-on-restrictions.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](04-profile-isolation-and-listening.md)

## Before starting

Independent. Pick any one preference as a small release while larger changes are in review.

## First update

Add the Offline Backup visibility toggle without touching cache contents.

## Follow-up changes

Add a Spotify Canvas off switch separately from priority. In a separate change, add the optional final 30-second sleep fade.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T28 · Make Offline Backup visibility configurable](../2026-12-12-offline-library.md#t28)

`scripts/sim-test.sh -only-testing:BitChordTests/OfflineBackupVisibilityTests`

### [T42 · Separate Spotify Canvas availability from priority](../2026-12-12-discovery.md#t42)

`scripts/kit-test.sh --filter CanvasEligibilityTests`

### [T37 · Offer a timed sleep fade](../2026-12-12-playback-and-lyrics.md#t37)

`scripts/kit-test.sh --filter TimedFadeTests`

## Phase acceptance

Restore old preferences, toggle each setting and relaunch. Verify no Spotify fetch when disabled and normal gain after cancelling a fade. Run the preferences portion of V6.

**If blocked** — Revert only the affected control and retain the previous default for missing keys.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
