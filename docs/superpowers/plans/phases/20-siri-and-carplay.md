# Phase 20 · Siri and CarPlay

[Previous](19-discord-and-invite-delivery.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](21-receiver-and-watch-feasibility.md)

## Before starting

Begin simulator and parser checks immediately. Verify signed Siri and CarPlay capabilities separately.

## First update

Exercise bare resume, free-text matching and no-match behavior with existing intent tests.

## Follow-up changes

Verify actual Siri delivery and reuse it for in-car search. Check CarPlay overflow, reconnect and account changes.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T07 · Voice "play X"](../2026-12-12-system-surfaces.md#t07)

`scripts/sim-test.sh -only-testing:BitChordTests/VoicePlayTests`

### [T06 · Car integration](../2026-12-12-system-surfaces.md#t06)

`scripts/sim-test.sh -only-testing:BitChordTests/CarIntegrationTests`

## Phase acceptance

Record the simulator result separately from a stationary head-unit test. Verify all six folders and no obsolete account rows.

**If blocked** — Leave missing grants open and preserve default builds without new entitlements.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
