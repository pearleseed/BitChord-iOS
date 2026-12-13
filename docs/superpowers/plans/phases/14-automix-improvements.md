# Phase 14 · Automix improvements

[Previous](13-lyrics-and-sharing.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](15-highlights-and-annual-replay.md)

## Before starting

Record the DSP-only baseline and bundled Core ML configuration separately. Use the same device, route and recordings.

## First update

Compare loop transitions with crossfade and document whether loop rendering is worth shipping.

## Follow-up changes

Expose handoff progress and optional artwork transitions against the current engine. Evaluate model delivery separately using measured size and cold-start cost.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T38 · Evaluate beat-loop transitions](../2026-12-12-playback-and-lyrics.md#t38)

`scripts/kit-test.sh --filter BeatLoopPolicyTests`

### [T39 · Show and control Automix transitions](../2026-12-12-playback-and-lyrics.md#t39)

`scripts/sim-test.sh -only-testing:BitChordTests/MixPresentationTests`

### [T40 · Evaluate on-demand analysis models](../2026-12-12-playback-and-lyrics.md#t40)

`scripts/kit-test.sh --filter AnalysisModelPolicyTests`

## Phase acceptance

Check skips, interruptions, spoken tracks, CPU and underruns. Exercise missing or corrupt models and reduced motion. Run V4.

**If blocked** — Retain plain crossfade and existing bundled models unless the experiment demonstrates a benefit.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
