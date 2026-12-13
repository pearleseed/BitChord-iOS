# Offline library Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal** — Keep offline music playable as files, downloads and library lists change.

**Architecture** — Use the existing download journal and app-owned file identifiers. Separate permanent files, playlist references and evictable cache records.

**Tech Stack** — Swift 5 language mode, SwiftUI, BitChordKit and XCTest.

**Spec** — [PORTING.md](../../PORTING.md) and the [execution order and evidence rules](2026-12-12-feature-checklist.md). Links below pin the upstream implementation and test cases.

## Global Constraints

- iOS 17+ and macOS 14 for BitChordKit. Follow [CONTRIBUTING.md](../../../CONTRIBUTING.md).
- XCTest only. Keep default tests offline, inject storage, clock and network dependencies, and keep credentials in Keychain.
- Preserve module boundaries. Put UI and platform adapters in the app. Localize new copy and port relevant Kotlin tests.
- The contracts below are proposed XCTest examples. For investigations, characterize the existing path first. Reuse equivalent APIs and skip new abstractions if evidence shows no change is needed.

## Review Focus

- T20 — A changed file cannot inherit old bytes.
- T19 — A broken page cannot empty a playlist.
- T26 — Missing media retains its list position.
- T28 — Hiding a folder preserves cached audio.
- T47 — Cancelled export leaves no partial destination.

---

<a id="t20"></a>

### T20 — Verify recovery through real offline playback

