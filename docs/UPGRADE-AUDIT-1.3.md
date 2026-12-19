# BitChord 1.3 upgrade audit

19 December 2026 · Local build 16 at `a83d5aa` · [Reference build 10 at 4762bad](https://github.com/maanya145/BitChord-iOS/tree/4762bad3822d09beb8c22cce16d6440d8359ae69)

## Decision

Protect listening history and downloaded music first. Next reduce repeated storage and network work, then unify Home, player and extension behavior. Release these changes separately so a performance regression can be reverted without undoing data protection. Keep iOS 17 support, the current player, existing backup formats and local customization.

The review covered the inventory of 1,266 tracked Swift files and traced selected paths across the app, extensions, package, tests and CI. It did not inspect every line. The production trees under App/BitChord and BitChordKit/Sources differ from the reference in 794 files. Selective adoption keeps the local SQLite implementation, Home redesign and existing tests intact. A full upstream merge would require reconciling substantial changes to storage, playback and app structure together.

The findings describe reachable code paths or performance hypotheses. No live accounts, user libraries or remote backups were changed. Failure scenarios below are proposed tests. No data loss was reproduced.

## 1 · Protect local and cloud data

### Critical · A failed local read can turn into a remote deletion

[Replay export](../BitChordKit/Sources/Replay/ReplayListeningStats+Backup.swift#L10) flushes and compact-maps local months. [The reader](../BitChordKit/Sources/Replay/ReplayListeningStats+Record.swift#L415) returns nil on decoding failure and suppresses other errors in read. [The push planner](../BitChordKit/Sources/Replay/ReplaySyncEngine.swift#L30) subtracts the resulting keys from remote keys. [The engine](../BitChordKit/Sources/Replay/ReplaySyncEngine.swift#L187) executes those deletions. [The single-device fallback](../BitChordKit/Sources/Replay/DriveBackupCoordinator+Sync.swift#L192) has the same exposure.

For example, if January and February exist on Drive and January fails to decode locally, a February-only export can schedule January for deletion. A manual backup can silently omit the same month.

- Introduce a strict, throwing snapshot for backup, push, fork and rollback. Check enumeration, pending flushes, every expected month and payload identity under serialized access. Keep partial results available to read-only charts.
- Abort an incomplete push before remote writes. Require evidence of intentional pruning before deleting a remote month. Preserve the previous good manifest during interrupted updates and let the user retry.
- Extend DeviceListeningTests and DriveBackupTests with a broken local row, missing table, failed flush, interrupted upload and intentional retention expiry. Assert zero remote mutations for an incomplete snapshot, unchanged remote contents after recovery, and successful intentional pruning. Use a fake Drive client.

### High · A partially loaded download index can replace a complete one

[DownloadLibrary](../BitChordKit/Sources/Downloads/DownloadLibrary.swift#L124) treats failed queries and unreadable records as absent. [The writer](../BitChordKit/Sources/Downloads/DownloadsPersistenceActor.swift#L111) clears and repopulates three tables in a transaction, skipping failed encodings. A later successful save can therefore commit an incomplete index. The transaction protects against failed SQL statements but cannot identify missing input. A write failure is logged after the pending batch has been removed.

- Distinguish empty, loaded and failed states. Block destructive saves and orphan cleanup after a failed load. Keep subsequent edits ordered, retry the load, and merge pending edits including deletions. Encode the whole change set before committing. Return persistence failures to flush callers and retain recoverable pending work.
- Reopen a populated library after injecting one failed query, malformed payload or full disk. Add a track during recovery. Verify all previously valid records, new edits, artwork and collection order after restart.
- [Upstream DownloadLibrary](https://github.com/maanya145/BitChord-iOS/blob/4762bad3822d09beb8c22cce16d6440d8359ae69/BitChordKit/Sources/Downloads/DownloadLibrary.swift) retries temporary failures and merges pending records. Adapt that behavior to the local SQLite store.

### High · Rollback can fail silently and restore occupies the UI thread

[Settings import](../App/BitChord/Features/Settings/SettingsScreen+StartExport.swift#L50) reads the file off the main actor, then invokes synchronous restore. [BackupRestorePolicy](../BitChordKit/Sources/Replay/BackupRestorePolicy.swift#L95) stages a potentially incomplete export and discards errors restoring listening history. [Import](../BitChordKit/Sources/Replay/ReplayListeningStats+Backup.swift#L23) also performs file cleanup after SQLite commit, which can fail separately.

Stage a verified recovery copy and validate the new archive before replacing data. Serialize restore with recording and sync. Move encoding, database and file operations off the main actor, keeping UI and preference updates isolated. Distinguish an apply failure from a failed rollback and preserve recovery material until success. Test failure after commit, a second failure during rollback, concurrent playback, and restart with both SQLite and JSON storage.

### High when aliases exist · Automatic cleanup checks IDs but removes files

[Saved list reconciliation](../BitChordKit/Sources/Downloads/SavedListSync+Reconcile.swift#L386) checks protection by video ID. [Deletion](../BitChordKit/Sources/Downloads/DownloadLibrary+Delete.swift#L18) removes every ID for a path. [The library](../BitChordKit/Sources/Downloads/DownloadLibrary.swift#L454) supports two IDs for one file, although current downloads usually use one. Reconciliation also releases ownership for every candidate even when a deletion fails.

Before automatic cleanup, check all aliases for manual, imported, other-profile, liked and collection ownership. Keep failed deletions eligible for retry. Preserve explicit user deletion behavior. Test two IDs sharing one file, a second profile, an individually saved playlist track, and a file that cannot be removed. Keep the existing manual-save protection.

## 2 · Reduce repeat work

### First performance target · Download All

[Batch enqueue](../BitChordKit/Sources/Downloads/DownloadManager.swift#L293) loops through accepted songs on the main actor. Each insertion checks [pending jobs](../BitChordKit/Sources/Downloads/DownloadManager+IsQueuedOrRunning.swift#L9) linearly and [rebuilds the entire queue](../BitChordKit/Sources/Downloads/DownloadManager+Route.swift#L174). JSON encoding happens synchronously before the writer can combine requests. For an empty queue with 1,000 new tracks and workers paused, this means 1 + 2 + … + 1,000 = **500,500 job encodings**. This is a count derived from the loop, not an elapsed-time measurement.

Build a set of queued IDs once, append accepted jobs in order, publish one queue snapshot and start workers once. Preserve individual ownership callbacks, duplicate counts, album art and worker limits. Test 0, 1, 100 and 1,000 tracks with workers paused, then resume, cancel, flush and relaunch. Require one initial queue encoding for a nonempty batch and identical restored job order. Measure completion-time persistence separately.

| Area | Evidence and intervention | Acceptance check |
| --- | --- | --- |
| Download writes | [Persistence](../BitChordKit/Sources/Downloads/DownloadsPersistenceActor.swift#L26) encodes queue JSON before coalescing. Each drained library snapshot rewrites all rows. Coalesce values before encoding and commit changed rows and tombstones after recovery is safe. | Measure a one-track edit in 100, 1,000 and 10,000 tracks. SQL row changes should follow the edit size. Verify the reopened database matches the full snapshot after randomized edits. |
| Queue read-ahead | [AudioCacheReadAhead](../BitChordKit/Sources/AudioCache/AudioCacheReadAhead.swift#L95) follows a failed preload with up to four whole-track attempts. Only successful warm-ups get a freshness window. [Upstream](https://github.com/maanya145/BitChord-iOS/blob/4762bad3822d09beb8c22cce16d6440d8359ae69/BitChordKit/Sources/AudioCache/AudioCacheReadAhead.swift) distinguishes permanent refusals. | Stop speculative work on definitive refusal. Bound negative entries by time and account/source, clear on change and allow explicit play. Count requests across pause, resume and skip. Preserve transient retries and expired-URL recovery. |
| Home | [HomeScreen](../App/BitChord/Features/Browse/HomeScreen.swift#L55) schedules weekly totals even when hidden. [Weekly aggregation](../BitChordKit/Sources/Replay/ReplayWeeklyHighlights.swift#L45) calls flush, which can write dirty months. [Composition](../App/BitChord/Features/Browse/HomePersonalization.swift#L64) filters, ranks and deduplicates during view evaluation. | Skip hidden chart work, refresh on re-enable and day change, and measure composition before adding caching. Test midnight, month rollover, account switch, refresh and preference changes. Require zero hidden chart queries. |
| Player opening | [Portrait](../App/BitChord/Features/NowPlaying/NowPlayingScreen+MainBlock.swift#L54) and [landscape](../App/BitChord/Features/NowPlaying/LandscapePlayer.swift#L191) can reach [synchronous cover reads and decoding](../App/BitChord/Components/ArtworkImage.swift#L104) after a memory miss. | Retain the current mini-player thumbnail by track and prewarm through the existing shared loader. Trace cold and warm expansion after memory pressure. Require no disk decode during view evaluation, no stale art after skips and no placeholder flash when a thumbnail exists. |
| Offline Backup | [OfflineBackup](../App/BitChord/Services/OfflineBackup.swift#L43) synchronously decodes up to 2,000 remembered entries at initialization. Sorting, folding and matching also run on the main actor. | Profile a full list. Load asynchronously and merge songs noted before loading finishes. Compare launch, time to first usable row and row stability. [Upstream](https://github.com/maanya145/BitChord-iOS/blob/4762bad3822d09beb8c22cce16d6440d8359ae69/App/BitChord/Services/OfflineBackup.swift) also shows source and total size. Reuse Downloads formatting and distinguish cached copies from saved files. |

## 3 · Make controls predictable

- **Mixed shelves.** [HomeVisibility](../App/BitChord/Features/Browse/HomeVisibility.swift#L204) derives a set from browse types and drops items with no browse ID while classifying. A playlist plus a video-ID-only song becomes a playlist shelf. Hiding playlists then hides both. Classify each item first, preserve unknown items, and drop only empty shelves. Test both orders and every single-type toggle.
- **Nested songs.** [Mix cards](../App/BitChord/Features/Browse/HomeMixPreview.swift#L61) apply Hide Videos but ignore the hidden Songs type. Proposed behavior keeps the playlist tile and hides inline tracks, avoiding preview fetches when unused. Opening the full playlist remains available. Explicit playback should respect Hide Videos through continuation pages. Keep Search independent of Home preferences.
- **Recents.** [Filtering](../App/BitChord/Features/Browse/HomeVisibility.swift#L70) recognizes four titles while [rendering](../App/BitChord/Features/Browse/HomeScreen+Actions.swift#L93) special-cases only Recents. Use one classifier across rendering, layout, ordering and Surprise Me. Exercise all four labels with list and grid preferences and accessibility text sizes.
- **Language and accessibility.** All 40 [Browse keys](../App/BitChord/Features/Browse/Browse.xcstrings) have English and Vietnamese only. Downloads and App Shortcuts have 16 locales. The [weekly chart](../App/BitChord/Features/Browse/HomeIdentity.swift#L217) uses English metric names. The [Control Center descriptions](../App/BitChordWidget/PlaybackControls.swift) use three keys absent from the main catalog, and the play/pause toggle is labelled Play. Add catalog coverage checks, localized chart units and a label describing the toggle. Verify extension resources in a built app, language overrides, VoiceOver, dark mode and large text. Retain the shared transport intents.

## 4 · Release evidence

Preserve optimizations already present. [Lyrics](../BitChordKit/Sources/Lyrics/Repository/LyricsRepository.swift#L217) launches providers in waves, [Listen Together](../BitChordKit/Sources/ListenTogether/PartyPlayerBridge+PartySyncCoordinator.swift#L123) cancels its tick task outside parties, and [Canvas](../BitChordKit/Sources/Canvas/HLSClipAssembler.swift#L158) writes through a file handle. Recheck older modernization items against this revision before investing in them again.

Use the same release configuration, device, fixture and network conditions on both revisions. Record cold and warm runs separately. Report median and p95 across at least 30 repetitions for launch, Home interaction, player expansion and first audio. Collect main-thread stalls, peak memory, bytes and request counts. Compare energy over repeated fixed playback sessions. A faster launch cannot justify lost history, extra stalls or playback gaps.

Run the host suite and repository lint on every stage. Add the targeted failure cases above, simulator integration and accessibility runs, then physical iPhone and iPad checks for background playback, crossfade, interruptions, offline transitions and signed extensions. Verify backup recovery on disposable data before enabling cloud cleanup. Retain the previous release and backward-readable stores for rollback.

[Earlier validation](MODERNIZATION-VALIDATION.md) describes a previous build. Its performance numbers and UI passes do not certify build 16. This audit includes no new device traces, simulator run, hosted CI result or live service test.

### Current local baseline

- All 18 XCTest bundles passed on the Mac host. The log recorded 3,186 passed cases and 63 skips. One expected assertion failure in DashPlaybackTests.swift line 79 documents changed local-playlist playback behavior. Check the assumption on supported iOS versions before retiring that expectation.
- Swift Testing reported 127 passing tests across the package runs. No unexpected failures were reported.
- Repository lint passed with the existing SwiftLint baseline. All 31 Python tests passed.
