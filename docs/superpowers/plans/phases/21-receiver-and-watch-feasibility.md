# Phase 21 · Receiver and watch feasibility

[Previous](20-siri-and-carplay.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md)

## Before starting

Use T02 as the routing reference for T49 and T05 snapshots for T50. These are independent experiments.

## First update

Prototype a fake receiver that accepts only compatible, shareable streams.

## Follow-up changes

Exercise local resume after disconnect. Separately simulate watch snapshots and repeated transport commands.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T49 · Evaluate Google Cast alongside AirPlay](../2026-12-12-connected-devices.md#t49)

`scripts/sim-test.sh -only-testing:BitChordTests/ReceiverEligibilityTests`

### [T50 · Explore a watchOS companion](../2026-12-12-connected-devices.md#t50)

`scripts/sim-test.sh -only-testing:BitChordTests/CompanionSnapshotTests`

## Phase acceptance

Record two independent go or no-go decisions with device evidence, dependency costs and unresolved signing needs.

**If blocked** — Do not add a production SDK, target or enabled feature on the strength of a simulated result alone.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
