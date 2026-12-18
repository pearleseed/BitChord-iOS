# Contributing to BitChord for iOS

Thank you for helping with BitChord for iOS. This guide covers how to propose a change, build and test the project, and what a pull request needs before review.

BitChord for iOS is a port of [BitChord for Android](https://github.com/kushagrasinghx/BitChord). Bugs that also happen on Android, and new features, usually belong upstream first. This repository takes iOS bugs, iOS-specific work, and ports of features that have already landed on Android.

## Proposing a change

- Open an issue before you start on a new feature, a refactor or a UI redesign, so the approach can be agreed first.
- Bug fixes, documentation fixes and small corrections can go straight to a pull request.
- Use Android as the behavioral reference. A change that makes the iOS app look or behave differently from Android needs a reason in the issue or the pull request.

## Branches and pull requests

Pull requests target `main`.

- Fork the repository and create a branch with a descriptive name, for example `fix/lyrics-offset` or `docs/build-steps`.
- Keep each pull request to one change. Do not mix refactors, reformatting or unrelated fixes into it.
- Keep your branch up to date with `main`.
- Describe what changed and why, and how you tested it. For UI changes, add screenshots or a short screen recording from a simulator or device.
- Do not commit your signing team, bundle identifiers, app group or API keys.
- Respond to review comments and keep the discussion on the code.

### Commit messages

Commits in this project name the area, then say what changed for the user in a full sentence:

```
Lyrics: kept on disk per track, used when nothing answers
Crossfade: the outgoing song no longer drops out as the next one starts
```

## Development setup

You need a Mac with Xcode 27. See [Building from source](README.md#building-from-source) for opening the workspace, signing for a device and the [optional integrations](docs/BUILDING.md#optional-integrations).

The scripts use `/Applications/Xcode.app` unless `DEVELOPER_DIR` points somewhere else.

## Build and test

```sh
scripts/kit-test.sh                       # BitChordKit tests on the Mac host, no simulator
scripts/kit-test.sh --filter LyricsTests  # one module's tests
scripts/kit-build-ios.sh                  # compile BitChordKit for the iOS Simulator
scripts/app-build.sh                      # compile the app, extensions and every test bundle
scripts/logs.sh                           # stream the Simulator's BitChord log (-l debug, -e errors, -s 10m, category)
scripts/sim-test.sh                       # the BitChord test plan on the "iPhone 16" simulator
scripts/sim-test.sh -only-testing:BitChordTests
```

The full gate is the `BitChord` scheme's test plan, `App/BitChord.xctestplan`. It runs `BitChordTests` and every `BitChordKit` test target:

```sh
xcodebuild test -workspace BitChord.xcworkspace -scheme BitChord \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

The UI tests in `BitChordUITests`, some of which need the network, are in a second test plan, `App/BitChordE2E.xctestplan`. Run it with `-testPlan BitChordE2E` added to the command above. Tests that call real services are skipped unless `BITCHORD_LIVE_TESTS=1` is set. The default run must stay offline and deterministic.

The [Tests workflow](.github/workflows/tests.yml) covers lint, Python tests, macOS package tests, the simulator plan and the offline UI suite. Scheduled and manually dispatched runs also exercise Thread Sanitizer. Simulator failures retain result bundles for seven days. Report the suites, skips and failures you observed.

```sh
scripts/lint.sh
python3 -m unittest discover -s scripts/tests
scripts/sim-test.sh -parallel-testing-worker-count 2
scripts/kit-test.sh --sanitize=thread
```

The default lint check uses the checked-in baseline for inherited warnings. Keep new violations out of the baseline. Xcode generates string symbols from the catalogs. To compare Android translations, run `python3 scripts/convert-strings.py <android-res-dir>` and review the candidate in `build/localization/` before merging individual keys.

### Reusing a local simulator

For repeated runs, choose a dedicated simulator from `xcrun simctl list devices available`. Set `BITCHORD_WARM_SIM_UDID` to its identifier in your shell. This overrides `BITCHORD_SIM_NAME` for both the build and the test. The runner waits for the usual device lock, boots that device if needed and leaves it running between invocations. The first run still pays for boot. The normal build and test plan remain in place.

```sh
export BITCHORD_WARM_SIM_UDID="REPLACE_WITH_SIMULATOR_UDID"
scripts/sim-test.sh
# Run further full or focused checks in this shell. When done with this device
xcrun simctl shutdown "$BITCHORD_WARM_SIM_UDID"
unset BITCHORD_WARM_SIM_UDID
```

Leave the variable unset for Xcode's default device lifecycle. A booted simulator consumes resources even between runs.

### Running focused tests

After an edit, pass one or more exact `Target[/Suite[/test]]` names to the focused runner. It batches them into one invocation of the existing kit or simulator script. The simulator still builds first and takes the usual device lock. Use `BITCHORD_SIM_NAME` for a different installed simulator.

```sh
scripts/focus_tests.py kit LyricsTests/LyricClockTests/testASeekWaitsForThePlayerToMoveAgain
scripts/focus_tests.py kit LyricsTests/LyricClockTests LyricsTests/LyricsOffsetTests
scripts/focus_tests.py sim BitChordTests/HomeFeedTests BitChordTests/HomeVisibilityTests
```

For a fix, reproduce the bug with a failing case first, then rerun its suite. For a feature, group related suites. Check the names and counts in the summary. Each selector needs at least one passing case. Failures, empty selections and skipped-only selections return a nonzero exit. A skipped case still needs its own verification. Use the original scripts for regex filters or additional flags. Keep the full regression checks at phase completion.

### Measuring test runs

The Tests job summary shows the revision, runner, device, package checkout cache, simulator boot request, build, audio probe, optional fallback, remaining boot wait and test time. A dash means no measurement. First-suite latency uses the embedded XCTest timestamp. The case-time sum excludes suite totals. Use the test step for elapsed time. The summary separates retry attempts from unique cases and checks every target in `App/BitChord.xctestplan`. Compare the test ID digest on the same revision, then check skips and failures separately.

After a completed run, include queue time and runner cleanup from the repository root with the GitHub CLI. Replace `RUN_ID` with the run number from its URL.

```sh
gh run view RUN_ID --json createdAt,updatedAt,jobs | python3 scripts/test_report.py --run
```

Run `python3 -m unittest discover -s scripts/tests` to check the reporting and simulator setup scripts without booting a device or changing the Mac's audio output.

### Testing conventions

- Prefer **Swift Testing** (`import Testing`, `@Suite`, `@Test`, `#expect`, `#require`, and parameterized `@Test(arguments:)`) for new unit and pure-logic tests in `BitChordKit`.
- Keep **XCTest** (`XCTestCase`) for `XCTMetric` performance benchmarks, `XCUITest` UI/accessibility suites, and test cases that depend on `XCTestCase` lifecycle hooks or UI test APIs.
- Use `TemporaryDirectory` / `EphemeralDefaults` (or `ShellTestSupport.makeTemporaryDirectory` in `App/BitChordTests`) instead of writing directly under `FileManager.default.temporaryDirectory`.
- Coordinate asynchronous work with `AsyncSignal` / `pollAsync` rather than `Thread.sleep` or arbitrary `Task.sleep` delays, and keep zero `!` force-unwraps and zero `swiftlint:disable` directives in test code.

### Comparing simulator startup

Pull requests and pushes to main run one full job with serial startup. In **Actions → Tests → Run workflow**, choose the branch containing the trial and set **startup** to `serial`, `overlap` or `compare`. Overlap requests boot before the build. Both modes check audio and wait for the same device before testing.

**Compare** runs six full jobs on one revision, one at a time, with three trials per mode. Budget roughly 3–4 runner hours based on the December 2026 runs. Each summary identifies its trial. Later jobs' trigger-to-start times include earlier jobs, so compare runner time and the interval from the first build or boot step to the first suite. Separate package cache misses and failed or cancelled runs. Repeat unmatched trials individually.

Keep the serial default unless overlap saves at least 90 seconds at the median to the first suite, with no increase in median runner time, skips, failures or retries. Require matching digests for all test IDs and for skipped IDs. Resolve incomplete or inconsistent attempt logs before comparing retries. Check the audio probe separately if it exceeds 60 seconds, and inspect install and launch logs if the test command takes over 90 seconds to reach its first suite.

## Code style

The repository has an `.editorconfig` for indentation and line endings: 4 spaces in Swift, 2 in C++ and shell scripts, LF line endings. Run `scripts/lint.sh` with Xcode and SwiftLint installed. Pass `--format` to apply the Xcode formatter before checking the app, package and tests. To format just one file, run `xcrun swift-format format -i path/to/file.swift`.

The project uses Xcode swift-format for layout and SwiftLint for additional checks. The SwiftLint profile allows short mathematical identifiers and intentional UTF-8 repair. Run `scripts/lint.sh --audit` to see all SwiftLint defaults, including size and complexity metrics. This separate audit reports existing findings and exits nonzero when it finds any.

### Porting

- Read the Kotlin before writing Swift. Keep the behaviour, including the edge cases the Kotlin comments explain, and drop Android plumbing.
- Port the Kotlin unit tests for the code you port.
- Name the Android file a Swift file ports in its header comment, as the existing files do.
- Where iOS cannot do what Android does, use the closest iOS equivalent and say so in a doc comment. [docs/PORTING.md](docs/PORTING.md) section 4 lists the equivalents already chosen.

### Modules

- All non-UI logic lives in `BitChordKit`, one module per subsystem. Screens live in `App/BitChord/Features/<Area>`.
- A module depends only on what `BitChordKit/Package.swift` declares. When a module needs something another module provides, it declares a small protocol and the app wires in the implementation. Shared types such as `Song` and `AppSettings` live in `BitChordCore`.
- Make public only what the app or another module uses. Everything else stays `internal`.
- Avoid generic top-level names such as `Client`, `Parser`, `Cache`, `Track`, `Settings` or `Store`. The app imports every module, so name types after their subsystem: `LyricsCache`, `InnerTubeClient`.
- Extensions on standard types (`String`, `Data`, `URL`) are `internal` or `fileprivate` unless they are part of the module's API.
- `BitChordKit` must also compile for macOS 14, so its tests run on the Mac host. Guard iOS-only frameworks such as `UIKit`, `AVAudioSession`, `CarPlay` and `WidgetKit` with `#if os(iOS)` or `#if canImport(UIKit)`.

### Code

- Swift 6 language mode. Use Swift concurrency (`async`/`await`, actors). UI-facing state is `@Observable` and `@MainActor`.
- Networking goes through an injectable session, so tests can inject the `URLProtocol` stubs in `BitChordTestSupport`.
- Store settings in `UserDefaults` (injectable suite), structured data in the owning module’s SQLite or JSON store, and credentials in the Keychain.
- Log with `BitChordLogging.logger("<Module>")` (`os.Logger`, subsystem `com.music.bitchord`, category set to the module name), not a hand-built `Logger(subsystem:category:)`. Use `DebugLog` outside the playback path and `TrackLog` inside it. Log decisions and failures, not per-frame or per-item progress. Watch the output with `scripts/logs.sh [-l debug] [-e] [category]`.
- Comment why the code does something, not what it does. No commented-out code. No TODO without an explanation.
- The app project uses synchronized folders. A new `.swift` file in a target's folder is compiled without editing the project file.

### Tests

- Use Swift Testing for pure logic and XCTest for UI and performance. Keep tests deterministic and offline by default.
- Put recorded API responses in the module's `Fixtures/` folder and load them with `Bundle.module`.
- Name test classes after the behaviour they check (`QueueShuffleTests`), not after the Android file.
- App tests go in `App/BitChordTests/<Area>`.

## Review

A maintainer reviews and approves every pull request before it merges. Review looks at correctness, fit with the Android behaviour and the module boundaries, and maintainability.

## Dependencies and licensing

BitChord for iOS is licensed under GPL-3.0. Everything you contribute, and every dependency, must be compatible with it. Files ported from Orchard keep their AGPL-3.0 headers; do not remove or weaken a licence header or a credit to another project.

The package has two third-party dependencies, AMSMB2 and ONNX Runtime. Do not add another unless the change cannot be done without it. A new dependency needs a reason in the pull request covering why it is necessary, its effect on app size, and its licence, and an entry in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
