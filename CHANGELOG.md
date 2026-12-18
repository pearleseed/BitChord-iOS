# Release notes

## 1.2 (13) · December 18, 2026

### Listening

- Jump to **Best Part** from Now Playing when a track has a highlight. The player uses available listening peaks or timed lyrics to locate it.
- See the transition waveform during Automix and control artwork blending independently on the main player and mini player. The beat and vocal models stay bundled for offline analysis.
- Open **Replay** to explore a year of listening, hear short clips, find your busiest day and share a poster.

### Library and backup

- Add files directly from Local Music. Filter short clips and recordings during scans while keeping individual file picks available.
- Export eligible tracks from the song menu. Protected, segmented and source-restricted tracks stay in the app.
- Review a JSON restore before replacing local data. Replay migrates legacy history to SQLite and retains a file fallback.
- Builds configured for Google Drive can back up app data and merge listening history across devices. The public IPA omits OAuth configuration. Keep a local backup before changing devices.

### Reliability and accessibility

- Fixed duplicate audio requests after interrupted playback, stale Discord updates after a skip and Spotify token changes during account switches.
- Improved lyric request sharing, transition handling, widget artwork, settings search and large text on the main tabs.
- Migrated the app to Swift 6 and added offline UI, accessibility and thread-safety checks.

### Compatibility

iOS 17 or later. AirPlay remains the supported wireless output. CarPlay needs Apple provisioning. Google Cast and a watchOS app were evaluated and deferred.

[Earlier releases](https://github.com/pearleseed/BitChord-iOS/releases)
