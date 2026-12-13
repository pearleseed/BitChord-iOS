# Phase 19 · Discord and invite delivery

[Previous](18-playback-and-widget-checks.md) · [All phases](../2026-12-12-feature-checklist.md#execution-order) · [Status](../../../PORTING.md) · [Next](20-siri-and-carplay.md)

## Before starting

Start independently with an authorized Discord account and a share-enabled install. Coordinate HTTPS association with the domain owner early.

## First update

Verify foreground Discord state and logout with a remote observer.

## Follow-up changes

Test the share inbox, refused launches and custom schemes. Enable HTTPS invites only with matching domain and signing configuration.

## Task plans and focused checks

Open each task for its source references, files and test cases. Run the focused check after each change. Confirm the expected tests actually ran.

### [T03 · Discord Rich Presence](../2026-12-12-system-surfaces.md#t03)

`scripts/sim-test.sh -only-testing:BitChordTests/DiscordPresenceScreenTests -only-testing:IntegrationsTests/DiscordGatewayPayloadTests -only-testing:IntegrationsTests/DiscordGatewayBackoffTests`

### [T04 · Deep links and sharing into the app](../2026-12-12-system-surfaces.md#t04)

`scripts/sim-test.sh -only-testing:BitChordTests/DeepLinkShareTests -only-testing:BitChordTests/DeepLinkRoutingTests`

## Phase acceptance

Confirm a stale gateway callback cannot restore status and each share opens once. Test invite fallback with and without the app installed. Run V5.

**If blocked** — Record unavailable live checks separately. Keep share and custom-scheme delivery usable.

Record each task result in [PORTING.md](../../../PORTING.md#verification). Use the [additional acceptance checks](../2026-12-12-feature-checklist.md#additional-acceptance-work-for-checked-features) and [regression commands](../2026-12-12-feature-checklist.md#verification-and-completion) for related behavior.
