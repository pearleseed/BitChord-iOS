# Release notes

## 1.3.4 (20) · December 22, 2026

- **Faster playback startup & skipping:** Wakes preloaded stream waiters as soon as the queue advances, keeps startup waits within their remaining budget, and refreshes expired direct stream URLs before opening.
- **Smarter animated covers:** Shares in-flight progressive clip downloads, HLS assemblies, and album-aware lookups across Now Playing and the Lock Screen, mounts cached clips before extracting posters, releases cancelled consumers promptly, and briefly yields background HLS assembly while audio starts.
- **Cleaner Home & Search loading:** Cancels superseded Home requests on account switches and stops pending search suggestions and typeahead work as soon as a search is submitted.

## 1.3.3 (19) · December 21, 2026

- **Animated covers** now work for supported tracks saved in Downloads, including during Automix and on compatible iOS 26 or later Lock Screens.
- **YouTube Music** tracks credited to channels ending in “ - Topic” now use the artist name when looking up animated covers.
- **Song lists** have fewer buttons. Open **More (…)** on a song to download it. VoiceOver still announces saved tracks in mixed lists.

## 1.3.2 (18) · December 19, 2026

- **Automix continuity:** Normalized BPM-stretched crossfade overlap timing, added gradual post-blend tempo release (`.releasingTempo`), added host-clock synchronized start with verified preroll and delayed handoff until incoming media advances, routed outgoing crossfade gain through the audio tap to eliminate ~369 ms outgoing-deck stutters, and deferred next-track preloading until transitions finish.
- **Inline downloads:** Added per-row inline download progress, cancel, retry, and saved controls across Home, Search, Album/Playlist, and Collections rows, and refined Song Actions sheet download dismissal.
- **Energy & runtime efficiency:** Slept periodic playback timers when idle or paused, skipped redundant stats and Now Playing updates, and reduced idle animation, frame, and watcher wakeups across Lyrics, Canvas, Browse skeletons, stream opening, Automix analysis, and LastPlayed persistence.

## 1.3.1 (17) · December 19, 2026

- **Data integrity:** Added strict complete-snapshot checks for Replay and Google Drive sync to prevent failed local reads from deleting remote months, improved recovery after interrupted restores, guarded DownloadLibrary loads and writes with restart recovery, and checked all path aliases before pruning shared files.
- **Performance:** Batched Download All queue snapshots to avoid repeated encoding on the main thread, updated only changed SQLite library rows, stopped permanent/terminal read-ahead retries while scoping speculative refusals, skipped hidden Home weekly highlight queries, switched mini-player opening artwork stand-ins to memory-only retention, and loaded Offline Backup asynchronously with source and total byte size summaries.
- **Home consistency:** Preserved visible and unknown items on mixed Home shelves across content-type toggles, skipped mix preview fetches when Songs are hidden while keeping playlist navigation available, and unified Recents classification across all localized titles.
- **Localization & Control Center:** Completed all 42 Browse strings and weekly chart axis labels across all 16 languages, and localized iOS 18+ Control Center **Play / Pause**, **Next**, and **Like** labels and descriptions from the app bundle.

## 1.3.0 (16) · December 19, 2026

- Redesigned **Home** with Mood & Genre quick-access chips, a paginated 3×3 Quick Picks grid, Play All song lists, circular Artist carousels, and Mix & Playlist preview cards with 3-track inline previews.
- Added personalized Home shelves (**Similar to**, **100% on repeat**, **Forgotten favorites**, and compact **From your library**), duplicate track filtering, and server-first ordering.
- Added **BitChord Identity** touches: artwork-adaptive top and mix card gradients, a time-of-day **Discover** banner with **Surprise Me**, a 7-day **Weekly Listening** chart from stored Replay data, and customizable section order and content-type filters in **Home Controls**.
- Refined animated Canvas transitions during Automix and improved lock-screen animated artwork tracking.

## 1.2.2 (15) · December 18, 2026

- Now Playing brings the playback buttons closer to the volume slider, softens the glass controls and improves text contrast on bright artwork.
- Added a large Home Screen widget and a Lock Screen widget. On iOS 18 or later, you can also play or pause, skip ahead and like tracks from Control Center.
- Follow Listen Together sessions with a Live Activity on supported iPhones.
- Simplified the Account and Listen Together screens and updated percentage formatting to follow the selected language.

## 1.2.1 (14) · December 18, 2026

- Moved **Best Part** off the Now Playing artwork (portrait and landscape) into the song `...` menu so album artwork stays unobstructed.
- Shows the Best Part highlight timestamp in the song menu and updates the **Best Part** setting copy across all 16 languages.

## 1.2 (13) · December 18, 2026

### Settings and localization

- Redesigned Settings into a cleaner Apple Settings-style 10-category layout with full-catalog search and contextual sections, while keeping all settings and saved preferences intact.
- Simplified numbered rows under **Sources, tried in this order** by removing per-source icons while keeping controls, ordering and WebDAV/SMB icons intact.
- Added complete Vietnamese localization alongside English across the app, search, Home Screen widgets and Share Extension, with live in-app language switching and Vietnamese diacritic/`đ`-insensitive settings search.

### Listening

- Jump to **Best Part** from Now Playing when a track has a highlight. The player uses available listening peaks or timed lyrics to locate it.
- See the transition waveform during Automix and control artwork blending independently on the main player and mini player. The beat and vocal models stay bundled for offline analysis.
- Moved audio session activation off the main thread for smoother playback startup.

### Library and backup

- Add files directly from Local Music. Filter short clips and recordings during scans while keeping individual file picks available.
- Export eligible tracks from the song menu. Protected, segmented and source-restricted tracks stay in the app.
- Review a JSON restore before replacing local data. Replay UI is temporarily hidden in this release while backup and listening-history storage stay intact.
- Builds configured for Google Drive can back up app data across devices. The public IPA omits OAuth configuration. Keep a local backup before changing devices.

### Reliability and accessibility

- Fixed duplicate audio requests after interrupted playback, stale Discord updates after a skip and Spotify token changes during account switches.
- Improved lyric request sharing, transition handling, widget artwork, settings search and large text on the main tabs.
- Migrated the app to Swift 6 and added offline UI, accessibility and thread-safety checks.

### Compatibility

iOS 17 or later. AirPlay remains the supported wireless output. CarPlay needs Apple provisioning. Google Cast and a watchOS app were evaluated and deferred.

[Earlier releases](https://github.com/pearleseed/BitChord-iOS/releases)
