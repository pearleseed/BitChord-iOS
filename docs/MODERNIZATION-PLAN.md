# BitChord-iOS: Comprehensive iOS Modernization & Swift 6 Migration Plan

> [!NOTE]
> This is a historical audit. Paths and counts refer to the pre-migration snapshot. See [validation results](MODERNIZATION-VALIDATION.md) for the current status.
>
> **Audit Scope & Execution Boundary**: This document is a repository-wide technical audit and implementation-ready modernization plan produced strictly from read-only inspection of the live codebase (`BitChord-iOS`, branch `main` at commit `1913372`) and read-only baseline compiler/linter diagnostics. **No source files were modified.** All findings distinguish verified file/line evidence and tool output from architectural recommendations.

---

## 1. Executive Summary

**BitChord-iOS** is a feature-rich native SwiftUI YouTube Music client for iPhone and iPad ported screen-for-screen from BitChord for Android (Kotlin/Compose/ExoPlayer/Media3). Unlike many early Android-to-iOS ports, the repository has already adopted several modern Apple foundations: `@Observable` (75 types; zero `ObservableObject` or `Combine`), `NavigationStack` (zero `NavigationView`), `actor` isolation (36 actors), Core ML `.mlmodelc` models (replacing ONNX Runtime), iOS 26 Liquid Glass adaptive surfaces, WidgetKit, App Intents, CarPlay, and an impressive **4,496 automated XCTest tests**.

However, our exhaustive audit of all **1,287 Swift files (288,134 LOC)**, **11 C++17 files (2,508 LOC)**, **19 SwiftPM targets**, **5 Xcode targets**, build configurations, scripts, and CI workflows reveals significant structural, concurrency, real-time audio, security, performance, and Apple-platform compliance gaps inherited directly from the Android/Kotlin port:

| Dimension | Verified Current Baseline | Target Modernized State |
| :--- | :--- | :--- |
| **Language & Concurrency** | `swift-tools-version: 5.10`, `SWIFT_VERSION = 5.0`, **0** `SWIFT_STRICT_CONCURRENCY` flags. Live `SWIFT_STRICT_CONCURRENCY=complete` scan on Xcode 27.3 / Swift 6.4.4 produced **1 hard compiler error** + **157 unique warnings** (plus `BitChordTests` blocked behind the app error). **111 `@unchecked Sendable`**, **71 `NSLock`**, **6 `nonisolated(unsafe)`**, **40 `Task.detached`**, **2 `DispatchSemaphore`**. | Full **Swift 6 language mode** (`swift-tools-version: 6.0`, `SWIFT_VERSION = 6.0`, `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES`), zero concurrency diagnostics, audited/minimized lock & `@unchecked Sendable` footprint, structured concurrency throughout. |
| **Real-Time Audio Safety** | **Critical**: Raw `os_unfair_lock` stored as Swift properties and locked inside `MTAudioProcessingTapProcessCallback`; heap allocation + `Logger.info` (`DSPChain.configure`) and `OSAllocatedUnfairLock` called on the CoreAudio render thread; deprecated Darwin `OSAtomic*` APIs; 736 LOC of dead duplicate `AudioDSP` tap/silence code. | Lock-free, allocation-free CoreAudio render path; `configure` strictly on prepare callback; modern atomics; `Accelerate`/`vDSP`-accelerated DSP; single unified tap/silence stack. |
| **Security & Privacy** | **Critical**: **Zero `PrivacyInfo.xcprivacy`** despite calling 4 Apple Required Reason API categories; **`NSAllowsArbitraryLoads = true`** globally; **WebDAV Basic Auth exfiltration** via unvalidated `<d:href>` URLs; Keychain uses backup-migratable `kSecAttrAccessibleAfterFirstUnlock`; **139 `.public` vs 1 `.private`** `os.Logger` calls leaking unscrubbed `URLError` URLs/hosts in Release; unrestricted SSRF & uninterruptible remote JS in `ModuleScriptEngine`. | Complete `PrivacyInfo.xcprivacy` manifests; ATS enforced (`NSAllowsLocalNetworking` only); WebDAV host authorization enforced; `ThisDeviceOnly` Keychain; scrubbed/private logging; hardened JSC & WebView sandboxing. |
| **Performance & Battery** | **Critical**: `@MainActor` `ReplaySyncEngine` runs up to 64 MB `zlib` gzip + JSON + disk I/O on main thread; `PartySyncCoordinator` polls every **700 ms** even when idle; `LyricsRepository` fires **14 concurrent HTTP requests per track** without cache-first lookup; `StreamFactsBook` writes up to **5,000 entries** into `UserDefaults.standard`; synchronous `CIContext` double Gaussian blur in WidgetKit provider; 120Hz `CADisplayLink` mutating `@Observable` in `PlayerDock`; full-file RAM copies in `MediaTagger` & `HLSClipAssembler`. | Zero heavy compression/serialization/disk I/O on `@MainActor`; reactive observation (0 idle polling); cache-first staggered lyrics; streaming file I/O; pre-rendered widget blur; Instruments-verified performance budgets. |
| **Apple Platform Standards** | Dynamic Type broken (`AppTheme.Typeface` + **120 fixed `.font(.system(size:))`** sites across 52 files vs 4 `@ScaledMetric`); **0** `colorSchemeContrast` checks; `ReduceTransparency` missed in sheets/MiniPlayer; **3,460 LOC** manual `L10n*.swift` despite `STRING_CATALOG_GENERATE_SYMBOLS = YES`; **232–244 missing translations** in 15 languages; Share Extension uses private `UIResponder`/`NSSelectorFromString` `openURL` hack and bundles `WidgetKit`/`CoreImage`. | Full Dynamic Type, High Contrast, Reduce Transparency, Reduce Motion; generated String Catalog symbols + complete localized pluralization; HIG-compliant Share Extension and iOS 18+/26 Tinted/Clear widgets. |
| **Quality, Tests & CI** | 4,496 XCTest tests, **0 Swift Testing**, **296 `Task.sleep`** + **20 `Thread.sleep`** calls; CI never runs `scripts/lint.sh`, `scripts/tests/`, or `BitChordE2E.xctestplan`; CI masks flakes with `-retry-tests-on-failure -test-iterations 2` & `-collect-test-diagnostics never`; **1,121 SwiftLint `--audit` violations** disabled; **954 LOC** of NO-GO feasibility prototypes shipped in production binaries. | CI gates lint, format, Python script tests, Swift 6 build, and TSan/MTC test runs; deterministic async tests; incremental Swift Testing adoption; zero dead prototypes; zero warnings/errors. |

**Recommendation**: Execute modernization in **7 dependency-ordered phases (32 discrete tasks: `MOD-001` through `MOD-032`)**, keeping the minimum deployment target at **iOS 17.0 / macOS 14.0** (preserving full backward compatibility while adopting iOS 18+/26+ capabilities via `#available`), preserving all Android backup/wire-format contracts, and shipping zero-regression increments gated by automated tests.

---

## 2. Current Architecture and Technology Assessment

### 2.1 Toolchain & Build Environment (Verified)
- **Host Toolchain**: Xcode `27.3` (`27C47`), Apple Swift `6.4.4` (`swiftlang-6.4.4.3.6`, `clang-2100.5.3.3`), `swiftlint 0.65.1`, `xcrun swift-format 6.4.4`.
- **Workspace**: [BitChord.xcworkspace](../BitChord.xcworkspace/contents.xcworkspacedata) pairing [BitChord.xcodeproj](../App/BitChord.xcodeproj/project.pbxproj) (`objectVersion = 77`, `PBXFileSystemSynchronizedRootGroup`) and local Swift package [Package.swift](../BitChordKit/Package.swift).
- **Platforms & Targets**:
  - `BitChordKit`: `swift-tools-version: 5.10`, `.iOS(.v17)`, `.macOS(.v14)` (macOS target enables fast host-side `swift test`). Contains **18 Swift library targets**, **1 C++17 target** (`AutomixAnalyzer`, `cxxLanguageStandard: .cxx17`, `.unsafeFlags(["-O3"])`), **1 test support target** (`BitChordTestSupport`), and **18 test targets**.
  - `App/BitChord.xcodeproj`: `IPHONEOS_DEPLOYMENT_TARGET = 17.0`, `TARGETED_DEVICE_FAMILY = "1,2"`, `SWIFT_VERSION = 5.0`, `CLANG_CXX_LANGUAGE_STANDARD = "gnu++20"`. Five targets: `BitChord`, `BitChordWidgetExtension`, `BitChordShareExtension`, `BitChordTests`, `BitChordUITests`.
- **External Dependencies**: Only **1 SPM package** — `AMSMB2` `4.0.3` (LGPL-2.1, wrapping C `libsmb2`, pinned in [Package.resolved](../BitChordKit/Package.resolved)). Plus two pre-compiled Core ML models (`23.98 MiB` total) in `BitChordKit/Sources/Automix/Models/`.

### 2.2 Codebase Scale Breakdown (Verified)

| Layer / Target | Files | LOC | Primary Role |
| :--- | ---: | ---: | :--- |
| `BitChordKit/Sources/` (18 Swift + 1 C++ + TestSupport) | 456 | 98,784 | All non-UI domain, networking, playback, DSP, Automix, lyrics, downloads, Replay, theming |
| `App/BitChord/` | 257 | 63,549 | SwiftUI screens, `AppModel`, `PlayerController`, CarPlay, App Intents, `L10n` |
| `App/Shared/` | 8 | 869 | App Group constants, widget views/art/snapshot, shared intents, link handoff |
| `App/BitChordWidget/` | 2 | 98 | WidgetKit bundle & timeline provider |
| `App/BitChordShare/` | 1 | 54 | UIKit Share Extension |
| `BitChordKit/Tests/` (18 test targets) | 341 | 66,835 | 3,384 XCTest unit/integration tests |
| `App/BitChordTests/` | 146 | 36,925 | 1,093 XCTest app-hosted tests |
| `App/BitChordUITests/` | 11 | 1,034 | 19 XCUITest & screenshot verification tests |
| **Total** | **1,222+ (1,287 `.swift` + 11 C/C++)** | **~290,642** | |

### 2.3 High-Level Current Architecture & Android Structural Carryover

```mermaid
flowchart TD
    subgraph AppTarget["App/BitChord (Swift 5.0, 63.5K LOC)"]
        Root["BitChordApp / RootView / AppDelegate"]
        GodModel["AppModel (1,184 LOC God Service Locator + AppModel.current)"]
        ChangeTracker["ChangeTracker (14 manual withObservationTracking loops)"]
        Views["SwiftUI Features (257 files, 3.4K LOC manual L10n, 120 fixed fonts)"]
        StaticReg["CollectionsStore Static Weak Registry ([unowned model])"]
        Root --> GodModel
        GodModel --> ChangeTracker
        GodModel --> Views
        Views -. "reads AppModel.current / AppSettings.shared" .-> GodModel
        Views --> StaticReg
    end

    subgraph Extensions["Extensions (App/Shared mis-scoped to Share)"]
        Widget["BitChordWidgetExtension (sync CIContext blur)"]
        Share["BitChordShareExtension (private UIResponder openURL)"]
    end

    subgraph Kit["BitChordKit (swift-tools 5.10, 98.8K LOC)"]
        Core["BitChordCore (1,454 LOC AppSettings + JSONFileStore + Keychain + Logs)"]
        Net["InnerTube / StreamResolution / Sources / NetworkLibrary (AMSMB2)"]
        Media["Playback / PlaybackQueue / PlaybackPolicy / AudioCache / AudioDSP"]
        Extras["Automix (+C++17 -O3 + 24MB CoreML) / Lyrics / Downloads / Replay / Canvas / Theming"]
    end

    GodModel --> Core
    GodModel --> Net
    GodModel --> Media
    GodModel --> Extras
    Extensions -. "App Group UserDefaults" .-> Core
```

**Core Architectural Strengths to Preserve**:
1. Clean separation of non-UI domain logic into 18 testable SwiftPM modules (`BitChordKit`) with fast macOS host test execution.
2. Zero `Combine` / `ObservableObject` / `NavigationView` / `try!` / `as!` / `swiftlint:disable` legacy cruft.
3. Minimal third-party dependency surface (only `AMSMB2`), with native Core ML replacing ONNX Runtime.
4. Explicit offline-first test discipline (`URLProtocolStub`, `EphemeralDefaults`, `BITCHORD_LIVE_TESTS` gating).

**Core Architectural Weaknesses (Android-Port Artifacts)**:
1. **Service-Locator God Objects**: `AppModel` (~1,184 LOC, ~45 subsystems, static `AppModel.current`), `AppSettings` (1,454 LOC, 115+ `SharedPreferences` keys), `PlaybackQueueController` (1,626 LOC), `AudioPlayerEngine` (~2,200+ LOC).
2. **Manual Reactive Glue**: 14 files use hand-rolled `ChangeTracker` recursive `withObservationTracking` loops, while `PlaybackPolicy` and `NetworkMonitor` manually fire `ObservationRegistrar` from `DispatchQueue.main.async` after `NSLock` mutations (mimicking Kotlin `StateFlow`).
3. **Flat JSON + `UserDefaults` Persistence**: No structured database; entire JSON indexes (`library.json`, `queue.json`, monthly Replay stats, 4,000-artist facts) and 5,000-entry loudness dictionaries (`UserDefaults.standard`) are serialized wholesale, often synchronously on `@MainActor`.
4. **Kotlin/Java Runtime Emulation**: Custom `InnerTubeJSON` DOM, `LenientJSON`, `JavaPriorityQueue` + AndroidX `ColorCutQuantizer` + scalar box blur, Java `String.hashCode()` filenames, `Deadline.swift`/`ResumeOnce`/`TimeoutRace`/`SharedWalk`/`SharedCalls`/`SerialGate` coroutine shims, and `DispatchSemaphore`-blocked `RemoteArtReader`.

---

## 3. Detailed Component-by-Component Audit

Every module, target, and infrastructure component was audited directly from source.

### 3.1 `BitChordKit` Core, Networking & Social Modules

