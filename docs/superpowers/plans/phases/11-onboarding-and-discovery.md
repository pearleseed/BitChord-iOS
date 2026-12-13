# Phase 11 · Onboarding and discovery

[Previous](10-spotify-playlists.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](12-song-details-and-player-layout.md)

## Before starting

Independent UI work. Use clean-install, upgrade and signed-out fixtures.

## First update

Add Edit to recent text searches. Ship skippable first launch separately, preserving pending links.

## Follow-up changes

Add Home visibility preferences and a Mixes destination with named, personal and mood groups.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T44 · Improve first launch and recent searches](../2026-12-12-discovery.md#t44)

`scripts/sim-test.sh -only-testing:BitChordTests/FirstLaunchPolicyTests`

### [T31 · Add a Mixes destination and personalized Home controls](../2026-12-12-discovery.md#t31)

`scripts/sim-test.sh -only-testing:BitChordTests/HomeVisibilityTests`

## Phase acceptance

Skip login, reopen a shared link and switch profile. Verify hidden video shelves disappear only from Home and search still finds videos. Run V2.

**If blocked** — Keep existing installs on the current launch path and preserve all Home defaults.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
