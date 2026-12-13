# Discovery and personalization Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Improve first launch, browsing, metadata and playlist import.

**Architecture** — Keep provider parsing out of views and bind requests to the active profile. Reuse existing collection navigation and route confirmed imports through the appropriate store.

**Tech Stack** — Swift 5 language mode, SwiftUI, BitChordKit and XCTest.

**Spec** — [PORTING.md](../../PORTING.md) and the [execution order and evidence rules](2026-12-12-feature-checklist.md). Links below pin the upstream implementation and test cases.

## Global Constraints

- iOS 17+ and macOS 14 for BitChordKit. Follow [CONTRIBUTING.md](../../../CONTRIBUTING.md).
- XCTest only. Keep default tests offline, inject storage, clock and network dependencies, and keep credentials in Keychain.
- Preserve module boundaries. Put UI and platform adapters in the app. Localize new copy and port relevant Kotlin tests.
- The contracts below are proposed XCTest examples. For investigations, characterize the existing path first. Reuse equivalent APIs and skip new abstractions if evidence shows no change is needed.

## Review Focus

- T44 — Upgrades retain the current session.
- T31 — Hidden videos leave search intact.
- T32 — Missing counts differ from zero.
- T29 — Matching preserves input order despite timeouts.
- T30 — Disconnect discards in-flight pages.

---

<a id="t44"></a>

### T44 — Improve first launch and recent searches

**Upstream** — [OnboardingScreen.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/onboarding/OnboardingScreen.kt) · [SearchScreen.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/SearchScreen.kt)

**Files to inspect and update**

- `App/BitChord/App/RootView.swift`
- `App/BitChord/Features/Browse/SearchScreen.swift`
- `App/BitChord/Features/Browse/SearchModel.swift`
- `BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift`

**Proposed file** — `App/BitChord/Features/Browse/FirstLaunchPolicy.swift`

**Test** — `App/BitChordTests/Browse/FirstLaunchPolicyTests.swift`

**Interface** — `FirstLaunchPolicy.showSetup(completed: Bool, existingInstall: Bool) -> Bool`

- [ ] Add the following case to `FirstLaunchPolicyTests`. Add a second case to verify the following behavior. Upgrades retain the current session.

```swift
func testUpgradeKeepsSession() {
    XCTAssertEqual(FirstLaunchPolicy.showSetup(completed: false, existingInstall: true), false)
}
```

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/FirstLaunchPolicyTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Distinguish upgrade from clean install before setting completion.
- [ ] Offer optional display name and skippable login.
- [ ] Keep pending link delivery.
- [ ] Separately add Edit to recent text searches, focusing the field without submitting or altering the history until Search.
- [ ] Rerun `scripts/sim-test.sh -only-testing:BitChordTests/FirstLaunchPolicyTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Improve first launch and recent searches`. Record the outcome against T44 in the checklist.

<a id="t31"></a>

### T31 — Add a Mixes destination and personalized Home controls

**Upstream** — [MixesScreen.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/sharedUi/src/jvmSharedMain/kotlin/com/music/bitchord/ui/screens/MixesScreen.kt) · [TopPicks.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/commonMain/kotlin/com/music/bitchord/data/model/TopPicks.kt)

**Files to inspect and update**

- `App/BitChord/Features/Browse/HomeFeedModel.swift`
- `App/BitChord/Features/Browse/HomeScreen.swift`
- `App/BitChord/Features/Browse/HomeShelves.swift`
- `BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift`

**Proposed file** — `App/BitChord/Features/Browse/HomeVisibility.swift`

**Test** — `App/BitChordTests/Browse/HomeVisibilityTests.swift`

**Interface** — `HomeVisibility.displayIDs(ids: [String], videoIDs: [String], hideVideos: Bool) -> [String]`

- [ ] Add the following case to `HomeVisibilityTests`. Add a second case to verify the following behavior. Hidden videos leave search intact.

```swift
func testAllVideosHidden() {
    XCTAssertEqual(HomeVisibility.displayIDs(ids: ["v","s"], videoIDs: ["v"], hideVideos: true), ["s"])
}
```

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/HomeVisibilityTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Filter Home before rendering and remove empty shelves.
- [ ] Add independent toggles for recents, top picks, moods and videos.
- [ ] Route a Mixes page from Home with named, personal and mood groups.
- [ ] Reset on profile changes and preserve Search and signed-out fallback.
- [ ] Rerun `scripts/sim-test.sh -only-testing:BitChordTests/HomeVisibilityTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Add a Mixes destination and personalized Home controls`. Record the outcome against T31 in the checklist.

<a id="t32"></a>

### T32 — Add song information and credits

**Upstream** — [SongInfoRepository.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmSharedMain/kotlin/com/music/bitchord/data/SongInfoRepository.kt) · [SongInfoDialog.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/components/SongInfoDialog.kt)

**Files to inspect and update**

