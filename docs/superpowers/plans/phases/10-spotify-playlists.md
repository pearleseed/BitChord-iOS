# Phase 10 · Spotify playlists

[Previous](09-playlist-editing.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](11-onboarding-and-discovery.md)

## Before starting

Public import can start with recorded pages. Connected browsing requires T29, T14 and approved access.

## First update

Preview a public playlist with ambiguous matches and save confirmed catalogue references locally.

## Follow-up changes

Add the owned-playlist destination, then connected Liked Songs and playlist browsing with separate authorization.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T29 · Import public Spotify playlists](../2026-12-12-discovery.md#t29)

`scripts/kit-test.sh --filter SpotifyImportTests`

### [T30 · Browse a connected Spotify library](../2026-12-12-discovery.md#t30)

`scripts/sim-test.sh -only-testing:BitChordTests/SpotifyLibrarySessionTests`

## Phase acceptance

Import a paginated list with unmatched songs. Disconnect during a page load and confirm imports remain while private data disappears.

**If blocked** — Keep public import independent of account authorization and Canvas cookies.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