#### `BitChordCore` (23 files, 4,818 LOC)
- **God Settings Class**: [AppSettings.swift](../BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift) (1,454 LOC) + [AppSettingsKeys.swift](../BitChordKit/Sources/BitChordCore/Settings/AppSettingsKeys.swift) (249 LOC) mirror Android `SharedPreferences` verbatim: 115+ properties, recursive `didSet` clamps (`L104-113`, `L148-157`, `L731-739`), fragile comma/`=` string serialization (`detailSongSorts` at `L1333-1344`), 11 synchronous Keychain IPC reads on `@MainActor` during `init()` (`L935`) caching all secrets in plaintext `@Observable` properties, write-on-read side effect in `migrateDownloadQuality()` (`L1321-1324`), hidden coupling with [SearchHistory.swift](../BitChordKit/Sources/BitChordCore/Settings/SearchHistory.swift) (`L1121-1140`), and an unsafe `default: return .bool` in `AppSettings.Key.kind` (`AppSettingsKeys.swift:164-190`).
- **Concurrency & Logging Bugs**:
  - [DiagnosticLog.swift](../BitChordKit/Sources/BitChordCore/Infrastructure/DiagnosticLog.swift#L19-L22): `public internal(set) static var shared` is a Swift 6 `#MutableGlobalVariable` error. `setEnabled(false)` vs `record()` (`L79-101`) races on `queue.async` without re-checking `isEnabled` inside `append()`, recreating deleted log files. Writes up to 16 MB without `FileProtectionType`.
  - [DebugLog.swift](../BitChordKit/Sources/BitChordCore/Infrastructure/DebugLog.swift#L46-L68) & [TrackLog.swift](../BitChordKit/Sources/BitChordCore/Infrastructure/TrackLog.swift#L110-L124): Emit unscrubbed `String(reflecting: error)` (including full `URLError` URLs/query params) to `os.Logger` with `privacy: .public` in Release builds, and `TrackLog.forTrack` (`L202-216`) allocates a fresh `DateFormatter()` per log line.
  - [KeychainStore.swift](../BitChordKit/Sources/BitChordCore/Infrastructure/KeychainStore.swift#L67): Uses `kSecAttrAccessibleAfterFirstUnlock` instead of `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`.
  - [NetworkMonitor.swift](../BitChordKit/Sources/BitChordCore/Infrastructure/NetworkMonitor.swift#L58-L117): `@unchecked Sendable` + `NSLock` + `DispatchQueue.main.async` calling `registrar.withMutation` with an empty closure *after* mutation.
  - [BitChordHTTP.swift](../BitChordKit/Sources/BitChordCore/Infrastructure/BitChordHTTP.swift#L52-L84): Hardcodes `"BitChord/v1.8"` User-Agent and leaves `timeoutIntervalForResource` at 7 days (good: disables cookies & URLCache).
  - [Song.swift](../BitChordKit/Sources/BitChordCore/Models/Song.swift#L302): `nonisolated(unsafe)` static regex literal (unnecessary since `Regex` is `Sendable` when constructed safely or wrapped).

#### `InnerTube` (33 files, 9,006 LOC)
- **Android Carryover**: Hand-rolled byte-level JSON DOM ([InnerTubeJSON.swift](../BitChordKit/Sources/InnerTube/InnerTubeJSON.swift) + extensions, 536 LOC) leaking domain state `var privateUploadOwner: String?` (`L80`) onto the generic JSON object; Kotlin stdlib shims in [InnerTubeText.swift](../BitChordKit/Sources/InnerTube/InnerTubeText.swift) (117 LOC); hardcoded `region = "US"` in [InnerTubeClient.swift](../BitChordKit/Sources/InnerTube/InnerTubeClient.swift#L28); 1,246-LOC monolith [SpotifyImport.swift](../BitChordKit/Sources/InnerTube/SpotifyImport.swift) duplicating fuzzy track matching from `Sources/TrackMatcher*.swift` and using incomplete 5-entity HTML decoding (`L514-548`).
- **Concurrency & Security**:
  - [YouTubeAuthStore.swift](../BitChordKit/Sources/InnerTube/YouTubeAuthStore.swift#L15-L77): Claims `Sendable` on a `final class` with zero synchronization across multi-step Keychain read-modify-write mutations (`upsertSession`, `removeAccount`).
  - [YouTubeAccountManager.swift](../BitChordKit/Sources/InnerTube/YouTubeAccountManager.swift#L126): Unstructured `Task.detached` for `ensureSessionScope()` never cancelled on sign-out.
  - [InnerTubeClient.swift](../BitChordKit/Sources/InnerTube/InnerTubeClient.swift#L126): Drops `scopeFetch = nil` (`L126, L289`) without calling `.cancel()`. [InnerTubeClient+EnsureVisitorData.swift](../BitChordKit/Sources/InnerTube/InnerTubeClient+EnsureVisitorData.swift#L13-L30) lacks in-flight coalescing and force-unwraps `URL(string:)!`.
  - [YouTubeLoginWebController.swift](../BitChordKit/Sources/InnerTube/YouTubeLoginWebController.swift#L79-L166): Uses shared `WKWebsiteDataStore.default()`, blindly allows all navigations, and wraps `evaluateJavaScript` without timeout or teardown cancellation (`L115-119`).
  - [SpotifyLibrary.swift](../BitChordKit/Sources/InnerTube/SpotifyLibrary.swift#L54-L71): Weak PKCE/CSRF fallback to `UUID()` if `SecRandomCopyBytes` fails; unvalidated `trimmedId` interpolated into URL path (`L503`); force-unwrapped URL (`L410`).

#### `StreamResolution` (25 files, 4,751 LOC)
- **Top Swift 6 Hotspot (22 compiler warnings)**:
  - [StreamCipherSolver.swift](../BitChordKit/Sources/StreamResolution/Cipher/StreamCipherSolver.swift) (10 warnings): Stores non-`Sendable` `UserDefaults?` (`L21`) and `PlayerScriptRuntime` (`L30`) inside an actor; orphans `loading` task without `.cancel()` (`L166, L172`); performs synchronous disk I/O and ~3 MB `JSContext.evaluateScript` on the actor's cooperative thread (`L218-295`) with no JS watchdog; stores full `player_configs.json` blob in `UserDefaults` (`L53-55, L338-342`).
  - [PlaybackHistoryTracker+Session.swift](../BitChordKit/Sources/StreamResolution/PlaybackHistoryTracker+Session.swift) (8 warnings) + `+TrackingRequest.swift` (1 warning): Non-`Sendable` `Session` captured across `@Sendable` closures + hand-rolled `SerialGate` (`NSLock`).
  - [InnerTubeStreamExtractor.swift](../BitChordKit/Sources/StreamResolution/InnerTubeStreamExtractor.swift#L131-L159): `catch` block swallows `CancellationError` and keeps walking remaining clients! Also flushes entire `minted` cache at 64 entries (`L340`) instead of LRU.
  - [WebViewPoTokenProvider.swift](../BitChordKit/Sources/StreamResolution/PoToken/WebViewPoTokenProvider.swift#L286-L296): `loadPage()` continuation lacks `withTaskCancellationHandler` (leaks hidden `WKWebView` up to 20s after `close()`).
  - [StreamVisitorDataStore.swift](../BitChordKit/Sources/StreamResolution/StreamVisitorDataStore.swift#L9-L53): Duplicates YouTube HTML shell regex scraping from `InnerTubeClient`, compiles fresh `NSRegularExpression` on every call (`L31-38`), and stores non-`Sendable` `UserDefaults?` in an actor.

#### `Sources` (36 files, 7,323 LOC)
- **Highest `@unchecked Sendable` Concentration (13 types) & Critical JSC Concurrency Bug**:
  - [ModuleScriptEngine+Call.swift](../BitChordKit/Sources/Sources/Module/ModuleScriptEngine+Call.swift#L65-L155) & [ModuleScriptEngine+ModuleScriptPool.swift](../BitChordKit/Sources/Sources/Module/ModuleScriptEngine+ModuleScriptPool.swift#L71-L110):
    1. Native `fetch()` (`L82`) and `setTimeout()` (`L107`) invoke JS `resolve`/`reject` on arbitrary Swift cooperative threads without synchronizing against `JSContext`.
    2. On timeout (`+Call.swift:17-20`), `ModuleScriptPool` immediately returns the `JSContext` to the pool (`+ModuleScriptPool.swift:72`) while in-flight async tasks still mutate that `JSContext`, and infinite JS loops hang the JS thread indefinitely.
    3. Pool waiters (`+ModuleScriptPool.swift:108-110`) lack `withTaskCancellationHandler`.
    4. **Security (SSRF & Unsigned Remote JS)**: `ModuleManager.swift:100-111` downloads unsigned remote JS (even over `http://`) and `__spine.fetch()` (`+Call.swift:125-150`) allows arbitrary `http://`/`https://` URLs including localhost/LAN/link-local IPs with arbitrary headers.
  - [SourceRegistry+TrackKey.swift](../BitChordKit/Sources/Sources/SourceRegistry+TrackKey.swift#L47-L111): Stores private addon tokens/URLs in plaintext `sources.json` outside Keychain.
  - [JioSaavnService.swift](../BitChordKit/Sources/Sources/JioSaavn/JioSaavnService.swift#L172-L271): Recompiles regex per call (`L172`), uses `CommonCrypto` DES-ECB, force-unwraps URLs (`L85, L231, L240`), and hardcodes spoofed `X-Forwarded-For` IP headers.
  - [SharedCalls.swift](../BitChordKit/Sources/Sources/Support/SharedCalls.swift#L83-L198): Duplicates `StreamResolution/SharedWalk` and spawns uncancelled waiter `Task`s.

#### `NetworkLibrary` (21 files, 3,057 LOC + `AMSMB2` 4.0.3)
- **Critical Security Vulnerability — WebDAV Credential Exfiltration**: [WebDavClient.swift](../BitChordKit/Sources/NetworkLibrary/WebDavClient.swift#L100-L147) resolves arbitrary absolute `<d:href>` URLs from PROPFIND XML (`L292-304`) and unconditionally attaches `Authorization: Basic ...` (`L143, L170, L205, L238, L264`, `+WebDavError.swift:22, 79`) without **ever calling** `credentials.shouldAuthorize(requestHost:)` ([WebDavConfig.swift:119](../BitChordKit/Sources/NetworkLibrary/WebDavConfig.swift#L119)).
- **Concurrency & Resource Bugs**:
  - [SmbConnection.swift](../BitChordKit/Sources/NetworkLibrary/SmbConnection.swift#L22-L24): `AmSmbShareSession` declares `private let lock = NSLock()` and **never acquires it**; lacks `deinit` to disconnect share.
  - [SmbConnectionPool.swift](../BitChordKit/Sources/NetworkLibrary/SmbConnectionPool.swift#L43-L80): Cold-start thundering herd opens N simultaneous SMB connections; retries non-`SmbError` AMSMB2 auth errors (risking account lockout).
  - [RemoteArtReader.swift](../BitChordKit/Sources/NetworkLibrary/RemoteArtReader.swift#L15-L192): Uses `DispatchSemaphore.wait()` on a 3-wide `OperationQueue` with Swift 6 data races on captured `var result` (`L96-112, L179-192`), lacks task cancellation, and downloads entire HTTP 200 responses into RAM if server ignores `Range`.
  - [RemoteAudioSources.swift](../BitChordKit/Sources/NetworkLibrary/RemoteAudioSources.swift#L76-L80): Opens an unused `SmbFileHandle` in `contentInfo()`.
  - `WebDavClient.listLibrary` (`L98-119`) and `SmbClient.listLibrary` (`L79-95`) omit `try Task.checkCancellation()`.

#### `Integrations` (15 files, 2,859 LOC)
- **Crasher & Retain Cycles**:
  - [DiscordGatewaySocket+OnMessage.swift](../BitChordKit/Sources/Integrations/DiscordGatewaySocket+OnMessage.swift#L158-L162): `UInt64(Date().timeIntervalSince(lastAck) * 1_000_000_000)` **traps fatally** if NTP/wall clock steps backwards (must use `ContinuousClock`).
  - [DiscordGatewaySocket+Configuration.swift](../BitChordKit/Sources/Integrations/DiscordGatewaySocket+Configuration.swift#L31): `loopTask` and `heartbeatTask` strongly capture `self` in infinite loops (permanent actor/WebSocket leak if dropped without `close()`); `waitBackoff` (`L251-260`) and `waitForSession` (`L271-290`) lack cancellation handlers.
  - [DiscordSuperProperties.swift](../BitChordKit/Sources/Integrations/DiscordSuperProperties.swift#L40-L41): 4 Swift 6 errors reading `@MainActor` `UIDevice.current` from nonisolated code.
  - [DiscordExternalAssets.swift](../BitChordKit/Sources/Integrations/DiscordExternalAssets.swift#L45-L64): Unbounded `[String: String]` artwork cache.
  - [ScrobbleTracker.swift](../BitChordKit/Sources/Integrations/ScrobbleTracker.swift#L30-L38): `parseDurationSeconds` only handles `"M:SS"`, silently breaking scrobbling for tracks >=1 hour; `noteStarted` (`L133`) fires untracked racing `Task`s.
  - [ScrobbleOutbox.swift](../BitChordKit/Sources/Integrations/ScrobbleOutbox.swift#L180-L233): Catches `CancellationError` as retryable failure, incrementing backoff.
  - [LastFMClient.swift](../BitChordKit/Sources/Integrations/LastFMClient.swift#L64): Allows `http://` for password-authenticated `fetchMobileSession`.

#### `ListenTogether` (21 files, 3,907 LOC)
- **Crashers, Polling & Concurrency**:
  - Force-unwrapped `URL(string:)!` from server/config strings in [PartyClient.swift:189](../BitChordKit/Sources/ListenTogether/PartyClient.swift#L189), [PartyClient+OnFrame.swift:110,117](../BitChordKit/Sources/ListenTogether/PartyClient+OnFrame.swift#L110-L117), [PartyClient+RefuseIfRecentlyKicked.swift:158-159](../BitChordKit/Sources/ListenTogether/PartyClient+RefuseIfRecentlyKicked.swift#L158-L159), and `pool.min(...)!` in [PartyServerClock.swift:79](../BitChordKit/Sources/ListenTogether/PartyServerClock.swift#L79).
  - [PartyPlayerBridge+PartySyncCoordinator.swift](../BitChordKit/Sources/ListenTogether/PartyPlayerBridge+PartySyncCoordinator.swift#L112-L119): Unconditional **700 ms polling loop** running indefinitely even when `!party.inParty` (~85 actor hops/min idle).
  - [PartyClient.swift:139-149](../BitChordKit/Sources/ListenTogether/PartyClient.swift#L139-L149): `stateStream()` `addContinuation`/`removeContinuation` race can leak dead continuations permanently; `sendControl` (`+RefuseIfRecentlyKicked.swift:97-108`) spawns unstructured per-message `Task`s (out-of-order delivery); `socketTask`/`pingTask`/`reportTask` (`L139-166`) strongly capture `self`; non-`@Sendable` closures stored on actors (`PartyClient.swift:56,94`, `PartySyncCoordinator:27`).
  - [PartyServerStore+PartyServerStore.swift](../BitChordKit/Sources/ListenTogether/PartyServerStore+PartyServerStore.swift#L137-L222): Holds `NSLock` across Keychain IPC and atomic disk writes; duplicates `NSLock.withLock` (also in `PartyServerClock.swift:102-108`); permits cleartext `http://`/`ws://` Bearer token transmission (`PartyServerStore.swift:92`, `JamInviteLink.swift:118-121`).
  - Production-exposed test hook `public func waitUntil(...)` (`PartyClient+OnFrame.swift:185-196`) and fragile `body.contains("\"ok\":true")` health check (`PartyClient.swift:243`).

---

### 3.2 `BitChordKit` Media, Playback, DSP, Automix & Data Modules

#### `Playback` (37 files, 6,609 LOC)
- **Critical Real-Time Audio Safety Violations**:
  - [AudioTap.swift](../BitChordKit/Sources/Playback/Audio/AudioTap.swift#L12-L135) & [SkipSilence+LiveSilenceDetector.swift](../BitChordKit/Sources/Playback/Audio/SkipSilence+LiveSilenceDetector.swift#L16-L121): Store raw `os_unfair_lock()` as Swift class properties (violating address stability) and lock inside CoreAudio's `MTAudioProcessingTapProcessCallback` render thread. Worse, `TapContext.process` (`AudioTap.swift:124-127`) invokes `processor.prepare(...)` -> `DSPChain.configure` (heap alloc/dealloc + `Logger.info` at `DSPChain.swift:118`) and `beginItem(...)` -> `LoudnessNormalizer.update` (`OSAllocatedUnfairLock` at `LoudnessNormalizer.swift:164`) **on the render thread**.
- **Swift 6 Diagnostics (19 warnings), Duplicate KVO & Deadlock Risk**:
  - [PlaybackDeck+CurrentItemChanged.swift](../BitChordKit/Sources/Playback/Engine/PlaybackDeck+CurrentItemChanged.swift#L37-L45): Registers **two duplicate KVO observers** on `loadedTimeRanges`.
  - [RemoteCommands.swift](../BitChordKit/Sources/Playback/System/RemoteCommands.swift#L90-L95): `onMain` uses `DispatchQueue.main.sync` off-main (deadlock hazard).
  - [AudioSessionEvents.swift:207](../BitChordKit/Sources/Playback/System/AudioSessionEvents.swift#L207): Non-`Sendable` `[any NSObjectProtocol]` accessed in nonisolated `deinit`.
  - `AudioPlayerEngine` spans 11 files (~2,200+ LOC, 50+ properties, 12+ unmanaged `Task` handles). Duplicates `AudioDSP`'s tap and silence detector stacks.

#### `AudioDSP` (19 files, 3,428 LOC)
- **Deprecated Atomics**: [LockFree.swift](../BitChordKit/Sources/AudioDSP/LockFree.swift#L18-L50) uses Darwin `OSAtomicAdd64Barrier` (`L33`) and `OSAtomicCompareAndSwap64Barrier` (`L47`) (deprecated since iOS 10 / macOS 10.12) + Swift 6 `#SendableClosureCaptures` warning (`L114`).
- **Scalar Android Ports & Dead Code**: Zero `Accelerate`/`vDSP` usage across `EqualizerProcessor`, `SpatialAudioProcessor`, `TransitionFilterProcessor`, and AOSP-ported `LoudnessNormalizer`. Ships **736 LOC of dead production code**: [AudioProcessingTap.swift](../BitChordKit/Sources/AudioDSP/AudioProcessingTap.swift) (117 LOC, tests-only) and [SilenceDetector.swift](../BitChordKit/Sources/AudioDSP/SilenceDetector.swift) (+ 2 extensions, 619 LOC — permanently disabled by `DSPProcessor.swift:125` yet still allocated and invoked on every audio render block in `DSPChain.swift:158`).

#### `PlaybackQueue` (20 files, 3,880 LOC)
- [LastPlayed.swift](../BitChordKit/Sources/PlaybackQueue/LastPlayed.swift#L30-L182): Unbounded `nonisolated(unsafe) static var writeQueues` dict (`L59`) + synchronous `writer.sync` blocking `@MainActor` on disk I/O (`L55, L112, L132, L173, L182`).
- [PartyPersonalQueueStash.swift](../BitChordKit/Sources/PlaybackQueue/PartyPersonalQueueStash.swift#L11-L119): `@unchecked Sendable` + `NSLock` + synchronous `JSONFileStore` I/O on caller thread.
- [PlaybackQueueController.swift](../BitChordKit/Sources/PlaybackQueue/PlaybackQueueController.swift) (+ 4 extensions): 1,626-LOC god controller with unbounded `sessionSongHistory: [Song]` (`L127`).

#### `PlaybackPolicy` (21 files, 4,136 LOC)
- 8 `@unchecked Sendable` + `NSLock` + manual `ObservationRegistrar` + `DispatchQueue.main.async` singletons porting Kotlin `object`/`StateFlow`.
- 6 Swift 6 warnings ([AudioRouting.swift:284](../BitChordKit/Sources/PlaybackPolicy/AudioRouting.swift#L284), [NerdStats+Publish.swift:105](../BitChordKit/Sources/PlaybackPolicy/NerdStats+Publish.swift#L105), [AudioFormatMeasurement.swift:179,187](../BitChordKit/Sources/PlaybackPolicy/AudioFormatMeasurement.swift#L179-L187)).
- [PolicySupport.swift](../BitChordKit/Sources/PlaybackPolicy/PolicySupport.swift#L41-L134): Duplicates `ResumeOnce` (`Downloads/MediaTagger`), duplicates `SourceTrackKey` (`Sources`), and ports Kotlin string helpers. `QualityUpgrade` spans 925 LOC coupled to global singletons.

#### `AudioCache` (20 files, 4,064 LOC)
- Ports ExoPlayer's `ChunkedDataSource` + `DynamicLruCacheEvictor` onto `bitchord-cache://` `AVAssetResourceLoaderDelegate` with `objc_setAssociatedObject` (`nonisolated(unsafe)` sentinel at [AudioStreamCache.swift:87](../BitChordKit/Sources/AudioCache/AudioStreamCache.swift#L87)).
- 6 `@unchecked Sendable` + `NSLock` classes; `AudioCacheEvictor.swift:149-192` uses an `O(n)` sorted `Array` for LRU eviction; `AudioCacheStore+Finish.swift:42-51` calls `F_BARRIERFSYNC` + full JSON index rewrite per fragment; duplicates `FragmentedMP4Durations.swift` (173 LOC).

#### `Automix` (27 files, 7,398 LOC) & `AutomixAnalyzer` (11 C++17 files, 2,508 LOC)
- **Dead Production Code**: [BeatLoopPolicy.swift](../BitChordKit/Sources/Automix/BeatLoopPolicy.swift) (385 LOC, NO-GO T38 prototype, tests-only); dead `AutomixAnalysisBudget.inferenceThreads` (`AutomixModelSession.swift:29-35`).
- **Core ML & Persistence Bugs**:
  - [AutomixModelSession.swift](../BitChordKit/Sources/Automix/AutomixModelSession.swift#L233-L253): ANE fallback calls `release()` + `openModel(.cpuOnly)` outside `lock` (concurrency race); `isAvailable` (`L160`) synchronously loads `MLModel`; heavy temporary array churn (`L255-453`).
  - [AutomixAnalysisStore.swift](../BitChordKit/Sources/Automix/AutomixAnalysisStore.swift#L49-L170): Java 32-bit `String.hashCode()` filenames (`L166-170`, collision risk), synchronous `prune()` enumerating 2,000+ files on every `save()` (`L114-151`), **missing `isExcludedFromBackup = true`** (`L49-54`), and unbounded `known` dictionary (`L62`).
  - [TrackAnalyzer.swift](../BitChordKit/Sources/Automix/TrackAnalyzer.swift#L41-L114): `@unchecked Sendable` + `NSLock` + 10+ never-evicted process-lifetime dictionaries.
- **C++ Bridge & Build Flags**:
  - [Package.swift:95](../BitChordKit/Package.swift#L95): `.unsafeFlags(["-O3"])` blocks versioned SPM consumption; mismatch with `project.pbxproj`'s `gnu++20`.
  - [automix_analyzer_bridge.cpp](../BitChordKit/Sources/AutomixAnalyzer/automix_analyzer_bridge.cpp#L31-L215): Triple PCM buffer copies (`CopyIn` -> `CopyOut` -> Swift `[Float]`), locale-sensitive `snprintf("%.6g")` JSON serialization across FFI, and wasted computation of unused chroma/energy/loudness features.

#### `Lyrics` (41 files, 7,833 LOC)
- **Battery & Network Fan-Out**: [LyricsRepository.swift](../BitChordKit/Sources/Lyrics/Repository/LyricsRepository.swift#L121-L244) launches **up to 14 concurrent HTTP requests simultaneously** on every track play (after an upfront 2.5s BiniLyrics ISRC lookup) and **only reads `LyricsDiskStore` as a fallback when all network providers return nil** — never cache-first.
- [LyricsDiskStore.swift](../BitChordKit/Sources/Lyrics/Repository/LyricsDiskStore.swift#L41-L75): Synchronous disk I/O on caller thread + probabilistic `Task.detached` full-directory `stat` prune of 3,000 files.

#### `Downloads` (24 files, 7,616 LOC)
- **Background Jetsam OOM Risk**: [MediaTagger.swift](../BitChordKit/Sources/Downloads/MediaTagger.swift#L190-L200) maps entire `.m4a`/lossless audio files into memory and allocates a second full copy during tagging — risking OOM termination during background `URLSession` relaunches.
- **Concurrency Bug**: `TimeoutRace<T>` (`MediaTagger.swift:336-388`) has a cancellation race and **never cancels its sleep `Task`** when `operation()` finishes early. [DownloadTransport.swift:76-109](../BitChordKit/Sources/Downloads/DownloadTransport.swift#L76-L109) uses `@unchecked Sendable` + `NSLock` + `URLSession!`. [DownloadManager+IsQueuedOrRunning.swift:122](../BitChordKit/Sources/Downloads/DownloadManager+IsQueuedOrRunning.swift#L122) has a Swift 6 sending warning.
- **Main-Actor I/O & God Files**: Synchronous whole-file JSON writes on `@MainActor` in `DownloadLibrary`, `DownloadManager`, `SavedListSync`; oversized files (`SavedListSync.swift` 697 LOC, `FormatEligibility.swift` 598 LOC, `Downloader` 904 LOC); triplicated `FragmentedMP4Durations.swift` (119 LOC).

#### `Replay` (20 files, 6,575 LOC)
- **Critical Main-Actor Bottleneck**: [ReplaySyncEngine.swift](../BitChordKit/Sources/Replay/ReplaySyncEngine.swift#L79-L80) (531 LOC) is `@MainActor`, executing `stats.exportAll()`, C `zlib` `DriveGzip` compression/decompression (up to 64 MB), JSON encode/decode, and disk I/O on the **main thread**.
- **Data Races**: [ReplayArtistFacts.swift](../BitChordKit/Sources/Replay/ReplayArtistFacts.swift#L48-L79) exposes unsynchronized mutable `var` properties on `@unchecked Sendable`; non-`@Sendable` clock closures stored in `ReplayListeningStats`, `ReplayListeningRecorder`, `ReplayArtistFacts`; `ReplayRecorder.swift:75-104` holds a lock across nested lock + synchronous monthly JSON disk flush; `DriveAPIClient.swift:66-96` force-unwraps `URLComponents(string:)!`.
- **God Coordinator & Scalability**: [DriveBackupCoordinator.swift](../BitChordKit/Sources/Replay/DriveBackupCoordinator.swift) (795 LOC) mixes `UserDefaults(suiteName:)` prefs, OAuth retry, device management, scheduling, and 7 closure hooks. `ReplayListeningStats` re-serializes monthly JSON every ~30s and scans all months on `noteMetadata(_:)`.

#### `Canvas` (16 files, 3,060 LOC)
- **Concurrency & OOM**: [CanvasClipCache.swift](../BitChordKit/Sources/Canvas/CanvasClipCache.swift#L23-L198) performs filesystem reads/writes outside its `NSLock` (racing `clear()`/`evictIfNeeded()`), enumerates the directory twice + runs `O(n log n)` `attributesOfItem` syscalls inside `NSLock`, and loads entire MP4s into RAM via `session.data(from:)`. [HLSClipAssembler.swift:31](../BitChordKit/Sources/Canvas/HLSClipAssembler.swift#L31) buffers up to **40 MB** of CMAF segments in memory.

#### `Theming` (15 files, 3,465 LOC)
- **AndroidX Literal Port**: [ColorCutQuantizer.swift](../BitChordKit/Sources/Theming/ColorCutQuantizer.swift) (`JavaPriorityQueue`), [ColorUtilsPort.swift](../BitChordKit/Sources/Theming/ColorUtilsPort.swift) (`javaRound`), and [ArtworkPixels.swift](../BitChordKit/Sources/Theming/ArtworkPixels.swift) (scalar un-premultiply, nearest-neighbor scaling, 3-pass scalar box blur instead of `vImageBoxConvolve_ARGB8888` / `CIGaussianBlur`).
- [ArtworkPaletteCache.swift](../BitChordKit/Sources/Theming/ArtworkPaletteCache.swift#L27-L297): Hand-rolled `LinkedHashMap` with `O(n)` eviction scans and **zero `didReceiveMemoryWarningNotification` eviction**; spawns `Task.detached` per cache miss and per Canvas video frame.

---

### 3.3 `App/BitChord`, `App/Shared`, Extensions & Xcode Project

#### `App/BitChord` (257 files, 63,549 LOC)
- **Entry, God Model & Lifecycle**:
  - [AppModel+AppModel.swift](../App/BitChord/Services/AppModel+AppModel.swift) (682 LOC) + [AppModel+Live.swift](../App/BitChord/Services/AppModel+Live.swift) (449 LOC): Owns ~45 subsystems, exposes static `AppModel.current` read directly in SwiftUI `@State` initializers (`NowPlayingScreen.swift:33-36`), hits the **sole hard Swift 6 compiler error** (`AppModel+AppModel.swift:125:63`), calls `Mirror(reflecting: route)` on every `.active` transition (`AppModel+Live.swift:245`), and calls `beginBackgroundTask(withName: "offline-backup")` with **no `expirationHandler`** (`AppModel+Live.swift:286-290`, risking `0x8badf00d` crashes).
  - [DSPProcessor.swift](../App/BitChord/Services/DSPProcessor.swift#L41-L66): Writes up to **5,000 `[String: Double]` loudness entries** into `UserDefaults.standard` on every new track.
  - [ChangeTracker.swift](../App/BitChord/Services/ChangeTracker.swift#L10-L45): 4 Swift 6 warnings, no `deinit` cancelling observation, used in 14 files as manual reactive glue.
  - [CollectionsStore+Entry.swift](../App/BitChord/Features/Collections/CollectionsStore+Entry.swift#L15-L72): Global `[ObjectIdentifier: Entry]` registry capturing `[unowned model]` in 5 async closures (crash hazard if tasks outlive `AppModel`).
  - **Oversized Feature Models & Duplication**: `SpotifyLibrarySession.swift` (1,080 LOC) and `DriveBackupSession.swift` (516 LOC) duplicate `ASWebAuthenticationSession` + `OAuthCallbackGate`; `CollectionsStore+AddToPlaylists.swift` (809 LOC); `SearchModel.swift` (715 LOC); `Deadline.swift` (`Task.detached` leak on timeout).
- **UI Rendering & UIKit Interop**:
  - [PlayerDock+AllowsPull.swift](../App/BitChord/Features/NowPlaying/PlayerDock+AllowsPull.swift#L293-L314): 120Hz `CADisplayLink` mutates `@Observable var fraction` every frame, invalidating 4 views + `GeometryReader` at 120Hz, with no `deinit`.
  - [LyricsPanel+LyricRowButtonStyle.swift:304](../App/BitChord/Features/Lyrics/LyricsPanel+LyricRowButtonStyle.swift#L304): Unpaused `TimelineView(.animation)` ignoring `prefersReducedMotion`. [PlayerControls.swift:219](../App/BitChord/Features/NowPlaying/PlayerControls.swift#L219): Continuous 30Hz shimmer even while paused.
  - [NowPlayingScreen.swift:173-182](../App/BitChord/Features/NowPlaying/NowPlayingScreen.swift#L173-L182): 2-second `while !Task.isCancelled` polling loop for party state.
  - [SettingsComponents+SettingsChoice.swift:164-183](../App/BitChord/Features/Settings/SettingsComponents+SettingsChoice.swift#L164-L183): `SearchFieldRedraw` fragile UIKit navigation-bar hierarchy hack.
  - [DiscordLoginScreen.swift:88-184](../App/BitChord/Features/Account/DiscordLoginScreen.swift#L88-L184): Shared `WKWebsiteDataStore.default()`, spoofs UA, scrapes `localStorage` token (Discord ToS), never clears cookies on sign-out, leaves retry `Task` uncancelled in `tearDown()`.
  - [RootView.swift:37](../App/BitChord/App/RootView.swift#L37): `.id(model.languageRevision)` destroys entire tab tree on language switch.
- **Accessibility & Localization**:
  - [Theme.swift:21-31](../App/BitChord/Components/Theme.swift#L21-L31) (`AppTheme.Typeface` 9 fixed sizes) + **120 `.font(.system(size:))`** across 52 files vs only **4 `@ScaledMetric`** properties.
  - **0** `colorSchemeContrast` checks; `accessibilityReduceTransparency` missing in [AdaptiveSurfaces.swift:33-46](../App/BitChord/Components/AdaptiveSurfaces.swift#L33-L46) (`AdaptiveSheetBackground`) and [MiniPlayer.swift:171-187](../App/BitChord/Components/MiniPlayer.swift#L171-L187).
  - **3,460 LOC** manual `L10n*.swift` (12 files) despite `STRING_CATALOG_GENERATE_SYMBOLS = YES`; `Localizable.xcstrings` has 9 raw auto-extracted keys, **232–244 missing translations** across 15 languages, and English-only `count == 1 ? ... : ...` plural ternaries (`L10n.swift:71, 93`).
- **System Surfaces & Dead Code**:
  - [PlayMusicIntents.swift](../App/BitChord/Intents/PlayMusicIntents.swift): 3 Swift 6 `static var` warnings; `PlaySearchIntent` throws `PlayMusicIntent`'s error (`L65`); English-only `BitChordShortcuts` phrases.
  - Ships **569 LOC of NO-GO prototypes** in Release `BitChord.app`: [ReceiverEligibility.swift](../App/BitChord/Features/NowPlaying/ReceiverEligibility.swift) (340 LOC) and [CompanionSnapshot.swift](../App/BitChord/Intents/CompanionSnapshot.swift) (229 LOC).

#### `App/Shared`, `App/BitChordWidget`, `App/BitChordShare`
- [SystemIntents.swift:63-117](../App/Shared/SystemIntents.swift#L63-L117): 15 Swift 6 `#MutableGlobalVariable` warnings (`static var` instead of `static let` on 5 `AudioPlaybackIntent`s) + `nonisolated(unsafe) static var handlerOverride` (`L49`).
- [NowPlayingProvider.swift:21-37](../App/BitChordWidget/NowPlayingProvider.swift#L21-L37) & [WidgetArt.swift:42-83](../App/Shared/WidgetArt.swift#L42-L83): Runs **two `CIFilter.gaussianBlur()` passes synchronously via `CIContext.createCGImage`** on every timeline reload for all 3 widgets; [WidgetViews.swift](../App/Shared/WidgetViews.swift) lacks `widgetRenderingMode`/`.widgetAccentable()` for iOS 18+ Tinted / iOS 26 Clear Home Screens.
- [ShareViewController.swift:20-53](../App/BitChordShare/ShareViewController.swift#L20-L53): 2 Swift 6 sending warnings; walks `UIResponder` chain and invokes `openURL:options:completionHandler:` via `NSSelectorFromString` + `unsafeBitCast` IMP; shows a completely transparent `UIViewController` with zero feedback on fallback.
- **Target Scoping Defect**: [project.pbxproj:275-278](../App/BitChord.xcodeproj/project.pbxproj#L275-L278) synchronizes all 8 `App/Shared/` files into `BitChordShareExtension`, linking `WidgetKit`, `CoreImage`, `AppIntents`, and SwiftUI widget views into the Share Extension unnecessarily.

#### `App/Config/` & `project.pbxproj`
- **Zero `PrivacyInfo.xcprivacy`** across all targets.
- [BitChord-Info.plist](../App/Config/BitChord-Info.plist): `NSAllowsArbitraryLoads = true` (`L48-49`), unused `com.music.bitchord.analysis` BGTask (`L7`) & `processing` background mode (`L80`), plaintext `LASTFM_API_SECRET` binding (`L34-35`).
- [project.pbxproj](../App/BitChord.xcodeproj/project.pbxproj): `SWIFT_VERSION = 5.0`, no `SWIFT_STRICT_CONCURRENCY`, hardcoded `DEVELOPMENT_TEAM = 3MZSQLPMVV` (`L510, L572`), `ENABLE_PREVIEWS = YES` in Release (`L639`), unused `INFOPLIST_KEY_NSAppleMusicUsageDescription` (`L611, L645`).

#### Testing, CI & Tooling (`BitChordKit/Tests`, `App/BitChordTests`, `App/BitChordUITests`, `scripts/`, `.github/`)
- **4,496 XCTest tests, 0 Swift Testing**, **296 `Task.sleep`** + **20 `Thread.sleep`** calls; global singletons (`OriginalVersion.shared`, `TrackLog.shared`, `DiagnosticLog.shared`) and raw `FileManager.default.temporaryDirectory` writes in 35 files block parallel testing.
- [tests.yml](../.github/workflows/tests.yml) never runs `scripts/lint.sh`, `scripts/tests/` (4 Python test files), `scripts/kit-test.sh`, or `BitChordE2E.xctestplan`; [ci-test.sh:64-65](../scripts/ci-test.sh#L64-L65) masks flakes with `-retry-tests-on-failure -test-iterations 2` and disables diagnostics (`-collect-test-diagnostics never`).
- [App/BitChord.xctestplan](../App/BitChord.xctestplan) has empty `"options": {}` (no TSan, ASan, MTC, or coverage).
- [.swiftlint.yml](../.swiftlint.yml) disables 12 rules (hiding **1,121 `--audit` violations**) with 0 `opt_in_rules` / `analyzer_rules`.
- ~6.5 GB of local build outputs + unignored `.superpowers/` and `.worktrees/` directories in workspace root.

---

## 4. Complete Inventory of Technical Debt and Identified Issues

| ID | Category | Severity | Summary & Evidence | Target Task |
| :--- | :--- | :--- | :--- | :--- |
| TD-01 | Security | **Critical** | WebDAV Basic Auth credential exfiltration via arbitrary `<d:href>` without `shouldAuthorize(requestHost:)` (`WebDavClient.swift:100-147,292-304`) | `MOD-005` |
| TD-02 | Privacy | **Critical** | Missing `PrivacyInfo.xcprivacy` across all targets despite 4 Required Reason API categories (`UserDefaults`, file timestamps, disk space, boot time) | `MOD-006` |
| TD-03 | Security | **Critical** | Global `NSAllowsArbitraryLoads = true` in `BitChord-Info.plist:48-49` + cleartext HTTP auth in `LastFMClient`, `WebDavConfig`, `PartyServerStore`, `ModuleManager` | `MOD-005`, `MOD-006` |
| TD-04 | Real-Time Audio | **Critical** | Raw `os_unfair_lock` Swift properties locked + `DSPChain.configure` (heap alloc + `Logger.info`) & `OSAllocatedUnfairLock` called inside `MTAudioProcessingTapProcessCallback` (`AudioTap.swift:12-135`, `LiveSilenceDetector.swift:16-121`) | `MOD-010` |
| TD-05 | Concurrency / Swift 6 | **Critical** | Codebase compiles in Swift 5.0 / tools 5.10 without strict concurrency: **1 error** (`AppModel+AppModel.swift:125`) + **157 unique warnings** + **111 `@unchecked Sendable`** masking real data races (`ReplayArtistFacts`, `CanvasClipCache`, `YouTubeAuthStore`, `AmSmbShareSession` dead lock, `ModuleScriptEngine` cross-thread JSC) | `MOD-013`, `MOD-014`, `MOD-015` |
| TD-06 | Stability | **Critical** | Runtime crashers: `UInt64(Date().timeIntervalSince(...))` negative wall-clock trap (`DiscordGatewaySocket+OnMessage.swift:158-162`), force-unwrapped server URLs (`PartyClient*.swift`), missing `expirationHandler` on `beginBackgroundTask` (`AppModel+Live.swift:286-290`) | `MOD-008` |
| TD-07 | Security | **Critical** | Unrestricted SSRF + cleartext HTTP + unsigned remote JS + uninterruptible JS infinite-loop hang + cross-thread `JSContext` pool corruption (`ModuleScriptEngine+Call.swift:17-155`, `+ModuleScriptPool.swift:71-72`) | `MOD-008`, `MOD-014` |
| TD-08 | Security / Privacy | **Critical** | Keychain uses `kSecAttrAccessibleAfterFirstUnlock` instead of `ThisDeviceOnly` (`KeychainStore.swift:67`); **139 `.public` vs 1 `.private`** `os.Logger` calls logging unscrubbed `URLError`s/hosts in Release (`DebugLog.swift:46-68`); `bitchord.log` lacks `FileProtectionType` | `MOD-007` |
| TD-09 | Performance | **Critical** | `@MainActor` `ReplaySyncEngine` (531 LOC) executes up to 64 MB `zlib` gzip + JSON + disk I/O on main thread (`ReplaySyncEngine.swift:79-80`) | `MOD-021` |
| TD-10 | Performance / Battery | **Critical** | `LyricsRepository` fires **14 concurrent HTTP requests per track** with no cache-first path (`LyricsRepository.swift:121-244`); `PartySyncCoordinator` polls every **700 ms** even when idle (`PartySyncCoordinator.swift:112-119`) | `MOD-022` |
| TD-11 | Security / Privacy | **High** | Shared `WKWebsiteDataStore.default()` & unvalidated navigations in `YouTubeLoginWebController` & `DiscordLoginScreen`; weak PKCE `UUID()` fallback & path interpolation in `SpotifyLibrary.swift:54-71,503`; unbounded backup `Data(contentsOf:)` in `SettingsScreen.swift:171` | `MOD-008`, `MOD-009` |
| TD-12 | Memory / OOM | **High** | `MediaTagger.swift:190-200` double-loads entire `.m4a` in RAM (background jetsam risk); `HLSClipAssembler.swift:31` buffers up to 40 MB in RAM; `StreamFactsBook` writes 5,000 entries to `UserDefaults.standard` (`DSPProcessor.swift:41-66`); `Theming` & `TrackAnalyzer` & `DiscordArtworkCache` have unbounded/no-memory-warning caches | `MOD-023` |
| TD-13 | Accessibility | **High** | Dynamic Type broken (`AppTheme.Typeface` + **120 `.font(.system(size:))`** across 52 files vs 4 `@ScaledMetric`); **0** `colorSchemeContrast`; `ReduceTransparency` missed in `AdaptiveSheetBackground`/`MiniPlayer`; `LyricsSkeleton` ignores `prefersReducedMotion` | `MOD-026`, `MOD-027` |
| TD-14 | Localization | **High** | 3,460 LOC manual `L10n*.swift` despite `STRING_CATALOG_GENERATE_SYMBOLS = YES`; 232–244 missing translations across 15 languages; 9 auto-extracted junk keys; English-only `count == 1` plural ternaries; English-only `AppShortcuts` | `MOD-028`, `MOD-029` |
| TD-15 | System Surfaces | **High** | `ShareViewController.swift:35-53` private `UIResponder`/`NSSelectorFromString` `openURL` hack; `App/Shared` compiles `WidgetKit`/`CoreImage` into Share Extension; WidgetKit runs synchronous double `CIContext` Gaussian blur on timeline reload and lacks Tinted/Clear rendering support | `MOD-003`, `MOD-024`, `MOD-029` |
| TD-16 | Dead Code & Build | **High** | 954 LOC of NO-GO prototypes (`ReceiverEligibility`, `CompanionSnapshot`, `BeatLoopPolicy`) + 736 LOC dead `AudioDSP` duplicates shipped in production; `ENABLE_PREVIEWS = YES` in Release; unused `NSAppleMusicUsageDescription` & `com.music.bitchord.analysis` BGTask; hardcoded `DEVELOPMENT_TEAM`; `AutomixAnalyzer` `.unsafeFlags(["-O3"])` | `MOD-002`, `MOD-003` |
| TD-17 | Concurrency / Leaks | **High** | `DiscordGatewaySocket` & `PartyClient` strong `self` infinite-loop retain cycles; `PartyClient.stateStream()` continuation leak; `RemoteCommands` `DispatchQueue.main.sync`; `Download` `TimeoutRace` sleep leak; `InnerTubeStreamExtractor` & `ScrobbleOutbox` swallowing `CancellationError`; `CollectionsStore` `[unowned model]` static registry | `MOD-012`, `MOD-014`, `MOD-016`, `MOD-017` |
| TD-18 | Architecture | **High** | God objects: `AppModel` (1,184 LOC), `AppSettings` (1,454 LOC), `PlaybackQueueController` (1,626 LOC), `AudioPlayerEngine` (2,200+ LOC), `SpotifyImport` (1,246 LOC), `SpotifyLibrarySession` (1,080 LOC), `DriveBackupCoordinator` (795 LOC); `ChangeTracker` manual loops; duplicate OAuth/MP4/matching code | `MOD-017`, `MOD-018`, `MOD-019` |
| TD-19 | Performance | **High** | `PlayerDock` 120Hz `CADisplayLink` mutating `@Observable` (no `deinit`); `LastPlayed` & `DownloadLibrary` synchronous `@MainActor` JSON I/O; `AutomixAnalysisStore` sync 2,000-file `prune()` + Java 32-bit `hashCode` + missing `isExcludedFromBackup`; `AudioCacheEvictor` `O(n)` array; `PlaybackDeck` duplicate KVO; `TrackLog` per-line `DateFormatter`; `AutomixAnalyzer` triple PCM copies + C++ JSON FFI | `MOD-012`, `MOD-021`, `MOD-022`, `MOD-023`, `MOD-024` |
| TD-20 | DSP / Legacy APIs | **High** | Deprecated Darwin `OSAtomicAdd64Barrier`/`OSAtomicCompareAndSwap64Barrier` (`LockFree.swift:33,47`); scalar Swift DSP without `Accelerate`/`vDSP`; scalar Swift 3-pass box blur & `JavaPriorityQueue` in `Theming` | `MOD-011`, `MOD-020` |
| TD-21 | Testing & CI | **High** | CI omits `scripts/lint.sh`, `scripts/tests/`, `kit-test.sh`, `BitChordE2E`; CI hides flakes (`-retry-tests-on-failure`, `-collect-test-diagnostics never`); **296 `Task.sleep`** + **20 `Thread.sleep`**; 0 Swift Testing; 0 TSan/MTC/`XCTMetric`; 1,121 disabled SwiftLint `--audit` violations | `MOD-001`, `MOD-004`, `MOD-030`, `MOD-031`, `MOD-032` |
| TD-22 | Correctness | **Medium** | `ScrobbleTiming.parseDurationSeconds` fails on `"H:MM:SS"` tracks (`ScrobbleTracker.swift:30-38`); `DiagnosticLog.setEnabled(false)` race; `AutomixModelSession` ANE retry race; `SmbConnectionPool` retries auth failures & cold-start thundering herd; `PlaySearchIntent` throws wrong intent error; `SearchFieldRedraw` UIKit nav-bar hack; `Mirror(reflecting: route)` in production | `MOD-012`, `MOD-013`, `MOD-014`, `MOD-018`, `MOD-029` |
| TD-23 | Compliance | **Medium** | Unconfirmed third-party license (`PoTokenPage.swift`) and unchecked MIT notices in `THIRD-PARTY-NOTICES.md`; GPL-3.0 + AGPL-3.0 + static LGPL-2.1 App Store boundary undocumented in build config | `MOD-009` |

---

## 5. Swift 6 Migration Strategy

### 5.1 Baseline Compiler Evidence (Xcode 27.3 / Swift 6.4.4)
Running `swift build --build-tests -Xswiftc -strict-concurrency=complete` on `BitChordKit` and `xcodebuild build-for-testing ... SWIFT_STRICT_CONCURRENCY=complete` on the `BitChord` workspace produced an exact diagnostic baseline:

- **1 Hard Compiler Error** (blocked `BitChordTests` compilation):
  - [AppModel+AppModel.swift:125:63](../App/BitChord/Services/AppModel+AppModel.swift#L125): `error: default argument cannot be both main actor-isolated and actor-isolated` (in `@ObservationIgnored lazy var downloads: DownloadManager = { ... }()` inside `@MainActor AppModel`).
- **157 Unique Strict Concurrency Warnings**:
  - **`BitChordKit/Sources` (62 warnings across 10 modules)**: `StreamResolution` (22), `Playback` (19), `PlaybackPolicy` (6), `Integrations` (4), `NetworkLibrary` (3), `BitChordCore` (2), `Sources` (2), `AudioDSP` (1), `BitChordTestSupport` (1), `ListenTogether` (1), `Downloads` (1).
  - **`App/` (35 warnings)**: `App/Shared/SystemIntents.swift` (15), `App/BitChord/Features` (9), `App/BitChord/Services` (6), `App/BitChord/Intents` (3), `App/BitChordShare/ShareViewController.swift` (2).
  - **`BitChordKit/Tests` (60 warnings)**: `StreamResolutionTests` (14), `CanvasTests` (12), `ReplayTests` (10), `AudioCacheTests` (9), `PlaybackPolicyTests` (6), `BitChordCoreTests` (3), `LyricsTests` (2), `IntegrationsTests` (2), `AudioDSPTests` (1), `NetworkLibraryTests` (1).
  - **Note**: `App/BitChordTests` and `App/BitChordUITests` diagnostics will surface immediately once `AppModel+AppModel.swift:125` compiles.
- **Top Diagnostic Root Causes**:
  1. `#SendableClosureCaptures` (38+): Non-`Sendable` `self`/handlers/closures captured in `@Sendable` closures (`PlaybackDeck*.swift`, `PlaybackHistoryTracker+Session.swift`, `CanvasArtworkPlayer`, `ChangeTracker.swift`, `AudioRouting.swift`, `NerdStats+Publish.swift`).
  2. `#RegionIsolation::SendingRisksDataRace` & `#SendingClosureRisksDataRace` (50+): Passing non-`Sendable` values/closures across isolation boundaries (`ShareViewController.swift`, `StreamResolver+Configuration.swift`, `ModuleScriptEngine+Call.swift`, `RemoteArtReader.swift`, `PartyClient.swift`, `DownloadManager`, `NowPlaying.swift`).
  3. `#MutableGlobalVariable` (22+): `static var` on `AppIntent` metadata (`SystemIntents.swift`, `PlayMusicIntents.swift` — trivial `static let` fix), `DiagnosticLog.shared`, `URLProtocolStub.registry`, `EnvironmentKey.defaultValue` closures/types (`LocalMusicRows.swift`, `LyricsPanelChrome.swift`).
  4. `#NonSendableExitingActor` / Missing `Sendable` conformance: `PlayerScriptRuntime` (`StreamCipherSolver.swift`), `AVAsset`/`AVAssetTrack` (`AudioFormatMeasurement.swift`), `UIDevice.current` (`DiscordSuperProperties.swift`).

### 5.2 Target Swift 6 Configuration Strategy
- **Do NOT blindly enable `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` on `BitChordKit`**: `BitChordKit` is a headless, cross-platform (iOS + macOS) audio/networking/DSP engine with 34 actors and real-time audio callbacks; default `MainActor` isolation would silently serialize background work onto the main thread. Keep `BitChordKit` **explicitly nonisolated by default** with `swift-tools-version: 6.0` (which enables Swift 6 language mode by default for all package targets) or explicit `.swiftLanguageMode(.v6)` per target during incremental wave migration!
- **App Target (`App/BitChord`, `App/BitChordWidget`, `App/BitChordShare`)**:
  - Upgrade `SWIFT_VERSION = 6.0` across all 5 Xcode targets and `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES` once clean.
  - Evaluate SE-0466 (`SWIFT_APPROACHABLE_CONCURRENCY = YES`, specifically `NonisolatedNonsendingByDefault` + `InferIsolatedConformances`) **for `App/BitChord` only** after stabilizing `BitChordKit`, keeping `SWIFT_DEFAULT_ACTOR_ISOLATION = nonisolated` initially so background services (`DSPProcessor`, `AutomixRenditions`, `SegmentedAudioSource`) never accidentally hop onto `@MainActor`. (Note: `BitChordCore/Infrastructure/TrackLog.swift:86` already uses `nonisolated(nonsending)`.)
- **Bottom-Up Target Rollout Order**:
  1. **Wave 1 (Leaf `BitChordKit` targets)**: `AudioDSP` -> `BitChordCore` -> `PlaybackQueue`, `PlaybackPolicy`, `Theming`, `Canvas`, `Lyrics`, `Replay`.
  2. **Wave 2 (Middle `BitChordKit` targets)**: `InnerTube`, `StreamResolution`, `Sources`, `Downloads`, `NetworkLibrary`, `ListenTogether`, `Integrations`, `Automix`.
  3. **Wave 3 (Composite `BitChordKit` targets)**: `AudioCache` -> `Playback` -> `BitChordTestSupport` -> all 18 `*Tests` targets.
  4. **Wave 4 (App & Extensions)**: `App/Shared` -> `BitChordShareExtension` -> `BitChordWidgetExtension` -> `BitChord` -> `BitChordTests` -> `BitChordUITests`.

### 5.3 Policy on Concurrency Escape Hatches (`@unchecked Sendable`, `nonisolated(unsafe)`, `@preconcurrency`)
Our audit counted **111 `@unchecked Sendable`**, **6 `nonisolated(unsafe)`**, and **4 `@preconcurrency`** in production code. Every single one will be triaged into one of three dispositions:
1. **Eliminate (Target: >=75% reduction)**: Convert stateful locked classes into `actor`s (`YouTubeAuthStore`, `StreamCipherSolver` helpers, `TrackAnalyzer`, `CanvasClipCache`, `ReplayArtistFacts`, `ArtworkPaletteCache`), immutable `struct`s, or `Sendable` wrappers around `OSAllocatedUnfairLock(initialState:)` (which is unconditionally `Sendable` in iOS 17+ — removing `@unchecked Sendable` completely!).
2. **Replace legacy locks/atomics**: Replace `NSLock` + `@unchecked Sendable` with state-owning `OSAllocatedUnfairLock(initialState:)` (available on iOS 16+/macOS 13+, zero deployment target bump) for short synchronous critical sections, and replace `OSAtomic*` with C11 `<stdatomic.h>` / `Synchronization.Atomic` (gated `#available(iOS 18, *)` or C11 atomic shim for iOS 17).
3. **Justified retention (documented invariant)**: Only allow `@unchecked Sendable` or `@preconcurrency import` where Apple SDK types lack `Sendable` conformance (`AVURLAsset`, `MTAudioProcessingTap` C render context, `AMSMB2` C wrapper) or on lock-free audio ring buffers (`FloatTripleBuffer`), with an inline `// SAFETY:` comment explaining the exact thread-ownership invariant and verified under Thread Sanitizer.

### 5.4 Modern Swift 6 Features to Adopt Where Measurably Beneficial
- **Structured Concurrency & Cancellation**: Replace `Deadline.swift`, `ResumeOnce`, `TimeoutRace`, `SharedWalk`, `SharedCalls`, and `Task.detached` fire-and-forget patterns with `withThrowingTaskGroup`, `withTaskCancellationHandler`, and `ContinuousClock` (fixing `DiscordGatewaySocket`'s wall-clock trap).
- **Typed Throws (Targeted Only)**: Use typed `throws(DomainError)` selectively on closed leaf parsers/validators (`BackupRestorePolicy`, `FormatEligibility`, `WebDavError`, `KeychainError`) where callers switch exhaustively; keep untyped `throws` on high-level network/I/O orchestration to avoid viral type-signature churn.
- **Value Semantics & Protocol-Oriented Design**: Replace mutable class-based `SongFacts`/`SettingsSnapshot`/`Session` transfer objects with `Sendable` structs; keep `Observation` (`@Observable`) strictly on UI/view-facing `@MainActor` models.
- **Swift Testing**: Adopt `@Test`, `@Suite`, `#expect`, `#require`, `confirmation`, and parameterized tests (`arguments:`) for pure `BitChordKit` suites and all newly added modernization regression tests (see Section 11).

---

## 6. Proposed Target Architecture

The target architecture preserves BitChord's clean `BitChordKit` modularization and SwiftUI MV + `@Observable` philosophy—avoiding unnecessary VIPER/TCA/Clean-Architecture ceremony—while eliminating Android god-objects, global singletons, manual reactive loops, and main-thread I/O bottlenecks.

```mermaid
flowchart TD
    subgraph App["App/BitChord (Swift 6, @MainActor UI Layer)"]
        Entry["BitChordApp + Slim AppDelegate (BGTasks + Audio/Siri Hooks)"]
        Container["AppContainer (DI Wiring, No Global Singleton in Views)"]
        Router["AppRouter (NavigationStack Paths + Unified Sheet Coordinator)"]
        Features["SwiftUI Views (Dynamic Type, Generated L10n, Adaptive Glass)"]
        Entry --> Container
        Container --> Router
        Container --> Features
    end

    subgraph Coordinators["Focused @MainActor Coordinators (Replacing 1,184-LOC AppModel)"]
        PlaybackCoord["PlaybackCoordinator (PlayerController + Queue + Policy)"]
        LibraryCoord["LibraryCoordinator (Collections + Accounts + Imports)"]
        SyncCoord["SyncCoordinator (DriveBackup + ReplaySync + SavedListSync)"]
        SocialCoord["SocialCoordinator (ListenTogether + Scrobble + Discord)"]
        Container --> PlaybackCoord
        Container --> LibraryCoord
        Container --> SyncCoord
        Container --> SocialCoord
    end

    subgraph Extensions["Cleanly Scoped Extensions"]
        WidgetExt["BitChordWidgetExtension (App/SharedWidget + Pre-Blurred Art)"]
        ShareExt["BitChordShareExtension (App/SharedLink Only, No WidgetKit)"]
    end

    subgraph Kit["BitChordKit (Swift 6, Nonisolated Domain + Actor Services)"]
        Settings["Scoped Preferences + Lazy KeychainService (ThisDeviceOnly)"]
        NetLayer["Actor Network Clients (InnerTube, StreamResolution, Hardened WebDAV/SMB)"]
        AudioEngine["Lock-Free AudioTap + vDSP AudioDSP + Unified Playback Engine"]
        Storage["Background Persistence Actors (SQLite/File Stores + Streaming I/O)"]
        AutomixMod["Actor Automix (Core ML + Zero-Copy C++ Bridge)"]
    end

    PlaybackCoord --> AudioEngine
    PlaybackCoord --> Settings
    LibraryCoord --> NetLayer
    LibraryCoord --> Storage
    SyncCoord --> Storage
    SocialCoord --> NetLayer
    AudioEngine --> AutomixMod
    WidgetExt -. "App Group Snapshot" .-> Storage
    ShareExt -. "App Group Link Handoff" .-> Router
```

### Key Target Architectural Decisions
1. **Replace `AppModel` God Class with `AppContainer` + 4 Focused Coordinators**:
   - `AppContainer` constructs and owns `PlaybackCoordinator`, `LibraryCoordinator`, `SyncCoordinator`, and `SocialCoordinator`, injecting them via SwiftUI `@Environment`.
   - Eliminate direct reads of `AppModel.current` and `AppSettings.shared` inside SwiftUI `@State` initializers (`NowPlayingScreen`, etc.). Keep only a minimal background-wake registry for `BGTaskScheduler` / `SystemIntentHandler` / `CarPlaySceneDelegate`.
   - Delete `CollectionsStore`'s static `[ObjectIdentifier: Entry]` `[unowned model]` side-registry; inject `CollectionsService` directly via `LibraryCoordinator`.
2. **Decompose `AppSettings` (1,454 LOC) into Domain Stores + `CredentialStore`**:
   - Split into focused, strongly-typed `@Observable` preference groups (`PlaybackPreferences`, `AppearancePreferences`, `SourcePreferences`, `IntegrationPreferences`, `BackupPreferences`) backed by a single schema-validated `PreferenceStore` (eliminating `default: return .bool` and fragile comma/`=` string serialization) while preserving 100% backward compatibility with existing `UserDefaults` keys and Android JSON backup formats.
   - Move all 11 Keychain credentials out of `@Observable` eagerly-loaded properties into an on-demand `actor CredentialVault` (`ThisDeviceOnly`), eliminating 11 synchronous `@MainActor` Keychain IPC calls at launch and removing plaintext secret retention in UI state.
3. **Eliminate Manual `ChangeTracker` Loops Where Native Observation / AsyncStreams Fit**:
   - Replace `NowPlayingScreen` 2s polling and `PartySyncCoordinator` 700ms idle polling with `AsyncStream`-driven state notifications from `PartyClient`.
   - Fix `ChangeTracker` with proper `deinit` cancellation and Swift 6 `@Sendable` constraints (or adopt iOS 26 `Observations` sequence with clean iOS 17 fallback) only where imperative services genuinely observe `@Observable` state.
4. **Strict Threading Boundaries**:
   - **Real-time Audio Thread**: Zero locks, zero Objective-C/Swift allocations, zero logging (`AudioTap` + `AudioDSP`).
   - **Main Thread (`@MainActor`)**: UI state, SwiftUI layout, AVPlayer control commands only. **Zero** gzip, JSON encode/decode of large catalogs, disk pruning, or `CIContext` rendering.
   - **Background Actors**: Dedicated serial actors for persistence (`ReplaySyncEngine`, `LastPlayedStore`, `DownloadLibraryStore`, `AutomixAnalysisStore`), networking (`InnerTubeClient`, `StreamResolver`, `LyricsRepository`), and C++/Core ML analysis.
5. **Split `App/Shared` into Two Target-Scoped Modules/Folders**:
   - `App/SharedCore/` (`SharedConstants.swift`, `SharedLinkHandoff.swift`): linked by `BitChord`, `BitChordWidgetExtension`, and `BitChordShareExtension`.
   - `App/SharedWidget/` (`NowPlayingSnapshot.swift`, `WidgetArt.swift`, `WidgetFace.swift`, `WidgetViews.swift`, `SystemIntents.swift`): linked **only** by `BitChord` and `BitChordWidgetExtension` — shrinking `BitChordShareExtension` binary size and memory footprint.

---

## 7. Native Apple Framework Adoption Strategy

Every major subsystem was evaluated against Apple's official iOS 17–26+ frameworks (`retain` / `refactor` / `replace` / `remove`), preserving the **iOS 17.0 / macOS 14.0** minimum deployment target:

| Subsystem | Current Implementation | Disposition | Native Apple Replacement / Modernization | Availability |
| :--- | :--- | :--- | :--- | :--- |
| **State & Observation** | `@Observable` + 14 manual `ChangeTracker` loops + 8 `NSLock`/`ObservationRegistrar` singletons | **Refactor** | Pure `@MainActor @Observable` for UI state + `AsyncStream` from domain actors; fix `ChangeTracker` (iOS 17+) and evaluate `Observations` async sequence where gated on iOS 26+ | iOS 17+ (iOS 26+ optional) |
| **Navigation & Sheets** | Per-tab `NavigationStack` + nested sheet forwarding hack (`NowPlayingScreen.swift:89-96`) + `presented()` env re-injection | **Refactor** | Unified `AppRouter` + sheet presentation coordinator; keep `NavigationStack`; remove `SearchFieldRedraw` UIKit nav-bar hack once verified on Xcode 27.3 SDK | iOS 17+ |
| **UIKit Interop (9 wrappers)** | 9 `UIViewRepresentable`/`UIViewControllerRepresentable` wrappers | **Selective Refactor** | **Retain** `AVRoutePickerView`, `MPVolumeView`, `AVPlayerLayer` (`PlayerCanvasClipView`), CoreText `LyricVoice`, `WKWebView` (isolated stores); **Replace** `LyricsMovieActivity` with native `ShareLink` + file cleanup where feasible; **Remove** `SearchFieldRedraw` hack | iOS 17+ |
| **Liquid Glass & Surfaces** | `AdaptiveSurfaces` + `MiniPlayer` (inconsistent `#available(iOS 26.0/26.1)` & missing `ReduceTransparency`) | **Refactor** | Standardize `#available(iOS 26, *)` gating across `AdaptiveSheetBackground`, `ControlSurface`, `MiniPlayer`, and `RootTabView`; enforce `accessibilityReduceTransparency` + `reduceDynamicBlur` everywhere | iOS 17+ fallback / iOS 26+ Glass |
| **Audio DSP & Tap** | Scalar Swift biquads + AOSP `LoudnessNormalizer` + duplicate `AudioDSP`/`Playback` tap & silence stacks + deprecated `OSAtomic*` | **Refactor / Remove Duplicate** | Delete dead `AudioDSP/AudioProcessingTap.swift` & `SilenceDetector*.swift`; keep single lock-free `MTAudioProcessingTap` + `DSPChain`; vectorize EQ/spatial/filter kernels with `Accelerate`/`vDSP` (`vDSP_biquad`, `vDSP_vsmul`, `vDSP_vadd`); replace `OSAtomic*` with C11 `<stdatomic.h>` / `Synchronization.Atomic` | iOS 17+ (`Synchronization` iOS 18+ gated) |
| **Automix ML & Signal Processing** | Bundled Core ML `.mlmodelc` (23.98 MiB) + C++17 `AutomixAnalyzer` (triple copies + JSON FFI) | **Retain Core ML / Refactor Bridge** | Keep Core ML `.mlmodelc` bundled (verified T40 decision: 21.9% smaller than ONNX, offline-ready, ANE-accelerated); replace JSON-string C++ FFI with typed C structs + zero-copy pointer views; remove dead chroma/energy computation | iOS 17+ |
| **Theming & Artwork Blur** | AndroidX `ColorCutQuantizer` + `JavaPriorityQueue` + scalar 3-pass box blur + hand-rolled `LinkedHashMap` | **Replace Internals** | Replace scalar un-premultiply/resize/box-blur in `ArtworkPixels.swift` with `Accelerate` `vImage` (`vImageScale_ARGB8888`, `vImageBoxConvolve_ARGB8888`) or `CoreImage` (`CIGaussianBlur`); replace `ArtworkResultStore` with `NSCache` + `didReceiveMemoryWarningNotification` eviction | iOS 17+ |
| **Persistence** | Flat `JSONFileStore` + `UserDefaults` (including 5,000-entry `StreamFactsBook` & 36 monthly Replay JSONs) | **Refactor / Targeted SQLite** | Keep `UserDefaults` strictly for small scalar preferences; move `StreamFactsBook` & `StreamCipherSolver` `player_configs.json` to disk cache files; migrate high-churn stores (`ReplayListeningStats`, `DownloadLibrary`, `AutomixAnalysisStore`) to background actor-isolated **SQLite3** (system `libsqlite3`, zero dependencies, deterministic cross-platform macOS/iOS testing, exact JSON export compatibility) or **SwiftData** (evaluate trade-offs in `MOD-025`) | iOS 17+ |
| **Networking & OAuth** | `BitChordHTTP` `URLSession`, duplicated `ASWebAuthenticationSession` in Spotify & Drive | **Refactor** | Consolidate shared `ASWebAuthenticationSession` PKCE authorizer; set explicit `timeoutIntervalForResource`; stream large downloads (`URLSession.download` for Canvas clips & WebDAV ranges); keep cookie-less `BitChordHTTP` | iOS 17+ |
| **Keychain & File Protection** | `KeychainStore` (`kSecAttrAccessibleAfterFirstUnlock`) + unprotected `bitchord.log` | **Refactor** | Upgrade Keychain items to `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (with safe migration of existing items); apply `.completeFileProtectionUntilFirstUserAuthentication` to `DiagnosticLog` and private stores | iOS 17+ |
| **Background Execution** | `BGAppRefreshTask` (2 active + 1 dead `analysis` ID) + `beginBackgroundTask` without expiration handler | **Refactor** | Remove unused `com.music.bitchord.analysis` & `processing` mode from `BitChord-Info.plist`; add mandatory `expirationHandler` to `offline-backup` `beginBackgroundTask`; keep `BGAppRefreshTask` handlers | iOS 17+ |
| **Siri & App Intents** | Dual `INPlayMediaIntent` (free-form spoken search) + `AppIntents` (`static var` warnings, English-only shortcuts) | **Retain Both / Fix** | Retain `INPlayMediaIntent` for free-form media search (not yet replaceable by App Intents); fix `static let` Swift 6 warnings across `SystemIntents` & `PlayMusicIntents`; fix `PlaySearchIntent` error type; localize `AppShortcuts.xcstrings` | iOS 17+ |
| **Widgets & Share Extension** | Sync `CIContext` double-blur in `NowPlayingProvider`; private `UIResponder` `openURL` hack in `ShareViewController` | **Refactor** | Pre-render blurred widget artwork in host app on track change; add `widgetRenderingMode` / `.widgetAccentable()` for Tinted/Clear Home Screens; replace `ShareViewController` private `IMP` hack with safe `extensionContext?.open` + SwiftUI handoff feedback | iOS 17+ (Tinted iOS 18+) |
| **Localization** | 3,460 LOC manual `L10n*.swift` + `LanguageBundle` + 1,332-key `.xcstrings` (244 missing in 14 langs) | **Replace Manual Layer** | Adopt Xcode String Catalogs generated symbols (`STRING_CATALOG_GENERATE_SYMBOLS = YES` already active), migrate in-app language selection to Apple's per-app language Settings (`UIApplication.openSettingsURLString`) or lightweight `Locale`-injected `LocalizedStringResource` resolver, remove 3,460 LOC boilerplate, complete translations & `.xcstrings` plural rules | iOS 17+ (Xcode 27 generated symbols) |
| **Privacy Manifest** | Missing entirely | **Add** | Add `PrivacyInfo.xcprivacy` to `BitChord`, `BitChordWidgetExtension`, `BitChordShareExtension`, and `BitChordKit` (or bundle per target) declaring all 4 Required Reason APIs | iOS 17+ (App Store Mandatory) |

---

## 8. Performance Optimization Strategy

Every optimization below targets an **evidenced bottleneck** from our audit—no speculative micro-optimizations. Before modifying code in Phase 5, engineers must capture quantitative baselines on a reference physical device (and `BitChord QA` simulator) using **Xcode Instruments** (`Time Profiler`, `Allocations`, `Leaks`, `SwiftUI`, `Core Animation`, `Audio System Trace`, `Energy Log`), **Memory Graph Debugger**, **Thread Sanitizer**, and **Main Thread Checker**.

### 8.1 Baseline Measurement Protocol & Acceptance Criteria

| Domain | Verified Bottleneck (Codebase Evidence) | Profiling Tool / Benchmark | Target Acceptance Criteria |
| :--- | :--- | :--- | :--- |
| **App Cold Launch** | 11 synchronous Keychain IPC calls on `@MainActor` in `AppSettings.init()` (`L935`); synchronous `ReplayListeningStats` migration (`L88`); eager `AppModel` graph | Instruments *App Launch* + `XCTApplicationLaunchMetric` | Cold launch to first interactive frame reduced by **>=20%**; **0** synchronous Keychain IPC calls during `AppSettings.init()` (`Keychain` lazy-loaded on demand). |
| **Main-Thread Hangs** | `@MainActor` `ReplaySyncEngine` running 64 MB `zlib` + JSON + disk I/O (`ReplaySyncEngine.swift:79-80`); sync `LastPlayed` (`writer.sync`), `DownloadLibrary`, `SavedListSync`, `ReplayListeningStats` JSON writes on `@MainActor` | Instruments *Hangs* / *Time Profiler* + Main Thread Checker | **0** main-thread hitches >16 ms during Replay sync, download enqueue/completion, queue persistence, or library refresh; **0** disk/zlib calls on `@MainActor`. |
| **Real-Time Audio** | `os_unfair_lock`, `DSPChain.configure` (heap alloc + `Logger.info`), and `OSAllocatedUnfairLock` on CoreAudio render thread (`AudioTap.swift:88-135`, `LiveSilenceDetector.swift:91`); scalar SVF biquads | Instruments *Audio System Trace* + `AudioDSP` render benchmark | **0** locks, **0** heap allocations, **0** `os.Logger` calls inside `MTAudioProcessingTapProcessCallback`; **>=30%** reduction in DSP render CPU time via `vDSP` with bit-accurate/<-90 dBFS regression tolerance. |
| **Network & Battery (Idle & Per-Track)** | `LyricsRepository` fires **14 concurrent HTTP requests per track** with no cache-first lookup (`L121-244`); `PartySyncCoordinator` polls every **700 ms** even when `!inParty` (`L112-119`); `NowPlayingScreen` polls every **2 s** (`L173-182`) | Instruments *Network* + *Energy Log* + unit counters | **0** network requests on cached lyrics repeat plays; **<=3** concurrent requests in Tier 1 on cache miss (staggered fallback); **0** background/idle timer wakeups when not in a party (`PartySyncCoordinator` & `NowPlayingScreen`). |
| **Memory & Background Jetsam** | `MediaTagger.swift:190-200` double-loads entire `.m4a` in RAM; `HLSClipAssembler.swift:31` buffers up to 40 MB in RAM; `CanvasClipCache` uses `session.data(from:)`; `ArtworkPaletteCache` & `TrackAnalyzer` & `DiscordArtworkCache` never evict on memory warnings | Instruments *Allocations* + *VM Tracker* + Memory Graph Debugger | Peak RAM during 60 MB lossless `.m4a` tagging **<=8 MB** (streaming box rewrite); peak RAM during 40 MB HLS canvas assembly **<=4 MB** (file-backed streaming); **>=80%** cache memory released on `didReceiveMemoryWarningNotification`; **0** retain cycles in Memory Graph (`DiscordGatewaySocket`, `PartyClient`, `PlayerDock`, `CollectionsStore`). |
| **UI Rendering & Widget CPU** | `PlayerDock` 120Hz `CADisplayLink` mutating `@Observable var fraction` (`L293-314`); unpaused `LyricsSkeleton` `TimelineView(.animation)` (`L304`); continuous 30Hz `PlayerShimmerText` while paused (`L219`); sync double `CIContext` Gaussian blur in `NowPlayingProvider` (`WidgetArt.swift:42-83`) | Instruments *SwiftUI* + *Core Animation* + WidgetKit timeline timing | **0** SwiftUI body invalidations per frame from `PlayerDock` drag/animation (layer/presentation-driven or scoped); **0** `TimelineView` ticks when paused or `prefersReducedMotion == true`; WidgetKit `getTimeline` latency **<15 ms** (down from sync `CIContext` blur) with **0** `CIContext` creation in widget extension. |
| **Disk I/O & iCloud Backup Bloat** | `AutomixAnalysisStore` sync `prune()` `stat`-s 2,000 files on every `save()` & omits `isExcludedFromBackup = true`; `StreamFactsBook` writes 5,000-entry dict to `UserDefaults.standard`; `CanvasClipCache` `O(n log n)` `stat` inside `NSLock`; `AudioCacheEvictor` `O(n)` array shifts; `TrackLog` per-line `DateFormatter` | Instruments *File Activity* + `XCTClockMetric` benchmarks | `AutomixAnalysisStore` excluded from iCloud backup, async debounced pruning (**<2 ms** `save()` p95), SHA-256 filenames; `UserDefaults.standard` plist size **<32 KB**; `AudioCacheEvictor` `O(log n)` touch/evict; `TrackLog.forTrack` uses static/cached `Date.FormatStyle` (**>5x** faster). |
| **Playback Startup Tail (V1)** | `docs/PORTING.md:70` records cold playback startup p95 = **4.268 s** (4/20 tracks failed the `<=3.0 s` target; warm median = 0.646 s) | `PlaybackStartupUITests` (20-track seeded live benchmark) | Investigate & eliminate avoidable cold startup stalls (`StreamCipherSolver` actor-blocking JS eval, `StreamVisitorDataStore` duplicate shell fetch, `InnerTubeClient` uncoalesced visitor-data fetch, `AudioCache` sync fsyncs); target cold p95 **<=3.0 s**. |
| **Binary Size** | 954 LOC dead prototypes + 736 LOC dead `AudioDSP` + 3,460 LOC manual `L10n` + `App/Shared` widget code linked into `BitChordShareExtension` | `scripts/make-ipa.sh` + `otool`/`du` size diff | Measurable reduction in `BitChordShareExtension` binary size (dropping `WidgetKit` & `CoreImage` linkage) and app Swift binary size; retain bundled Core ML models (`23.98 MiB`) per verified T40 trade-off. |

---

## 9. Security, Privacy, and Accessibility Improvements

### 9.1 Security Remediation Matrix
1. **WebDAV Basic Auth Exfiltration (`MOD-005`, Critical)**: Enforce `credentials.shouldAuthorize(requestHost:)` in every `WebDavClient` request builder (`propfindRequest`, `exists`, `putFile`, `ensureCollection`, `audioContentInfo`, `getRange`) AND reject cross-origin `<d:href>` URLs in `resolveHref` / `listLibrary`. Warn/block cleartext `http://` Basic Auth on non-LAN hosts.
2. **Transport Security (`MOD-005`, `MOD-006`, Critical)**: Remove `NSAllowsArbitraryLoads = true` from [BitChord-Info.plist](../App/Config/BitChord-Info.plist#L48-L49), retaining only `NSAllowsLocalNetworking = true` (which permits local LAN SMB/WebDAV/Listen Together without downgrading TLS globally). Enforce `https://` in `LastFMClient.normalizeEndpoint` (`L64`), `ModuleManager` remote JS downloads (`L100-102`), and non-LAN `PartyServerStore`/`JamInviteLink`.
3. **Keychain & Storage Hardening (`MOD-007`, Critical)**:
   - Migrate [KeychainStore.swift:67](../BitChordKit/Sources/BitChordCore/Infrastructure/KeychainStore.swift#L67) from `kSecAttrAccessibleAfterFirstUnlock` to `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (with automatic seamless re-save migration on read so existing signed-in users are not logged out).
   - Move private add-on URLs/tokens from plaintext `sources.json` (`SourceRegistry+TrackKey.swift:47-111`) into `KeychainStore` (storing only non-secret metadata in `sources.json`).
   - Apply `FileProtectionType.completeUntilFirstUserAuthentication` to `bitchord.log` (`DiagnosticLog.swift:159-174`).
4. **Unified Logging Privacy (`MOD-007`, Critical)**:
   - Audit all **139 `privacy: .public`** calls across 26 files. Run `DiagnosticLog.scrub(_:)` **before** emitting to `os.Logger` AND before storing in `TrackLog.heldLines`.
   - Switch hostnames (`SmbConnection.swift:110`), URLs (`WebDavClient.swift:286`, `ArtworkPaletteCache.swift`), `URLError` reflections (`DebugLog.swift:67`), and user-identifying IDs to `privacy: .private` (or `.private(mask: .hash)` where correlation is needed in Release logs).
5. **Untrusted JS & WebView Sandboxing (`MOD-008`, Critical)**:
   - **SSRF Protection in `ModuleScriptEngine+Call.swift:125-150`**: Restrict `__spine.fetch()` to `https://` only, block loopback (`127.0.0.0/8`, `::1`), RFC1918 private ranges (`10/8`, `172.16/12`, `192.168/16`), and link-local (`169.254/16`, `fe80::/10`) addresses, strip sensitive/forbidden headers, and enforce response size caps.
   - **JSC Watchdog & Pool Isolation**: Never return a timed-out `JSContext` to `ModuleScriptPool`; destroy and replace it, bind each `JSContext` to a dedicated serial queue/actor, and require explicit user opt-in warning + SHA-256 pinning for remote JS add-on scripts.
   - **Isolated `WKWebsiteDataStore`**: Give `YouTubeLoginWebController` and `DiscordLoginScreen` separate non-default/ephemeral `WKWebsiteDataStore` instances (or explicit host-allowlisted `decidePolicyFor navigationAction` + cookie clearing on sign-out + cancelling retry `Task` in `tearDown()`).
   - **PKCE & Path Safety**: Fail closed (throw error) if `SecRandomCopyBytes` fails in `SpotifyLibrary.swift:54-71`; validate/percent-encode `trimmedId` (`L503`).
6. **Backup & Secret Hygiene (`MOD-009`, High)**:
   - Enforce a strict file-size cap (e.g., 32 MB) before `Data(contentsOf:)` in `SettingsScreen.swift:171`.
   - Document clearly that Android-compatible JSON backups contain non-credential PII (SMB/WebDAV hostnames/usernames, search/listening history) and offer optional passphrase-based `CryptoKit` AES-GCM encryption for iOS-to-iOS backups without breaking Android import compatibility.
   - Document `LASTFM_API_SECRET` build-time injection risks (preferring proxy or keeping unset in public unsigned IPAs).

### 9.2 Apple Privacy Manifest (`PrivacyInfo.xcprivacy`) — Mandatory (`MOD-006`)
Add `PrivacyInfo.xcprivacy` to `BitChord`, `BitChordWidgetExtension`, `BitChordShareExtension`, and `BitChordKit` (or ensure Xcode aggregates per-target manifests) declaring:
- `NSPrivacyTracking = false`, `NSPrivacyTrackingDomains = []`.
- `NSPrivacyAccessedAPITypes`:
  1. `NSPrivacyAccessedAPICategoryUserDefaults`: `CA92.1` (app/widget preferences) + `1C8F.1` (App Group `group.com.music.bitchord` shared container).
  2. `NSPrivacyAccessedAPICategoryFileTimestamp`: `C617.1` (cache pruning & freshness checks in `AudioCache`, `Automix`, `Lyrics`, `NetworkLibrary`, `StreamResolution`, `ArtworkImage`).
  3. `NSPrivacyAccessedAPICategoryDiskSpace`: `E174.1` & `85F4.1` (cache budget & download free-space checks in `AudioStreamCache` and `DownloadLibrary`).
  4. `NSPrivacyAccessedAPICategorySystemBootTime`: `35F9.1` (monotonic elapsed timing in `PartyServerClock`, `PlaybackStartupProbe`, `QualityUpgradeController` — or migrate all three to Swift `ContinuousClock`, allowing removal of `NSPrivacyAccessedAPICategorySystemBootTime` completely!).

### 9.3 Accessibility & Inclusive Design Remediation (`MOD-026`, `MOD-027`, `MOD-028`)
1. **Dynamic Type**: Refactor `AppTheme.Typeface` (`Theme.swift:21-31`) from hardcoded `Font.system(size:)` to semantic `Font.TextStyle` (`.largeTitle`, `.title`, `.title2`, `.headline`, `.body`, `.subheadline`, `.caption`, `.caption2`), and audit/convert all **120 `.font(.system(size:))`** sites across 52 files to semantic styles or `@ScaledMetric`-scaled sizes with `.dynamicTypeSize(... .accessibility3)` layout adaptation (switching horizontal rows to `ViewThatFits` / vertical stacks at AX sizes).
2. **Increased Contrast**: Observe `@Environment(\.colorSchemeContrast)` across dark player controls (`PlayerControls.swift:155,190,196`), frosted glass surfaces (`AdaptiveSurfaces.swift`), and badges, raising foreground opacities from `0.45`/`0.55` to `>=0.80` and adding subtle stroke borders when `.increased`.
3. **Reduce Transparency & Reduce Motion**: Wire `@Environment(\.accessibilityReduceTransparency)` into `AdaptiveSheetBackground` (`AdaptiveSurfaces.swift:33-46`) and `MiniPlayer.swift:171-187`; gate `LyricsSkeleton` (`LyricsPanel+LyricRowButtonStyle.swift:304`) on `!prefersReducedMotion` (showing a static placeholder when enabled).
4. **Localization & Pluralization**: Eliminate English-only `count == 1 ? ... : ...` ternaries (`L10n.swift:71, 93`) in favor of `.xcstrings` CLDR plural variations (`zero`/`one`/`few`/`many`/`other`), strip the 9 auto-extracted junk keys from `Localizable.xcstrings`, localize `AppShortcuts`, and establish a CI completeness check for all 16 supported languages (including RTL verification for Hebrew `he`).

---

## 10. Dependency Modernization Strategy

| Dependency / Bundled Artifact | Version / Footprint | License | Audit Findings & Action Plan |
| :--- | :--- | :--- | :--- |
| **`AMSMB2` (`libsmb2`)** | `4.0.3` (pinned in `Package.resolved`) | **LGPL-2.1** (statically linked by SPM default) | **Retain & Verify**: Only external SPM dependency; Apple provides no native iOS SMB2 client API for third-party apps. Verify latest `4.x` patch compatibility with Swift 6 / Xcode 27.3. Fix our wrapper (`AmSmbShareSession` dead lock, missing `deinit`, `SmbConnectionPool` auth retry & thundering herd). Document dynamic-framework linking requirement if App Store distribution is ever pursued (LGPL-2.1 relinking clause). |
| **`AutomixAnalyzer` (Local C++17 target)** | 11 files, 2,508 LOC | **AGPL-3.0-or-later** (Orchard) | **Retain & Clean Build Flags**: Remove `.unsafeFlags(["-O3"])` from [Package.swift:95](../BitChordKit/Package.swift#L95) (rely on Release `-O` optimization + optional SwiftPM trait or `#pragma clang optimize on` for hot inner loops if Debug analysis speed is required). Align C++ standard (`gnu++17` / `.cxx17`) across workspace. Replace JSON FFI + triple buffer copies with zero-copy C structs (`MOD-003`, `MOD-023`). |
| **Core ML Bundles (`BeatThisFinal0.mlmodelc`, `VocalsUmxhq.mlmodelc`)** | `23.98 MiB` (`14.89` + `9.09 MiB`) | MIT checkpoints | **Retain Bundled** (verified T40 decision): Zero third-party ML runtime (replaced ONNX Runtime), 21.9% smaller, offline-ready. Fix `AutomixModelSession` ANE retry lock race (`MOD-014`). Verify MIT license copies against upstream repos and update `THIRD-PARTY-NOTICES.md` (`MOD-009`). |
| **`scripts/automix-models/` (`uv` Python 3.12)** | Dev-only model conversion | N/A | **Retain Dev-Only**: Never shipped in app. Keep `uv.lock` pinned. |
| **Licensing & Distribution Boundary** | GPL-3.0 + AGPL-3.0 + LGPL-2.1 | Copyleft | **Explicit Legal Note**: GPL-3.0 + AGPL-3.0 + static LGPL-2.1 are compatible with open-source sideloading (AltStore/SideStore) but **incompatible with Apple App Store distribution** due to FairPlay DRM conflicts. Additionally, resolve the *"Licence not confirmed"* notice for `PoTokenPage.swift` (`THIRD-PARTY-NOTICES.md:79`) and verify `Beat This!` / `Open-Unmix` upstream licenses (`MOD-009`). **Do NOT add any new third-party Swift packages** during this modernization (use system `libsqlite3`, `Accelerate`, `CryptoKit`, `Swift Testing`, `Synchronization`). |

---

## 11. Testing and Regression Prevention Strategy

### 11.1 Current State & Core Gaps (Verified)
- **4,496 XCTest tests across 498 files** (`3,384` in `BitChordKit/Tests`, `1,093` in `App/BitChordTests`, `19` in `App/BitChordUITests`), **0 Swift Testing tests**.
- **Flakiness & Slowness**: **296 `Task.sleep`** calls (115 files) + **20 `Thread.sleep`** calls (8 files); CI hides flakes with `-retry-tests-on-failure -test-iterations 2` and drops failure artifacts via `-collect-test-diagnostics never` (`scripts/ci-test.sh:64-65`).
- **Parallel-Execution Blockers**: Global singletons (`OriginalVersion.shared`, `TrackLog.shared`, `DiagnosticLog.shared`) mutated in tests; 35 test files write directly to `FileManager.default.temporaryDirectory` instead of `BitChordTestSupport.TemporaryDirectory`.
- **Missing Coverage & Diagnostics**: Zero `XCTMetric` performance tests; empty `"options": {}` in `App/BitChord.xctestplan` (no Thread Sanitizer, Main Thread Checker, or code coverage); `App/BitChordE2E.xctestplan` never run in CI; zero UI tests for Settings, Backup, Downloads, Accessibility/Dynamic Type, or Share/Widget flows.

### 11.2 Swift Testing Adoption Policy (Incremental, Zero Big-Bang Rewrite)
- **Adopt Swift Testing (`import Testing`, `@Suite`, `@Test`, `#expect`, `#require`, `confirmation`, parameterized `arguments:`)** for:
  1. **All new regression tests** written during Phases 0–7 (security, concurrency, audio safety, Dynamic Type, persistence migrations).
  2. **Pure deterministic `BitChordKit` logic modules** migrated opportunistically when touched (`BitChordCore`, `PlaybackPolicy`, `Lyrics` parsers, `Theming`, `Replay` math, `Downloads` policy/format eligibility, `Automix` policy). Parameterized `@Test(arguments:)` eliminates repetitive table-driven XCTest loops.
- **Retain XCTest / XCUITest** where Apple requires it or migration yields zero value:
  1. All `App/BitChordUITests` (`XCUIApplication` requires `XCTestCase`).
  2. All `XCTMetric` / `measure(metrics:)` performance & memory regression suites.
  3. Existing stable, passing XCTest suites that are not being rewritten—both frameworks coexist natively in the same test targets in Swift 6 / Xcode 27!

### 11.3 Deterministic Async Testing & Sanitizer Lanes
1. **Eliminate Sleeps (`MOD-030`)**: Replace `Task.sleep` / `Thread.sleep` polling with injectable `Clock` / `TestClock`, `AsyncStream` signals, Swift Testing `confirmation(expectedCount:)`, or bounded condition waiters (`eventually`) driven by event callbacks rather than fixed 300–500 ms delays.
2. **Isolate Globals (`MOD-030`)**: Inject `DiagnosticLog`, `TrackLog`, and `OriginalVersion` instances via initializers/task-locals (`@TaskLocal`) so test suites can run with `"parallelizable": true` and randomized execution order.
3. **CI Sanitizer & Coverage Matrix (`MOD-001`, `MOD-032`)**:
   - **PR Fast Gate**: `scripts/lint.sh` + `pytest`/`unittest` on `scripts/tests/` + `swift test` (macOS host `BitChordKit` in Swift 6) + `BitChord.xctestplan` (iOS Simulator, `-retry-tests-on-failure` **removed**, `-collect-test-diagnostics on-failure`).
   - **Nightly / Pre-Release Gate**: Thread Sanitizer (`-enableThreadSanitizer YES` on `BitChordKit` + `BitChordTests`), Main Thread Checker (`MTC` enabled in test plan), `XCTMetric` performance baselines, offline `BitChordE2E.xctestplan` UI tests (including Dynamic Type AX3 + Dark/Light + VoiceOver identifier audits), and Release `xcodebuild archive` / `scripts/make-ipa.sh` + `scripts/verify-ipa.sh`.

---

## 12. Linting, Formatting, and Code Quality Enforcement Strategy

### 12.1 Verified Current Baseline
- `scripts/lint.sh` currently exits `0` against [.swiftlint.yml](../.swiftlint.yml) and [.swift-format](../.swift-format), **but is NOT executed in GitHub Actions**.
- `scripts/lint.sh --audit` (default SwiftLint rules) reports **1,121 violations**:
  - `opening_brace` (286 — handled by `swift-format`), `function_body_length` (252), `cyclomatic_complexity` (123), `identifier_name` (93), `file_length` (81), `large_tuple` (79), `type_body_length` (63), `function_parameter_count` (55), `line_length` (47 — handled by `swift-format` at 120), `nesting` (19), `closure_parameter_position` (16 — handled by `swift-format`), `optional_data_string_conversion` (7).

### 12.2 Zero-Warning / Zero-Error Enforcement Policy
1. **Formatter Ownership (`xcrun swift-format`)**: Keep formatting rules (`line_length`, `opening_brace`, `closure_parameter_position`, `vertical_parameter_alignment`) owned exclusively by `.swift-format` and enforced via `xcrun swift-format lint --strict` in CI. Explicitly pin `swift-format` lint rules in `.swift-format` so toolchain updates never drift silently.
2. **SwiftLint Hardening (Without Blanket Disables)**:
   - Keep `scripts/lint.sh` running `--strict` in CI on every PR (`MOD-001`).
   - **Enable high-value `opt_in_rules` immediately** (fixing every violation, zero `swiftlint:disable` bypasses): `force_unwrapping` (catches `PartyClient` / `SpotifyLibrary` / `DriveAPIClient` URL crashers!), `implicitly_unwrapped_optional` (catches `URLSession!`), `weak_delegate`, `empty_count`, `unowned_variable_capture` (catches `CollectionsStore` `[unowned model]`!), `unavailable_function`, `contains_over_filter_count`, `first_where`, `last_where`, `reduce_into`, `redundant_nil_coalescing`.
   - **Enable `analyzer_rules` in a dedicated CI job**: `unused_import`, `unused_declaration` (prevents dead prototypes like `BeatLoopPolicy` / `ReceiverEligibility` / `AudioProcessingTap` from ever re-entering production targets!).
   - **Re-enable structural complexity/size rules incrementally** (`file_length`, `type_body_length`, `function_body_length`, `cyclomatic_complexity`, `function_parameter_count`, `large_tuple`, `nesting`) using a tracked SwiftLint `--baseline` JSON file so **no new violation can ever be introduced**, and ratchet the baseline count down to `0` across Phases 4–6 as god files are decomposed.
3. **Compiler Zero-Warning Policy**:
   - Set `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES` on all 5 Xcode targets (Debug & Release) and `-Xswiftc -warnings-as-errors` in CI `swift build`/`swift test` for `BitChordKit` once Phase 3 achieves zero Swift 6 diagnostics.
   - Zero `swiftlint:disable`, zero `#warning` workarounds, zero weakened compiler settings, zero excluded source files.

---

## 13. Phased Implementation Roadmap

See the [phase 4–7 validation record](MODERNIZATION-VALIDATION.md) for measured results and outstanding device checks.

```mermaid
flowchart LR
    P0["Phase 0: Guardrails & Dead Code (MOD-001..004)"]
    P1["Phase 1: Security, Privacy & Crashers (MOD-005..009)"]
    P2["Phase 2: Real-Time Audio & Playback (MOD-010..012)"]
    P3["Phase 3: Swift 6 Migration (MOD-013..016)"]
    P4["Phase 4: Native Architecture Cleanup (MOD-017..020)"]
    P5["Phase 5: Performance & Persistence (MOD-021..025)"]
    P6["Phase 6: Accessibility, L10n & HIG (MOD-026..029)"]
    P7["Phase 7: Test Modernization & DoD (MOD-030..032)"]

    P0 --> P1 --> P2 --> P3
    P3 --> P4 --> P5
    P3 --> P6
    P5 --> P7
    P6 --> P7
```

> [!IMPORTANT]
> **Execution Rule**: Complete and verify every phase's exit gate (build Debug + Release, `scripts/lint.sh`, `scripts/kit-test.sh`, `scripts/sim-test.sh`) before advancing to dependent phases. Every task below specifies all 11 mandatory planning attributes so an engineering team or autonomous coding agent can execute systematically without architectural guesswork.

---

### Execution Progress

**Wave 1 (Phase 0 & Phase 1)** completed and verified against `scripts/lint.sh`, `scripts/tests`, `scripts/kit-test.sh` (all 18 targets), `scripts/app-build.sh`, `BITCHORD_SIM_NAME="iPhone 17" scripts/sim-test.sh` (all 19 XCTest bundles + Swift Testing suites), and `scripts/make-ipa.sh` (`build/BitChord-1.1.2-12.ipa`).

- **Phase 0 — Guardrails & Dead Code**
  - [x] `MOD-001` — Enforce Lint, Format, Script Tests & Honest Failure Reporting in CI
  - [x] `MOD-002` — Remove Shipped NO-GO Feasibility Prototypes & Dead `AudioDSP` Duplicates
  - [x] `MOD-003` — Fix Xcode Target Scoping, Build Settings, Entitlements & `AutomixAnalyzer` Unsafe Flags
  - [x] `MOD-004` — Harden SwiftLint & `swift-format` Governance With Baseline Ratchet *(baseline reduced from 1,037 to 1,023; `--analyze` CI job tracked with remaining Swift 6 / cleanup work)*
- **Phase 1 — Critical Security, Privacy & Stability Fixes**
  - [x] `MOD-005` — Fix WebDAV Basic Auth Credential Exfiltration & Enforce HTTPS
  - [x] `MOD-006` — Add `PrivacyInfo.xcprivacy` Manifests & Remove `NSAllowsArbitraryLoads`
  - [x] `MOD-007` — Harden Keychain Accessibility, Unified Logging Privacy & Log File Protection
  - [x] `MOD-008` — Fix Live Crashers, JSC SSRF/Watchdog & Isolated `WKWebView` Sandboxing
  - [x] `MOD-009` — Harden Backup Import/Export & Resolve Third-Party License Audit Gaps *(32 MB import cap + `THIRD-PARTY-NOTICES.md` distribution compliance tracking completed; UI disclosure copy follows in Phase 6 `MOD-028`)*
- **Phase 2 — Real-Time Audio & Playback**
  - [x] `MOD-010` — Make CoreAudio `MTAudioProcessingTap` Render Path 100% Lock-Free & Allocation-Free
  - [x] `MOD-011` — Replace Deprecated `OSAtomic*` & Vectorize `AudioDSP` With `Accelerate`/`vDSP`
  - [x] `MOD-012` — Fix `Playback` Observer/Deadlock Bugs, `ScrobbleTiming` Bug & Decompose `AudioPlayerEngine`
- **Phase 3 — Swift 6 Strict Concurrency Migration**
  - [x] `MOD-013` — Migrate Leaf `BitChordKit` Modules to Swift 6 Language Mode (Wave 1)
  - [x] `MOD-014` — Migrate Networking, Media & Streaming `BitChordKit` Modules to Swift 6 (Wave 2 & 3)
  - [x] `MOD-015` — Migrate App, Extensions & All Test Targets to Swift 6 (`SWIFT_VERSION = 6.0`)
  - [x] `MOD-016` — Consolidate Kotlin Concurrency Shims & Audit Remaining `@unchecked Sendable` / `Task.detached`
- **Phase 4 — Native iOS Architecture Cleanup**
  - [x] `MOD-017` — Decompose `AppModel` God Object & Eliminate `CollectionsStore` `[unowned model]` Static Registry
  - [x] `MOD-018` — Split `AppSettings` Into Domain Preference Stores & Lazy `CredentialVault`; Deduplicate OAuth
  - [ ] `MOD-019` — Eliminate Cross-Module Code Duplication & Split Remaining Monolithic Files
  - [ ] `MOD-020` — Replace AndroidX `Theming` Pixel/Blur Pipelines With `Accelerate`/`vImage` + `NSCache` & Modernize JSON Decoding
- **Phase 5 — Performance & Persistence**
  - [ ] `MOD-021` — Eliminate All Heavy Compression, Serialization & Disk I/O From `@MainActor`
  - [ ] `MOD-022` — Eliminate Network/Battery Hotspots (Lyrics 14-Way Fan-Out, Idle Party Polling, `TrackLog` Formatter)
  - [ ] `MOD-023` — Fix Memory/OOM Risks, Filesystem Scaling & `AutomixAnalyzer` Triple-Copy FFI
  - [ ] `MOD-024` — Optimize SwiftUI 120Hz Rendering, WidgetKit Blur & Cold Playback Startup Tail
  - [ ] `MOD-025` — Evaluate & Migrate High-Churn JSON Stores to Actor-Isolated SQLite (`libsqlite3`)
- **Phase 6 — Accessibility, L10n & HIG**
  - [ ] `MOD-026` — Restore Full Dynamic Type Across `AppTheme.Typeface` & All 120 Fixed-Font Sites
  - [ ] `MOD-027` — Complete Adaptive Accessibility Compliance (High Contrast, Reduce Transparency, Reduce Motion, VoiceOver)
  - [ ] `MOD-028` — Modernize Localization (String Catalogs Generated Symbols, 16-Language Parity & CLDR Plurals)
  - [ ] `MOD-029` — Modernize System Surfaces (Share Extension, Widgets Tinted/Clear, Siri/AppIntents, Liquid Glass, UIKit Hacks)
- **Phase 7 — Test Modernization, Sanitizers & Release Validation**
  - [x] `MOD-030` — Eliminate Test Sleeps/Flakes & Isolate Global Singletons for Parallel Testing
  - [x] `MOD-031` — Incrementally Adopt Swift Testing for Pure Logic & Regression Suites
  - [ ] `MOD-032` — Enable Sanitizers (TSan/MTC), Performance Metrics (`XCTMetric`) & Offline UI Test Coverage

---

### Phase 0: Baseline Hygiene, Dead-Code Removal, Build & CI Guardrails ✅

#### ✅ `MOD-001` — Enforce Lint, Format, Script Tests & Honest Failure Reporting in CI
- **Priority**: Critical
- **Current Problem & Evidence**: [.github/workflows/tests.yml](../.github/workflows/tests.yml) never runs `scripts/lint.sh`, `scripts/tests/` (4 Python test files), or `scripts/kit-test.sh`. [scripts/ci-test.sh:64-65](../scripts/ci-test.sh#L64-L65) masks flakiness via `-retry-tests-on-failure -test-iterations 2` and suppresses crash/hang logs via `-collect-test-diagnostics never`. [scripts/make-ipa.sh:28-30](../scripts/make-ipa.sh#L28-L30) splits paths on whitespace; [scripts/logs.sh:22](../scripts/logs.sh#L22) interpolates `$1` unsanitized into an `NSPredicate`.
- **Affected Files / Modules**: `.github/workflows/tests.yml`, `scripts/ci-test.sh`, `scripts/make-ipa.sh`, `scripts/logs.sh`, `scripts/tests/*`.
- **Recommended Technical Solution**: Add dedicated CI jobs for `scripts/lint.sh`, `python3 -m unittest discover -s scripts/tests`, and `scripts/kit-test.sh`. Switch `-collect-test-diagnostics` to `on-failure` and remove `-retry-tests-on-failure` (or isolate it behind a temporary tracking flag removed in `MOD-030`). Fix shell quoting/escaping bugs in `make-ipa.sh` and `logs.sh`.
- **Implementation Steps**:
  1. Update `.github/workflows/tests.yml` to run `scripts/lint.sh`, `python3 -m unittest discover -s scripts/tests`, and `scripts/kit-test.sh` before or in parallel with simulator tests.
  2. Update `scripts/ci-test.sh` to use `-collect-test-diagnostics on-failure` and upload `.xcresult` on failure; remove `-retry-tests-on-failure -test-iterations 2` (record any flaky test immediately for `MOD-030`).
  3. Fix `find ... -print0 | while IFS= read -r -d '' fw` in `scripts/make-ipa.sh:28-30` and sanitize/escape quotes in `scripts/logs.sh:22`.
  4. Update `scripts/tests/test_ci.py` to assert the hardened CI flags.
- **Expected Benefits**: Prevents style, lint, and test regressions from ever merging during Phases 1–7.
- **Risks & Trade-Offs**: Removing test retries may expose pre-existing timing flakes immediately; track and fix them in `MOD-030` rather than re-enabling retries.
- **Prerequisites**: None.
- **Required Tests & Validation Commands**: `scripts/lint.sh`, `python3 -m unittest discover -s scripts/tests`, `shellcheck scripts/*.sh` (if installed).
- **Measurable Acceptance Criteria**: CI workflow gates 100% of PRs on lint, format, Python script unit tests, host `BitChordKit` tests, and simulator tests with `-collect-test-diagnostics on-failure`.

#### ✅ `MOD-002` — Remove Shipped NO-GO Feasibility Prototypes & Dead `AudioDSP` Duplicates
- **Priority**: High
- **Current Problem & Evidence**: Three NO-GO feasibility prototypes totaling **954 LOC** are compiled into shipping production binaries (`BitChord.app` / `BitChordKit`) and referenced only by their own unit tests: [ReceiverEligibility.swift](../App/BitChord/Features/NowPlaying/ReceiverEligibility.swift) (340 LOC, T49), [CompanionSnapshot.swift](../App/BitChord/Intents/CompanionSnapshot.swift) (229 LOC, T50), and [BeatLoopPolicy.swift](../BitChordKit/Sources/Automix/BeatLoopPolicy.swift) (385 LOC, T38). Additionally, [AudioProcessingTap.swift](../BitChordKit/Sources/AudioDSP/AudioProcessingTap.swift) (117 LOC) and [SilenceDetector.swift](../BitChordKit/Sources/AudioDSP/SilenceDetector.swift) (+ 2 extensions, 619 LOC) are dead/disabled duplicates of `Playback/Audio/AudioTap.swift` and `SkipSilence*.swift`, yet `DSPChain.swift:158` still allocates and invokes `silenceDetector.process(...)` on every audio render block. Also remove dead `AutomixAnalysisBudget.inferenceThreads` (`AutomixModelSession.swift:29-35`).
- **Affected Files / Modules**: `App/BitChord/Features/NowPlaying/ReceiverEligibility.swift`, `App/BitChord/Intents/CompanionSnapshot.swift`, `BitChordKit/Sources/Automix/BeatLoopPolicy.swift`, `BitChordKit/Sources/AudioDSP/AudioProcessingTap.swift`, `BitChordKit/Sources/AudioDSP/SilenceDetector*.swift`, `BitChordKit/Sources/AudioDSP/DSPChain.swift`, `BitChordKit/Sources/Automix/AutomixModelSession.swift`, `App/BitChord/Services/DSPProcessor.swift`, corresponding prototype-only test files.
- **Recommended Technical Solution**: Delete the three NO-GO prototypes (their decisions are already documented in `docs/PORTING.md`), remove the dead `AudioDSP` duplicate tap and silence detector (keeping `Playback`'s active silence detector for `MOD-010`), and remove `silenceDetector` allocation/call from `DSPChain`.
- **Implementation Steps**:
  1. Verify zero production callers of `ReceiverEligibility`, `CompanionSnapshot`, `BeatLoopPolicy`, `AudioProcessingTap`, and `AudioDSP.SilenceDetector` via repo-wide search.
  2. Delete the 3 NO-GO prototype files and their prototype-only test files (`ReceiverEligibilityTests.swift`, `CompanionSnapshotTests.swift`, `BeatLoopPolicyTests.swift`); keep T02/T05 control tests untouched.
  3. Remove `AudioDSP/AudioProcessingTap.swift`, `AudioDSP/SilenceDetector*.swift`, their unused fields in `DSPChain.swift` & `DSPProcessor.swift:125`, and their obsolete tests (`AudioProcessingTapTests.swift`, `SilenceDetectorTests.swift`).
  4. Remove unused `AutomixAnalysisBudget.inferenceThreads` property.
- **Expected Benefits**: Removes **1,690+ LOC** of dead production code, eliminates wasted per-render-block work in `DSPChain`, and shrinks Swift 6 migration surface area.
- **Risks & Trade-Offs**: Test count drops slightly by removing prototype-only tests; explicitly note in commit message so stakeholders know no shipping feature lost coverage.
- **Prerequisites**: `MOD-001`.
- **Required Tests & Validation Commands**: `scripts/lint.sh`, `scripts/kit-test.sh`, `scripts/app-build.sh`, `scripts/sim-test.sh -only-testing:BitChordTests/AudioOutputPickerTests -only-testing:BitChordTests/HomeScreenWidgetTests`.
- **Measurable Acceptance Criteria**: Zero references to deleted prototypes or dead `AudioDSP` silence/tap types; `DSPChain.process` has zero silence-detector branches; all remaining tests pass.

#### ✅ `MOD-003` — Fix Xcode Target Scoping, Build Settings, Entitlements & `AutomixAnalyzer` Unsafe Flags
- **Priority**: High
- **Current Problem & Evidence**:
  - [project.pbxproj:275-278](../App/BitChord.xcodeproj/project.pbxproj#L275-L278) includes all 8 files of `App/Shared/` in `BitChordShareExtension`, pulling `WidgetKit`, `CoreImage`, `AppIntents`, and SwiftUI widget views into the Share Extension.
  - `ENABLE_PREVIEWS = YES` in `BitChord` Release config (`project.pbxproj:639`); `DEVELOPMENT_TEAM = 3MZSQLPMVV` hardcoded (`L510, L572`); unused `INFOPLIST_KEY_NSAppleMusicUsageDescription` (`L611, L645`); unused `com.music.bitchord.analysis` BGTask & `UIBackgroundModes` `processing` in [BitChord-Info.plist:7,80](../App/Config/BitChord-Info.plist#L7).
  - [Package.swift:95](../BitChordKit/Package.swift#L95) sets `cxxSettings: [.unsafeFlags(["-O3"])]` on `AutomixAnalyzer` (blocks versioned SPM consumption) and `project.pbxproj:486,548` sets `gnu++20` while `Package.swift:110` sets `.cxx17`.
  - `.gitignore` does not ignore `.superpowers/` or `.worktrees/`.
- **Affected Files / Modules**: `App/BitChord.xcodeproj/project.pbxproj`, `App/Shared/*`, `App/Config/BitChord-Info.plist`, `BitChordKit/Package.swift`, `BitChordKit/Sources/AutomixAnalyzer/*`, `.gitignore`.
- **Recommended Technical Solution**: Split `App/Shared` into `App/SharedCore` (all 3 targets) and `App/SharedWidget` (App + Widget only); clean up invalid Release/Info.plist/team settings (move team ID to optional `Local.xcconfig`); remove `.unsafeFlags(["-O3"])` (use Release optimization + `#pragma clang optimize on` on hot FFT/mel kernels if Debug test speed needs it) and align C++ standard to `c++17`/`gnu++17`.
- **Implementation Steps**:
  1. Split `App/Shared/` into `App/SharedCore/` (`SharedConstants.swift`, `SharedLinkHandoff.swift`) and `App/SharedWidget/` (`NowPlayingSnapshot.swift`, `WidgetArt.swift`, `WidgetFace.swift`, `WidgetViews.swift`, `SystemIntents.swift`); update `PBXFileSystemSynchronizedRootGroup` target memberships.
  2. Set `ENABLE_PREVIEWS = NO` in Release; remove unused `INFOPLIST_KEY_NSAppleMusicUsageDescription`; remove `com.music.bitchord.analysis` and `processing` from `BitChord-Info.plist`; clear hardcoded `DEVELOPMENT_TEAM` (document `Local.xcconfig` override in `README.md`).
  3. Remove `.unsafeFlags(["-O3"])` in `BitChordKit/Package.swift:95`; benchmark `AutomixTests` in Debug and add `#pragma clang optimize on` only to `mel_spectrogram.cpp`/`vocal_spectrogram.cpp`/`audio_analysis.cpp` if Debug runtime regresses >2x (never `-ffast-math`). Align `CLANG_CXX_LANGUAGE_STANDARD` to `"gnu++17"`.
  4. Add `.superpowers/` and `.worktrees/` to `.gitignore`.
- **Expected Benefits**: Smaller `BitChordShareExtension` binary (zero `WidgetKit`/`CoreImage` linkage), App Store metadata compliance, clean SPM manifest, reproducible signing.
- **Risks & Trade-Offs**: Removing `-O3` in Debug builds may slow `AutomixTests` unless hot C++ translation units retain targeted optimization pragma; benchmark before/after.
- **Prerequisites**: `MOD-001`.
- **Required Tests & Validation Commands**: `scripts/app-build.sh`, `scripts/make-ipa.sh`, `scripts/verify-ipa.sh build/*.ipa`, `otool -L` on `BitChordShareExtension` binary, `scripts/kit-test.sh --filter AutomixTests`.
- **Measurable Acceptance Criteria**: `BitChordShareExtension` does not link `WidgetKit`; `BitChord-Info.plist` contains zero unused BGTasks/background modes/usage keys; `Package.swift` has 0 `.unsafeFlags`; Debug + Release builds succeed cleanly.

#### ✅ `MOD-004` — Harden SwiftLint & `swift-format` Governance With Baseline Ratchet
- **Priority**: Medium
- **Current Problem & Evidence**: [.swiftlint.yml](../.swiftlint.yml) disables 12 default rules (masking **1,121 `--audit` violations**) and enables **0 `opt_in_rules`** and **0 `analyzer_rules`**. [.swift-format](../.swift-format) leaves lint rules implicit.
- **Affected Files / Modules**: `.swiftlint.yml`, `.swift-format`, `.swiftlint-baseline.json` (new), `scripts/lint.sh`, `.github/workflows/tests.yml`.
- **Recommended Technical Solution**: Enable high-signal `opt_in_rules` (`force_unwrapping`, `implicitly_unwrapped_optional`, `weak_delegate`, `empty_count`, `unowned_variable_capture`, `first_where`, `last_where`, `contains_over_filter_count`, `reduce_into`, `redundant_nil_coalescing`) and `analyzer_rules` (`unused_import`, `unused_declaration`). Re-enable size/complexity rules using a generated SwiftLint baseline so new code is strictly gated while existing violations are burned down in Phases 1–6.
- **Implementation Steps**:
  1. Add `opt_in_rules` to `.swiftlint.yml`; fix immediate violations (or defer force-unwrap fixes to `MOD-008` in the same PR wave).
  2. Re-enable `file_length`, `type_body_length`, `function_body_length`, `function_parameter_count`, `cyclomatic_complexity`, `large_tuple`, `nesting` with sensible thresholds and generate `.swiftlint-baseline.json` (`swiftlint --write-baseline`).
  3. Update `scripts/lint.sh` to enforce `--baseline .swiftlint-baseline.json --strict` and add a `--analyze` mode running `swiftlint analyze` in CI.
  4. Explicitly document active `rules` in `.swift-format`.
- **Expected Benefits**: Stops new god files, force unwraps, unowned captures, and unused imports at PR time.
- **Risks & Trade-Offs**: `swiftlint analyze` requires a compiler log; run it as an asynchronous CI job after `xcodebuild` / `swift build` so local `scripts/lint.sh` stays <10s.
- **Prerequisites**: `MOD-001`, `MOD-002`.
- **Required Tests & Validation Commands**: `scripts/lint.sh`, `swiftlint analyze --compiler-log-path ...`.
- **Measurable Acceptance Criteria**: `scripts/lint.sh` exits `0` with all new `opt_in_rules` active and zero `swiftlint:disable` comments added.

---

### Phase 1: Critical Security, Privacy & Stability Fixes ✅

#### ✅ `MOD-005` — Fix WebDAV Basic Auth Credential Exfiltration & Enforce HTTPS
- **Priority**: Critical
- **Current Problem & Evidence**: [WebDavClient.swift:100-147, 292-304](../BitChordKit/Sources/NetworkLibrary/WebDavClient.swift#L100-L147) resolves arbitrary absolute `<d:href>` URLs from PROPFIND XML and attaches `Authorization: Basic ...` across 7 request builders without ever calling `credentials.shouldAuthorize(requestHost:)` ([WebDavConfig.swift:119](../BitChordKit/Sources/NetworkLibrary/WebDavConfig.swift#L119)). Cleartext `http://` auth is permitted in [LastFMClient.swift:64](../BitChordKit/Sources/Integrations/LastFMClient.swift#L64), [ModuleManager.swift:100-102](../BitChordKit/Sources/Sources/Module/ModuleManager.swift#L100-L102), [PartyServerStore.swift:92](../BitChordKit/Sources/ListenTogether/PartyServerStore.swift#L92), and [JamInviteLink.swift:118-121](../BitChordKit/Sources/ListenTogether/JamInviteLink.swift#L118-L121).
- **Affected Files / Modules**: `BitChordKit/Sources/NetworkLibrary/WebDavClient*.swift`, `WebDavConfig.swift`, `BitChordKit/Sources/Integrations/LastFMClient.swift`, `BitChordKit/Sources/Sources/Module/ModuleManager.swift`, `BitChordKit/Sources/ListenTogether/PartyServerStore.swift`, `JamInviteLink.swift`, plus new unit tests.
- **Recommended Technical Solution**: Enforce same-origin + `credentials.shouldAuthorize(requestHost:)` on every `WebDavClient` request and discard cross-origin `<d:href>` entries during PROPFIND traversal. Require `https://` for `LastFMClient`, `ModuleManager`, and non-LAN (`!isLocalNetworkHost`) WebDAV/Listen Together servers.
- **Implementation Steps**:
  1. Create a shared `WebDavClient.authorizedRequest(for:method:)` helper that verifies `url.host` matches the configured origin (`credentials.shouldAuthorize(requestHost:)`) before attaching `Authorization: Basic ...`; refactor all 7 call sites (`propfindRequest`, `exists`, `putFile`, `ensureCollection`, `audioContentInfo`, `getRange`) to use it.
  2. Reject any `<d:href>` in `resolveHref` whose scheme/host/port differs from the configured WebDAV root URL.
  3. Restrict `LastFMClient.normalizeEndpoint` and `ModuleManager` remote script downloads to `https://` only (allow `http://` solely in explicit test endpoints if injected via `URLProtocolStub`, or require `https://` in tests too).
  4. Restrict `WebDavConfig`, `PartyServerStore`, and `JamInviteLink` `http://`/`ws://` to local/RFC1918/`.local`/`localhost` hosts only (blocking cleartext WAN credentials).
  5. Add Swift Testing regression tests simulating a malicious PROPFIND `<d:href>https://attacker.example/steal</d:href>` verifying zero `Authorization` headers leak.
- **Expected Benefits**: Closes a critical credential-theft vulnerability and eliminates cleartext credential transmission over WAN.
- **Risks & Trade-Offs**: Users running self-hosted HTTP-only WebDAV/Listen Together on public IPs (outside LAN) will need HTTPS; document in release notes and surface a clear UI validation message.
- **Prerequisites**: `MOD-001`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "NetworkLibraryTests|IntegrationsTests|ListenTogetherTests|SourcesTests"`.
- **Measurable Acceptance Criteria**: 0 cross-origin `Authorization` headers emitted in malicious-href test; 0 WAN `http://` credential requests permitted; all existing LAN tests pass.

#### ✅ `MOD-006` — Add `PrivacyInfo.xcprivacy` Manifests & Remove `NSAllowsArbitraryLoads`
- **Priority**: Critical
- **Current Problem & Evidence**: Zero `PrivacyInfo.xcprivacy` files exist across the entire repo despite calling 4 Apple Required Reason API categories (`UserDefaults`, File Timestamps, Disk Space, System Boot Time). [BitChord-Info.plist:46-52](../App/Config/BitChord-Info.plist#L46-L52) globally disables ATS via `NSAllowsArbitraryLoads = true` alongside `NSAllowsLocalNetworking = true`.
- **Affected Files / Modules**: `App/Config/PrivacyInfo.xcprivacy` (new), `App/BitChordWidget/PrivacyInfo.xcprivacy` (new), `App/BitChordShare/PrivacyInfo.xcprivacy` (new), `BitChordKit/Sources/BitChordCore/PrivacyInfo.xcprivacy` (new + `Package.swift` resource), `App/Config/BitChord-Info.plist`, `BitChordKit/Sources/ListenTogether/PartyServerClock.swift`, `App/BitChord/Features/Browse/PlaybackStartupProbe.swift`, `App/BitChord/Services/QualityUpgradeController.swift`.
- **Recommended Technical Solution**: Add accurate `PrivacyInfo.xcprivacy` manifests to all targets; migrate `ProcessInfo.processInfo.systemUptime` calls (3 files) to Swift `ContinuousClock` so `NSPrivacyAccessedAPICategorySystemBootTime` is no longer needed; delete `NSAllowsArbitraryLoads = true` keeping `NSAllowsLocalNetworking = true`.
- **Implementation Steps**:
  1. Replace `ProcessInfo.processInfo.systemUptime` with `ContinuousClock.now` in `PartyServerClock.swift:52`, `PlaybackStartupProbe.swift:23,45`, and `QualityUpgradeController.swift:136`.
  2. Author `PrivacyInfo.xcprivacy` declaring `NSPrivacyTracking = false` and exact Required Reason API codes (`CA92.1` + `1C8F.1` for `UserDefaults`; `C617.1` for File Timestamp; `E174.1` + `85F4.1` for Disk Space) for `BitChord`, `BitChordWidgetExtension`, `BitChordShareExtension`, and `BitChordCore` resource bundle.
  3. Remove `NSAllowsArbitraryLoads` from `App/Config/BitChord-Info.plist`, retaining `NSAllowsLocalNetworking = true`.
  4. Verify generated Privacy Report in Xcode (`Product > Generate Privacy Report`) and run live/offline playback + source tests.
- **Expected Benefits**: Unblocks Apple privacy compliance and enforces TLS 1.2+ across all non-local network connections.
- **Risks & Trade-Offs**: Any third-party HTTP-only lyrics/canvas/add-on endpoint will fail ATS; verify all built-in lyrics/canvas/InnerTube endpoints use HTTPS (audit confirms they do; `MOD-005` handles custom add-ons).
- **Prerequisites**: `MOD-005`.
- **Required Tests & Validation Commands**: `scripts/app-build.sh`, `scripts/kit-test.sh`, `scripts/sim-test.sh`, `plutil -lint App/Config/PrivacyInfo.xcprivacy App/Config/BitChord-Info.plist`.
- **Measurable Acceptance Criteria**: `PrivacyInfo.xcprivacy` bundled in app & extensions; `plutil -lint` passes; `NSAllowsArbitraryLoads` absent; zero `systemUptime` calls remain.

#### ✅ `MOD-007` — Harden Keychain Accessibility, Unified Logging Privacy & Log File Protection
- **Priority**: Critical
- **Current Problem & Evidence**: [KeychainStore.swift:67](../BitChordKit/Sources/BitChordCore/Infrastructure/KeychainStore.swift#L67) sets `kSecAttrAccessibleAfterFirstUnlock` (backup-migratable) instead of `ThisDeviceOnly`. [DebugLog.swift:29-68](../BitChordKit/Sources/BitChordCore/Infrastructure/DebugLog.swift#L29-L68) and [TrackLog.swift:110-124](../BitChordKit/Sources/BitChordCore/Infrastructure/TrackLog.swift#L110-L124) emit unscrubbed `URLError`s and messages to `os.Logger` with `privacy: .public` (139 `.public` vs 1 `.private` across `BitChordKit`). [DiagnosticLog.swift:159-174](../BitChordKit/Sources/BitChordCore/Infrastructure/DiagnosticLog.swift#L159-L174) writes `bitchord.log` without `FileProtectionType`. [SourceRegistry+TrackKey.swift:47-111](../BitChordKit/Sources/Sources/SourceRegistry+TrackKey.swift#L47-L111) stores private addon tokens/URLs in plaintext `sources.json`.
- **Affected Files / Modules**: `BitChordKit/Sources/BitChordCore/Infrastructure/KeychainStore.swift`, `DebugLog.swift`, `TrackLog.swift`, `DiagnosticLog.swift`, `BitChordKit/Sources/Sources/SourceRegistry+TrackKey.swift`, 26 files with `.public` logger calls (`SmbConnection.swift`, `WebDavClient.swift`, `ArtworkPaletteCache.swift`, `InnerTubeStreamExtractor.swift`, `PlaybackHistoryTracker+Session.swift`, etc.).
- **Recommended Technical Solution**: Upgrade `KeychainStore` to `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` with transparent read-time migration for legacy items; run `DiagnosticLog.scrub(_:)` centrally before `os.Logger` and `TrackLog.heldLines`; switch host/URL/token/error interpolations from `.public` to `.private`; set `.completeUntilFirstUserAuthentication` on `bitchord.log`; store addon auth URLs/tokens in Keychain.
- **Implementation Steps**:
  1. Update `KeychainStore.save` to write `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and handle `errSecDuplicateItem` by deleting+re-adding if accessibility attribute changed; add one-time migration on `load`.
  2. Apply `DiagnosticLog.scrub(_:)` inside `DebugLog` and `TrackLog` before emitting to `os.Logger` or appending to `heldLines`.
  3. Audit all 139 `privacy: .public` call sites: keep `.public` strictly for static enum names/numeric codes/counts; switch URLs, hostnames, paths, video IDs, and error descriptions to `privacy: .private`.
  4. Apply `FileAttributeKey.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication` on `DiagnosticLog` file creation/rotation (iOS).
  5. Migrate private addon credential URLs/tokens in `SourceConfigStore` into `KeychainStore` (backward-compatible migration from legacy `sources.json`).
- **Expected Benefits**: Prevents credential extraction via device backups, eliminates secret leakage in Console/sysdiagnose/Copy-Log output, and encrypts on-disk logs at rest.
- **Risks & Trade-Offs**: Updating `kSecAttrAccessible` via `SecItemUpdate` can fail on existing items with different accessibility; handle via delete+add under a transaction lock with unit tests verifying zero session loss.
- **Prerequisites**: `MOD-001`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "BitChordCoreTests|SourcesTests"`, grep verification of `privacy: .public` across `BitChordKit/Sources`.
- **Measurable Acceptance Criteria**: Zero Keychain items stored without `ThisDeviceOnly`; zero unscrubbed URLs/hosts/tokens in `os.Logger` or `TrackLog`; `bitchord.log` has `.completeUntilFirstUserAuthentication`; Keychain migration test preserves all 11 credentials.

#### ✅ `MOD-008` — Fix Live Crashers, JSC SSRF/Watchdog & Isolated `WKWebView` Sandboxing
- **Priority**: Critical
- **Current Problem & Evidence**:
  1. [DiscordGatewaySocket+OnMessage.swift:158-162](../BitChordKit/Sources/Integrations/DiscordGatewaySocket+OnMessage.swift#L158-L162): `UInt64(Date().timeIntervalSince(lastAck) * 1e9)` crashes fatally if wall clock steps backwards.
  2. Force-unwrapped `URL(string:)!` from dynamic strings in [PartyClient.swift:189](../BitChordKit/Sources/ListenTogether/PartyClient.swift#L189), `+OnFrame.swift:110,117`, `+RefuseIfRecentlyKicked.swift:158-159`, `PartyServerClock.swift:79`, `SpotifyLibrary.swift:410`, `DriveAPIClient.swift:66-96`, `JioSaavnService.swift:85,231,240`, `InnerTubeClient+EnsureVisitorData.swift:30`.
  3. [AppModel+Live.swift:286-290](../App/BitChord/Services/AppModel+Live.swift#L286-L290): `beginBackgroundTask(withName: "offline-backup")` has no `expirationHandler` (`0x8badf00d` crash risk).
  4. [SpotifyLibrary.swift:54-71,503](../BitChordKit/Sources/InnerTube/SpotifyLibrary.swift#L54-L71): Weak PKCE fallback to `UUID()` and unvalidated `trimmedId` URL path interpolation.
  5. [ModuleScriptEngine+Call.swift:17-155](../BitChordKit/Sources/Sources/Module/ModuleScriptEngine+Call.swift#L17-L155) & `+ModuleScriptPool.swift:71-72`: Unrestricted SSRF (`http://`, localhost/private IPs), timed-out `JSContext` returned to pool while in-flight async tasks still mutate it.
  6. [YouTubeLoginWebController.swift:79,166](../BitChordKit/Sources/InnerTube/YouTubeLoginWebController.swift#L79) & [DiscordLoginScreen.swift:88-184](../App/BitChord/Features/Account/DiscordLoginScreen.swift#L88-L184): Share `WKWebsiteDataStore.default()`, allow arbitrary navigations, leave Discord retry `Task` uncancelled in `tearDown()`.
- **Affected Files / Modules**: `DiscordGatewaySocket+OnMessage.swift`, `PartyClient*.swift`, `PartyServerClock.swift`, `SpotifyLibrary.swift`, `DriveAPIClient.swift`, `JioSaavnService.swift`, `InnerTubeClient+EnsureVisitorData.swift`, `AppModel+Live.swift`, `ModuleScriptEngine*.swift`, `YouTubeLoginWebController.swift`, `DiscordLoginScreen.swift`.
- **Recommended Technical Solution**: Use `ContinuousClock.Instant` for Discord heartbeat latency; replace every dynamic `URL(string:)!` with `guard let` throwing typed errors; add `expirationHandler` cancelling/ending the `offline-backup` background task; fail closed on `SecRandomCopyBytes` and percent-encode/validate `trimmedId`; enforce SSRF IP/scheme filtering and discard (never recycle) timed-out `JSContext` instances; isolate `WKWebsiteDataStore` with domain allowlists and clean `tearDown()`.
- **Implementation Steps**:
  1. Replace `Date()` heartbeat math with `ContinuousClock.now` in `DiscordGatewaySocket+OnMessage.swift`.
  2. Replace all dynamic force-unwrapped URLs and `pool.min(...)!` with safe guards; verify `force_unwrapping` SwiftLint rule passes cleanly.
  3. Add an `expirationHandler` (guarded by atomic once-flag) to `beginBackgroundTask(withName: "offline-backup")` in `AppModel+Live.swift:286-290`.
  4. Make `SpotifyLibrary` PKCE fail closed on `SecRandomCopyBytes != errSecSuccess` and validate `trimmedId` against `^[A-Za-z0-9]{1,64}$`.
  5. Add a URL/IP SSRF validator (`https://` only, reject loopback/RFC1918/link-local/metadata IPs, cap response at 10 MB) to `ModuleScriptEngine+Call.swift`, and retire timed-out `ModuleScriptEngine` instances instead of calling `giveBack`.
  6. Assign separate `WKWebsiteDataStore.nonPersistent()` (or per-provider persistent identifier on iOS 17 `WKWebsiteDataStore(forIdentifier:)`) + navigation host allowlists to `YouTubeLoginWebController` and `DiscordLoginScreen`; clear Discord WebKit data on sign-out and cancel its retry `Task` in `tearDown()`.
- **Expected Benefits**: Eliminates deterministic crashers, SSRF vectors, cross-service cookie leakage, and background task watchdogs.
- **Risks & Trade-Offs**: Google/Discord OAuth flows redirect through regional/SSO domains (`accounts.google.com`, `accounts.youtube.com`, `discord.com`, `cdn.discordapp.com`, `hcaptcha.com`, etc.); test login redirects carefully so allowlists don't break legitimate auth flows.
- **Prerequisites**: `MOD-004`, `MOD-005`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh`, `scripts/sim-test.sh -only-testing:BitChordTests/DiscordPresenceScreenTests -only-testing:BitChordTests/SpotifyLibrarySessionTests`, plus new Swift Testing tests for SSRF blocking, backwards-clock resilience, and invalid server URLs.
- **Measurable Acceptance Criteria**: Zero `force_unwrapping` violations; SSRF test blocks `http://`, `127.0.0.1`, `169.254.169.254`, `192.168.1.1`; Discord heartbeat survives simulated negative clock jump; `offline-backup` background task always calls `endBackgroundTask` on expiration.

#### ✅ `MOD-009` — Harden Backup Import/Export & Resolve Third-Party License Audit Gaps
- **Priority**: High
- **Current Problem & Evidence**: [SettingsScreen.swift:171](../App/BitChord/Features/Settings/SettingsScreen.swift#L171) calls `Data(contentsOf: url)` with no size cap (OOM risk on large/corrupt files). Plaintext JSON backups export SMB/WebDAV hostnames/usernames and full history without user disclosure. [THIRD-PARTY-NOTICES.md:27,33,43,79](../THIRD-PARTY-NOTICES.md#L79) lists unverified MIT notices (`Beat This!`, `Open-Unmix`) and *"Licence not confirmed"* for `PoTokenPage.swift`.
- **Affected Files / Modules**: `App/BitChord/Features/Settings/SettingsScreen.swift`, `BitChordKit/Sources/Replay/BackupRestorePolicy.swift`, `THIRD-PARTY-NOTICES.md`.
- **Recommended Technical Solution**: Check file size via `URLResourceValues.fileSize` (cap at 32 MB) before reading backup files; surface clear UI notice that JSON backups exclude passwords/tokens but contain hostnames/history (and optionally support `CryptoKit` AES-GCM passphrase-encrypted `.bitchordenc` backups while keeping plaintext JSON Android-compatible); verify upstream license files and update `THIRD-PARTY-NOTICES.md`.
- **Implementation Steps**:
  1. Add `BackupRestorePolicy.maximumImportBytes = 32 * 1024 * 1024` and validate file size via `resourceValues(forKeys: [.fileSizeKey])` before reading in `SettingsScreen.swift:171`.
  2. Add localized privacy disclosure copy on the Backup Export screen noting what non-secret fields are included.
  3. Verify `Beat This!`, `Open-Unmix`, and `po_token.html` provenance/licenses against upstream repositories and update `THIRD-PARTY-NOTICES.md` (if `po_token.html` lacks a clear compatible license, document replacement/clean-room reimplementation task).
- **Expected Benefits**: Eliminates backup-import OOM risk, clarifies user privacy expectations, and closes open-source compliance gaps.
- **Risks & Trade-Offs**: Keeping Android JSON format plaintext by default preserves cross-platform restore parity; optional encryption is strictly additive.
- **Prerequisites**: `MOD-001`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter ReplayTests`, `scripts/sim-test.sh -only-testing:BitChordTests/SettingsBackupTests`.
- **Measurable Acceptance Criteria**: Backup import rejects files >32 MB before loading into RAM; `THIRD-PARTY-NOTICES.md` has zero unverified MIT claims and an explicit compliance disposition for `PoTokenPage.swift`.

---

### Phase 2: Real-Time Audio Safety & Playback Engine Hardening ✅

#### ✅ `MOD-010` — Make CoreAudio `MTAudioProcessingTap` Render Path 100% Lock-Free & Allocation-Free
- **Priority**: Critical
- **Current Problem & Evidence**: [AudioTap.swift:12-135](../BitChordKit/Sources/Playback/Audio/AudioTap.swift#L12-L135) and [SkipSilence+LiveSilenceDetector.swift:16-121](../BitChordKit/Sources/Playback/Audio/SkipSilence+LiveSilenceDetector.swift#L16-L121) store raw `os_unfair_lock()` as Swift class properties and acquire locks on CoreAudio's real-time `MTAudioProcessingTapProcessCallback` thread. Worse, `AudioTap.swift:124-127` invokes `processor.prepare(...)` -> `DSPChain.configure(...)` (heap alloc/dealloc + `Logger.info` at `DSPChain.swift:118`) and `beginItem(...)` -> `LoudnessNormalizer.update` (`OSAllocatedUnfairLock` at `LoudnessNormalizer.swift:164`) directly inside `process`.
- **Affected Files / Modules**: `BitChordKit/Sources/Playback/Audio/AudioTap.swift`, `SkipSilence+LiveSilenceDetector.swift`, `BitChordKit/Sources/AudioDSP/DSPChain.swift`, `LoudnessNormalizer.swift`, `App/BitChord/Services/DSPProcessor.swift`.
- **Recommended Technical Solution**: Move `processor.prepare(sampleRate:channelCount:maxFrames:)` and `beginItem(...)` exclusively into `MTAudioProcessingTapPrepareCallback` (non-real-time CoreAudio setup callback). Pass processor snapshots and silence-detector state between control and render threads using lock-free atomic pointers / `FloatTripleBuffer` / SPSC ring buffer (zero `os_unfair_lock`, zero `OSAllocatedUnfairLock`, zero `Logger`, zero Swift heap allocations on `process`). Replace control-path raw `os_unfair_lock` fields with `OSAllocatedUnfairLock(initialState:)`.
- **Implementation Steps**:
  1. Refactor `DeckProcessorBinding` to use `OSAllocatedUnfairLock(initialState:)` on control paths and hand off an immutable, pre-configured processor reference during `MTAudioProcessingTapPrepareCallback` (`prepare` callback), never lazily inside `process`.
  2. Replace `LoudnessNormalizer`'s `settings.withLock` inside `process` with an atomic/triple-buffered parameter snapshot written on the control thread and read lock-free on the render thread.
  3. Replace `LiveSilenceDetector`'s raw `os_unfair_lock` in `feed(...)` with a lock-free atomic state word / SPSC ring buffer polled by the control side.
  4. Remove `Logger.info` from `DSPChain.configure` (or emit it asynchronously on a non-audio queue).
  5. Add a stress test hammering `AudioTap` + `DSPChain` with concurrent EQ/loudness/spatial parameter updates while rendering buffers under Thread Sanitizer.
- **Expected Benefits**: Eliminates audio glitches, priority inversions, and undefined raw `os_unfair_lock` memory-address behavior on iOS devices.
- **Risks & Trade-Offs**: Must guarantee `TapContext` lifetime remains pinned via `Unmanaged.passRetained` until `MTAudioProcessingTapFinalizeCallback` runs; verify under ASan/TSan.
- **Prerequisites**: `MOD-002`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "PlaybackTests|AudioDSPTests"`, TSan run (`swift test --package-path BitChordKit --sanitize=thread --filter "PlaybackTests|AudioDSPTests"`), Instruments *Audio System Trace*.
- **Measurable Acceptance Criteria**: Zero locks, zero heap allocations, and zero `os.Logger` calls in `TapContext.process` and `LiveSilenceDetector.feed`; zero raw `os_unfair_lock()` Swift properties in repo; TSan passes with 0 data races.

#### ✅ `MOD-011` — Replace Deprecated `OSAtomic*` & Vectorize `AudioDSP` With `Accelerate`/`vDSP`
- **Priority**: High
- **Current Problem & Evidence**: [LockFree.swift:18-50](../BitChordKit/Sources/AudioDSP/LockFree.swift#L18-L50) uses Darwin `OSAtomicAdd64Barrier` (`L33`) and `OSAtomicCompareAndSwap64Barrier` (`L47`) (deprecated since iOS 10 / macOS 10.12) and triggers a Swift 6 `#SendableClosureCaptures` warning (`L114`). `EqualizerProcessor`, `SpatialAudioProcessor`, `TransitionFilterProcessor`, and `LoudnessNormalizer` execute pure scalar Swift loops with zero `Accelerate`/`vDSP` utilization.
- **Affected Files / Modules**: `BitChordKit/Sources/AudioDSP/LockFree.swift`, `EqualizerProcessor*.swift`, `SpatialAudioProcessor.swift`, `TransitionFilterProcessor.swift`, `LoudnessNormalizer.swift`, optional tiny C11 atomic shim target (`AudioDSPAtomics`) if supporting iOS 17 alongside iOS 18 `Synchronization.Atomic`.
- **Recommended Technical Solution**: Replace `OSAtomic*` with `Synchronization.Atomic` on iOS 18+ / tiny C11 `<stdatomic.h>` inline shim for iOS 17 (fixing `LockFree.swift:114` warning cleanly). Vectorize hot audio buffer operations (gain scaling, stereo M/S matrix, peak/RMS calculation, biquad filtering via `vDSP_biquad`) using `Accelerate`/`vDSP` while keeping exact mathematical parity verified by existing `AudioDSPTests` golden impulse/frequency-response tests.
- **Implementation Steps**:
  1. Replace `OSAtomicAdd64Barrier` / `OSAtomicCompareAndSwap64Barrier` in `LockFree.swift` with a tiny C11 `_Atomic(int64_t)` helper (compatible with iOS 17+ and macOS 14+) or `#available(iOS 18, macOS 15, *)` `Synchronization.Atomic<Int64>` with C11 fallback; fix `LockFree.swift:114` closure signature.
  2. Vectorize `SpatialAudioProcessor` mid/side sum/difference (`vDSP_vadd`/`vDSP_vsub`/`vDSP_vsmul`), `LoudnessNormalizer` peak/gain application, and `EqualizerProcessor` static-band biquad blocks (`vDSP_biquad` when parameters are settled between smooth ramps).
  3. Benchmark 10 minutes of 48 kHz stereo audio rendering before/after using `XCTClockMetric`.
- **Expected Benefits**: Zero deprecated Darwin symbols, lower CPU/battery draw during background playback with EQ/spatial enabled, Swift 6 compliance for `AudioDSP`.
- **Risks & Trade-Offs**: Floating-point rounding differences between scalar SVF and Direct-Form II `vDSP_biquad` must stay within <-90 dBFS of existing golden audio tests; preserve SVF topology for rapid Automix filter sweeps (`TransitionFilterProcessor`) while vectorizing gain/channel math.
- **Prerequisites**: `MOD-010`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter AudioDSPTests`, TSan on `AudioDSPTests`, `AudioDSP` CPU microbenchmark.
- **Measurable Acceptance Criteria**: Zero `OSAtomic*` references in codebase; `AudioDSP` compiles cleanly in Swift 6; >=30% reduction in EQ+Spatial render CPU time; all impulse/frequency-response tests pass within tolerance.

#### ✅ `MOD-012` — Fix `Playback` Observer/Deadlock Bugs, `ScrobbleTiming` Bug & Decompose `AudioPlayerEngine`
- **Priority**: High
- **Current Problem & Evidence**:
  - [PlaybackDeck+CurrentItemChanged.swift:37-45](../BitChordKit/Sources/Playback/Engine/PlaybackDeck+CurrentItemChanged.swift#L37-L45) registers **two duplicate KVO observers** on `loadedTimeRanges`.
  - [RemoteCommands.swift:90-95](../BitChordKit/Sources/Playback/System/RemoteCommands.swift#L90-L95) calls `DispatchQueue.main.sync` off-main (deadlock risk).
  - [ScrobbleTracker.swift:30-38](../BitChordKit/Sources/Integrations/ScrobbleTracker.swift#L30-L38) only parses `"M:SS"`, returning `0` for `"H:MM:SS"` tracks >=1 hour and silently breaking scrobbling.
  - `AudioPlayerEngine` spans 11 files (~2,200+ LOC, 50+ stored properties, 12+ unmanaged `Task` handles).
- **Affected Files / Modules**: `BitChordKit/Sources/Playback/Engine/PlaybackDeck*.swift`, `AudioPlayerEngine*.swift`, `BitChordKit/Sources/Playback/System/RemoteCommands.swift`, `BitChordKit/Sources/Integrations/ScrobbleTracker.swift`.
- **Recommended Technical Solution**: Remove the duplicate `loadedTimeRanges` KVO observer; replace `RemoteCommands.onMain` `DispatchQueue.main.sync` with `@MainActor` isolation (`MainActor.assumeIsolated` when on main callback from `MPRemoteCommandCenter`, or async `Task { @MainActor in ... }` for command handlers); delegate `ScrobbleTiming.parseDurationSeconds` to `BitChordCore`'s `DurationText.millis(from:)`; extract cohesive sub-coordinators (`CrossfadeCoordinator`, `SkipSilenceCoordinator`, `DeckLifecycleCoordinator`) from `AudioPlayerEngine` with explicit task lifecycle cleanup.
- **Implementation Steps**:
  1. Remove duplicate `loadedTimeRanges` observer in `PlaybackDeck+CurrentItemChanged.swift:37-45`.
  2. Replace `RemoteCommands.onMain` synchronous dispatch with `@MainActor`-isolated registration and async command dispatch returning `.success` or `MPRemoteCommandHandlerStatus` cleanly.
  3. Replace `ScrobbleTiming.parseDurationSeconds` with `DurationText.millis(from:)` and add `"1:05:30"` regression test in `IntegrationsTests`.
  4. Group `AudioPlayerEngine`'s 12+ unmanaged `Task` properties into typed, cancel-on-transition task slots and extract crossfade/skip-silence state into dedicated `@MainActor` helper types.
- **Expected Benefits**: Eliminates KVO double-work, eliminates a latent main-thread deadlock, fixes >1h track scrobbling, and prepares `Playback` for clean Swift 6 migration.
- **Risks & Trade-Offs**: `MPRemoteCommandCenter` callbacks arrive on main thread on iOS; verify `RemoteCommandTests` and `LockedTransportTests` thoroughly.
- **Prerequisites**: `MOD-010`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "PlaybackTests|IntegrationsTests"`, `scripts/sim-test.sh -only-testing:BitChordTests/LockedTransportTests -only-testing:BitChordTests/CrossfadeInterruptionTests`.
- **Measurable Acceptance Criteria**: Zero `DispatchQueue.main.sync` calls in `Playback`; 1 `loadedTimeRanges` observer per item; `"1:05:30"` track scrobbles accurately; all `PlaybackTests` & `IntegrationsTests` pass.

---

### Phase 3: Swift 6 Strict Concurrency & Language Mode Migration ✅

#### ✅ `MOD-013` — Migrate Leaf `BitChordKit` Modules to Swift 6 Language Mode (Wave 1)
- **Priority**: Critical
- **Current Problem & Evidence**: Wave 1 modules (`AudioDSP`, `BitChordCore`, `PlaybackQueue`, `PlaybackPolicy`, `Theming`, `Canvas`, `Lyrics`, `Replay`) currently compile under `swift-tools-version: 5.10` with Swift 6 diagnostics (`DiagnosticLog.shared` `#MutableGlobalVariable`, `AppSettings.swift:1367` `#RegionIsolation`, `PlaybackPolicy` 6 warnings, `LastPlayed` static `nonisolated(unsafe)` dict) plus real hidden races (`DiagnosticLog.setEnabled(false)` race, `ReplayArtistFacts` unprotected vars on `@unchecked Sendable`, `CanvasClipCache` unlocked FS race, non-`@Sendable` clock closures in `Replay`).
- **Affected Files / Modules**: `BitChordKit/Package.swift`, `BitChordKit/Sources/{AudioDSP,BitChordCore,PlaybackQueue,PlaybackPolicy,Theming,Canvas,Lyrics,Replay}/**`.
- **Recommended Technical Solution**: Enable `.swiftLanguageMode(.v6)` on Wave 1 targets in `Package.swift` (upgrading manifest to `// swift-tools-version: 6.0` with per-target `.swiftLanguageMode(.v5)` temporarily for Wave 2–3 until `MOD-014`/`MOD-015` complete). Fix every compiler diagnostic AND every hidden race in `@unchecked Sendable` types.
- **Implementation Steps**:
  1. **`BitChordCore`**: Replace mutable `DiagnosticLog.shared` with immutable `let shared` + `@TaskLocal` test override (or `OSAllocatedUnfairLock`-backed holder); fix `setEnabled(false)` race by checking `isEnabled` inside `queue.async` `append()`; remove `nonisolated(unsafe)` on `Song.sizeHint`; fix `AppSettings.swift:1367`; refactor `NetworkMonitor` to an `@MainActor @Observable` or clean actor-backed monitor without post-mutation `withMutation` hack.
  2. **`PlaybackPolicy`**: Fix `AudioRouting.swift:284` (box/unregister notification token safely), `NerdStats+Publish.swift:105` (use `Sendable` keyPath/updater closure), `AudioFormatMeasurement.swift:179,187` (extract `Sendable` track metadata inside isolation boundary instead of passing `AVAsset`/`AVAssetTrack` across actors). Replace the 8 `NSLock`+`ObservationRegistrar` singletons' locks with `OSAllocatedUnfairLock(initialState:)`.
  3. **`PlaybackQueue`**: Replace `LastPlayed.writeQueues` `nonisolated(unsafe)` static dict with an `OSAllocatedUnfairLock`-guarded cache or dedicated actor per store URL; make `PartyPersonalQueueStash` an actor or `OSAllocatedUnfairLock(initialState:)` `Sendable` class.
  4. **`Replay`**: Make `ReplayArtistFacts` an `actor` (fixing unprotected `genresEnabled`/`cardProvider`/`tagProvider`); mark clock closures `@Sendable` in `ReplayListeningStats`, `ReplayListeningRecorder`, `ReplayArtistFacts`; remove `NSLock` nesting across disk flush in `ReplayRecorder`.
  5. **`Canvas` & `Lyrics` & `Theming`**: Convert `CanvasClipCache` to an `actor` (fixing unlocked `localFile`/`store` race); convert `LyricLineCache` to `OSAllocatedUnfairLock(initialState:)`; mark `LyricsRegex` safely `Sendable`.
  6. Enable `.swiftLanguageMode(.v6)` on all 8 Wave 1 targets and verify zero warnings/errors.
- **Expected Benefits**: Eliminates all Swift 6 errors and hidden data races across the foundational half of `BitChordKit`.
- **Risks & Trade-Offs**: Changing `CanvasClipCache` / `ReplayArtistFacts` to `actor` introduces `await` at call sites; update all callers in `BitChordKit` and `App/BitChord` in lockstep.
- **Prerequisites**: `MOD-010`, `MOD-011`, `MOD-012`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "BitChordCoreTests|AudioDSPTests|PlaybackQueueTests|PlaybackPolicyTests|ThemingTests|CanvasTests|LyricsTests|ReplayTests"`, TSan on all 8 test targets.
- **Measurable Acceptance Criteria**: All 8 Wave 1 targets compile in `.swiftLanguageMode(.v6)` with 0 errors and 0 warnings; TSan passes with 0 data races; `DiagnosticLog.setEnabled(false)` race regression test passes.

#### ✅ `MOD-014` — Migrate Networking, Media & Streaming `BitChordKit` Modules to Swift 6 (Wave 2 & 3)
- **Priority**: Critical
- **Current Problem & Evidence**: Remaining 10 `BitChordKit` targets (`InnerTube`, `StreamResolution`, `AudioCache`, `Sources`, `Downloads`, `NetworkLibrary`, `ListenTogether`, `Integrations`, `Playback`, `Automix`) + `BitChordTestSupport` contain **53 of the 62** `BitChordKit/Sources` strict-concurrency warnings plus severe hidden concurrency bugs: `StreamCipherSolver` (10 warnings + actor-blocking 3 MB JS eval + `UserDefaults?`), `PlaybackDeck` (14 warnings), `PlaybackHistoryTracker` (9 warnings), `DiscordSuperProperties` (4 `@MainActor` `UIDevice` warnings), `AmSmbShareSession` dead `NSLock` + missing `deinit`, `SmbConnectionPool` thundering herd + auth retry bug, `RemoteArtReader` `DispatchSemaphore` data races, `ModuleScriptEngine` cross-thread `JSContext` mutation, `AutomixModelSession` ANE retry lock race, `YouTubeAuthStore` unsynchronized Keychain RMW, `DiscordGatewaySocket` & `PartyClient` strong-`self` infinite-loop retain cycles, `PartyClient.stateStream()` continuation leak, `PartyClient.sendControl` out-of-order tasks, and `CancellationError` swallowed in `InnerTubeStreamExtractor` & `ScrobbleOutbox`.
- **Affected Files / Modules**: `BitChordKit/Package.swift`, `BitChordKit/Sources/{InnerTube,StreamResolution,AudioCache,Sources,Downloads,NetworkLibrary,ListenTogether,Integrations,Playback,Automix,BitChordTestSupport}/**`.
- **Recommended Technical Solution**: Systematically fix every Swift 6 diagnostic and real concurrency bug across all 11 targets, convert unsafe lock classes into actors/serial executors, and enable `.swiftLanguageMode(.v6)` across the entire `BitChordKit` package.
- **Implementation Steps**:
  1. **`StreamResolution`**: Move `PlayerScriptRuntime` + `JSContext` evaluation onto a dedicated actor/serial background executor (never blocking cooperative pool; move `player_configs.json` from `UserDefaults` to disk cache file; cancel `loading` on refresh); make `PlaybackHistoryTracker.Session` `Sendable`/actor-isolated; rethrow `CancellationError` in `InnerTubeStreamExtractor.swift:131-159`; add `withTaskCancellationHandler` to `WebViewPoTokenProvider.loadPage()`; remove `UserDefaults?` from `StreamVisitorDataStore` & `StreamCipherSolver` actors (inject a `Sendable` key-value box).
  2. **`InnerTube`**: Make `YouTubeAuthStore` an `actor` (atomic RMW); cancel `scopeFetch` before overwriting in `InnerTubeClient.swift:126,289`; coalesce concurrent `ensureVisitorData` requests; store & cancel `ensureSessionScope` task on sign-out in `YouTubeAccountManager`; wrap `artistSplitRegex` cleanly; add timeout/teardown cancellation to `YouTubeLoginWebController.evaluateJavaScript`.
  3. **`Sources`**: Bind each `ModuleScriptEngine` `JSContext` to a single dedicated serial executor so `fetch`/`setTimeout` callbacks always marshal back to that executor before touching `JSValue`; add `withTaskCancellationHandler` to `ModuleScriptPool` waiters.
  4. **`NetworkLibrary`**: Fix `AmSmbShareSession` by isolating `SMB2Manager` inside an `actor` (removing dead `NSLock`) and closing share explicitly on `close()`/`deinit`; coalesce cold-start connects in `SmbConnectionPool` and inspect `POSIXError`/auth codes to avoid retrying auth failures; rewrite `RemoteArtReader` as pure `async`/`await` (deleting `DispatchSemaphore` and `OperationQueue` completely, fixing both Swift 6 data races and enabling cancellation); add `try Task.checkCancellation()` in `WebDavClient.listLibrary`/`SmbClient.listLibrary`; remove unused `SmbFileHandle` open in `RemoteAudioSources.swift:76-80`.
  5. **`Integrations` & `ListenTogether`**: Capture `[weak self]` in `DiscordGatewaySocket` & `PartyClient` loops (ending loops cleanly on dealloc); add cancellation handlers to `waitBackoff`/`waitForSession`; serialize `PartyClient.sendControl` through an `AsyncStream` outbound queue; fix `PartyClient.stateStream()` registration race (synchronous actor-side stream creation or pre-allocated ID table); mark clock closures `@Sendable`; capture `UIDevice` properties once on `@MainActor` or use `sysctlbyname`/`ProcessInfo` in `DiscordSuperProperties` (eliminating `UIKit` main-actor dependency completely!); rethrow `CancellationError` in `ScrobbleOutbox`; cancel prior `nowPlaying` task in `ScrobbleTracker`; remove `NSLock` held across Keychain/disk I/O in `PartyServerStore`; replace `body.contains("\"ok\":true")` with JSON decoding.
  6. **`Playback`, `AudioCache`, `Downloads`, `Automix`, `BitChordTestSupport`**: Fix all 19 `Playback` warnings (`PlaybackDeck*.swift` `@MainActor`/`@Sendable` captures, `AudioSessionEvents` `deinit` via `OSAllocatedUnfairLock`-boxed observers, `NowPlaying.swift:251`); fix `DownloadManager+IsQueuedOrRunning.swift:122`; fix `AutomixModelSession` ANE retry lock race; replace `URLProtocolStub.registry` static var with `let` `OSAllocatedUnfairLock(initialState:)`.
  7. Flip `BitChordKit/Package.swift` to `// swift-tools-version: 6.0` (removing all `.swiftLanguageMode(.v5)` overrides on source targets).
- **Expected Benefits**: Entire 98.8K-LOC `BitChordKit` achieves compile-time data-race safety and fixes 15+ severe production concurrency/leak bugs.
- **Risks & Trade-Offs**: Actorizing `YouTubeAuthStore` and rewriting `RemoteArtReader` to async touches several app callers; keep commits modular (1–2 targets per PR) so regressions are trivially bisectable.
- **Prerequisites**: `MOD-013`.
- **Required Tests & Validation Commands**: `swift build --package-path BitChordKit -Xswiftc -warnings-as-errors`, `scripts/kit-test.sh`, `scripts/kit-build-ios.sh`, TSan on `NetworkLibraryTests`, `IntegrationsTests`, `ListenTogetherTests`, `SourcesTests`, `StreamResolutionTests`, `PlaybackTests`.
- **Measurable Acceptance Criteria**: `BitChordKit` compiles for macOS and iOS Simulator in Swift 6 language mode with **0 errors and 0 warnings**; `DispatchSemaphore` count in production = **0**; all 18 `BitChordKit` test suites pass cleanly.

#### ✅ `MOD-015` — Migrate App, Extensions & All Test Targets to Swift 6 (`SWIFT_VERSION = 6.0`)
- **Priority**: Critical
- **Current Problem & Evidence**: All 5 Xcode targets (`BitChord`, `BitChordWidgetExtension`, `BitChordShareExtension`, `BitChordTests`, `BitChordUITests`) compile under `SWIFT_VERSION = 5.0` with no strict concurrency. Baseline scan revealed **1 hard compiler error** ([AppModel+AppModel.swift:125:63](../App/BitChord/Services/AppModel+AppModel.swift#L125)), **35 warnings** across `App/` (`SystemIntents.swift` 15, `CanvasArtworkPlayer+PlayerCanvasUIView.swift` 5, `ChangeTracker.swift` 4, `PlayMusicIntents.swift` 3, `ShareViewController.swift` 2, `AppModel+Live.swift` 2, `LocalMusicRows.swift` 1, `LyricsPanelChrome.swift` 1, `LyricsAttributionFooter.swift` 1, `JoinPartySheet.swift` 1), and **60 warnings** across `BitChordKit/Tests` (plus uncompiled `BitChordTests`).
- **Affected Files / Modules**: `App/BitChord.xcodeproj/project.pbxproj`, `App/Shared*/SystemIntents.swift`, `App/BitChordShare/ShareViewController.swift`, `App/BitChord/Services/{AppModel+AppModel,AppModel+Live,ChangeTracker}.swift`, `App/BitChord/Intents/PlayMusicIntents.swift`, `App/BitChord/Features/**`, `BitChordKit/Tests/**`, `App/BitChordTests/**`, `App/BitChordUITests/**`.
- **Recommended Technical Solution**: Fix the `AppModel+AppModel.swift:125` actor/MainActor default-argument error, fix all 35 `App/` warnings cleanly without unsafe suppressions, migrate all 18 `BitChordKit/Tests` targets + `BitChordTests` + `BitChordUITests` to Swift 6, and enable `SWIFT_VERSION = 6.0` + `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES` across Debug & Release.
- **Implementation Steps**:
  1. Fix `AppModel+AppModel.swift:125` (extract `makeDownloads()` `@MainActor` factory method passing explicit non-isolated arguments to `DownloadManager.live`).
  2. Convert `static var title` / `isDiscoverable` / `openAppWhenRun` to `static let` in `SystemIntents.swift` (15 warnings) and `PlayMusicIntents.swift` (3 warnings).
  3. Fix `ChangeTracker.swift` (`Value: Equatable & Sendable` or `@MainActor`-isolated tracking closure + add `deinit { cancel() }`), `CanvasArtworkPlayer+PlayerCanvasUIView.swift` (`@MainActor` isolation on `UIView` subclass & `readFrame()`), `ShareViewController.swift` (extract `Sendable` URLs before crossing isolation), `LocalMusicRows.swift` & `LyricsPanelChrome.swift` (`@Entry` macro from SwiftUI iOS 17+ / Xcode 16+ or `Sendable` `EnvironmentKey`), `LyricsAttributionFooter.swift:108`, `JoinPartySheet.swift:61`.
  4. Resolve all 60 `BitChordKit/Tests` warnings and all newly-surfaced `BitChordTests` / `BitChordUITests` Swift 6 diagnostics (using `@MainActor` on UI/view-model test classes and `OSAllocatedUnfairLock` / actors for test doubles).
  5. Set `SWIFT_VERSION = 6.0` and `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES` on all 5 targets in `project.pbxproj` (Debug & Release).
- **Expected Benefits**: Full workspace-wide compile-time data-race safety with zero compiler warnings in Debug and Release.
- **Risks & Trade-Offs**: `BitChordTests` (146 files) was blocked behind `AppModel+AppModel.swift:125`; expect ~40–100 test-only concurrency fixes once unblocked (mostly adding `@MainActor` to UI test classes and making mock boxes `Sendable`).
- **Prerequisites**: `MOD-014`.
- **Required Tests & Validation Commands**: `scripts/lint.sh`, `scripts/kit-test.sh`, `scripts/app-build.sh`, `scripts/sim-test.sh`, `xcodebuild -workspace BitChord.xcworkspace -scheme BitChord -configuration Release -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`.
- **Measurable Acceptance Criteria**: All 24 targets (19 `BitChordKit` + 5 `App` targets) compile in Swift 6 language mode in both Debug and Release with **0 errors and 0 warnings**; `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES` active; all 4,400+ tests pass.

#### ✅ `MOD-016` — Consolidate Kotlin Concurrency Shims & Audit Remaining `@unchecked Sendable` / `Task.detached`
- **Priority**: High
- **Current Problem & Evidence**: Six separate Kotlin-coroutine shims duplicate one-shot timeout/cancellation/deduplication logic: [Deadline.swift](../App/BitChord/Services/Deadline.swift) (leaks uncooperative `Task.detached` on timeout), `PlaybackPolicy/PolicySupport.swift:41-95` (`ResumeOnce`), `Downloads/MediaTagger.swift:336-388` (`TimeoutRace` — cancellation race + sleep-task leak!), `StreamResolution/SharedWalk.swift`, `Sources/Support/SharedCalls.swift`, `StreamResolution/PlaybackHistoryTracker+TrackingRequest.swift` (`SerialGate`). Across production code, **40 `Task.detached`** calls break structured cancellation and priority inheritance, and **111 `@unchecked Sendable`** annotations remain from Swift 5.
- **Affected Files / Modules**: `BitChordKit/Sources/BitChordCore/Infrastructure/AsyncUtilities.swift` (new small shared helper), `Deadline.swift`, `PolicySupport.swift`, `MediaTagger.swift`, `SharedWalk.swift`, `SharedCalls.swift`, `PlaybackHistoryTracker+TrackingRequest.swift`, plus remaining audited `@unchecked Sendable` & `Task.detached` sites.
- **Recommended Technical Solution**: Introduce a single, thoroughly-tested, cancellation-safe `withTimeout(_:operation:)` (using `withThrowingTaskGroup` + `ContinuousClock`, cancelling both child tasks on first completion) and a single `InFlightCoalescer<Key, Value>` actor in `BitChordCore`. Delete all 6 duplicated shims. Replace unnecessary `Task.detached` calls with structured child tasks or `@concurrent` / background actor methods, and audit/trim `@unchecked Sendable` down by >=75% with `// SAFETY:` comments on every justified remainder.
- **Implementation Steps**:
  1. Implement `withTimeout` and `InFlightCoalescer` in `BitChordCore` with unit tests covering early finish (sleep task cancelled immediately), timeout (work task cancelled immediately), and parent cancellation.
  2. Replace `Deadline.swift`, `ResumeOnce`, `TimeoutRace`, `SharedWalk`, `SharedCalls`, and `SerialGate` with the unified primitives and delete the duplicates.
  3. Audit all 40 `Task.detached` sites: replace background work in `AppModel+Live`, `ReplayPageModel`, `ArtworkImage`, `DownloadLibrary`, `LocalMusicImporter`, `OfflineBackup`, and `Theming` with structured tasks or actor methods (`@concurrent` where CPU-bound).
  4. Audit every remaining `@unchecked Sendable` and `nonisolated(unsafe)` site: convert to `actor` or `OSAllocatedUnfairLock(initialState:)`, and require an explicit `// SAFETY:` comment on the small justified set (e.g., `AVURLAsset` wrapper, CoreAudio tap context, lock-free triple buffer).
- **Expected Benefits**: Eliminates leaked sleep/work tasks, cuts `@unchecked Sendable` by >=75%, removes ~500 LOC of duplicated concurrency plumbing, and restores structured cancellation.
- **Risks & Trade-Offs**: Uncooperative C/Foundation calls inside `withTimeout` cannot be preempted by Swift cancellation; preserve non-blocking deadline return where callers require strict latency bounds while still signalling cancellation to cooperative work.
- **Prerequisites**: `MOD-015`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh`, `scripts/sim-test.sh`, grep count check of `@unchecked Sendable`, `nonisolated(unsafe)`, `Task.detached`.
- **Measurable Acceptance Criteria**: Zero duplicated `ResumeOnce`/`TimeoutRace`/`SharedWalk`/`SharedCalls`/`Deadline` shims; >=75% reduction in `@unchecked Sendable` (from 111 to <=28, 100% documented with `// SAFETY:`); `TimeoutRace` sleep-leak regression test passes.

---

### Phase 4: Native iOS Architecture & Android Carryover Cleanup

#### `MOD-017` — Decompose `AppModel` God Object & Eliminate `CollectionsStore` `[unowned model]` Static Registry
- **Priority**: High
- **Current Problem & Evidence**: [AppModel+AppModel.swift](../App/BitChord/Services/AppModel+AppModel.swift) (682 LOC) + [AppModel+Live.swift](../App/BitChord/Services/AppModel+Live.swift) (449 LOC) + extensions (~1,184 LOC) act as a 45-subsystem service locator with a mutable static singleton `AppModel.current` read directly in SwiftUI `@State` initializers (`NowPlayingScreen.swift:33-36`). [AppModel+Live.swift:245](../App/BitChord/Services/AppModel+Live.swift#L245) runs `Mirror(reflecting: route)` on every `.active` transition. [CollectionsStore+Entry.swift:15-72](../App/BitChord/Features/Collections/CollectionsStore+Entry.swift#L15-L72) maintains a global `[ObjectIdentifier: Entry]` side-registry capturing `[unowned model]` in 5 async closures (crash hazard if tasks outlive `AppModel`).
- **Affected Files / Modules**: `App/BitChord/Services/AppModel*.swift`, `App/BitChord/Features/Collections/CollectionsStore*.swift`, `App/BitChord/App/RootView.swift`, `App/BitChord/App/RootTabView.swift`, `App/BitChord/Features/NowPlaying/NowPlayingScreen.swift`, `App/BitChord/Services/SystemAppAccess.swift`.
- **Recommended Technical Solution**: Refactor `AppModel` into a lightweight `AppContainer` owning 4 focused `@MainActor @Observable` coordinators (`PlaybackCoordinator`, `LibraryCoordinator`, `SyncCoordinator`, `SocialCoordinator`), injected through SwiftUI `@Environment`. Remove `AppModel.current` reads from SwiftUI views; delete the static `[ObjectIdentifier: Entry]` `[unowned model]` registry in `CollectionsStore` (inject `CollectionsService` directly via `LibraryCoordinator`); add a typed `AppRoute.logLabel: String` property replacing `Mirror(reflecting: route)`.
- **Implementation Steps**:
  1. Replace `Mirror(reflecting: route)` with an explicit `AppRoute.logLabel` computed property.
  2. Move `CollectionsStore` ownership directly into `LibraryCoordinator` (replacing `[unowned model]` with weak/injected service dependencies and deleting the global `[ObjectIdentifier: Entry]` dictionary).
  3. Extract `PlaybackCoordinator`, `LibraryCoordinator`, `SyncCoordinator`, and `SocialCoordinator` from `AppModel`, leaving a slim `AppContainer` (or keeping `AppModel` as a thin composition root facade during transition to minimize diff churn in 146 `BitChordTests` files).
  4. Replace direct `AppModel.current` / `AppSettings.shared` reads inside SwiftUI views (`NowPlayingScreen.swift:33-36`, etc.) with `@Environment` injection.
  5. Simplify `RootTabView.presented(_:themed:)` / `RootView` environment injection into a single `ViewModifier` (`withAppEnvironment(_:)`) and eliminate the `NowPlayingScreen` nested sheet forwarding hack (`NowPlayingScreen.swift:89-96`) via a unified sheet presenter.
- **Expected Benefits**: Eliminates `[unowned model]` crash vector, removes runtime reflection on foreground resume, reduces coupling and SwiftUI observation blast radius, and makes feature previews/tests trivial to construct.
- **Risks & Trade-Offs**: `App/BitChordTests` (146 files) constructs `AppModel` extensively; keeping `AppModel` as a slim composition root delegating to the 4 coordinators avoids gratuitous test-churn while achieving clean internal boundaries.
- **Prerequisites**: `MOD-015`.
- **Required Tests & Validation Commands**: `scripts/lint.sh`, `scripts/app-build.sh`, `scripts/sim-test.sh`.
- **Measurable Acceptance Criteria**: Zero `[unowned` captures in `CollectionsStore*`; zero `Mirror(reflecting:)` calls in `App/`; zero `AppModel.current` reads in `App/BitChord/Features/`; `AppModel+AppModel.swift` & `AppModel+Live.swift` each <350 LOC; all tests pass.

#### `MOD-018` — Split `AppSettings` (1,454 LOC) Into Domain Preference Stores & Lazy `CredentialVault`; Deduplicate OAuth
- **Priority**: High
- **Current Problem & Evidence**: [AppSettings.swift](../BitChordKit/Sources/BitChordCore/Settings/AppSettings.swift) (1,454 LOC) + [AppSettingsKeys.swift](../BitChordKit/Sources/BitChordCore/Settings/AppSettingsKeys.swift) (249 LOC) pack 115+ Android `SharedPreferences` keys into one class, execute 11 synchronous Keychain IPC reads on `@MainActor` during `init()` (`L935`) caching all secrets in plaintext `@Observable` properties, mutate `UserDefaults` during reads (`migrateDownloadQuality` at `L1321-1324`), use fragile `id=sort,id=sort` serialization (`detailSongSorts`, `L1333-1344`), hide `SearchHistory` coupling (`L1121-1140`), and default unknown backup keys to `.bool` (`AppSettingsKeys.swift:164-190`). Meanwhile, `SpotifyLibrarySession.swift` (1,080 LOC) and `DriveBackupSession.swift` (516 LOC) duplicate `ASWebAuthenticationSession` + `OAuthCallbackGate` + `presentationAnchor` (`~115 LOC` verbatim).
- **Affected Files / Modules**: `BitChordKit/Sources/BitChordCore/Settings/{AppSettings,AppSettingsKeys,SearchHistory}.swift`, `App/BitChord/Services/{OAuthAuthorizer.swift (new),DriveBackupSession.swift}`, `App/BitChord/Features/Account/SpotifyLibrarySession.swift`.
- **Recommended Technical Solution**: Split `AppSettings` into cohesive domain preference structs/stores (`PlaybackSettings`, `AppearanceSettings`, `NetworkAndSourceSettings`, `IntegrationSettings`) coordinated by a slim `AppSettings` facade (preserving 100% of existing `UserDefaults` keys and JSON backup export/import format), move all 11 secrets to a lazy on-demand `CredentialVault` (with boolean `hasDiscordToken` / `hasGoogleDriveToken` flags for UI state rather than holding plaintext secrets in `@Observable`), replace `default: return .bool` with an exhaustive `switch` over `Key`, encode `detailSongSorts` as JSON with legacy read-fallback, and extract one shared `SystemOAuthAuthorizer` (`ASWebAuthenticationSession` PKCE).
- **Implementation Steps**:
  1. Make `AppSettings.Key.kind` an exhaustive `switch` (removing `default: return .bool` so compiler catches any new key).
  2. Move `migrateDownloadQuality()` out of `readAll()` into an explicit one-time migration hook on launch.
  3. Encode `detailSongSorts` as JSON (`[String: String]`) while retaining backward-compatible decoding of legacy `id=sort,id=sort` strings on import/read.
  4. Move the 11 Keychain credentials behind an on-demand `CredentialVault` (caching only presence booleans in UI state, reading secrets from Keychain when services actually need them — eliminating 11 `@MainActor` Keychain IPCs at launch).
  5. Partition `AppSettings.swift` into domain-scoped files/stores (<350 LOC each) and explicitly coordinate `SearchHistory` reload via callback/notification on `importPrefs`.
  6. Extract `SystemOAuthAuthorizer` shared by `SpotifyLibrarySession` and `DriveBackupSession` (respecting `prefersEphemeralWebBrowserSession` policy cleanly).
- **Expected Benefits**: Eliminates 11 launch-time Keychain IPCs, removes plaintext secrets from UI `@Observable` memory, prevents silent backup corruption of new keys, and removes ~115 LOC of duplicated OAuth plumbing.
- **Risks & Trade-Offs**: Existing backup JSON files from Android and prior iOS releases must import identically; guard with `SettingsBackupTests` & `QuickPreferenceTests` regression matrices.
- **Prerequisites**: `MOD-007`, `MOD-015`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "BitChordCoreTests|ReplayTests"`, `scripts/sim-test.sh -only-testing:BitChordTests/SettingsBackupTests -only-testing:BitChordTests/SpotifyLibrarySessionTests -only-testing:BitChordTests/DriveBackupScreenTests`.
- **Measurable Acceptance Criteria**: Zero `default:` branch in `AppSettings.Key.kind`; 0 Keychain IPC calls during `AppSettings.init()`; `detailSongSorts` round-trips IDs containing `,` and `=`; single shared `SystemOAuthAuthorizer`; all backup compatibility tests pass.

#### `MOD-019` — Eliminate Cross-Module Code Duplication & Split Remaining Monolithic Files
- **Priority**: Medium
- **Current Problem & Evidence**:
  - **Triplicated `FragmentedMP4Durations`**: `StreamResolution` (`YouTubeMP4InitSegment`), `AudioCache/FragmentedMP4Durations.swift` (173 LOC), `Downloads/FragmentedMP4Durations.swift` (119 LOC).
  - **Duplicated `SourceTrackKey`**: `PlaybackPolicy/PolicySupport.swift:104-119` & `Sources/SourceRegistry+TrackKey.swift`.
  - **Duplicated YouTube HTML shell/visitor scraping**: `InnerTube/InnerTubeClient.swift:335-366` + `+EnsureVisitorData.swift` AND `StreamResolution/StreamVisitorDataStore.swift:9-28,185-217`.
  - **Duplicated fuzzy track matching**: `InnerTube/SpotifyImport.swift:950-1060` AND `Sources/TrackMatcher*.swift`.
  - **Copy-pasted `NSLock.withLock`**: `ListenTogether/PartyServerClock.swift:102-108` & `PartyServerStore+PartyServerStore.swift:216-222` (redundant on iOS 16+/macOS 13+).
  - **Unbounded `sessionSongHistory`**: `PlaybackQueueController.swift:127` + 1,626-LOC god queue controller.
  - **Monoliths >500 LOC**: `SpotifyImport.swift` (1,246 LOC), `SpotifyLibrarySession.swift` (1,080 LOC), `CollectionsStore+AddToPlaylists.swift` (809 LOC), `DriveBackupCoordinator.swift` (795 LOC), `SearchModel.swift` (715 LOC), `SavedListSync.swift` (697 LOC).
- **Affected Files / Modules**: `BitChordCore` (new small shared value types), `StreamResolution`, `AudioCache`, `Downloads`, `PlaybackPolicy`, `Sources`, `InnerTube`, `ListenTogether`, `PlaybackQueue`, `Replay`, `App/BitChord/Features/{Account,Browse,Collections}`.
- **Recommended Technical Solution**: Lift `FragmentedMP4Durations`, `SourceTrackKey`, `TrackMatcher` scoring, and `YouTubeShellScraper` into `BitChordCore` (deleting all duplicates); delete redundant `NSLock.withLock` extensions; cap `PlaybackQueueController.sessionSongHistory` (e.g., 1,000 items); decompose the 6 monoliths into cohesive files (<400 LOC each) and burn down the SwiftLint size/complexity baseline.
- **Implementation Steps**:
  1. Move `FragmentedMP4Durations` and `SourceTrackKey` to `BitChordCore`; delete copies in `AudioCache`, `Downloads`, `PlaybackPolicy`, and `StreamResolution`.
  2. Consolidate YouTube HTML shell + `sw.js_data` parser (with precompiled static `Regex`es, fixing per-call `NSRegularExpression` compilation in `StreamVisitorDataStore.swift:31-38` and `JioSaavnService.swift:172`) and shared fuzzy track matcher into `BitChordCore`.
  3. Delete both `fileprivate extension NSLock { func withLock }` copies in `ListenTogether`.
  4. Cap `PlaybackQueueController.sessionSongHistory` and extract shuffle/repeat/radio-continuation policies out of `PlaybackQueueController`.
  5. Split `SpotifyImport.swift`, `SpotifyLibrarySession.swift`, `CollectionsStore+AddToPlaylists.swift`, `DriveBackupCoordinator.swift`, `SearchModel.swift`, and `SavedListSync.swift` into single-responsibility files and remove fixed entries from `.swiftlint-baseline.json`.
- **Expected Benefits**: Single source of truth for MP4 patching, track keys, and matching (preventing drift bugs); eliminates repeated regex compilation; cuts SwiftLint audit debt substantially.
- **Risks & Trade-Offs**: Keep `BitChordCore` lean—only lift tiny, zero-dependency pure-Swift utilities shared by 2+ sibling modules.
- **Prerequisites**: `MOD-015`, `MOD-018`.
- **Required Tests & Validation Commands**: `scripts/lint.sh`, `scripts/kit-test.sh`, `scripts/sim-test.sh`.
- **Measurable Acceptance Criteria**: Exactly 1 implementation each of `FragmentedMP4Durations`, `SourceTrackKey`, YouTube shell scraper, and track matcher; 0 redundant `NSLock.withLock` helpers; SwiftLint `--audit` `file_length`/`type_body_length` violations reduced by >=50%.

#### `MOD-020` — Replace AndroidX `Theming` Pixel/Blur Pipelines With `Accelerate`/`vImage` + `NSCache` & Modernize JSON Decoding
- **Priority**: Medium
- **Current Problem & Evidence**: [ArtworkPixels.swift:53-239](../BitChordKit/Sources/Theming/ArtworkPixels.swift#L53-L239) performs scalar Swift pixel un-premultiplication, nearest-neighbor scaling, and 3-pass scalar box blur over `[UInt32]` porting Android `Bitmap.getPixels`. [ArtworkPaletteCache.swift:27-297](../BitChordKit/Sources/Theming/ArtworkPaletteCache.swift#L27-L297) re-implements `LinkedHashMap` with `O(n)` eviction scans and **zero `didReceiveMemoryWarningNotification` eviction**. `Integrations`, `ListenTogether`, and `StreamResolution` mix raw `JSONSerialization` + hand-interpolated JSON strings (`PartyClient+RefuseIfRecentlyKicked.swift:238,253`) alongside `Codable`, and `InnerTubeJSONObject.swift:80` leaks `var privateUploadOwner: String?` onto a generic JSON DOM.
- **Affected Files / Modules**: `BitChordKit/Sources/Theming/{ArtworkPixels,ArtworkPaletteCache,ArtworkColorModels}.swift`, `BitChordKit/Sources/InnerTube/InnerTubeJSON*.swift`, `BitChordKit/Sources/ListenTogether/PartyClient*.swift`, `BitChordKit/Sources/Integrations/{ListenBrainzClient,DiscordExternalAssets,DiscordSuperProperties,DiscordGatewayPayloads*}.swift`.
- **Recommended Technical Solution**: Replace scalar scaling & 3-pass box blur in `ArtworkPixels` with `Accelerate` `vImage` (`vImageScale_ARGB8888`, `vImageBoxConvolve_ARGB8888`); replace `ArtworkResultStore` with an `NSCache`-backed or memory-warning-evicting actor cache; convert hand-interpolated JSON strings & simple `JSONSerialization` payloads in `ListenTogether`/`Integrations` to strongly-typed `Codable` structs; decouple `privateUploadOwner` from `InnerTubeJSONObject` into a typed wrapper.
- **Implementation Steps**:
  1. Reimplement `ArtworkPixels` scaling & box blur using `vImage` (`Accelerate`) and verify perceptual/color-delta parity against `ThemingTests` golden fixture tests.
  2. Wire `UIApplication.didReceiveMemoryWarningNotification` (iOS) into `ArtworkPaletteCache`, `TrackAnalyzer`, and `DiscordArtworkCache` (plus add LRU cap of 512 entries to `DiscordArtworkCache`) to release cached buffers under memory pressure.
  3. Replace hand-interpolated JSON strings in `PartyClient+RefuseIfRecentlyKicked.swift:238,253` & `+OnFrame.swift:104` and raw `JSONSerialization` payloads in `Integrations` with `Codable` `Sendable` structs.
  4. Remove `privateUploadOwner` from `InnerTubeJSONObject` (pass owner alongside parsed response metadata).
- **Expected Benefits**: Hardware-vectorized image blurring via `vImage`, automatic memory-pressure eviction preventing jetsam kills, and type-safe JSON encoding.
- **Risks & Trade-Offs**: Keep `ColorCutQuantizer` palette algorithm output visually consistent with existing `ThemingTests` snapshots; do not break YouTube's polymorphic `InnerTube` responses by forcing rigid `Codable` where InnerTube's deeply nested arbitrary browse trees genuinely benefit from a lightweight `InnerTubeJSON` navigator.
- **Prerequisites**: `MOD-015`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "ThemingTests|InnerTubeTests|IntegrationsTests|ListenTogetherTests"`, Instruments *Allocations* memory-warning simulation.
- **Measurable Acceptance Criteria**: `ArtworkPixels` blur/scale >=3x faster via `vImage` with all `ThemingTests` passing; >=80% cache memory freed on simulated memory warning; zero hand-interpolated JSON strings in `ListenTogether`.

---

### Phase 5: Performance, Persistence & Resource Optimization

#### `MOD-021` — Eliminate All Heavy Compression, Serialization & Disk I/O From `@MainActor`
- **Priority**: Critical
- **Current Problem & Evidence**:
  - [ReplaySyncEngine.swift:79-80](../BitChordKit/Sources/Replay/ReplaySyncEngine.swift#L79-L80) (531 LOC) is `@MainActor`, executing `stats.exportAll()`, `DriveGzip.compress`/`decompress` (up to 64 MB `zlib`), JSON encode/decode, and peer file writes directly on the **main thread**.
  - [LastPlayed.swift:55,112,132,173,182](../BitChordKit/Sources/PlaybackQueue/LastPlayed.swift#L55) calls synchronous `writer.sync` blocking `@MainActor`.
  - [DownloadLibrary.swift:90,226,400,407](../BitChordKit/Sources/Downloads/DownloadLibrary.swift#L90), `DownloadManager.swift:266,349`, and `SavedListSync.swift:128-167` perform synchronous whole-file `JSONFileStore` disk writes on `@MainActor`.
  - [ReplayListeningStats.swift:88,215-234](../BitChordKit/Sources/Replay/ReplayListeningStats.swift#L88) runs synchronous directory enumeration & migration in `init`, and `noteMetadata(_:)` (`+Record.swift:91-140`) loads/scans every monthly file on disk under `lock`.
- **Affected Files / Modules**: `BitChordKit/Sources/Replay/{ReplaySyncEngine,DriveBackupCoordinator,ReplayListeningStats*,ReplayRecorder}.swift`, `BitChordKit/Sources/PlaybackQueue/{LastPlayed,PlaybackQueueController}.swift`, `BitChordKit/Sources/Downloads/{DownloadLibrary,DownloadManager,SavedListSync}.swift`.
- **Recommended Technical Solution**: Move `ReplaySyncEngine` off `@MainActor` into a dedicated `actor ReplaySyncEngine` (updating only lightweight UI progress state on `@MainActor`). Make `LastPlayed`, `DownloadLibrary`, `DownloadManager`, and `SavedListSync` persist asynchronously on a background serial persistence actor with debounced coalescing (preserving a bounded `flush()` for background-task/termination hooks). Run `ReplayListeningStats` migration lazily on a background actor.
- **Implementation Steps**:
  1. Convert `ReplaySyncEngine` from `@MainActor final class` to `actor` (running `DriveGzip`, `JSONEncoder`/`JSONDecoder`, and `PeerListeningStore` I/O off the main thread); bridge status updates back to `@MainActor` `DriveBackupCoordinator`.
  2. Replace `LastPlayed` synchronous `writer.sync` calls on `@MainActor` with fire-and-coalesce async writes to a dedicated persistence actor (keeping `flush()` async for app-backgrounding with `beginBackgroundTask`).
  3. Move `DownloadLibrary`, `DownloadManager`, and `SavedListSync` `JSONFileStore` saves onto a background actor queue (mutating in-memory `@MainActor` snapshot immediately for snappy UI, persisting serialized `Sendable` snapshot off-main).
  4. Move `ReplayListeningStats.moveOffsetYearMonths()` and `noteMetadata(_:)` scanning onto an actor with an in-memory month index so `ReplayListeningRecorder` never holds a lock across disk I/O.
- **Expected Benefits**: Eliminates main-thread UI freezes during Replay Drive sync, download queuing, queue changes, and track transitions.
- **Risks & Trade-Offs**: Async persistence requires explicit `await flush()` in unit tests and `scenePhase == .background` hooks to prevent data loss on app kill; pair with `MOD-008`'s fixed `beginBackgroundTask` expiration handler.
- **Prerequisites**: `MOD-015`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "ReplayTests|PlaybackQueueTests|DownloadsTests"`, `scripts/sim-test.sh`, Instruments *Hangs* + *Time Profiler* during Replay sync and batch download enqueue.
- **Measurable Acceptance Criteria**: Zero `DriveGzip` / `JSONFileStore` writes on main thread (verified via Instruments stack trace + Main Thread Checker); zero >16 ms main-thread hitches during sync or 100-track queue/download batch operations.

#### `MOD-022` — Eliminate Network/Battery Hotspots (Lyrics 14-Way Fan-Out, Idle Party Polling, `TrackLog` Formatter)
- **Priority**: Critical
- **Current Problem & Evidence**:
  - [LyricsRepository.swift:121-244](../BitChordKit/Sources/Lyrics/Repository/LyricsRepository.swift#L121-L244) fires **up to 14 concurrent HTTP requests on every track play** (plus an upfront 2.5s BiniLyrics ISRC lookup) and only checks `LyricsDiskStore` when every network provider returns nil.
  - [PartyPlayerBridge+PartySyncCoordinator.swift:112-119](../BitChordKit/Sources/ListenTogether/PartyPlayerBridge+PartySyncCoordinator.swift#L112-L119) polls every **700 ms** indefinitely even when `!party.inParty` (~85 wakeups/min idle).
  - [NowPlayingScreen.swift:173-182](../App/BitChord/Features/NowPlaying/NowPlayingScreen.swift#L173-L182) polls `await app.party.state` every 2 seconds in a `while !Task.isCancelled` loop.
  - [TrackLog.swift:202-216](../BitChordKit/Sources/BitChordCore/Infrastructure/TrackLog.swift#L202-L216) allocates a new `DateFormatter()` per log line.
- **Affected Files / Modules**: `BitChordKit/Sources/Lyrics/Repository/{LyricsRepository,LyricsDiskStore}.swift`, `BitChordKit/Sources/ListenTogether/PartyPlayerBridge+PartySyncCoordinator.swift`, `App/BitChord/Features/NowPlaying/NowPlayingScreen.swift`, `BitChordKit/Sources/BitChordCore/Infrastructure/TrackLog.swift`.
- **Recommended Technical Solution**: Make `LyricsRepository` check `LyricsDiskStore` **first** (instant cache hit, 0 network calls; keep an explicit "Refresh lyrics" action to bypass cache) and replace the 14-way simultaneous fan-out on cache miss with **staggered priority tiers** (Tier 1: top 3 user-ordered providers; Tier 2: next batch only if Tier 1 misses or returns unsynced). Gate `PartySyncCoordinator`'s 700 ms tick task strictly on active party membership via `party.stateStream()` (zero idle wakeups). Replace `NowPlayingScreen`'s 2 s polling with `@Observable` party state updated from `stateStream()`. Replace `TrackLog.clock` `DateFormatter()` with `Date.FormatStyle` or a cached thread-safe formatter.
- **Implementation Steps**:
  1. Refactor `LyricsRepository.lyrics(for:)` to check `LyricsDiskStore` first (respecting restricted providers like Spicy Lyrics that must never cache to disk per `README.md:170`) and stagger network queries in priority waves of 3 providers, cancelling remaining waves immediately upon finding a synced match. Move `LyricsDiskStore` I/O & pruning onto an actor.
  2. Refactor `PartySyncCoordinator` to subscribe to `party.stateStream()`, starting the 700 ms sync loop ONLY while `state.inParty == true` and cancelling it immediately on leave/disconnect.
  3. Replace `NowPlayingScreen.swift:173-182` 2 s polling loop with direct observation of `ListenTogetherSession`'s `@Observable` state.
  4. Replace per-line `DateFormatter()` in `TrackLog.swift:211-216` with `Date.FormatStyle` (value type, `Sendable`, zero heap formatter churn).
- **Expected Benefits**: Dramatic reduction in cellular/Wi-Fi radio wakeups, battery drain, and third-party lyrics API load; instant lyrics display on repeat plays; zero idle Listen Together wakeups.
- **Risks & Trade-Offs**: Staggering lyrics providers can add latency if the user's top 3 providers miss; keep Tier 1 timeout tight (e.g., 1.2s stagger before launching Tier 2) and preserve exact provider-priority semantics verified by `LyricsTests`.
- **Prerequisites**: `MOD-015`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "LyricsTests|ListenTogetherTests|BitChordCoreTests"`, `scripts/sim-test.sh -only-testing:BitChordTests/NowPlayingScreenTests -only-testing:BitChordTests/ListenTogetherWiringTests`, Instruments *Network* + *Energy Log*.
- **Measurable Acceptance Criteria**: 0 HTTP requests on repeat play of cached lyrics track; <=3 concurrent requests in Tier 1 on cache miss; 0 timer wakeups/min in `PartySyncCoordinator` when `!inParty`; 0 polling tasks in `NowPlayingScreen`; `TrackLog.forTrack` allocates 0 `DateFormatter`s.

#### `MOD-023` — Fix Memory/OOM Risks, Filesystem Scaling & `AutomixAnalyzer` Triple-Copy FFI
- **Priority**: High
- **Current Problem & Evidence**:
  - [MediaTagger.swift:190-200](../BitChordKit/Sources/Downloads/MediaTagger.swift#L190-L200) loads entire `.m4a` files into RAM twice (background URLSession jetsam risk).
  - [HLSClipAssembler.swift:31](../BitChordKit/Sources/Canvas/HLSClipAssembler.swift#L31) buffers up to 40 MB of CMAF segments in RAM; `CanvasClipCache.fetchClip` (`L88`) loads full MP4s into RAM via `session.data(from:)` and `evictIfNeeded` (`L184-198`) double-enumerates + runs `O(n log n)` `stat` inside a lock.
  - [DSPProcessor.swift:41-66](../App/BitChord/Services/DSPProcessor.swift#L41-L66) persists up to **5,000** `[String: Double]` entries in `UserDefaults.standard`.
  - [AutomixAnalysisStore.swift:49-170](../BitChordKit/Sources/Automix/AutomixAnalysisStore.swift#L49-L170) uses Java 32-bit `String.hashCode()` filenames, runs synchronous `prune()` `stat`-ing 2,000+ files on every `save()`, omits `isExcludedFromBackup = true`, and grows `known` unboundedly.
  - [AudioCacheEvictor.swift:149-192](../BitChordKit/Sources/AudioCache/AudioCacheEvictor.swift#L149-L192) uses `O(n)` sorted `Array` shifts; `InnerTubeStreamExtractor.swift:340` flushes all 64 `minted` entries at once.
  - [automix_analyzer_bridge.cpp:31-215](../BitChordKit/Sources/AutomixAnalyzer/automix_analyzer_bridge.cpp#L31-L215) performs triple PCM copies, locale-sensitive `snprintf` JSON marshalling, and unused chroma/energy computation.
  - `RemoteArtReader.swift:108` & `WebDavClient+WebDavError.swift:70-71` load entire HTTP 200 files into RAM if server ignores `Range`.
- **Affected Files / Modules**: `MediaTagger.swift`, `Mp4Tagger.swift`, `HLSClipAssembler.swift`, `CanvasClipCache.swift`, `DSPProcessor.swift`, `AutomixAnalysisStore.swift`, `AudioCacheEvictor.swift`, `InnerTubeStreamExtractor.swift`, `automix_analyzer_bridge.cpp`, `AutomixAnalyzer.h`, `NativeAnalyzer.swift`, `RemoteArtReader.swift`, `WebDavClient+WebDavError.swift`.
- **Recommended Technical Solution**: Stream MP4 box rewriting (`FileHandle` chunked copy) in `Mp4Tagger`; stream HLS segments & `CanvasClipCache` downloads directly to temp files (`URLSession.download` / `FileHandle`) and cache file metadata during single-pass eviction; move `StreamFactsBook` out of `UserDefaults.standard` into an Application Support JSON/binary file (`isExcludedFromBackup = true`); fix `AutomixAnalysisStore` (SHA-256 filenames with legacy migration, `isExcludedFromBackup = true`, debounced async pruning, bounded `known`); replace `AudioCacheEvictor.SpanOrder` with an indexed binary heap / doubly-linked LRU (`O(log n)`/`O(1)`); replace `InnerTubeStreamExtractor.minted` clear-all with LRU; pass `const float*` directly without `CopyIn`, return typed C structs (eliminating JSON FFI & locale-sensitive `snprintf`), and disable unused chroma/energy passes in `AutomixAnalyzer`; cap HTTP 200 range fallback via `URLSession.bytes(for:)` reading only requested bytes.
- **Implementation Steps**:
  1. Refactor `Mp4Tagger` to rewrite `mdat`/`moov`/`meta` boxes via chunked 256 KB streaming `FileHandle` copy into a temp file + atomic replace.
  2. Refactor `HLSClipAssembler` & `CanvasClipCache.fetchClip` to stream directly to disk (`FileHandle` / `URLSession.download`), pre-fetching `contentModificationDateKey`/`fileSizeKey` once during eviction.
  3. Move `StreamFactsBook` from `UserDefaults.standard` (`loudness_db_by_track`) to `Application Support/stream_facts.json` (one-time migration + delete legacy `UserDefaults` key) with debounced background saves.
  4. Fix `AutomixAnalysisStore`: set `isExcludedFromBackup = true`, switch to SHA-256 filenames (read-fallback to legacy hash), debounce `prune()` asynchronously (every 50 saves or on idle), evict `known` entries deleted by `prune()`.
  5. Replace `AudioCacheEvictor.SpanOrder` sorted array with an indexed min-heap / LRU list; replace `minted.removeAll()` with bounded LRU; switch `RemoteArtReader`/`WebDavClient.readRange` to `URLSession.bytes(for:)` when status is `200` (cancelling stream after reading `length` bytes).
  6. Update `AutomixAnalyzer.h` / `automix_analyzer_bridge.cpp` / `NativeAnalyzer.swift` to operate on zero-copy `const float*` views, return typed C result structs instead of `snprintf` JSON, and skip dead chroma/mid/high energy computation.
- **Expected Benefits**: Prevents background OOM jetsam kills, stops iCloud backup bloat, cuts Automix C++ memory/CPU overhead, and eliminates `O(n)` cache/eviction stalls.
- **Risks & Trade-Offs**: Streaming `Mp4Tagger` must preserve `stco`/`co64` chunk offset adjustments identically to existing `DownloadsTests` golden tagged-file tests; `AutomixAnalyzer` struct ABI changes must preserve exact parity with `AutomixTests`.
- **Prerequisites**: `MOD-015`, `MOD-021`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "DownloadsTests|CanvasTests|AutomixTests|AudioCacheTests|NetworkLibraryTests"`, `scripts/sim-test.sh`, Instruments *Allocations* on 60 MB `.m4a` tagging & 40 MB HLS clip assembly.
- **Measurable Acceptance Criteria**: Peak RAM <=8 MB during 60 MB `.m4a` tagging and <=4 MB during HLS assembly; `AutomixAnalysisStore` directory has `isExcludedFromBackup == true` and `save()` p95 <2 ms; `UserDefaults.standard` plist <32 KB; `AutomixAnalyzer` eliminates `CopyIn` and `snprintf` JSON with 100% `AutomixTests` parity.

#### `MOD-024` — Optimize SwiftUI 120Hz Rendering, WidgetKit Blur & Cold Playback Startup Tail (V1)
- **Priority**: High
- **Current Problem & Evidence**:
  - [PlayerDock+AllowsPull.swift:293-314](../App/BitChord/Features/NowPlaying/PlayerDock+AllowsPull.swift#L293-L314) drives a 120Hz `CADisplayLink` mutating `@Observable var fraction` every frame (invalidating 4 views + `GeometryReader`) with no `deinit`.
  - [LyricsPanel+LyricRowButtonStyle.swift:304](../App/BitChord/Features/Lyrics/LyricsPanel+LyricRowButtonStyle.swift#L304) (`LyricsSkeleton`) runs unpaused `TimelineView(.animation)` ignoring `prefersReducedMotion`; [PlayerControls.swift:219](../App/BitChord/Features/NowPlaying/PlayerControls.swift#L219) (`PlayerShimmerText`) ticks 30Hz even while paused.
  - [NowPlayingProvider.swift:21-37](../App/BitChordWidget/NowPlayingProvider.swift#L21-L37) & [WidgetArt.swift:42-83](../App/Shared/WidgetArt.swift#L42-L83) run two synchronous `CIFilter.gaussianBlur()` passes via `CIContext.createCGImage` inside `getTimeline` on every reload for all 3 widgets (widget extensions have strict ~30 MB memory limits!).
  - [docs/PORTING.md:70](../docs/PORTING.md#L70) documents live cold playback startup p95 = **4.268 s** (4/20 tracks exceeding the `<=3.0 s` target).
- **Affected Files / Modules**: `App/BitChord/Features/NowPlaying/{PlayerDock*,DockEdgeShade,PlayerControls}.swift`, `App/BitChord/Features/Lyrics/LyricsPanel+LyricRowButtonStyle.swift`, `App/SharedWidget/WidgetArt.swift`, `App/BitChordWidget/NowPlayingProvider.swift`, `App/BitChord/Services/WidgetSnapshotObserver.swift`, `BitChordKit/Sources/StreamResolution/*`, `BitChordKit/Sources/AudioCache/*`.
- **Recommended Technical Solution**: Replace `PlayerDock`'s `@Observable` 120Hz `CADisplayLink` with SwiftUI spring `withAnimation` (or `Animatable` / `UIViewPropertyAnimator` presentation-layer animation) and add `deinit` invalidation; pause `PlayerShimmerText` when `!isPlaying` and disable `LyricsSkeleton` animation when `prefersReducedMotion`; pre-render the small blurred widget backdrop JPEG in the host app (`WidgetSnapshotObserver`) alongside the cover artwork file so `NowPlayingProvider` simply loads a pre-rendered image (<5 ms, zero `CIContext` in widget extension); profile and optimize cold playback startup bottlenecks (`StreamCipherSolver` pre-warming, coalesced visitor data, eliminating sync `F_BARRIERFSYNC` on initial playback chunk).
- **Implementation Steps**:
  1. Refactor `PlayerDock` spring open/close transition to drive SwiftUI animation / `EdgeBlur` directly without mutating `@Observable var fraction` at 120Hz (and add `deinit` to invalidate any remaining display link).
  2. Pause `PlayerShimmerText` `TimelineView` when playback is paused or backgrounded; gate `LyricsSkeleton` `TimelineView` on `!prefersReducedMotion` and replace nested `GeometryReader`s with `containerRelativeFrame` / lightweight `Canvas` where cleaner.
  3. Move blurred widget backdrop generation (`WidgetArt` double Gaussian blur) into `WidgetSnapshotObserver` (host app, background actor), writing `artwork-blur.jpg` into the App Group container so `NowPlayingProvider` does zero `CoreImage` filtering.
  4. Profile V1 20-track cold playback startup (`PlaybackStartupUITests`) with Instruments *Time Profiler* & *Network*: verify impact of `MOD-014` (`StreamCipherSolver` non-blocking + `InnerTubeClient` coalesced visitor data), pre-warm `StreamCipherSolver` lazily after first frame, and defer `F_BARRIERFSYNC` in `AudioCacheStore+Finish.swift` until chunk commit after initial audio frames are delivered.
- **Expected Benefits**: Smooth 120Hz dock gestures without SwiftUI body thrash, dramatically lower WidgetKit memory/CPU (preventing widget reload kills), lower GPU/battery drain when paused, and faster cold track startup.
- **Risks & Trade-Offs**: Host-generated `artwork-blur.jpg` must keep backward fallback in `WidgetArt` if an older snapshot lacks the pre-blurred file (graceful fallback without blur or single lightweight downsample).
- **Prerequisites**: `MOD-014`, `MOD-015`, `MOD-023`.
- **Required Tests & Validation Commands**: `scripts/sim-test.sh -only-testing:BitChordTests/HomeScreenWidgetTests -only-testing:BitChordTests/WidgetSnapshotTests -only-testing:BitChordTests/NowPlayingScreenTests`, Instruments *SwiftUI* & *Core Animation*, live `PlaybackStartupUITests` (when network available).
- **Measurable Acceptance Criteria**: 0 `CIContext` allocations in `BitChordWidgetExtension`; `NowPlayingProvider.getTimeline` <15 ms; 0 `TimelineView` updates while paused or under Reduce Motion; `PlayerDock` has `deinit` cleanup and zero 120Hz `@Observable` invalidations; cold startup p95 benchmarked and documented against <=3.0 s target.

#### `MOD-025` — Evaluate & Migrate High-Churn JSON Stores to Actor-Isolated SQLite (`libsqlite3`)
- **Priority**: Medium
- **Current Problem & Evidence**: High-churn relational/indexed datasets currently rewrite entire flat JSON files: `ReplayListeningStats` (36 monthly JSONs re-serialized every 30s; `noteMetadata` scans all 36 files), `ReplayArtistFacts` (single 4,000-artist JSON), `DownloadLibrary` (`library.json`, `queue.json`), and `AutomixAnalysisStore` (2,000 individual JSON files).
- **Affected Files / Modules**: `BitChordKit/Sources/BitChordCore/Infrastructure/SQLiteStore.swift` (new slim `libsqlite3` wrapper, zero external packages), `Replay/ReplayListeningStats*.swift`, `Replay/ReplayArtistFacts.swift`, `Downloads/DownloadLibrary.swift`, `Automix/AutomixAnalysisStore.swift`.
- **Recommended Technical Solution**: Use Apple's system `libsqlite3` (WAL mode, `SQLITE_OPEN_FULLMUTEX` behind a Swift `actor`, zero third-party dependencies, 100% deterministic on iOS 17+ and macOS 14+ without SwiftData's iOS 17 `@Model` concurrency/CloudKit/migration quirks!) for `ReplayListeningStats`, `ReplayArtistFacts`, `DownloadLibrary`, and `AutomixAnalysisStore`. Provide automatic, idempotent, rollback-safe one-time import from existing JSON files on first open, while keeping existing JSON export/import (`ReplayBackup` / Google Drive `appDataFolder`) **100% wire-compatible with Android**.
- **Implementation Steps**:
  1. Benchmark `MOD-021` + `MOD-023` JSON persistence first; proceed with SQLite migration for stores exceeding 10 ms p95 write or >2 MB single-file rewrites (specifically `ReplayListeningStats` & `ReplayArtistFacts`, then `AutomixAnalysisStore` & `DownloadLibrary`).
  2. Build a minimal, tested `actor SQLiteDatabase` (~250 LOC) over system `SQLite3` with WAL mode, `PRAGMA user_version` schema migrations, `FileProtectionType.completeUntilFirstUserAuthentication`, and `isExcludedFromBackup` toggle.
  3. Implement atomic one-time migration from existing `YYYY-MM.json`, `artist_facts.json`, `library.json`, and `smart_analysis/*.json` (retaining `.migrated` backup until verified, preserving rollback path).
  4. Verify `ReplayBackup` / `DriveBackupCoordinator` export produces byte-for-byte schema-equivalent JSON for Android cross-restore.
- **Expected Benefits**: `O(1)` incremental row writes (vs rewriting megabytes of JSON every 30s), instant indexed `noteMetadata` & annual Replay queries, ACID crash safety without partial JSON corruption, zero added dependencies.
- **Risks & Trade-Offs**: Why system `libsqlite3` over `SwiftData`? `BitChordKit` is a headless SwiftPM package tested across macOS & iOS under Swift 6 actors; iOS 17 `SwiftData` had well-documented `@ModelActor` threading, `#Predicate` limitations, and non-`Sendable` `@Model` friction under Swift 6, whereas `libsqlite3` WAL behind an `actor` is battle-tested, tiny, fast, and trivially testable.
- **Prerequisites**: `MOD-021`, `MOD-023`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh --filter "ReplayTests|DownloadsTests|AutomixTests"`, `scripts/sim-test.sh -only-testing:BitChordTests/SettingsBackupTests -only-testing:BitChordTests/DriveBackupScreenTests`, migration tests with legacy v1/v2 JSON fixtures.
- **Measurable Acceptance Criteria**: 100% lossless migration from legacy JSON fixtures; Android JSON export/import round-trip tests pass identically; incremental play-tick flush <1 ms p95; `noteMetadata` update <2 ms across 36 months of data.

---

### Phase 6: Apple Platform Standards — Accessibility, HIG, Localization & System Surfaces

#### `MOD-026` — Restore Full Dynamic Type Across `AppTheme.Typeface` & All 120 Fixed-Font Sites
- **Priority**: High
- **Current Problem & Evidence**: [Theme.swift:21-31](../App/BitChord/Components/Theme.swift#L21-L31) defines all 9 shared `AppTheme.Typeface` styles as hardcoded `Font.system(size: ...)` (zero scaling). Additionally, **120 direct `.font(.system(size: ...))`** calls span **52 production files** (`SearchRows.swift`, `LocalMusicRows+ArtistAvatar.swift`, `LocalMusicView+LocalRowDivider.swift`, `DetailComponents+CollectionsSongRow.swift`, `PlaylistPickerSheet.swift`, `LyricsProviderSheet.swift`, `PlayerControls.swift`, `MiniPlayer.swift`, `WidgetViews.swift`, etc.) while only **4 `@ScaledMetric`** properties exist across 3 files.
- **Affected Files / Modules**: `App/BitChord/Components/Theme.swift`, all 52 `App/BitChord/` & `App/SharedWidget/` files containing `.font(.system(size:))`.
- **Recommended Technical Solution**: Refactor `AppTheme.Typeface` to semantic `Font.TextStyle` mappings (e.g., `.largeTitle`, `.title`, `.title2`, `.title3`, `.headline`, `.body`, `.subheadline`, `.caption`, `.caption2` with `.weight(...)` / custom font relative-to `Font.custom(_:size:relativeTo:)`). Convert all 120 direct `.font(.system(size:))` sites to semantic `Font.TextStyle` or `@ScaledMetric(relativeTo:)`-backed sizes; wrap dense chrome (`MiniPlayer`, `PlayerControls`, widgets) with appropriate `.dynamicTypeSize(... .accessibility2)` bounds and `ViewThatFits` / vertical-stack fallbacks at AX sizes so text scales without clipping.
- **Implementation Steps**:
  1. Refactor `AppTheme.Typeface` in `Theme.swift:21-31` to semantic text styles (preserving custom app-font preference via `relativeTo:` text styles).
  2. Audit and convert all 120 `.font(.system(size:))` call sites across 52 files in logical batches (Browse/Search, Collections/LocalMusic, NowPlaying/Lyrics, Settings/Account, Widgets).
  3. Add `@ScaledMetric` for icon/avatar dimensions that sit inline with scaled text, and add `ViewThatFits` / `dynamicTypeSize.isAccessibilitySize` vertical layouts for key rows (`SongRow`, `PlaylistPickerSheet`, `SettingsComponents`).
  4. Add an automated lint check (or SwiftLint custom regex rule) warning on new unscaled `.font(.system(size:` without `@ScaledMetric`, and add XCUITest / snapshot verification at `extraExtraExtraLarge` and `accessibilityExtraLarge`.
- **Expected Benefits**: Meets Apple HIG & WCAG/Accessibility Nutrition Label requirements for Dynamic Type across every screen.
- **Risks & Trade-Offs**: Large AX sizes can overflow fixed-height surfaces (`MiniPlayer`, lock-screen-style `NowPlaying`, `WidgetViews`); cap chrome-only surfaces cleanly with `.dynamicTypeSize(... .xxxLarge)` while allowing full AX5 scaling on all list/detail/settings/lyrics screens.
- **Prerequisites**: `MOD-015`.
- **Required Tests & Validation Commands**: `scripts/lint.sh`, `scripts/sim-test.sh`, manual/automated simulator verification across `Default`, `XXXLarge`, and `AX3` Dynamic Type sizes.
- **Measurable Acceptance Criteria**: Zero hardcoded `Font.system(size:)` in `AppTheme.Typeface`; 100% of 120 fixed-size font sites migrated to semantic `Font.TextStyle` or `@ScaledMetric`; zero clipped primary labels at `XXXLarge` and `AX3`.

#### `MOD-027` — Complete Adaptive Accessibility Compliance (High Contrast, Reduce Transparency, Reduce Motion, VoiceOver)
- **Priority**: High
- **Current Problem & Evidence**: **0 occurrences** of `colorSchemeContrast` across the entire codebase (muted `.white.opacity(0.45)`/`.opacity(0.55)` controls in `PlayerControls.swift:155,190,196` fail contrast under Increased Contrast). `@Environment(\.accessibilityReduceTransparency)` is checked in only 2 files and **omitted** in [AdaptiveSurfaces.swift:33-46](../App/BitChord/Components/AdaptiveSurfaces.swift#L33-L46) (`AdaptiveSheetBackground`) and [MiniPlayer.swift:171-187](../App/BitChord/Components/MiniPlayer.swift#L171-L187). `LyricsSkeleton` (`LyricsPanel+LyricRowButtonStyle.swift:290-350`) ignores `prefersReducedMotion`.
- **Affected Files / Modules**: `App/BitChord/Components/{AdaptiveSurfaces,MiniPlayer,Theme}.swift`, `App/BitChord/Features/NowPlaying/PlayerControls.swift`, `App/BitChord/Features/Lyrics/LyricsPanel+LyricRowButtonStyle.swift`, `App/BitChord/Features/Social/ReplayYearSlides.swift`.
- **Recommended Technical Solution**: Wire `@Environment(\.colorSchemeContrast)` into a central semantic contrast palette (raising muted opacities from `0.45–0.55` to `>=0.85` and adding hairline high-contrast strokes on glass/button surfaces when `.increased`); wire `@Environment(\.accessibilityReduceTransparency)` into `AdaptiveSheetBackground` and `MiniPlayer`; wire `prefersReducedMotion` into `LyricsSkeleton`; audit VoiceOver focus restoration after sheet/player dismissals.
- **Implementation Steps**:
  1. Add `accessibilityReduceTransparency` checks to `AdaptiveSheetBackground` and `MiniPlayer` matching `ControlSurface`.
  2. Introduce contrast-aware foreground/border helpers reading `@Environment(\.colorSchemeContrast)` and apply across `PlayerControls`, `AdaptiveSurfaces`, `MiniPlayer`, `QueuePanel`, and `LyricsPanel`.
  3. Gate `LyricsSkeleton` shimmer animation on `!prefersReducedMotion`.
  4. Audit VoiceOver traversal order, `.accessibilityElement(children:)`, and `@AccessibilityFocusState` restoration when dismissing `NowPlayingScreen` and `SongActionsSheet`; run Xcode Accessibility Inspector audit on simulator.
- **Expected Benefits**: Full compliance with Apple HIG adaptive accessibility preferences and VoiceOver ergonomics.
- **Risks & Trade-Offs**: Verify Liquid Glass surfaces remain crisp in default mode while gracefully switching to opaque/high-contrast surfaces when accessibility toggles are active.
- **Prerequisites**: `MOD-026`.
- **Required Tests & Validation Commands**: `scripts/sim-test.sh -only-testing:BitChordTests/SheetPresentationTests -only-testing:BitChordTests/NowPlayingScreenTests`, Accessibility Audit (`performAccessibilityAudit()` in `BitChordUITests` on iOS 17+).
- **Measurable Acceptance Criteria**: `accessibilityReduceTransparency` enforced on 100% of glass/blurred surfaces; `colorSchemeContrast` raises muted opacities >=0.85; `performAccessibilityAudit()` passes with 0 contrast/hit-target/label errors on primary tabs & Now Playing.

#### `MOD-028` — Modernize Localization (String Catalogs Generated Symbols, 16-Language Parity & CLDR Plurals)
- **Priority**: High
- **Current Problem & Evidence**: Despite `STRING_CATALOG_GENERATE_SYMBOLS = YES` already enabled (`project.pbxproj:534,589`), the app maintains **3,460 LOC** across 12 manual `L10n*.swift` files (`~1,273` `NSLocalizedString` wrappers) to support an Android-style in-app language picker (`LanguageBundle.swift`) that tears down the entire tab hierarchy via `.id(model.languageRevision)` (`RootView.swift:37`). `Localizable.xcstrings` (1,332 keys) contains **9 raw auto-extracted SwiftUI junk keys** (`""`, `"%@ +"`, `"Explicit"`, etc.), **232 missing translations in `vi`**, and **244 missing translations across 14 other languages** (`de`, `es`, `fr`, `he`, `hi`, `id`, `it`, `ja`, `pl`, `pt`, `ru`, `th`, `tr`, `zh-Hans`). `L10n.swift:71, 93` hardcode English `count == 1 ? ... : ...` plural ternaries (broken in `pl`, `ru`, `he`).
- **Affected Files / Modules**: `App/BitChord/Resources/Localizable.xcstrings`, `App/BitChord/Support/{L10n*.swift,LanguageBundle.swift}`, `App/BitChord/App/RootView.swift`, `App/BitChord/Features/Settings/*`, `App/BitChord/Intents/AppShortcuts.xcstrings` (new), `App/BitChordTests/Settings/LocalizationTests.swift`.
- **Recommended Technical Solution**: Adopt Xcode String Catalogs generated symbols (`LocalizedStringResource` / `String(localized:)`), replace hardcoded `count == 1` plural ternaries with `.xcstrings` CLDR plural variations, clean the 9 auto-extracted junk keys (wrapping non-translatable literals like `"https://party.example.com"` in `Text(verbatim:)`), complete missing translations across all 16 languages, and replace the Android-style in-app `LanguageBundle` + `.id(languageRevision)` tree teardown with iOS's native per-app language Settings deep link (`UIApplication.openSettingsURLString`)—OR, if keeping an in-app override is a hard product requirement, resolve generated `LocalizedStringResource` with an explicit `locale` environment value without 3,460 LOC of `NSLocalizedString` wrappers.
- **Implementation Steps**:
  1. Replace non-localizable raw SwiftUI string literals (`""`, `"%@ +"`, `"%@ Hz"`, example URLs) with `Text(verbatim:)` and prune the 9 junk keys from `Localizable.xcstrings`.
  2. Convert English `count == 1 ? ... : ...` ternaries (`L10n.swift:71, 93` and any sibling sites) to `.xcstrings` CLDR plural variations.
  3. Decide & implement language-picker strategy (recommended: native iOS per-app language via `UIApplication.openSettingsURLString` + remove `LanguageBundle.swift` and `.id(languageRevision)` tree teardown; fallback: inject `\.locale` into `LocalizedStringResource`).
  4. Migrate call sites from `L10n.*` wrappers to generated String Catalog symbols incrementally by feature folder and delete the 12 manual `L10n*.swift` files (3,460 LOC).
  5. Complete missing translations (232–244 keys across 15 languages), add `AppShortcuts.xcstrings` for Siri shortcuts, and tighten `LocalizationTests.swift` to fail if any supported language drops below 100% key coverage or contains unlocalized placeholders.
- **Expected Benefits**: Deletes 3,460 LOC of hand-maintained boilerplate, provides compile-time-safe localization keys, fixes multi-form pluralization (`pl`/`ru`/`he`), and restores 100% parity across all 16 languages.
- **Risks & Trade-Offs**: Migrating 1,273 keys touches many view files; script mechanical replacements cleanly per feature folder and validate with `LocalizationTests` + RTL preview check for `he`.
- **Prerequisites**: `MOD-015`.
- **Required Tests & Validation Commands**: `scripts/lint.sh`, `scripts/app-build.sh`, `scripts/sim-test.sh -only-testing:BitChordTests/LocalizationTests`, RTL pseudo-language launch check (`-AppleTextDirection YES -NSForceRightToLeftWritingDirection YES`).
- **Measurable Acceptance Criteria**: 0 manual `L10n*.swift` wrapper files remaining; 100% key coverage across all 16 languages in `Localizable.xcstrings`; 0 English-only `count == 1` plural ternaries; 0 junk auto-extracted keys; Hebrew RTL layout verified.

#### `MOD-029` — Modernize System Surfaces (Share Extension, Widgets Tinted/Clear, Siri/AppIntents, Liquid Glass, UIKit Hacks)
- **Priority**: High
- **Current Problem & Evidence**:
  - [ShareViewController.swift:35-53](../App/BitChordShare/ShareViewController.swift#L35-L53) walks the `UIResponder` chain and invokes `openURL:options:completionHandler:` via `NSSelectorFromString` + `unsafeBitCast` IMP (App Store private/fragile API rejection risk), and dismisses a transparent view with zero feedback on fallback.
  - [WidgetViews.swift](../App/Shared/WidgetViews.swift) hardcodes `.foregroundStyle(.white)` with no `@Environment(\.widgetRenderingMode)` or `.widgetAccentable()` for iOS 18+ Tinted / iOS 26 Clear Home Screens.
  - [SettingsComponents+SettingsChoice.swift:164-183](../App/BitChord/Features/Settings/SettingsComponents+SettingsChoice.swift#L164-L183) (`SearchFieldRedraw`) hacks UIKit's `navigationController?.topViewController?.navigationItem.searchController?.searchBar` in `viewDidAppear`.
  - [PlayMusicIntents.swift:65](../App/BitChord/Intents/PlayMusicIntents.swift#L65) throws `PlayMusicIntent().needsToContinueInForegroundError()` even when invoked by `PlaySearchIntent`.
  - Inconsistent `#available(iOS 26.0, *)` (`MiniPlayer.swift:66,316`, `AdaptiveSurfaces.swift`) vs `#available(iOS 26.1, *)` (`RootTabView.swift:122,136`).
- **Affected Files / Modules**: `App/BitChordShare/ShareViewController.swift`, `App/SharedWidget/WidgetViews.swift`, `App/BitChord/Features/Settings/SettingsComponents+SettingsChoice.swift`, `App/BitChord/Intents/PlayMusicIntents.swift`, `App/BitChord/App/RootTabView.swift`, `App/BitChord/Components/MiniPlayer.swift`, `App/BitChord/Features/Lyrics/LyricsShareSheet.swift`.
- **Recommended Technical Solution**: Replace `ShareViewController`'s private `UIResponder`/`NSSelectorFromString` `openURL` hack with `extensionContext?.open(url)` (with fallback saving to `SharedLinkInbox` + brief SwiftUI confirmation banner before `completeRequest`); add `@Environment(\.widgetRenderingMode)` + `.widgetAccentable()` to all 3 widgets; remove `SearchFieldRedraw` once verified unnecessary on Xcode 27.3 SDK (or gate strictly to affected OS version if bug persists); fix `PlaySearchIntent` error; align iOS 26 availability checks; document CarPlay (`com.apple.developer.carplay-audio`) & Universal Links (`applinks:`) entitlements as signing-gated external prerequisites.
- **Implementation Steps**:
  1. Rewrite `ShareViewController` using public `extensionContext?.open(bitchordURL)` API and a lightweight SwiftUI `UIHostingController` status view ("Opening in BitChord..." / "Saved to BitChord") on fallback; delete `NSSelectorFromString` / `unsafeBitCast` IMP code.
  2. Update `WidgetViews.swift` to inspect `@Environment(\.widgetRenderingMode)`: render accented/desaturated artwork & `.widgetAccentable()` controls in `.accented` mode (iOS 18+ Tinted / iOS 26 Clear) while preserving rich artwork backdrop in `.fullColor`.
  3. Fix `PlayIntentRunner.run` (`PlayMusicIntents.swift:65`) to be generic over `I: AppIntent` so `PlaySearchIntent` throws its own `needsToContinueInForegroundError()`.
  4. Verify on iOS 27.2/27.3 Simulator whether `SearchFieldRedraw` is still needed; remove if fixed in SDK, or isolate behind an explicit OS version guard with a documented radar/FB note.
  5. Audit and align `#available(iOS 26.0/26.1)` annotations between `RootTabView.swift` and `MiniPlayer.swift` (document why `.tabViewBottomAccessory(isEnabled:)` requires 26.1 if SDK mandates it).
- **Expected Benefits**: Eliminates private-API/responder-chain fragility in Share Extension, brings widgets up to iOS 18+/26 Tinted & Clear HIG standards, and removes brittle UIKit hierarchy hacks.
- **Risks & Trade-Offs**: iOS Share Extensions restrict `extensionContext?.open(url)` on some host apps; keeping the `SharedLinkInbox` App Group fallback with explicit user confirmation preserves 100% functionality safely.
- **Prerequisites**: `MOD-003`, `MOD-015`, `MOD-024`.
- **Required Tests & Validation Commands**: `scripts/app-build.sh`, `scripts/sim-test.sh -only-testing:BitChordTests/DeepLinkShareTests -only-testing:BitChordTests/HomeScreenWidgetTests -only-testing:BitChordTests/VoicePlayTests -only-testing:BitChordTests/VoiceDeliveryTests`.
- **Measurable Acceptance Criteria**: Zero `NSSelectorFromString` / `unsafeBitCast` calls in `App/BitChordShare/`; widgets render cleanly in `.fullColor` and `.accented` modes; `PlaySearchIntent` throws `PlaySearchIntent` foreground error; all system-surface unit tests pass.

---

### Phase 7: Test Modernization, Sanitizers & Release Validation

#### `MOD-030` — Eliminate Test Sleeps/Flakes & Isolate Global Singletons for Parallel Testing
- **Priority**: High
- **Current Problem & Evidence**: **296 `Task.sleep`** calls (115 files) + **20 `Thread.sleep`** calls (8 files) make test runs slow and timing-sensitive (previously masked by CI `-retry-tests-on-failure`). Tests mutate process-global singletons (`OriginalVersion.shared`, `TrackLog.shared`, `DiagnosticLog.shared`) and write directly to `FileManager.default.temporaryDirectory` in 35 files, blocking parallel test execution.
- **Affected Files / Modules**: `BitChordKit/Sources/BitChordTestSupport/*`, `BitChordKit/Tests/**` (top offenders: `AudioCacheTests`, `CanvasTests`, `AutomixTests`, `StreamResolutionTests`, `BitChordCoreTests`), `App/BitChordTests/**` (top offenders: `PresenceResumeTests`, `SearchTests`, `HomeFeedTests`, `ScrobblingSettingsTests`, `ScrobblingWiringTests`, `PlayerFeatureTests`), `App/BitChordUITests/**`.
- **Recommended Technical Solution**: Add a deterministic `ManualClock` / `Signal` utility to `BitChordTestSupport`; replace `Thread.sleep` (all 20 occurrences, switching `BitChordUITests` to `waitForExistence(timeout:)` / `XCTNSPredicateExpectation`) and top fixed `Task.sleep` delays (300–500 ms) with event-driven signals/expectations; inject `OriginalVersion`, `TrackLog`, and `DiagnosticLog` via initializers/`@TaskLocal`; route all 35 raw temp-dir writes through `TemporaryDirectory`.
- **Implementation Steps**:
  1. Add `TestClock` / `AsyncSignal` helpers to `BitChordTestSupport` and enforce `TemporaryDirectory` across all 35 raw `FileManager.default.temporaryDirectory` test files.
  2. Eliminate all 20 `Thread.sleep` calls (`CanvasRepositoryTests`, `FakeYouTube`, `ListenTogetherWiringTests`, and all 16 calls in `BitChordUITests`).
  3. Replace the worst fixed `Task.sleep` polling loops in `PresenceResumeTests` (13), `SearchTests` (12), `HomeFeedTests` (9), `ReadAheadTests` (6), `ScrobblingSettingsTests` (500ms), `ScrobblingWiringTests` (300ms), and remaining unit suites with deterministic signals/continuations (reducing `Task.sleep` by >=80%; keep only tests explicitly exercising real timeout/debounce clocks where `ManualClock` is impractical).
  4. Replace global singleton mutations (`OriginalVersion.shared`, `TrackLog.shared`, `DiagnosticLog.shared`) in tests with isolated per-test instances.
  5. Enable `"parallelizable": true` and `"executionOrder": "random"` in `App/BitChord.xctestplan` and verify 3 consecutive zero-retry passes.
- **Expected Benefits**: Faster, deterministic test execution; exposes hidden state-leakage bugs; removes reliance on CI retry masking.
- **Risks & Trade-Offs**: Audio/AVPlayer integration tests on simulator may still need bounded `eventually(timeout:)` assertions; never replace a meaningful async assertion with a mock that skips real execution.
- **Prerequisites**: `MOD-015`, `MOD-022`.
- **Required Tests & Validation Commands**: 3 consecutive runs of `scripts/kit-test.sh` and `scripts/sim-test.sh` with zero retries and randomized execution order.
- **Measurable Acceptance Criteria**: 0 `Thread.sleep` calls across entire repo; >=80% reduction in `Task.sleep` calls; 0 raw `FileManager.default.temporaryDirectory` leaks; 3/3 consecutive parallel randomized runs pass with 0 failures and 0 retries.

#### `MOD-031` — Incrementally Adopt Swift Testing for Pure Logic & Regression Suites
- **Priority**: Medium
- **Current Problem & Evidence**: All **4,496 tests** across 498 files use legacy `XCTest`; **0 files** import `Testing`. Table-driven policy/parser/math tests in `BitChordKit` contain heavy XCTest boilerplate and lack parameterized `@Test(arguments:)` failure pinpointing.
- **Affected Files / Modules**: `BitChordKit/Tests/{BitChordCoreTests,PlaybackPolicyTests,LyricsTests,ReplayTests,ThemingTests,DownloadsTests,AutomixTests}/**`, `App/BitChordTests/**` (new regression suites).
- **Recommended Technical Solution**: Adopt Swift Testing (`@Suite`, `@Test`, `#expect`, `#require`, `confirmation`, parameterized `arguments:`) for all newly added modernization regression tests and migrate representative pure-logic suites in `BitChordKit/Tests` (coexisting cleanly alongside XCTest and retaining XCTest for `BitChordUITests` and `XCTMetric` benchmarks).
- **Implementation Steps**:
  1. Establish Swift Testing conventions in `CONTRIBUTING.md` (when to use Swift Testing vs XCTest/XCUITest/XCTMetric).
  2. Ensure all regression tests added in `MOD-005` through `MOD-030` are authored in Swift Testing (`@Suite`, `@Test`, `#expect`, `#require`).
  3. Migrate high-value table-driven suites (`BackupRestorePolicyTests`, `HighlightLocatorTests`, `FormatEligibilityTests`, `FileTransferPolicyTests`, `SourceTrackKeyTests`, `LyricsParserTests`, `ColorUtilsTests`) to parameterized `@Test(arguments:)`.
  4. Verify `scripts/test_report.py`, `scripts/kit-test.sh`, and `scripts/sim-test.sh` parse and report both XCTest and Swift Testing results cleanly in CI.
- **Expected Benefits**: Richer failure diagnostics (`#expect` expression capture), cleaner parameterized coverage, faster parallel-by-default execution, and native Swift 6 concurrency ergonomics.
- **Risks & Trade-Offs**: Avoid a risky 4,496-test big-bang rewrite; verify `scripts/test_report.py` parses Swift Testing `xcresult` entries accurately before migrating existing suites.
- **Prerequisites**: `MOD-015`, `MOD-030`.
- **Required Tests & Validation Commands**: `scripts/kit-test.sh`, `scripts/sim-test.sh`, `python3 -m unittest discover -s scripts/tests`.
- **Measurable Acceptance Criteria**: Swift Testing runs cleanly under both `swift test` and `xcodebuild test`; `scripts/test_report.py` accurately counts both XCTest and Swift Testing passes/skips/failures; >=10 pure-logic & regression suites using Swift Testing with 100% pass rate.

#### `MOD-032` — Enable Sanitizers (TSan/MTC), Performance Metrics (`XCTMetric`) & Offline UI Test Coverage
- **Priority**: High
- **Current Problem & Evidence**: [App/BitChord.xctestplan](../App/BitChord.xctestplan) and [App/BitChordE2E.xctestplan](../App/BitChordE2E.xctestplan) have empty `"options": {}` (no Thread Sanitizer, Main Thread Checker, or code coverage). Zero `XCTMetric` performance tests exist. `BitChordUITests` has only 19 tests (never run in CI) with zero UI coverage for Settings, Backup, Downloads, Accessibility/Dynamic Type, or offline playback flows.
- **Affected Files / Modules**: `App/BitChord.xctestplan`, `App/BitChordSanitizers.xctestplan` (new), `App/BitChordE2E.xctestplan`, `BitChordKit/Tests/**/PerformanceBenchmarks.swift` (new), `App/BitChordUITests/**`, `.github/workflows/tests.yml`.
- **Recommended Technical Solution**: Enable Main Thread Checker and code coverage in `BitChord.xctestplan`; add a dedicated `BitChordSanitizers.xctestplan` (TSan enabled) executed on nightly/release CI and `swift test --sanitize=thread` on `BitChordKit`; add `XCTMetric` (`XCTClockMetric`, `XCTMemoryMetric`) tests for AudioDSP rendering, `AutomixAnalyzer`, `MediaTagger` streaming RAM, `Theming` blur, and `Replay` sync; add offline deterministic `BitChordUITests` (Settings, Backup export/import UI, Local Music/Downloads, Dynamic Type AX3 + `performAccessibilityAudit()`) and wire offline UI tests into CI.
- **Implementation Steps**:
  1. Enable Main Thread Checker (`mainThreadCheckerEnabled`) and code coverage in `App/BitChord.xctestplan`; create `App/BitChordSanitizers.xctestplan` with `threadSanitizerEnabled: true`.
  2. Add `XCTMetric` regression suites covering Phase 5 performance baselines (launch, AudioDSP CPU, streaming `MediaTagger` memory, `AutomixAnalyzer` runtime, `Replay` flush latency).
  3. Add offline deterministic `BitChordUITests` (stubbed/local fixtures, zero network required) covering Settings search/toggles, Backup flow, Downloads/Local Music, and `performAccessibilityAudit()` across primary tabs and Now Playing (Default + AX3 Dynamic Type, Light + Dark).
  4. Wire offline `BitChordUITests` + `BitChordSanitizers.xctestplan` into `.github/workflows/tests.yml` (PR offline UI gate + nightly TSan gate).
  5. Run full Debug + Release builds (`scripts/app-build.sh`, `scripts/make-ipa.sh`, `scripts/verify-ipa.sh`) and document all baseline vs post-modernization measurements.
- **Expected Benefits**: Guarantees data-race safety at runtime (TSan), prevents UI/performance/accessibility regressions automatically, and closes all CI validation blind spots.
- **Risks & Trade-Offs**: TSan increases test runtime ~2–4x and memory ~3–5x; run TSan on `BitChordKit` core/audio/concurrency targets on PRs and full workspace on nightly/release to keep PR turnaround fast.
- **Prerequisites**: `MOD-024`, `MOD-027`, `MOD-030`, `MOD-031`.
- **Required Tests & Validation Commands**: `scripts/lint.sh`, `scripts/kit-test.sh`, `swift test --package-path BitChordKit --sanitize=thread`, `scripts/sim-test.sh`, `xcodebuild test -workspace BitChord.xcworkspace -scheme BitChord -testPlan BitChordE2E ...` (offline filter), `scripts/make-ipa.sh && scripts/verify-ipa.sh build/*.ipa`.
- **Measurable Acceptance Criteria**: 0 TSan data races across `BitChordKit` and `BitChordTests`; 0 Main Thread Checker violations; all `XCTMetric` benchmarks meet Section 8 targets; offline `BitChordUITests` + `performAccessibilityAudit()` pass in CI; Debug & Release builds + IPA verification exit 0 with 0 warnings.

---

## 14. Risk Assessment and Rollback Strategies

| Risk | Likelihood | Impact | Mitigation Strategy | Rollback Strategy |
| :--- | :---: | :---: | :--- | :--- |
| **Swift 6 strict-concurrency migration breaks subtle actor reentrancy or AVPlayer callback timing** | High | High | Migrate bottom-up in 4 small waves (`MOD-013` -> `MOD-015`), 1–2 modules per PR; run full `kit-test.sh` + `sim-test.sh` + TSan after every wave; never use `MainActor.assumeIsolated` without verified main-thread guarantee. | Each target has an independent `.swiftLanguageMode(.v6)` toggle in `Package.swift`; revert single PR cleanly without blocking prior waves. |
| **CoreAudio `AudioTap` lock-free refactor introduces audio glitches or UAF crash on item teardown** | Medium | Critical | Keep `TapContext` retained via `Unmanaged.passRetained` until `MTAudioProcessingTapFinalizeCallback`; stress-test rapid track skips, crossfade interruptions, and EQ slider drags under TSan + ASan + physical device speakers/AirPods. | Isolate `MOD-010` in a dedicated PR; revert `AudioTap.swift` + `DSPChain.swift` atomically if hardware Audio System Trace detects glitches. |
| **Keychain `ThisDeviceOnly` migration (`MOD-007`) logs out existing users on upgrade** | Medium | High | Write explicit read-time migration that reads legacy `AfterFirstUnlock` item, re-saves as `AfterFirstUnlockThisDeviceOnly` (handling `errSecDuplicateItem` via delete+add), and preserves legacy item if write fails; test on simulator & physical device upgrade path. | Keep read query independent of `kSecAttrAccessible` so reverting write attribute immediately restores legacy compatibility without losing tokens. |
| **ATS removal of `NSAllowsArbitraryLoads` (`MOD-006`) or WebDAV/Module HTTPS enforcement breaks custom user servers** | Medium | Medium | Retain `NSAllowsLocalNetworking = true` so LAN SMB/WebDAV/Listen Together servers keep working over HTTP; test all 16 built-in lyrics providers, 4 canvas providers, InnerTube, and JioSaavn over HTTPS before merging. | If a specific third-party domain legitimately lacks TLS, use a narrowly scoped `NSExceptionDomains` entry (documented with justification) rather than re-enabling global `NSAllowsArbitraryLoads`. |
| **SQLite persistence migration (`MOD-025`) or `detailSongSorts` JSON change corrupts existing user data or breaks Android backup parity** | Low | Critical | Keep legacy JSON files untouched (renamed `.migrated` only after checksum verification); run `BackupRestorePolicy` + `SettingsBackupTests` + Android v1.10.1 fixture round-trip tests on every commit. | Ship feature flag/schema fallback reading `.migrated` JSON if SQLite open fails; never delete legacy JSON until a full release cycle confirms stability. |
| **`L10n` -> String Catalogs migration (`MOD-028`) breaks localized formatting or in-app language switching** | Medium | Medium | Verify `LocalizationTests` across all 16 languages and all format specifiers (`%@`, `%lld`) before deleting any `L10n+*.swift` file; migrate one feature folder per PR. | Revert individual feature-folder PRs; `Localizable.xcstrings` keys remain backwards-compatible throughout migration. |
| **External / Hardware Blockers (Non-Code)** | High | Medium | Explicitly track non-code blockers separately so they never block code-quality DoD: (1) `com.apple.developer.carplay-audio` & `com.apple.developer.siri` & `applinks:` Apple signing grants, (2) live Spotify & Google Drive OAuth client IDs, (3) physical iPhone/AirPods/AirPlay/CarPlay hardware QA, (4) GPL-3.0/AGPL-3.0/LGPL-2.1 licensing incompatibility with App Store distribution. | Document every external blocker with root cause, impact, and verification checklist in `docs/PORTING.md` without fabricating pass results. |

### Deployment Target & Compatibility Commitment
- **Minimum Deployment Target**: **Preserved at iOS 17.0 / macOS 14.0** (no bump required). iOS 18+ (`Synchronization.Atomic`, Tinted widgets) and iOS 26+ (Liquid Glass `.glassEffect`, `.tabViewBottomAccessory`) enhancements are strictly `#available`-gated with verified iOS 17 fallbacks.
- **Android Wire & Backup Compatibility**: Preserved across `ReplayBackup`, Google Drive `appDataFolder`, `ListenTogether` HMAC framing (`PartyPseudonym`), and `AppSettings` JSON export keys.

---

## 15. Final Acceptance Criteria and Definition of Done

Modernization is complete **only** when **every** criterion below is verified with recorded command outputs and zero suppressions, workarounds, or skipped checks:

### 15.1 Compilation & Language Mode
- [x] `BitChordKit/Package.swift` targets `// swift-tools-version: 6.0` (Swift 6 language mode across all 18 library targets, `BitChordTestSupport`, and all 18 test targets) with **0 `.unsafeFlags`**.
- [x] All 5 Xcode targets (`BitChord`, `BitChordWidgetExtension`, `BitChordShareExtension`, `BitChordTests`, `BitChordUITests`) compile with `SWIFT_VERSION = 6.0` and `SWIFT_TREAT_WARNINGS_AS_ERRORS = YES` in both **Debug** and **Release** configurations.
- [x] **0 compiler errors**, **0 compiler warnings**, **0 unresolved Swift 6 concurrency diagnostics**, and **0 deprecated API warnings** (`OSAtomic*` removed).

### 15.2 Code Quality, Linting & Formatting
- [ ] `scripts/lint.sh` (`xcrun swift-format lint --strict` + `swiftlint lint --strict`) exits `0` with **0 violations** and **0 `swiftlint:disable`** comments.
- [ ] All newly enabled `opt_in_rules` (`force_unwrapping`, `implicitly_unwrapped_optional`, `weak_delegate`, `unowned_variable_capture`, etc.) and `analyzer_rules` (`unused_import`, `unused_declaration`) pass in CI.
- [x] All 954 LOC of NO-GO prototypes (`ReceiverEligibility`, `CompanionSnapshot`, `BeatLoopPolicy`) and 736 LOC of dead `AudioDSP` duplicates (`AudioProcessingTap`, `SilenceDetector`) are removed; `BitChordShareExtension` does not link `WidgetKit` or `CoreImage`.

### 15.3 Security, Privacy & Accessibility
- [x] `PrivacyInfo.xcprivacy` is bundled in `BitChord`, `BitChordWidgetExtension`, `BitChordShareExtension`, and `BitChordCore` declaring all accessed Required Reason APIs; `plutil -lint` passes.
- [x] `NSAllowsArbitraryLoads` is removed from `BitChord-Info.plist`; WebDAV cross-origin Basic Auth exfiltration, JSC SSRF, weak PKCE fallback, Keychain `ThisDeviceOnly`, and `.public` PII logging issues are all resolved and covered by automated regression tests.
- [ ] Dynamic Type (`AppTheme.Typeface` + 120 sites), High Contrast (`colorSchemeContrast`), Reduce Transparency (`AdaptiveSheetBackground` + `MiniPlayer`), Reduce Motion (`LyricsSkeleton`), and `performAccessibilityAudit()` pass across primary screens; all 16 languages reach 100% key coverage with proper CLDR pluralization.

### 15.4 Performance, Real-Time Audio & Runtime Validation
- [x] CoreAudio `MTAudioProcessingTapProcessCallback` has **0 locks**, **0 heap allocations**, and **0 logging**; `AudioDSP` meets >=30% CPU reduction target with golden test parity.
- [ ] **0 main-thread hangs >16 ms** during Replay sync, downloads, and queue mutations; **0 idle Listen Together polling wakeups**; **0 network calls on cached lyrics repeat plays**; **0 `CIContext` work in `BitChordWidgetExtension`**; streaming `MediaTagger` <=8 MB peak RAM; **0 retain cycles** in Xcode Memory Graph Debugger.
- [ ] Instruments baselines (App Launch, Time Profiler, Allocations, Audio System Trace, SwiftUI, Energy Log) recorded before and after modernization with every target criterion in Section 8 verified.

### 15.5 Automated Testing & CI Enforcement
- [ ] All `BitChordKit` tests (`scripts/kit-test.sh`), all simulator tests (`scripts/sim-test.sh`), offline `BitChordUITests`, and `scripts/tests/` Python tests pass on CI with **0 failures**, **0 retries** (`-retry-tests-on-failure` removed), and **0 `Thread.sleep`** calls.
- [ ] Thread Sanitizer (`swift test --sanitize=thread` + `BitChordSanitizers.xctestplan`) and Main Thread Checker report **0 data races** and **0 main-thread UI violations**.
- [x] Release IPA builds and passes `scripts/make-ipa.sh` + `scripts/verify-ipa.sh` cleanly.
- [x] Any remaining external hardware/account/signing blockers (CarPlay entitlement, Siri entitlement, Universal Links AASA, live OAuth credentials, physical device QA) are explicitly documented with root cause, impact, and verification steps—never reported as passed.