- `App/BitChord/Features/Collections/SongActionsSheet.swift`
- `BitChordKit/Sources/InnerTube/YTMusicRepository.swift`
- `BitChordKit/Sources/InnerTube/InnerTubeParser.swift`

**Proposed file** — `BitChordKit/Sources/InnerTube/SongFacts.swift`

**Test** — `BitChordKit/Tests/InnerTubeTests/SongFactsTests.swift`

**Interface** — `SongFacts.metricLabel(count: Int?, unavailable: String) -> String`

- [ ] Add the following case to `SongFactsTests`. Add a second case to verify the following behavior. Missing counts differ from zero.

```swift
func testMissingMetrics() {
    XCTAssertEqual(SongFacts.metricLabel(count: nil, unavailable: "—"), "—")
}
```

- [ ] Run `scripts/kit-test.sh --filter SongFactsTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Fetch on menu demand by video ID.
- [ ] Parse album, date, views, likes, comments and grouped role credits.
- [ ] Distinguish missing values from zero.
- [ ] Retry without replacing the queue and discard late replies on item change.
- [ ] Rerun `scripts/kit-test.sh --filter SongFactsTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Add song information and credits`. Record the outcome against T32 in the checklist.

<a id="t43"></a>

### T43 — Enhance artist pages

**Upstream** — [AppleArtistPhotos.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmSharedMain/kotlin/com/music/bitchord/data/AppleArtistPhotos.kt) · [ArtistSignatures.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/canvas/ArtistSignatures.kt) · [SignatureApiEditor.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/screens/SignatureApiEditor.kt)

**Files to inspect and update**

- `App/BitChord/Features/Collections/ArtistScreen.swift`
- `App/BitChord/Features/Settings/SettingsScreen.swift`
- `BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift`

**Proposed file** — `App/BitChord/Features/Collections/ArtistHeaderChoice.swift`

**Test** — `App/BitChordTests/Collections/ArtistHeaderChoiceTests.swift`

**Interface** — `ArtistHeaderChoice.artwork(logo: String?, signature: String?, optedIn: Bool) -> String?`

- [ ] Add the following case to `ArtistHeaderChoiceTests`. Cover the companion scenario below with a fixture.

```swift
func testLogoBeforeSignature() {
    XCTAssertEqual(ArtistHeaderChoice.artwork(logo: "logo", signature: "signature", optedIn: true), "logo")
}
```

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/ArtistHeaderChoiceTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Prefer existing catalogue photography and logo.
- [ ] Ask a user-configured service only if opted in and missing a logo.
- [ ] Cancel stale artist loads and preserve the readable artist name in offline, error and accessibility modes.
- [ ] Rerun `scripts/sim-test.sh -only-testing:BitChordTests/ArtistHeaderChoiceTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Enhance artist pages`. Record the outcome against T43 in the checklist.

<a id="t29"></a>

### T29 — Import public Spotify playlists

**Upstream** — [SpotifyImporter.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmSharedMain/kotlin/com/music/bitchord/data/spotify/SpotifyImporter.kt) · [SpotifyMatch.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/commonMain/kotlin/com/music/bitchord/data/model/SpotifyMatch.kt) · [LocalPlaylistStore.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/spotify/LocalPlaylistStore.kt)

**Files to inspect and update**

- `BitChordKit/Sources/InnerTube/YTMusicRepository.swift`
- `App/BitChord/Features/Collections/PlaylistPickerSheet.swift`
- `App/BitChord/Features/Collections/CollectionsService.swift`
- `App/BitChord/Features/Collections/LibraryScreen.swift`

**Proposed file** — `BitChordKit/Sources/InnerTube/SpotifyImport.swift`

**Test** — `BitChordKit/Tests/InnerTubeTests/SpotifyImportTests.swift`

**Interface** — `SpotifyImport.matchedIDs(inOrder: [String?]) -> [String]`

Use recorded public pages including a missing second page. Do not treat an external catalogue identifier as a downloaded file.

- [ ] Add the following case to `SpotifyImportTests`. Add a second case to verify the following behavior. Matching preserves input order despite timeouts.

```swift
func testPartialMatch() {
    XCTAssertEqual(SpotifyImport.matchedIDs(inOrder: ["yt1",nil,"yt3"]), ["yt1","yt3"])
}
```

- [ ] Run `scripts/kit-test.sh --filter SpotifyImportTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Validate public playlist URLs, fetch pages and match title, artist, duration and album.
- [ ] Preserve source positions through concurrent lookups.
- [ ] Preview uncertain and missing matches.
- [ ] Commit only on confirmation to local catalogue references or an owned list.
- [ ] Keep catalogue IDs separate from offline file IDs.
- [ ] Rerun `scripts/kit-test.sh --filter SpotifyImportTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Import public Spotify playlists`. Record the outcome against T29 in the checklist.

<a id="t30"></a>

### T30 — Browse a connected Spotify library

