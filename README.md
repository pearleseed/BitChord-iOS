<div align="center">

<br/>

<img src=".github/assets/icon.png" alt="BitChord app icon" width="160" />

# BitChord for iOS

**A native YouTube Music player for iPhone and iPad**

Play your library offline, blend tracks with Automix and revisit your year in music.

[![Add to AltStore Classic](https://img.shields.io/badge/Add_to_AltStore_Classic-e5404f?style=for-the-badge)](https://altdirect.app/?url=https%3A%2F%2Fraw.githubusercontent.com%2Fpearleseed%2FBitChord-iOS%2Fmain%2Fsource.json&r=altstore)
[![Version](https://img.shields.io/github/v/release/pearleseed/BitChord-iOS?style=for-the-badge&labelColor=0d1117&color=e5404f)](https://github.com/pearleseed/BitChord-iOS/releases/latest)
[![License](https://img.shields.io/github/license/pearleseed/BitChord-iOS?style=for-the-badge&labelColor=0d1117)](LICENSE)
[![Platform](https://img.shields.io/badge/iOS-17%2B-0d1117?style=for-the-badge)](#requirements)

[Install](#install) · [What’s new](#version-134) · [Features](#features) · [Build](#building-from-source) · [Credits](#credits)

</div>

## Version 1.3.4

| Try it | Where to look |
| --- | --- |
| Start & skip faster | Tap any song or skip ahead — preloaded stream waiters wake immediately, expired direct URLs refresh before opening, and cached animated covers load sooner. |
| See animated covers | Play a supported track, including one saved in Downloads. Animated covers also appear on compatible Lock Screens with iOS 26 or later. |
| Explore faster | Open **Home** for Mood chips, a 3×3 Quick Picks grid, Play All song lists and Mix preview cards. |
| Discover & track your week | Tap **Surprise Me** on the time-of-day Discover banner and view your 7-day **Weekly Listening** chart on Home. |
| Customize Home | Tap the sliders button on **Home** to toggle content types and reorder sections. |
| Jump to a highlight | Open **...** in Now Playing and tap **Best Part** when a highlight is available. |
| Follow a mix | Watch the waveform and smoother animated Canvas transitions during Automix. |
| Control playback | Add the large Home Screen widget, Lock Screen widget or iOS 18 Control Center buttons. |

[Release notes](CHANGELOG.md) · [Download 1.3.4](https://github.com/pearleseed/BitChord-iOS/releases/tag/v1.3.4)

## Requirements

Use an iPhone or iPad running **iOS 17 or later** and a sideloading tool. BitChord is distributed through GitHub. Apple, Google and YouTube are unaffiliated with this project.

## Install

**AltStore Classic or SideStore**

[Add the BitChord source](https://altdirect.app/?url=https%3A%2F%2Fraw.githubusercontent.com%2Fpearleseed%2FBitChord-iOS%2Fmain%2Fsource.json&r=altstore) or paste the following address into **Sources → +**. Confirm **BitChord by pearleseed** and install BitChord.

```text
https://raw.githubusercontent.com/pearleseed/BitChord-iOS/main/source.json
```

**Manual IPA**

Download the IPA from [GitHub Releases](https://github.com/pearleseed/BitChord-iOS/releases/latest). Use AltStore, SideStore or Sideloadly to re-sign it. Keep both extensions and their shared app group enabled for widgets and link sharing. Before switching signing identities or reinstalling, export a backup and keep a separate copy of your local audio.

## Features

### Find and organize music

- Browse Home, Mixes, Explore, artist pages and credits. Search YouTube Music or an enabled source directly.
- Switch between personal and brand profiles. Choose Premium audio for eligible accounts and set separate Wi-Fi, cellular and add-on quality preferences.
- Import public Spotify playlists, edit playlist order, select queue entries to save and undo queue changes. Create local favorites and offline playlists.

### Playback and lyrics

- Choose gapless playback, crossfade or Automix. The bundled beat and vocal models analyze music on the device.
- Shape the sound with the equalizer, stereo widening, loudness normalization and silence skipping. Set a sleep timer with a fade or stop at the end of a track.
- View codec and audio pipeline details, choose animated artwork, or use the landscape player. The interface supports 16 languages.
- Follow line or word timing, adjust offsets, reorder providers and translate lyrics. Share a card or export a synced lyric video when the provider permits it.

### Library and listening history

- Keep downloaded playlists and liked tracks current. Control the streaming cache, import files, filter short recordings and browse SMB or WebDAV shares.
- Back up settings and listening history as JSON. Review a backup before confirming a restore. Audio files stay separate.
- Explore Replay by period and share listening statistics. Join a Listen Together session by invitation link, code or QR.

### Devices and services

- Use AirPlay, Lock Screen and Control Center playback controls, Home Screen widgets, Shortcuts and the Share extension.
- Connect ListenBrainz or show the current track and playback progress in Discord. Service availability depends on the account and provider.
- Connected Spotify library browsing, Google Drive backup, cross-device Replay merging and Last.fm require [configured builds](docs/BUILDING.md#optional-integrations). The public IPA ships without those credentials.
- CarPlay requires Apple’s audio entitlement. Siri and universal links depend on signing and device configuration. Version 1.2 has no Google Cast receiver support or watchOS companion.

## Building from source

Open `BitChord.xcworkspace` in Xcode 27, select **BitChord** and choose an iOS simulator. SwiftPM resolves AMSMB2 on first use.

```sh
git clone https://github.com/pearleseed/BitChord-iOS.git
cd BitChord-iOS
scripts/kit-test.sh
scripts/make-ipa.sh
```

The [build guide](docs/BUILDING.md) covers signing, optional integrations, project layout and packaging. See the [feature map](docs/FEATURES.md), [Automix models](docs/AUTOMIX-MODELS.md), [Android porting notes](docs/PORTING.md) and [validation results](docs/MODERNIZATION-VALIDATION.md) for implementation details.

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
