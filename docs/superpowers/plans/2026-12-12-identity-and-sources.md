# Identity and sources Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Protect party membership and honor add-on policy before expanding discovery.

**Architecture** — Separate identity derivation and credential persistence from party transport. Resolve provider eligibility before scheduling any network work.

**Tech Stack** — Swift 5 language mode, SwiftUI, BitChordKit and XCTest.

**Spec** — [PORTING.md](../../PORTING.md) and the [execution order and evidence rules](2026-12-12-feature-checklist.md). Links below pin the upstream implementation and test cases.

## Global Constraints

- iOS 17+ and macOS 14 for BitChordKit. Follow [CONTRIBUTING.md](../../../CONTRIBUTING.md).
- XCTest only. Keep default tests offline, inject storage, clock and network dependencies, and keep credentials in Keychain.
- Preserve module boundaries. Put UI and platform adapters in the app. Localize new copy and port relevant Kotlin tests.
- The contracts below are proposed XCTest examples. For investigations, characterize the existing path first. Reuse equivalent APIs and skip new abstractions if evidence shows no change is needed.

## Review Focus

- T09 — A failed secure write leaves a recoverable migration.
- T08 — Equivalent host spellings agree while distinct servers remain isolated.
- T10 — Missing legacy flags retain defaults.
- T11 — Unknown routes never cause gated probes.
- T21 — Late providers cannot overwrite a newer query.

---

<a id="t09"></a>

### T09 — Protect party credentials

**Upstream** — [PartySecretStoreTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/data/listentogether/PartySecretStoreTest.kt) · [PartySecretStore.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/listentogether/PartySecretStore.kt)

**Files to inspect and update**

- `BitChordKit/Sources/ListenTogether/PartyServerStore+PartyServerStore.swift`
- `BitChordKit/Sources/ListenTogether/PartyClient.swift`
- `BitChordKit/Sources/BitChordCore/Infrastructure/KeychainStore.swift`

**Proposed file** — `BitChordKit/Sources/ListenTogether/PartyMembershipVault.swift`

**Test** — `BitChordKit/Tests/ListenTogetherTests/PartyMembershipVaultTests.swift`

**Interface** — `PartyMembershipVault.load(server: String, code: String) throws -> String?`

Inject CredentialStoring and InMemoryCredentialStore. Test server B before leaving A, reopen after leave and assert the old JSON field is absent after successful migration.

- [ ] Add the following case to `PartyMembershipVaultTests`. Add a second case to verify the following behavior. A failed secure write leaves a recoverable migration.

```swift
func testRelaunchAfterLeave() throws {
    XCTAssertEqual(try sut.load(server: "https://a.example", code: "ABC123"), nil)
}
```

- [ ] Run `scripts/kit-test.sh --filter PartyMembershipVaultTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Seed legacy JSON, migrate to a server and code scoped Keychain entry, read back before removing the old field.
- [ ] Never guess an ambiguous server.
- [ ] Clear on leave, kick and invalidation.
- [ ] Inject storage failure mid-migration.
- [ ] Rerun `scripts/kit-test.sh --filter PartyMembershipVaultTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Protect party credentials`. Record the outcome against T09 in the checklist.

<a id="t08"></a>

### T08 — Scope Listen Together identities to the destination

**Upstream** — [PartyPseudonymsTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/data/listentogether/PartyPseudonymsTest.kt) · [ListenTogether.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/listentogether/ListenTogether.kt)

**Files to inspect and update**

- `App/BitChord/Services/ListenTogetherBridge.swift`
- `BitChordKit/Sources/ListenTogether/PartyClient+Nickname.swift`
- `BitChordKit/Sources/ListenTogether/PartySessionState.swift`

**Proposed file** — `BitChordKit/Sources/ListenTogether/PartyPseudonym.swift`

**Test** — `BitChordKit/Tests/ListenTogetherTests/PartyPseudonymTests.swift`

**Interface** — `PartyPseudonym.derive(secret: String, server: String, subject: String) -> String`

Use CredentialStoring from T09. Compare /join, create and invite switch payloads against the upstream vector and confirm that changing only the server changes both identifiers.

- [ ] Add the following case to `PartyPseudonymTests`. Add a second case to verify the following behavior. Equivalent host spellings agree while distinct servers remain isolated.

```swift
func testServerScopedVector() {
    XCTAssertEqual(PartyPseudonym.derive(secret: "secret", server: "https://parties.example", subject: "user:a:profile"), "b2b8f7dd5b94cf2615d5854709a70a30")
}
```

- [ ] Run `scripts/kit-test.sh --filter PartyPseudonymTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Port versioned length framing and canonicalization.
- [ ] Resolve the actual destination before creating either ID, including fallback and transactional switches.
- [ ] Use a protected random installation key and refuse raw-ID fallback.
- [ ] Rerun `scripts/kit-test.sh --filter PartyPseudonymTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Scope Listen Together identities to the destination`. Record the outcome against T08 in the checklist.

