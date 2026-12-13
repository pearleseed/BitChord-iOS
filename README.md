<div align="center">

<br/>

<img src=".github/assets/icon.png" alt="BitChord app icon" width="160" />

# BitChord for iOS

### A YouTube Music client for iPhone and iPad, ported from BitChord for Android

<br/>

[![Add to AltStore Classic](https://img.shields.io/badge/Add_to_AltStore_Classic-e5404f?style=for-the-badge)](https://altdirect.app/?url=https%3A%2F%2Fraw.githubusercontent.com%2Fpearleseed%2FBitChord-iOS%2Fmain%2Fsource.json&r=altstore)
[![Version](https://img.shields.io/github/v/release/pearleseed/BitChord-iOS?style=for-the-badge&labelColor=0d1117&color=e5404f)](https://github.com/pearleseed/BitChord-iOS/releases/latest)
[![License](https://img.shields.io/github/license/pearleseed/BitChord-iOS?style=for-the-badge&labelColor=0d1117)](LICENSE)
[![Platform](https://img.shields.io/badge/iOS-17%2B-0d1117?style=for-the-badge)](#requirements)

<br/>

[Install](#install) · [Features](#features) · [Building from source](#building-from-source) · [Contributing](#contributing) · [Credits](#credits) · [Disclaimer](#disclaimer-and-legal-notice)

</div>

> [!IMPORTANT]
> BitChord is not affiliated with, endorsed by, or connected to YouTube, Google or Apple in any way. Use it at your own discretion.

---

## What this is

This repository holds the iOS port of [BitChord](https://github.com/kushagrasinghx/BitChord), the open-source YouTube Music client for Android by [Kushagra Singh](https://github.com/kushagrasinghx). It is a native SwiftUI app for iPhone and iPad that follows the Android app screen for screen, currently tracking BitChord for Android 1.8.

Where iOS cannot do what Android does, the port uses the closest iOS equivalent or leaves the feature out. The [porting notes](docs/PORTING.md) list each feature, the Android source it comes from, and the tests that cover it. The Android app remains the upstream project. Bugs in the iOS app belong here; bugs in the Android app belong [upstream](https://github.com/kushagrasinghx/BitChord/issues).

<!-- Screenshots: no iOS screenshots exist yet. Add them here once taken. -->

## Features

### Playback

- Search, browse and play the YouTube Music catalogue: Home, Explore, moods and genres, artist, album and playlist pages.
- Separate streaming quality for Wi-Fi and mobile data, plus a Dolby Atmos option.
- Optional add-on sources for lossless and Atmos streams, with YouTube Music as the fallback. Sources can be added, tested and reordered.
- Crossfade from 0 to 12 seconds, and Automix, which plans each transition from the beat grid and vocal activity of both tracks.
- Loudness normalization, skip silence, stereo widening and a built-in equalizer.
- A sleep timer: 15, 30, 45 or 60 minutes, or the end of the current track.
- An on-device song cache with an adjustable size limit.
- Stats for nerds on the now playing screen: codec, bitrate and the audio pipeline.

### Lyrics

- Synced lyrics with line and word highlighting, gathered from several providers: LRCLIB, Musixmatch, Genius, KuGou, PaxSenix, BetterLyrics, BiniLyrics, LyricsPlus, SimpMusic, Unison, Megalobiz and YouTube Music.
- Choose and reorder providers, adjust the timing offset, and translate lyrics into another language.
- Share selected lines as an image card.
- Lyrics are kept on the device per track.

### Library and offline

- Sign in with a Google account for your YouTube Music library, playlists and history. You can add several accounts and switch between personal and brand profiles.
- Download tracks for offline play, with metadata and lyrics written into the file.
- Import your own audio files from the Files app.
- Play music from SMB and WebDAV shares on your network.
- Export and import settings and listening history as a JSON file.

### Look and feel

- Animated cover art from Apple Music, Tidal, Spotify and a community index, on the player and on the lock screen.
- Player colours and background taken from the album artwork.
- A landscape player layout and iPad support.
- Five app icons to choose from in Settings.
- The interface is available in 16 languages.

### Social and integrations

- Listen Together: host a listening party and invite others with a code, a link or a QR code.
- Replay: listening statistics by period, with a shareable poster.
- Scrobbling to Last.fm and ListenBrainz.
- Discord Rich Presence with in-app Discord sign-in, showing the track, artist, progress and audio quality.

### System

- Lock screen and Control Center controls.
- Three Home Screen widgets, in small and medium sizes.
- A Share extension that opens YouTube and YouTube Music links in BitChord.
- App Intents for playback.
- A CarPlay interface. It needs Apple's CarPlay audio entitlement, which the project does not carry.

## Requirements

- iPhone or iPad running iOS 17 or later.
- A sideloading tool such as AltStore or SideStore. BitChord is not on the App Store.

## Install

On your iPhone or iPad, [add BitChord to AltStore Classic](https://altdirect.app/?url=https%3A%2F%2Fraw.githubusercontent.com%2Fpearleseed%2FBitChord-iOS%2Fmain%2Fsource.json&r=altstore) via AltDirect. Confirm **BitChord by pearleseed**, then install **BitChord**.

To add the source manually in AltStore Classic or SideStore, open **Sources → +** and paste this URL.

```text
https://raw.githubusercontent.com/pearleseed/BitChord-iOS/main/source.json
```

Prefer to sideload the IPA yourself? [Download the latest release](https://github.com/pearleseed/BitChord-iOS/releases/latest).

## Building from source

### What you need

- A Mac with Xcode 27.
- An Apple ID if you want to run the app on a device. The simulator needs no signing setup.

### Open the project

```sh
git clone https://github.com/pearleseed/BitChord-iOS.git bitchord-ios
cd bitchord-ios
open BitChord.xcworkspace
```

Open `BitChord.xcworkspace` and pick the `BitChord` scheme. Xcode resolves AMSMB2 on first open. Automix runs its native C++ analyzer alongside bundled Core ML models (see [Automix models](docs/AUTOMIX-MODELS.md)).

### Signing for a device

The project includes the upstream signing settings and bundle identifiers. To run on your own device:

1. Select your team under Signing & Capabilities for the `BitChord`, `BitChordWidgetExtension` and `BitChordShareExtension` targets.
2. Change the bundle identifiers to a prefix you own. The app is `com.music.bitchord`, the widget is `com.music.bitchord.widget` and the Share extension is `com.music.bitchord.share`. The extensions must keep the app's identifier as their prefix.
3. Change the app group `group.com.music.bitchord` in the three files under `App/Config/*.entitlements` and in `App/Shared/SharedConstants.swift`. The widget and the Share extension read the app's data through this group. After a sideload, BitChord can also use a signer-advertised `ALTAppGroups` remapping of that group, provided both the app and extensions are granted access.

Do not commit these changes in a pull request.

### Optional keys

The app reads two optional build settings, `LASTFM_API_KEY` and `LASTFM_API_SECRET`, into its `Info.plist`. Without them the app builds and runs, but Last.fm sign-in and scrobbling and the genre chart in Replay stay unavailable. To use them, get a key from [Last.fm](https://www.last.fm/api/account/create) and pass both on the command line:

```sh
xcodebuild -workspace BitChord.xcworkspace -scheme BitChord \
  -destination 'generic/platform=iOS Simulator' \
  LASTFM_API_KEY=your_key LASTFM_API_SECRET=your_secret build
```

In Xcode, add them as user-defined build settings on the `BitChord` target, and keep them out of commits. No `.xcconfig` file is attached to the project.

The PaxSenix lyrics key is entered in the app under the lyrics sources, not at build time.

### Optional Spicy Lyrics source

Spicy Lyrics is off by default. Production use requires provider approval for the native app, the necessary content rights, and an approved way for the app to authenticate to its backend. This repository contains the iOS adapter and synthetic fixtures. The app currently sends only the lookup payload, so a production deployment still needs to wire its authentication into the adapter's transport. The backend must restrict the route to your app's authorized users and keep its Spicy Lyrics credentials server-side. [Spicy Lyrics developer terms](https://developers.spicylyrics.org/terms)

For a build with an authorized backend and access in place, set the `BitChord` target's `SPICY_LYRICS_ENDPOINT` build setting to the route's full HTTPS URL. Turn on **Spicy Lyrics** in **Lyrics sources** and drag it to the desired priority.

The app sends a JSON `POST` to that URL. It sends a known `spotifyTrackID` or `isrc` when available. Otherwise it sends `title`, `artist`, `durationMs` and optional `album`. For metadata lookups, the backend must accept only an unambiguous exact recording match, then fetch lyrics for that exact Spotify ID. Return a miss for a different cut or an ambiguous result. [Track search](https://developers.spicylyrics.org/docs/reference/search.tracks) · [Lyrics API](https://developers.spicylyrics.org/docs/reference/get.lyrics)

The app expects this normalized response from the backend. The example uses synthetic data.

```json
{
  "spotifyTrackID": "0a123456789ABCDEFGHIJK",
  "match": { "tier": "exact", "title": "Fixture Song", "artists": ["Fixture Singer"], "durationMs": 202000 },
  "source": "spicy_lyrics",
  "uploader": { "name": "Fixture Uploader", "url": "https://spicylyrics.org/uid/123" },
  "sync": "line",
  "lines": [{ "lead": { "text": "Fixture line", "startMs": 1000, "endMs": 2000 } }]
}
```

- Use HTTP 200 for a match. Include `match` for metadata lookups and `isrc` for ISRC lookups. The app verifies the exact title and artist and a duration difference of at most two seconds for metadata matches.
- Pass through the answering catalogue as `source`. For a community sync include the uploader and optional `maker`, each with the supplied name and HTTPS attribution link. Preserve provider attribution and response markings when normalizing the response. [Attribution](https://developers.spicylyrics.org/docs/attribution)
- Use `static` for untimed text, `line` for line timing, and `syllable` for word timing. Convert the upstream seconds to integer milliseconds. A syllable vocal includes `syllables` with `text`, `startMs`, `endMs` and optional `joinsNext` when it continues into the next syllable. A row can include `oppositeAligned: true` and one `background` vocal with the same fields as `lead`. Return a miss if the response needs several independent backing vocals, which the player cannot render faithfully.
- Return an HTTP error status for a miss or unavailable upstream. The app falls back to the next enabled provider. Spicy Lyrics results stay in the player for the current track, with no disk cache, share card, download tags or backup export.

### Command line

The scripts in `scripts/` wrap the common builds. They can be run from any directory.

```sh
scripts/kit-test.sh                      # BitChordKit tests on the Mac, no simulator
scripts/kit-test.sh --filter LyricsTests # one module's tests
scripts/kit-build-ios.sh                 # compile BitChordKit for the iOS Simulator
scripts/app-build.sh                     # compile the app, extensions and test bundles
scripts/sim-test.sh                      # run the BitChord test plan on the "iPhone 16" simulator
scripts/make-ipa.sh                      # build an unsigned Release IPA in build/
scripts/verify-ipa.sh build/<file>.ipa   # check an IPA's signature and app-group entitlements
```

The scripts use `/Applications/Xcode.app` unless `DEVELOPER_DIR` is set. `JOBS=n` sets the number of parallel compile jobs. `BITCHORD_SIM_NAME` picks a different simulator for `sim-test.sh`, and extra arguments go to `xcodebuild`, for example `scripts/sim-test.sh -only-testing:BitChordTests`.

Tests that call real services are skipped unless `BITCHORD_LIVE_TESTS=1` is set, so the default run works offline.

## Project layout

```
BitChord.xcworkspace      open this
App/
  BitChord.xcodeproj      app, widget, Share extension and app-hosted test targets
  BitChord/               the SwiftUI app: screens, navigation, CarPlay, App Intents
  BitChordWidget/         Home Screen widgets
  BitChordShare/          Share extension
  Shared/                 code compiled into the app and both extensions
  BitChordTests/          app-hosted unit and view model tests
  BitChordUITests/        UI and end-to-end tests
  Config/                 Info.plists and entitlements
  BitChord.xctestplan     the scheme's test plan: BitChordTests and every BitChordKit test target
  BitChordE2E.xctestplan  the UI tests, some of which need the network
BitChordKit/              Swift package with all non-UI logic, one module per subsystem
  Sources/
    BitChordCore          shared models, settings, HTTP and logging
    InnerTube             YouTube Music API client, parser and Google sign-in
    StreamResolution      turns a video id into a playable audio stream
    Sources               add-on and JioSaavn sources, matching and fallback to YouTube
    PlaybackQueue         queue, shuffle, autoplay, history and sleep timer
    PlaybackPolicy        quality choice, upgrades, fallbacks and stats for nerds
    Playback              the AVPlayer engine, crossfade and system media controls
    AudioCache            on-disk cache for streamed audio
    AudioDSP              equalizer, loudness, skip silence and spatial audio
    Automix               transition planning with the beat and vocal models
    AutomixAnalyzer       C++ audio analyzer behind a C header
    Lyrics                lyrics providers, parsing, storage and translation
    Downloads             offline downloads, tagging and Files imports
    NetworkLibrary        SMB and WebDAV libraries
    ListenTogether        Listen Together client and invite links
    Integrations          Last.fm, ListenBrainz and Discord
    Replay                listening statistics and backup
    Canvas                animated cover art lookups
    Theming               colours taken from artwork
    BitChordTestSupport   test helpers, never shipped
  Tests/                  one test target per module
scripts/                  build, test and packaging scripts
docs/PORTING.md           feature checklist and porting decisions
```

The top of `BitChordKit/Package.swift` lists the Android source each module ports. Android paths in code comments are relative to `app/src/main/java/com/music/bitchord/` in the [upstream repository](https://github.com/kushagrasinghx/BitChord).

## Contributing

Contributions are welcome. Read the [contributing guide](CONTRIBUTING.md) and the [code of conduct](CODE_OF_CONDUCT.md) before you open a pull request. Pull requests target `main`. For anything larger than a bug fix, open an issue first.

## Credits

### BitChord for Android

This app is a port of [BitChord](https://github.com/kushagrasinghx/BitChord) by [Kushagra Singh](https://github.com/kushagrasinghx), licensed under GPL-3.0. The design, the features and most of the behaviour come from that project, and the Android source is the reference for every module here. If you like the app, support the [upstream project](https://github.com/kushagrasinghx/BitChord).

Thanks also to the [contributors to BitChord for Android](https://github.com/kushagrasinghx/BitChord/graphs/contributors).

### Credited by the Android project

- [binimum](https://github.com/binimum/am-lyrics) for the Apple-style lyrics animation, which the iOS lyrics view ports from Android. binimum also runs the BiniLyrics and LyricsPlus services the app reads lyrics from.

### Third-party code and models

[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) lists every third-party work in this repository or linked into the app, with its licence. In short:

- [AMSMB2](https://github.com/amosavian/AMSMB2), which wraps libsmb2 (LGPL-2.1), for SMB shares.
- [Core ML](https://developer.apple.com/documentation/coreml) runs the converted Automix models on CPU and Apple Neural Engine. See [Automix models](docs/AUTOMIX-MODELS.md).
- [Orchard](https://github.com/SFG5453/Orchard) by SFG545. The Automix analyzer and several Automix files are ported from Orchard through BitChord for Android and stay under AGPL-3.0.
- The Beat This! beat model by CPJKU and the Open-Unmix vocals model by Inria and SigSep.
- Stream resolution follows NewPipe Extractor, InnerTubeX and zemer-cipher; the Discord integration ports Kizzy; the artwork colours port AndroidX Palette and ColorUtils.

### Services

Lyrics come from LRCLIB, Musixmatch, Genius, KuGou, PaxSenix, BetterLyrics, BiniLyrics, LyricsPlus, SimpMusic, Unison, Megalobiz and YouTube Music. Animated covers come from Apple Music, Tidal, Spotify and a community canvas index. Listen Together uses the BitChord Listen Together backend from the Android project. Thanks to the people who run these services.

## Disclaimer and legal notice

BitChord for iOS is an independent, community-driven third-party audio player and client. It is not associated with Google LLC, YouTube, YouTube Music, Apple Inc. or any of their parent companies.

- **No media hosting.** BitChord does not host, upload or store copyrighted music. It plays files you import, files on your own network shares, and streams from public or user-authenticated APIs.
- **Fair use and API usage.** This software is made for personal research, education and fair use. You are responsible for making sure your use complies with your local copyright laws and the YouTube Terms of Service.
- **No guarantee of service.** BitChord does not guarantee that any third-party platform will keep working with it.
- **Copyleft.** BitChord is free software under GPL-3.0. Anyone may sell or redistribute copies, but every distribution must come with the corresponding source under the same license.

## License

BitChord for iOS is licensed under the [GNU General Public License v3.0](LICENSE). It is a port of BitChord for Android, which is GPL-3.0, so the port carries the same license. The files ported from Orchard remain under the [GNU Affero General Public License v3.0](LICENSES/AGPL-3.0.txt), as their headers state. See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) for the full list.
