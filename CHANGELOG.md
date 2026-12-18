# Release notes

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