**Upstream** — [DownloadStorageFailureTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/DownloadStorageFailureTest.kt) · [DownloadOrphanReclaimTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/DownloadOrphanReclaimTest.kt) · [DownloadRecoveryWorker.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/download/DownloadRecoveryWorker.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Downloads/DownloadManager+Route.swift`
- `BitChordKit/Sources/Downloads/DownloadManager+IsQueuedOrRunning.swift`
- `BitChordKit/Sources/Downloads/DownloadStore.swift`
- `BitChordKit/Sources/Downloads/Downloader+PackageSegments.swift`

**Proposed file** — `BitChordKit/Sources/Downloads/DownloadRestart.swift`

**Test** — `BitChordKit/Tests/DownloadsTests/DownloadRestartTests.swift`

**Interface** — `DownloadRestart.resumeOffset(written: Int, validatorMatches: Bool) -> Int`

- [ ] Add the following case to `DownloadRestartTests`. Add a second case to verify the following behavior. A changed file cannot inherit old bytes.

```swift
func testChangedValidator() {
    XCTAssertEqual(DownloadRestart.resumeOffset(written: 8192, validatorMatches: false), 0)
}
```

- [ ] Run `scripts/kit-test.sh --filter DownloadRestartTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Kill between part write and checkpoint.
- [ ] Reopen with valid and expired URLs, changed entity, low disk and network loss.
- [ ] Exercise a single file and segmented package.
- [ ] Verify final tags, seek and lyrics in airplane mode.
- [ ] Reclaim only unreferenced parts.
- [ ] Fix only demonstrated failures.
- [ ] Rerun `scripts/kit-test.sh --filter DownloadRestartTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Verify recovery through real offline playback`. Record the outcome against T20 in the checklist.

<a id="t19"></a>

### T19 — Keep downloaded playlists and likes current

**Upstream** — [PlaylistSyncTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/PlaylistSyncTest.kt) · [LikedMusicSyncTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/LikedMusicSyncTest.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Downloads/DownloadManager.swift`
- `BitChordKit/Sources/Downloads/DownloadStore.swift`
- `App/BitChord/Features/Downloads/DownloadsService.swift`
- `BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift`

**Proposed file** — `BitChordKit/Sources/Downloads/SavedListSync.swift`

**Test** — `BitChordKit/Tests/DownloadsTests/SavedListSyncTests.swift`

**Interface** — `SavedListSync.newIDs(remote: [String], saved: [String], pending: [String]) -> [String]`

Depends on T10–T12 and T20. Keep scheduled work opportunistic and provide a manual refresh. Repeat a sync after switching profiles.

- [ ] Add the following case to `SavedListSyncTests`. Add a second case to verify the following behavior. A broken page cannot empty a playlist.

```swift
func testNoDuplicateJob() {
    XCTAssertEqual(SavedListSync.newIDs(remote: ["a","b","b","c"], saved: ["a"], pending: ["b"]), ["c"])
}
```

- [ ] Run `scripts/kit-test.sh --filter SavedListSyncTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Add separate opt-ins for liked songs and saved lists.
- [ ] Fetch all pages on first sync, check twice daily when possible, refresh on foreground and after likes.
- [ ] Break token cycles, exclude suggestions and never prune from a partial response.
- [ ] Reconcile per profile under Wi-Fi policy and add-on exclusions.
- [ ] Rerun `scripts/kit-test.sh --filter SavedListSyncTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Keep downloaded playlists and likes current`. Record the outcome against T19 in the checklist.

<a id="t26"></a>

### T26 — Add offline playlists and local favorites

**Upstream** — [OfflinePlaylists.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/OfflinePlaylists.kt) · [LocalPlaylistRemoveSongTest.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/test/java/com/music/bitchord/LocalPlaylistRemoveSongTest.kt)

**Files to inspect and update**

- `App/BitChord/Features/Downloads/LocalMusicState.swift`
- `App/BitChord/Features/Downloads/LocalMusicView.swift`
- `App/BitChord/Features/Collections/SongActionsSheet.swift`
- `BitChordKit/Sources/Downloads/DownloadLibrary.swift`

**Proposed file** — `BitChordKit/Sources/Downloads/LocalPlaylistIndex.swift`

**Test** — `BitChordKit/Tests/DownloadsTests/LocalPlaylistIndexTests.swift`

**Interface** — `LocalPlaylistIndex.visibleIDs(saved: [String], present: [String]) -> [String]`

- [ ] Add the following case to `LocalPlaylistIndexTests`. Add a second case to verify the following behavior. Missing media retains its list position.

```swift
func testMissingFileIsRetained() {
    XCTAssertEqual(LocalPlaylistIndex.visibleIDs(saved: ["f1","f2"], present: ["f2"]), ["f2"])
}
```

- [ ] Run `scripts/kit-test.sh --filter LocalPlaylistIndexTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Persist stable file IDs and metadata independently of the account.
- [ ] Keep local favorites first and newest likes first.
- [ ] Add create, rename, membership edits and playlist deletion.
- [ ] Restore f1 and confirm its position returns.
- [ ] Deleting a list never removes audio.
- [ ] Rerun `scripts/kit-test.sh --filter LocalPlaylistIndexTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Add offline playlists and local favorites`. Record the outcome against T26 in the checklist.

<a id="t28"></a>

### T28 — Make Offline Backup visibility configurable

**Upstream** — [AppSettings.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/settings/AppSettings.kt) · [LibraryPhoneParts.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/ui/screens/LibraryPhoneParts.kt)

**Files to inspect and update**

- `App/BitChord/Features/Collections/LibraryScreen.swift`
- `App/BitChord/Features/Downloads/OfflineBackupScreen.swift`
- `BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift`
- `BitChordKit/Sources/BitChordCore/Settings/AppSettingsKeys.swift`
- `App/BitChord/Features/Settings/SettingsScreen+RowView.swift`

**Proposed file** — `App/BitChord/Features/Collections/OfflineBackupVisibility.swift`

**Test** — `App/BitChordTests/Collections/OfflineBackupVisibilityTests.swift`

**Interface** — `OfflineBackupVisibility.showFolder(preference: Bool) -> Bool`

- [ ] Add the following case to `OfflineBackupVisibilityTests`. Add a second case to verify the following behavior. Hiding a folder preserves cached audio.

```swift
func testHideWithoutClearing() {
    XCTAssertEqual(OfflineBackupVisibility.showFolder(preference: false), false)
}
```

- [ ] Run `scripts/sim-test.sh -only-testing:BitChordTests/OfflineBackupVisibilityTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Keep the iOS default visible.
- [ ] Hide only the Library item, include the setting in search and backup, then toggle back after eviction.
- [ ] Confirm fully cached rows reappear without partial prefetches or permanent downloads.
- [ ] Rerun `scripts/sim-test.sh -only-testing:BitChordTests/OfflineBackupVisibilityTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Make Offline Backup visibility configurable`. Record the outcome against T28 in the checklist.

<a id="t47"></a>

### T47 — Improve file import and export

**Upstream** — [LocalMediaRepository.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/data/LocalMediaRepository.kt) · [MediaTagger.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/download/MediaTagger.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Downloads/LocalMusicImporter.swift`
- `BitChordKit/Sources/Downloads/MediaTagger.swift`
- `App/BitChord/Features/Downloads/LocalMusicView.swift`
- `App/BitChord/Features/Downloads/DownloadsService.swift`

**Proposed file** — `BitChordKit/Sources/Downloads/FileTransferPolicy.swift`

**Test** — `BitChordKit/Tests/DownloadsTests/FileTransferPolicyTests.swift`

**Interface** — `FileTransferPolicy.exportable(singleFile: Bool, permitted: Bool) -> Bool`

- [ ] Add the following case to `FileTransferPolicyTests`. Add a second case to verify the following behavior. Cancelled export leaves no partial destination.

```swift
func testRejectSegmented() {
    XCTAssertEqual(FileTransferPolicy.exportable(singleFile: false, permitted: true), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter FileTransferPolicyTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Make the folder filter optional without changing explicit picks.
- [ ] Test 29 and 30 seconds and recordings.
- [ ] Export allowed single files via a user-selected Files destination.
- [ ] Preserve tags, avoid overwrites and clean temporary copies on cancel.
- [ ] Deny protected and segmented items.
- [ ] Rerun `scripts/kit-test.sh --filter FileTransferPolicyTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Improve file import and export`. Record the outcome against T47 in the checklist.

<a id="t48"></a>

### T48 — Evaluate additional audio formats

**Upstream** — [DsdExtractor.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/dsd/DsdExtractor.kt) · [DsdDecoders.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/playback/dsd/DsdDecoders.kt) · [WebmTagger.kt](https://github.com/kushagrasinghx/BitChord/blob/06b658585891248bb7dafa117000b22540a96673/app/src/main/java/com/music/bitchord/download/WebmTagger.kt)

**Files to inspect and update**

- `BitChordKit/Sources/Downloads/LocalMusicImporter.swift`
- `BitChordKit/Sources/Downloads/MediaTagger.swift`
- `App/BitChord/Services/PlaybackSourceFactory.swift`

**Proposed file** — `BitChordKit/Sources/Downloads/FormatEligibility.swift`

**Test** — `BitChordKit/Tests/DownloadsTests/FormatEligibilityTests.swift`

**Interface** — `FormatEligibility.supported(decodes: Bool, seeks: Bool, readsTags: Bool) -> Bool`

- [ ] Add the following case to `FormatEligibilityTests`. Cover the companion scenario below with a fixture.

```swift
func testUnseekableSample() {
    XCTAssertEqual(FormatEligibility.supported(decodes: true, seeks: false, readsTags: true), false)
}
```

- [ ] Run `scripts/kit-test.sh --filter FormatEligibilityTests`. Expect the missing API or the specified mismatch. For a passing characterization test, record the baseline before deciding on a change.
- [ ] Use redistributable DSF, DFF and WebM/Opus samples plus truncated files.
- [ ] Record decode, seek and tag results separately on device.
- [ ] Reject unsupported playback before queueing and label any PCM conversion.
- [ ] Widen filters only after end-to-end support is demonstrated.
- [ ] Rerun `scripts/kit-test.sh --filter FormatEligibilityTests`. Require zero failures and verify the integrated behavior in the listed consumer files.
- [ ] Commit the reviewed implementation, fixtures and test together as `Evaluate additional audio formats`. Record the outcome against T48 in the checklist.
