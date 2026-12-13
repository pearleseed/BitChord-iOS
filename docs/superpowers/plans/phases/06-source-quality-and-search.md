# Phase 06 · Source quality and search

[Previous](05-account-aware-playback.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](07-durable-downloads.md)

## Before starting

Complete T10–T12 before enabling provider requests. Use slow and offline providers alongside YouTube.

## First update

Expose quality choices for one add-on, including recovery when a saved option disappears.

## Follow-up changes

Search eligible sources under Songs with configured ranking and independent deadlines. Carry the selected source into playback.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T22 · Choose quality per add-on](../2026-12-12-identity-and-sources.md#t22)

`scripts/kit-test.sh --filter AddonQualityChoiceTests`

### [T21 · Search enabled sources directly](../2026-12-12-identity-and-sources.md#t21)

`scripts/kit-test.sh --filter SourceSearchOrderTests`

## Phase acceptance

Change the query and network mid-search. Verify no stale rows, at most 12 results per provider and a four-second deadline per provider. Run V1 on catalogue results.

**If blocked** — Keep catalogue search available when every add-on times out.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