<a id="t10"></a>

### T10 — Enforce add-on download permissions

**Upstream** — [AddonPolicyTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/AddonPolicyTest.kt) · [SourceRegistry.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/sources/SourceRegistry.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Sources/Addon/AddonModels.swift`
- `BitChordKit/Sources/Sources/SourceRegistry.swift`
- `BitChordKit/Sources/Downloads/DownloadManager+Route.swift`
- `App/BitChord/Features/Settings/SourcesScreen.swift`

**Proposed file** — `BitChordKit/Sources/Sources/AddonPermissions.swift`

**Test** — `BitChordKit/Tests/SourcesTests/AddonPermissionsTests.swift`

**Interface** — `AddonPermissions.permitsDownload(manifest: Data) -> Bool`

Read numeric, Boolean and string forms. Reopen the registry before testing a manifest refresh from allowed to denied.

- [ ] Add the following case to `AddonPermissionsTests`. Add a second case to verify the following behavior. Missing legacy flags retain defaults.

```swift
func testStreamingOnly() {
    XCTAssertEqual(AddonPermissions.permitsDownload(manifest: Data(#"{"allowDownloads":0}"#.utf8)), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter AddonPermissionsTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Persist normalized flags after manifest reads.
- [ ] Filter providers before single, pack, retry and direct download resolution.
- [ ] Preserve streaming and show the exclusion reason.
- [ ] Pin absent and malformed values to upstream defaults.
- [ ] Rerun `scripts/kit-test.sh --filter AddonPermissionsTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Enforce add-on download permissions`. Record the outcome against T10 in the checklist.

<a id="t11"></a>

### T11 — Respect output restrictions

**Upstream** — [AddonPolicyTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/AddonPolicyTest.kt) · [AudioOutputPolicyTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/playback/AudioOutputPolicyTest.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Sources/SourceRegistry.swift`
- `BitChordKit/Sources/Sources/SourceEnvironment.swift`
- `BitChordKit/Sources/Playback/System/AudioSessionEvents.swift`
- `BitChordKit/Sources/Sources/SourceResolver+Resolve.swift`

**Proposed file** — `BitChordKit/Sources/Sources/AddonRoutePolicy.swift`

**Test** — `BitChordKit/Tests/SourcesTests/AddonRoutePolicyTests.swift`

**Interface** — `AddonRoutePolicy.mayContact(requiresLossless: Bool, verifiedOutput: Bool?) -> Bool`

Build on T10. Assert a counting transport receives zero requests on unknown output, including health checks.

- [ ] Add the following case to `AddonRoutePolicyTests`. Add a second case to verify the following behavior. Unknown routes never cause gated probes.

```swift
func testUnknownOutput() {
    XCTAssertEqual(AddonRoutePolicy.mayContact(requiresLossless: true, verifiedOutput: nil), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter AddonRoutePolicyTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Use an optional Bool for observed eligibility.
- [ ] Cache checkValidLossless with permissions, filter before any probe, search or download, then rebuild eligibility after a route change.
- [ ] Never infer codec from the device name.
- [ ] Rerun `scripts/kit-test.sh --filter AddonRoutePolicyTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Respect output restrictions`. Record the outcome against T11 in the checklist.

<a id="t12"></a>

### T12 — Detect add-ons requiring authentication

**Upstream** — [AddonAuthTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/AddonAuthTest.kt) · [AddonTransportAuthTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/AddonTransportAuthTest.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Sources/Addon/AddonClient.swift`
- `BitChordKit/Sources/Sources/Addon/AddonModels.swift`
- `App/BitChord/Features/Settings/SourcesModel.swift`
- `App/BitChord/Features/Settings/SourcesScreen.swift`

**Proposed file** — `BitChordKit/Sources/Sources/AddonAccess.swift`

**Test** — `BitChordKit/Tests/SourcesTests/AddonAccessTests.swift`

**Interface** — `AddonAccess.canUse(requiresProof: Bool, authorized: Bool) -> Bool`

Build on T10. Stub public, accepted and denied responses. Inspect logs and redirects for credential exposure.

- [ ] Add the following case to `AddonAccessTests`. Cover the companion scenario below with a fixture.

```swift
func testDeniedWithoutProof() {
    XCTAssertEqual(AddonAccess.canUse(requiresProof: true, authorized: false), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter AddonAccessTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Keep advertised bitchordAuth separate from actual denial.
- [ ] Show unsupported authentication on denial, suppress repeated unauthorized attempts and continue with eligible providers.
- [ ] Keep public legacy access.
- [ ] Defer protected requests until the provider approves an iOS proof flow.
- [ ] Rerun `scripts/kit-test.sh --filter AddonAccessTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Detect add-ons requiring authentication`. Record the outcome against T12 in the checklist.

<a id="t22"></a>

### T22 — Choose quality per add-on

**Upstream** — [AddonPolicyTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/AddonPolicyTest.kt) · [SourceRegistry.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/sources/SourceRegistry.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Sources/Addon/AddonModels.swift`
- `App/BitChord/Features/Settings/SourcesScreen+AddonEditorSheet.swift`
- `BitChordKit/Sources/Sources/SourceRegistry.swift`
- `BitChordKit/Sources/Sources/Addon/AddonClient.swift`

**Proposed file** — `BitChordKit/Sources/Sources/AddonQualityChoice.swift`

**Test** — `BitChordKit/Tests/SourcesTests/AddonQualityChoiceTests.swift`

**Interface** — `AddonQualityChoice.selection(saved: String, offered: [String]) -> String?`

- [ ] Add the following case to `AddonQualityChoiceTests`. Cover the companion scenario below with a fixture.

```swift
func testRemovedOption() {
    XCTAssertEqual(AddonQualityChoice.selection(saved: "ultra", offered: ["high","low"]), "high")
}
```

- [ ] Run `scripts/kit-test.sh --filter AddonQualityChoiceTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Persist the offered labels and values per server.
- [ ] Apply a surviving value or first available option, omit on empty and enforce existing global limits after selection.
- [ ] Refresh editor without contacting a gated source.
- [ ] Rerun `scripts/kit-test.sh --filter AddonQualityChoiceTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Choose quality per add-on`. Record the outcome against T22 in the checklist.

<a id="t21"></a>

### T21 — Search enabled sources directly

**Upstream** — [MainViewModel.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/MainViewModel.kt) · [SearchPagingTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/SearchPagingTest.kt)

**Files to inspect and update**

- `App/BitChord/Features/Browse/SearchModel.swift`
- `BitChordKit/Sources/Sources/SourceRegistry.swift`
- `BitChordKit/Sources/Sources/MusicSource.swift`
- `BitChordKit/Sources/Sources/SourceResolver.swift`

**Proposed file** — `BitChordKit/Sources/Sources/SourceSearchOrder.swift`

**Test** — `BitChordKit/Tests/SourcesTests/SourceSearchOrderTests.swift`

**Interface** — `SourceSearchOrder.orderedIDs(ranked: [String], available: [String]) -> [String]`

After T10–T12 and T22, cap each source at 12 results and 4 seconds. Use a delayed response from the previous query as the cancellation fixture.

- [ ] Add the following case to `SourceSearchOrderTests`. Add a second case to verify the following behavior. Late providers cannot overwrite a newer query.

```swift
func testRankAroundYouTube() {
    XCTAssertEqual(SourceSearchOrder.orderedIDs(ranked: ["nas","youtube","slow"], available: ["youtube","nas"]), ["nas","youtube"])
}
```

- [ ] Run `scripts/kit-test.sh --filter SourceSearchOrderTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Fan out only submitted Songs queries to eligible sources with independent deadlines.
- [ ] Merge by configured rank, label provenance, discard stale generations and retain the selected source key through queueing.
- [ ] Paginate YouTube independently.
- [ ] Rerun `scripts/kit-test.sh --filter SourceSearchOrderTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Search enabled sources directly`. Record the outcome against T21 in the checklist.
