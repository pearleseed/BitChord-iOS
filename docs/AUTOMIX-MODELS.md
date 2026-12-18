# Automix Core ML Models

Automix ships two pre-compiled Core ML (`.mlmodelc`) bundles in `BitChordKit/Sources/Automix/Models/`:

| Bundle | Source Checkpoint | Format & Compression | Compiled Size | Upstream `v1.10.1` ONNX Equivalent |
| --- | --- | --- | ---: | --- |
| `BeatThisFinal0.mlmodelc` | [Beat This!](https://github.com/CPJKU/beat_this) `final0.ckpt` (CPJKU, ISMIR 2024) | ML Program (`iOS 17+`), FP16 compute, 6-bit k-means palettized weights, static `[1, 1500, 128]` + `attention_mask` `[1, 1, 1, 1500]` | 14.89 MiB | `beat_this_final0_q8.onnx` (22.07 MiB) |
| `VocalsUmxhq.mlmodelc` | [Open-Unmix](https://github.com/sigsep/open-unmix-pytorch) `umxhq` `vocals` (Inria/SigSep) | Core ML Neural Network (`Espresso`), 8-bit linear quantized weights, `[1, 2, 2049, 960]` | 9.09 MiB | `vocals_umxhq_int8.onnx` (8.63 MiB) |

Total compiled bundle footprint: **23.98 MiB** (21.9% smaller than the 30.70 MiB upstream ONNX pair, with zero third-party inference runtime).

> Why `VocalsUmxhq` uses `neuralnetwork`: Open-Unmix's 3-layer BiLSTM triggers an E5RT BNNS runtime failure (`kernel id 266 does not support blocking`) on iOS 27.2 Simulator when compiled as an `mlprogram`. Using Core ML's `neuralnetwork` format keeps both macOS and iOS Simulator reliable while preserving full parity and ~9 MiB footprint.

See [third-party notices](../THIRD-PARTY-NOTICES.md#models-in-this-repository) for model provenance and outstanding checks.

## Runtime Architecture & Background Execution

- `AutomixModelSession` uses Apple's built-in `CoreML` and `Accelerate` frameworks directly, so the beat and vocal models are always active on iOS 17+ and macOS 14+ with no external package dependency.
- `AutomixAnalysisBudget.computeUnits` is pinned to `.cpuAndNeuralEngine` (with automatic `.cpuOnly` fallback on physical devices; Simulator uses `.cpuOnly` directly). Metal GPU execution is avoided because iOS rejects GPU command buffers while an app analyzes upcoming tracks in the background with the screen locked.
- `TrackAnalyzer` releases both `MLModel` instances when the analysis queue goes idle so model buffers do not stay resident between transitions.
- `AutomixAnalysisStore.schemaVersion` is `2` (matching upstream commit `a3a351f8`), ensuring cached v1 analyses are automatically re-earned with the `final0` beat grid.

## Regenerating or Converting Models

Conversion uses an isolated Python 3.12 `uv` environment (`scripts/automix-models/pyproject.toml`):

```sh
# Download upstream v1.10.1 ONNX references + source checkpoints, convert, sweep compression,
# verify parity against ONNX Runtime, and compile .mlmodelc bundles:
uv run --project scripts/automix-models --python 3.12 scripts/convert-automix-models.py build
```

For future **unquantized FP32** `.onnx` models:

```sh
uv run --project scripts/automix-models --python 3.12 scripts/convert-automix-models.py from-onnx path/to/model.onnx --compress int8
```

Quantized ONNX graphs containing Microsoft contrib ops (`DynamicQuantizeLSTM`, `MatMulInteger`, `DynamicQuantizeLinear`) are rejected by `from-onnx` and must be converted from their FP32 checkpoints.

## Parity vs Upstream `v1.10.1` ONNX

Measured on macOS against the upstream `v1.10.1` ONNX models (`beat_this_final0_q8.onnx`, `vocals_umxhq_int8.onnx`):

- **`BeatThisFinal0` (`pal6`)**: Beat F1 `100.0%`, Downbeat F1 `100.0%`, max BPM error `0.113%`, Beat logit correlation `0.9997`, Downbeat logit correlation `0.9992` (including masked short windows).
- **`VocalsUmxhq` (`neuralnetwork int8`)**: 200–4000 Hz vocal curve MAE `0.01022`, Pearson `r = 0.99853`.