**Upstream** — [SpotifyLibraryTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/shared/src/jvmTest/kotlin/com/music/bitchord/data/spotify/SpotifyLibraryTest.kt) · [SpotifyLibraryScreen.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/screens/SpotifyLibraryScreen.kt)

**Files to inspect and update**

- `App/BitChord/Features/Account/AccountScreen.swift`
- `App/BitChord/Features/Collections/LibraryScreen.swift`
- `App/BitChord/Features/Settings/SpotifyCanvasSetupScreen.swift`
- `BitChordKit/Sources/BitChordCore/Infrastructure/KeychainStore.swift`

**Proposed file** — `App/BitChord/Features/Account/SpotifyLibrarySession.swift`

**Test** — `App/BitChordTests/Account/SpotifyLibrarySessionTests.swift`

**Interface** — `SpotifyLibrarySession.acceptPage(requestGeneration: Int, activeGeneration: Int) -> Bool`

Depends on T29. Keep the fake session and imported playlist usable when live authorization is unavailable.

- [ ] Add the following case to `SpotifyLibrarySessionTests`. Add a second case to verify the following behavior. Disconnect discards in-flight pages.

```swift
func testDisconnectMidPage() {
    XCTAssertEqual(SpotifyLibrarySession.acceptPage(requestGeneration: 1, activeGeneration: 2), false)
}
```

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/SpotifyLibrarySessionTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Use a separately authorized library session with credentials isolated from Canvas.
- [ ] Page through Liked Songs and playlists, map through task 29 and surface unmatched rows.
- [ ] Disconnect cancels reads and purges private responses while retaining imports.
- [ ] Ship connection only with approved provider access.
- [ ] Rerun `scripts/sim-test.sh -only-testing:BitChordTests/SpotifyLibrarySessionTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Browse a connected Spotify library`. Record the outcome against T30 in the checklist.

<a id="t41"></a>

### T41 — Add player presentation choices

**Upstream** — [AppSettings.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/settings/AppSettings.kt) · [SettingsSheet.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/screens/SettingsSheet.kt)

**Files to inspect and update**

- `BitChordKit/Sources/BitChordCore/Settings/AppSettingsKeys.swift`
- `BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift`
- `App/BitChord/Features/Settings/SettingsSearch.swift`
- `App/BitChord/Features/Settings/SettingsScreen+RowView.swift`
- `App/BitChord/Features/NowPlaying/NowPlayingScreen.swift`
- `App/BitChord/Features/NowPlaying/PlayerControls.swift`

**Proposed file** — `App/BitChord/Features/NowPlaying/PlayerPreferences.swift`

**Test** — `App/BitChordTests/NowPlaying/PlayerPreferencesTests.swift`

**Interface** — `PlayerPreferences.displaySeconds(duration: Int, position: Int, total: Bool) -> Int`

- [ ] Add the following case to `PlayerPreferencesTests`. Cover the companion scenario below with a fixture.

```swift
func testRemainingVersusTotal() {
    XCTAssertEqual(PlayerPreferences.displaySeconds(duration: 240, position: 60, total: true), 240)
}
```

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/PlayerPreferencesTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Register settings in keys, backup, search and localized rows.
- [ ] First wire elapsed labels, lyrics preview, status bar and party shortcut.
- [ ] Then simple layout, square thumbnails, detail artwork and typeface.
- [ ] Preserve current defaults and validate rotation and largest supported text without hidden controls.
- [ ] Rerun `scripts/sim-test.sh -only-testing:BitChordTests/PlayerPreferencesTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Add player presentation choices`. Record the outcome against T41 in the checklist.

<a id="t42"></a>

### T42 — Separate Spotify Canvas availability from priority

**Upstream** — [AppSettings.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/settings/AppSettings.kt) · [CanvasRepository.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/canvas/CanvasRepository.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Canvas/CanvasRepository.swift`
- `App/BitChord/Services/CurrentTrackCanvas.swift`
- `App/BitChord/Features/Settings/SpotifyCanvasSetupScreen.swift`
- `BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift`

**Proposed file** — `BitChordKit/Sources/Canvas/CanvasEligibility.swift`

**Test** — `BitChordKit/Tests/CanvasTests/CanvasEligibilityTests.swift`

**Interface** — `CanvasEligibility.trySpotify(disabled: Bool, prioritized: Bool, cellularAllowed: Bool) -> Bool`

- [ ] Add the following case to `CanvasEligibilityTests`. Cover the companion scenario below with a fixture.

```swift
func testDisabledBeatsPriority() {
    XCTAssertEqual(CanvasEligibility.trySpotify(disabled: true, prioritized: true, cellularAllowed: true), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter CanvasEligibilityTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Check provider enablement before token lookup, cache reuse and network fetch.
- [ ] Invalidate only Spotify work on toggle, leave priority stored and verify fallback artwork respects mobile data settings.
- [ ] Rerun `scripts/kit-test.sh --filter CanvasEligibilityTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Separate Spotify Canvas availability from priority`. Record the outcome against T42 in the checklist.
