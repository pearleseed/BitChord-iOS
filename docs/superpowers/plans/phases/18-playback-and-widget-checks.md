# Phase 18 · Playback and widget checks

[Previous](17-files-and-formats.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](19-discord-and-invite-delivery.md)

## Before starting

Start alongside Phase 01. Use a signed phone, headphones, an AirPlay route and a widget-capable installation.

## First update

Verify lock-screen and headset transport with two tracks and one interruption.

## Follow-up changes

Check physical route switching while paused and playing. Check both widget sizes with cold and suspended app states.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T01 · Background playback and lock-screen controls](../2026-12-12-system-surfaces.md#t01)

`scripts/sim-test.sh -only-testing:PlaybackTests/RemoteCommandTests -only-testing:PlaybackTests/AudioSessionEventTests -only-testing:PlaybackTests/NowPlayingInfoTests`

### [T02 · Audio output picker](../2026-12-12-system-surfaces.md#t02)

`scripts/sim-test.sh -only-testing:BitChordTests/AudioOutputPickerTests`

### [T05 · Home-screen widgets](../2026-12-12-system-surfaces.md#t05)

`scripts/sim-test.sh -only-testing:BitChordTests/HomeScreenWidgetTests -only-testing:BitChordTests/WidgetSnapshotTests`

## Phase acceptance

Record each result independently. Ensure a single command advances once, pause survives disconnect and delayed artwork cannot replace the current cover.

**If blocked** — Keep absent hardware checks open. Exercise app-side handlers separately.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
