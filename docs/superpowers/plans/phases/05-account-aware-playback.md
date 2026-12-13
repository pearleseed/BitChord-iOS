# Phase 05 · Account-aware playback

[Previous](04-profile-isolation-and-listening.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](06-source-quality-and-search.md)

## Before starting

Confirm T14 before multi-profile playback. Use fixtures for uploaded and catalogue copies of the same title.

## First update

Recognize a private upload and resolve it only under its owner.

## Follow-up changes

Add a separate Premium preference. Respect account eligibility, the connection ceiling and actual decoder support.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T17 · Respect private uploads](../2026-12-12-accounts-and-listening.md#t17)

`scripts/kit-test.sh --filter PrivateUploadIndexTests`

### [T18 · Make Premium audio an explicit choice](../2026-12-12-accounts-and-listening.md#t18)

`scripts/kit-test.sh --filter PremiumAudioPolicyTests`

## Phase acceptance

Switch accounts after resolving an upload. Verify no cached private URL is reused. Reject an unavailable Premium format and confirm fallback and Stats. Run V1.

**If blocked** — Keep the standard stream for unsupported Premium formats. Never substitute a public recording for an inaccessible upload.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
