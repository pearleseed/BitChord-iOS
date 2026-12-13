# Phase 04 · Profile isolation and listening

[Previous](03-quick-player-and-library-updates.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](05-account-aware-playback.md)

## Before starting

Start with two profiles and a controlled interruption during an account switch.

## First update

Prove that relaunch picks a coherent profile before writing a recovery journal.

## Follow-up changes

Scope completed scrobbles to that account and retry offline submissions. Add history removal as a separate change with failure recovery.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T14 · Verify interrupted account changes](../2026-12-12-accounts-and-listening.md#t14)

`scripts/kit-test.sh --filter ProfileRecoveryTests`

### [T13 · Retry completed scrobbles](../2026-12-12-accounts-and-listening.md#t13)

`scripts/kit-test.sh --filter ScrobbleOutboxTests`

### [T27 · Remove an item from listening history](../2026-12-12-accounts-and-listening.md#t27)

`scripts/kit-test.sh --filter HistoryRemovalTests`

## Phase acceptance

Switch profiles with a queued listen and a pending deletion. Check no cross-account writes, no duplicated successful listen and correct history after refresh. Run V3 and V5.

**If blocked** — If identity is ambiguous, pause pending submissions until the original profile returns.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
