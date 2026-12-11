# ONNX Runtime (Automix models)

## Status

ONNX Runtime is **opt-in**. BitChordKit used to depend on
`https://github.com/microsoft/onnxruntime-swift-package-manager` (1.24.2, revision
`b7fb7f7dea8a2469e6335d95a61b8f36d0dc83b2`), which was removed from GitHub in November 2026.
A copy of that Swift package is available in [`Vendor/`](../Vendor/README.md). Linking it still
requires the binary archives declared in its package manifest.

Without it Automix still runs. `AutomixModelSession` answers nil for every model step
(`#if canImport(OnnxRuntimeBindings)`), so there is no beat grid or vocal curve from the two models, and
transitions are planned from the native analyzer alone. The two tests that run the shipped models
(`BeatTrackerTests.testTheShippedModelTracksADrumKit`, `VocalTrackerTests.testTheShippedModelHearsWhenTheVoiceIsThere`)
are skipped while the runtime is absent.

## Is there a source again?

```
scripts/check-onnxruntime.sh                 # the original address
scripts/check-onnxruntime.sh 'GIT_URL'       # a mirror or a new home
```

It says whether the address answers and whether tag `1.24.2` is still the revision this project was built
against. Check it now and then; nothing else watches for the package coming back.

## Enabling ONNX Runtime

Set `BITCHORD_ONNXRUNTIME` when running a build or test command:

```sh
# the package included in this repository
BITCHORD_ONNXRUNTIME=vendor scripts/kit-test.sh --filter AutomixTests
# a git URL (resolved at exactly 1.24.2)
BITCHORD_ONNXRUNTIME='https://github.com/OWNER/onnxruntime-swift-package-manager' scripts/sim-test.sh
# or a local checkout
BITCHORD_ONNXRUNTIME=$HOME/src/onnxruntime-swift-package-manager scripts/sim-test.sh
```

- Use an absolute path or start a relative path with `./` or `../`. Relative paths are resolved from `BitChordKit/`.
- Name the repository or local folder `onnxruntime-swift-package-manager` so SwiftPM can find the product.
- Use the terminal scripts so the process evaluating the manifest receives the environment variable.

## What to check before trusting a copy

This package is code and a prebuilt binary that ship inside the app.

1. **The source is the original.** Tag `1.24.2` must point at `b7fb7f7dea8a2469e6335d95a61b8f36d0dc83b2`. A git revision covers every file and the whole history, so a copy that matches it has the original `Package.swift`. `scripts/check-onnxruntime.sh` compares it. A copy that changes the binaries' address has a different revision; read that diff yourself.
2. **The binary is the original.** `Package.swift` of that revision declares the binary archives with a SHA-256 checksum, and SwiftPM refuses an archive that does not match. If a copy re-hosts the archives and also rewrote the checksums, nothing protects you: compute the checksum of the archive (`swift package compute-checksum <zip>`) and compare it with the original's published value.
3. **After linking:** run the Automix tests and confirm both model tests execute and pass.
