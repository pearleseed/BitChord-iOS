# Building BitChord for iOS

## What you need

- A Mac with Xcode 27.
- An Apple ID if you want to run the app on a device. The simulator needs no signing setup.

## Open the project

```sh
git clone https://github.com/pearleseed/BitChord-iOS.git bitchord-ios
cd bitchord-ios
open BitChord.xcworkspace
```

Open `BitChord.xcworkspace` and pick the `BitChord` scheme. Xcode resolves AMSMB2 on first open. Automix runs its native C++ analyzer alongside bundled Core ML models (see [Automix models](AUTOMIX-MODELS.md)).

## Signing for a device

The project includes the upstream signing settings and bundle identifiers. To run on your own device:

1. Select your team under Signing & Capabilities for the `BitChord`, `BitChordWidgetExtension` and `BitChordShareExtension` targets.
2. Change the bundle identifiers to a prefix you own. The app is `com.music.bitchord`, the widget is `com.music.bitchord.widget` and the Share extension is `com.music.bitchord.share`. The extensions must keep the app's identifier as their prefix.
3. Change the app group `group.com.music.bitchord` in the three files under `App/Config/*.entitlements` and in `App/SharedCore/SharedConstants.swift`. The widget and the Share extension read the app's data through this group. After a sideload, BitChord can also use a signer-advertised `ALTAppGroups` remapping of that group, provided both the app and extensions are granted access.

Do not commit these changes in a pull request.

## Optional integrations

A clean build leaves these values empty. The app reads them from the BitChord target’s Info.plist. Any value compiled into a public IPA can be extracted. Keep personal credentials and private keys out of commits and public builds.

| Integration | Build settings | When unconfigured |
| --- | --- | --- |
| Google Drive | `GOOGLE_DRIVE_CLIENT_ID`, optional `GOOGLE_DRIVE_REDIRECT_URI` (default `bitchord://google-drive-callback`) | Use manual JSON backup and restore. Cloud backup and Replay merging require Drive access. |
| Spotify library | `SPOTIFY_CLIENT_ID`, optional `SPOTIFY_REDIRECT_URI` (default `bitchord://spotify-callback`) | Public playlist link import is separate from browsing a connected account. |
| Last.fm | `LASTFM_API_KEY` and `LASTFM_API_SECRET` for a private build | Last.fm authentication, scrobbling and Replay genre data depend on credentials. |
| PaxSenix | Enter the key in Lyrics sources | Other enabled providers remain available. |

For an OAuth build, register the matching callback with the provider and make sure its scheme is registered in the app. Check sign-in, renewal and revocation with a test account before distributing a configured build. The Drive adapter requests the app data scope.

## Optional Spicy Lyrics source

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

## Command line

Run these commands from the repository root.

```sh
scripts/kit-test.sh                      # BitChordKit tests on the Mac, no simulator
scripts/kit-test.sh --filter LyricsTests # one module's tests
scripts/kit-build-ios.sh                 # compile BitChordKit for the iOS Simulator
scripts/app-build.sh                     # compile the app, extensions and test bundles
scripts/sim-test.sh                      # run the BitChord test plan on the "iPhone 16" simulator
scripts/make-ipa.sh                      # build an ad hoc signed Release IPA in build/
scripts/verify-ipa.sh build/BitChord-1.2-13.ipa   # check an IPA's signature and app-group entitlements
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
  SharedCore/             app group and Share extension handoff
  SharedWidget/           widget snapshots, artwork, views and shared intents
  BitChordTests/          app-hosted unit and view model tests
  BitChordUITests/        UI and end-to-end tests
  Config/                 Info.plists and entitlements
  BitChord.xctestplan     the scheme's test plan: BitChordTests and every BitChordKit test target
  BitChordSanitizers.xctestplan  Thread Sanitizer and Main Thread Checker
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
    AudioDSPAtomics       C11 atomics for the render thread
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

## Release checks

Keep the marketing version and build number in sync across the app and extensions. Build with `scripts/make-ipa.sh`. To keep separate builds, set `BITCHORD_IPA_DIR` to a different directory. The script signs the embedded frameworks, extensions and app, then checks the signature and shared group. Verify the three Info.plists and calculate the IPA checksum before publishing.

Publish the tag against the tested commit and attach one IPA. The [AltStore workflow](../.github/workflows/altstore.yml) validates the stable release download against GitHub’s asset digest, inspects its permissions and updates [source.json](../source.json) on main. Check the published source URL, version, size and checksum after release.
