# Phase 12 · Song details and player layout

[Previous](11-onboarding-and-discovery.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](13-lyrics-and-sharing.md)

## Before starting

Use partial metadata and the current player layout as the baseline.

## First update

Add read-only song facts with missing-field labels, credits and retry.

## Follow-up changes

Add artist artwork fallback. Deliver player choices in batches, starting with total time and lyric preview before layout and font options.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T32 · Add song information and credits](../2026-12-12-discovery.md#t32)

`scripts/kit-test.sh --filter SongFactsTests`

### [T43 · Enhance artist pages](../2026-12-12-discovery.md#t43)

`scripts/sim-test.sh -only-testing:BitChordTests/ArtistHeaderChoiceTests`

### [T41 · Add player presentation choices](../2026-12-12-discovery.md#t41)

`scripts/sim-test.sh -only-testing:BitChordTests/PlayerPreferencesTests`

## Phase acceptance

Rotate with large text, load a second artist before the first responds and verify offline fallback. Run V2 and the appearance checks in V6.

**If blocked** — Keep text labels and existing layouts usable without third-party artwork.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
