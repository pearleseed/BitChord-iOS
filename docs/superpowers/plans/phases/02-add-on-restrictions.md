# Phase 02 · Add-on restrictions

[Previous](01-party-privacy.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](03-quick-player-and-library-updates.md)

## Before starting

Independent of party work. Use a local manifest and a transport that counts requests.

## First update

Honor a streaming-only manifest for a single download first, then playlists and retries.

## Follow-up changes

Apply output eligibility before probes and transfers. Explain authorization failures and fall back to a public source.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T10 · Enforce add-on download permissions](../2026-12-12-identity-and-sources.md#t10)

`scripts/kit-test.sh --filter AddonPermissionsTests`

### [T11 · Respect output restrictions](../2026-12-12-identity-and-sources.md#t11)

`scripts/kit-test.sh --filter AddonRoutePolicyTests`

### [T12 · Detect add-ons requiring authentication](../2026-12-12-identity-and-sources.md#t12)

`scripts/kit-test.sh --filter AddonAccessTests`

## Phase acceptance

Refresh a manifest while work is queued, change routes and retry. Denied providers receive no prohibited request and eligible sources still play.

**If blocked** — Provider approval affects protected access only. Keep unapproved sources unavailable.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
