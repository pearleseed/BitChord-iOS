# Phase 01 · Party privacy

[All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](02-add-on-restrictions.md)

## Before starting

Start here. Use a disposable legacy membership and two test server URLs.

## First update

Migrate one saved token into Keychain and test relaunch, failed migration and leave.

## Follow-up changes

Derive server-specific IDs for create, join, fallback and invite switches. Preserve the nickname and avatar disclosure.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T09 · Protect party credentials](../2026-12-12-identity-and-sources.md#t09)

`scripts/kit-test.sh --filter PartyMembershipVaultTests`

### [T08 · Scope Listen Together identities to the destination](../2026-12-12-identity-and-sources.md#t08)

`scripts/kit-test.sh --filter PartyPseudonymTests`

## Phase acceptance

Compare captured requests to both servers. Rejoin the first after relaunch, then leave and confirm the token is gone. Run V5 with a second client.

**If blocked** — If secure storage fails, keep migration recoverable and prevent raw identity submission.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
