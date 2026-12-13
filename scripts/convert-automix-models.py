#!/usr/bin/env python3
"""Convert, optimize, benchmark, and verify BitChord Automix models for Core ML.

Run with:
    uv run --project scripts/automix-models --python 3.12 scripts/convert-automix-models.py build
"""

from __future__ import annotations

import argparse
import hashlib
import math
import shutil
import subprocess
import time
from pathlib import Path

import coremltools as ct
import coremltools.optimize as cto
import numpy as np
import onnx
import onnxruntime as ort
import torch
import torch.nn as nn

REPO_ROOT = Path(__file__).resolve().parent.parent
CACHE_DIR = REPO_ROOT / ".cache" / "automix-models"
UPSTREAM_DIR = CACHE_DIR / "upstream"
CHECKPOINTS_DIR = CACHE_DIR / "checkpoints"
WORK_DIR = CACHE_DIR / "work"
MODELS_OUT_DIR = REPO_ROOT / "BitChordKit" / "Sources" / "Automix" / "Models"

UPSTREAM_RELEASE_BASE = "https://github.com/kushagrasinghx/BitChord/releases/download/v1.10.1"
UPSTREAM_ASSETS = {
    "beat_this_final0_q8.onnx": {
        "url": f"{UPSTREAM_RELEASE_BASE}/model_beat_this_final0_q8.onnx",
        "bytes": 23_138_816,
        "sha256": "7801f9c1adfd5ff193f37ececa3320bf1fda1ddee2bf7de341cea4c25ffd0acd",
    },
    "vocals_umxhq_int8.onnx": {
        "url": f"{UPSTREAM_RELEASE_BASE}/model_vocals_umxhq_int8.onnx",
        "bytes": 9_054_206,
        "sha256": "a2be987b55a29bc149d3a6ae99b08175d81f85ee292a8ea21f96c3a473bc94cb",
    },
}

BEAT_THIS_CKPT_URL = "https://cloud.cp.jku.at/public.php/dav/files/7ik4RrBKTS273gp/final0.ckpt"
UMXHQ_VOCALS_URL = "https://zenodo.org/records/3370489/files/vocals-b62c91ce.pth"
BEAT_CHUNK_FRAMES = 1500

QUANTIZED_UNSUPPORTED_OPS = {
    "DynamicQuantizeLSTM",
    "DynamicQuantizeMatMul",
    "MatMulInteger",
    "MatMulIntegerToFloat",
    "DynamicQuantizeLinear",
    "ConvInteger",
    "QLinearConv",
    "QLinearMatMul",
}


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def dir_size_bytes(path: Path) -> int:
    if path.is_file():
        return path.stat().st_size
    return sum(p.stat().st_size for p in path.rglob("*") if p.is_file())


def curl_download(url: str, dest: Path, expected_bytes: int | None = None, expected_sha256: str | None = None) -> Path:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists():
        ok_size = expected_bytes is None or dest.stat().st_size == expected_bytes
        ok_sha = expected_sha256 is None or sha256_file(dest) == expected_sha256
        if ok_size and ok_sha:
            return dest
        dest.unlink()

    tmp = dest.with_suffix(dest.suffix + ".part")
    if tmp.exists():
        tmp.unlink()
    print(f"Downloading {url} -> {dest.relative_to(REPO_ROOT)}")
    subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", str(tmp), url], check=True)
    if expected_bytes is not None and tmp.stat().st_size != expected_bytes:
        size = tmp.stat().st_size
        tmp.unlink()
        raise RuntimeError(f"Size mismatch for {dest.name}: got {size}, expected {expected_bytes}")
    if expected_sha256 is not None:
        got = sha256_file(tmp)
        if got != expected_sha256:
            tmp.unlink()
            raise RuntimeError(f"SHA-256 mismatch for {dest.name}: got {got}, expected {expected_sha256}")
    tmp.replace(dest)
    return dest


def sync_upstream() -> dict[str, Path]:
    paths: dict[str, Path] = {}
    for name, spec in UPSTREAM_ASSETS.items():
        paths[name] = curl_download(
            spec["url"],
            UPSTREAM_DIR / name,
            expected_bytes=spec["bytes"],
            expected_sha256=spec["sha256"],
        )
        print(f"Verified upstream {name} ({spec['bytes'] / (1024 * 1024):.2f} MiB, sha256={spec['sha256'][:12]}...)")
    return paths


def coreml_compile(mlpackage: Path, out_dir: Path, final_name: str) -> Path:
    out_dir.mkdir(parents=True, exist_ok=True)
    tmp_out = WORK_DIR / "compiled_tmp"
    if tmp_out.exists():
        shutil.rmtree(tmp_out)
    tmp_out.mkdir(parents=True, exist_ok=True)
    subprocess.run(
        ["xcrun", "coremlcompiler", "compile", str(mlpackage), str(tmp_out)],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    compiled = tmp_out / f"{mlpackage.stem}.mlmodelc"
    if not compiled.exists():
        candidates = list(tmp_out.glob("*.mlmodelc"))
        if not candidates:
            raise RuntimeError(f"coremlcompiler produced no .mlmodelc for {mlpackage}")
        compiled = candidates[0]
    target = out_dir / f"{final_name}.mlmodelc"
    if target.exists():
        shutil.rmtree(target)
    shutil.copytree(compiled, target)
    return target


# ---------------------------------------------------------------------------
# Synthetic audio + spectrograms matching BitChordKit/Sources/AutomixAnalyzer
# ---------------------------------------------------------------------------


def synth_drum_track(bpm: float, seconds: float, sample_rate: float = 22_050.0, with_bass: bool = False) -> np.ndarray:
    """Deterministic kick/snare/hat (and optional harmonic bass) matching SyntheticAudio."""
    rng = np.random.default_rng(42)
    n = int(seconds * sample_rate)
    buf = np.zeros(n, dtype=np.float32)
    beat = 60.0 / bpm
    idx = 0
    t = 0.0
    while t < seconds - 1e-6:
        pos = idx % 4
        start = int(t * sample_rate)
        if pos in (0, 2):
            length = int(0.14 * sample_rate)
            gain = 0.9 * (1.0 if pos == 0 else 0.8)
            phase = 0.0
            for off in range(length):
                i = start + off
                if 0 <= i < n:
                    prog = off / sample_rate
                    freq = 50.0 + 90.0 * math.exp(-prog * 30.0)
                    phase += 2.0 * math.pi * freq / sample_rate
                    buf[i] += gain * float(math.sin(phase) * math.exp(-prog * 22.0))
        else:
            length = int(0.09 * sample_rate)
            for off in range(length):
                i = start + off
                if 0 <= i < n:
                    env = math.exp(-off / sample_rate * 30.0)
                    buf[i] += 0.5 * float(rng.uniform(-1.0, 1.0) * env)
        for eighth in range(2):
            h_start = int((t + eighth * beat / 2.0) * sample_rate)
            h_len = int(0.03 * sample_rate)
            prev = 0.0
            for off in range(h_len):
                i = h_start + off
                if 0 <= i < n:
                    w = float(rng.uniform(-1.0, 1.0))
                    s = (w - prev) * 0.5
                    prev = w
                    env = math.exp(-off / sample_rate * 90.0)
                    buf[i] += 0.12 * s * env
        if with_bass:
            b_len = int(beat * 0.9 * sample_rate)
            f0 = 55.0 if pos < 2 else 65.4
            end = min(n, start + b_len)
            if end > start:
                tt = np.arange(end - start, dtype=np.float64) / sample_rate
                env = np.minimum(1.0, tt / 0.02) * np.minimum(1.0, (beat * 0.9 - tt) / 0.03)
                chord = np.sin(2 * np.pi * f0 * tt) + 0.5 * np.sin(2 * np.pi * f0 * 2 * tt)
                if pos == 0:
                    chord += 0.35 * np.sin(2 * np.pi * 220.0 * tt)
                buf[start:end] += (0.28 * env * chord).astype(np.float32)
        idx += 1
        t = idx * beat
    return buf


def synth_voice_over_drums(seconds: float = 20.0, sample_rate: float = 44_100.0) -> np.ndarray:
    """Harmonic vibrato singing notes over drums, matching VocalTrackerTests."""
    n = int(seconds * sample_rate)
    voice = np.zeros(n, dtype=np.float32)
    notes = [220.0, 247.0, 262.0, 294.0, 330.0, 294.0, 262.0]
    t = 0.5
    note_idx = 0
    while t < seconds - 2.0:
        freq = notes[note_idx % len(notes)]
        s0 = int(t * sample_rate)
        length = int(2.0 * sample_rate)
        tt = np.arange(length, dtype=np.float64) / sample_rate
        vib = 1.0 + 0.012 * np.sin(2.0 * np.pi * 5.5 * tt)
        env = np.minimum(1.0, tt / 0.05) * np.minimum(1.0, (2.0 - tt) / 0.05)
        sig = np.zeros(length, dtype=np.float64)
        for h in range(1, 13):
            sig += np.sin(2.0 * np.pi * freq * h * vib * tt) / h
        end = min(n, s0 + length)
        voice[s0:end] += (0.15 * env[: end - s0] * sig[: end - s0]).astype(np.float32)
        t += 3.0
        note_idx += 1
    drums = synth_drum_track(120.0, seconds, sample_rate)
    return (voice + 0.6 * drums).astype(np.float32)


def compute_beat_mel_spectrogram(audio_22k: np.ndarray) -> np.ndarray:
    """Exact match to beat_this.preprocessing.LogMelSpect / mel_spectrogram.cpp: (1, T, 128)."""
    from beat_this.preprocessing import LogMelSpect

    mel_fn = LogMelSpect(sample_rate=22_050, n_fft=1024, hop_length=441, n_mels=128)
    with torch.no_grad():
        spec = mel_fn(torch.from_numpy(audio_22k).float())  # (time, 128)
    return spec.unsqueeze(0).numpy().astype(np.float32)


def compute_vocal_stft(mono_44k: np.ndarray) -> np.ndarray:
    """Exact match to VocalSpectrogram (1, 2, 2049, frames) bin-major STFT magnitude."""
    n_fft = 4096
    hop = 1024
    x = torch.from_numpy(mono_44k).float()
    window = torch.hann_window(n_fft, periodic=True)
    spec = torch.stft(
        x, n_fft=n_fft, hop_length=hop, window=window, center=True, pad_mode="reflect", return_complex=True
    )
    mag = spec.abs().numpy().astype(np.float32)
    return np.stack([mag, mag], axis=0)[None, ...]


# ---------------------------------------------------------------------------
# BeatTracker post-processing parity helpers (mirrors BeatTracker.swift)
# ---------------------------------------------------------------------------


def pick_peaks(logits: np.ndarray, peak_window: int = 7) -> np.ndarray:
    half = peak_window // 2
    n = len(logits)
    peaks: list[int] = []
    for idx in range(n):
        if logits[idx] <= 0:
            continue
        lo = max(0, idx - half)
        hi = min(n, idx + half + 1)
        if np.all(logits[lo:hi] <= logits[idx]):
            peaks.append(idx)
    deduped: list[int] = []
    i = 0
    while i < len(peaks):
        mean = float(peaks[i])
        cnt = 1
        while i + 1 < len(peaks) and float(peaks[i + 1]) - mean <= 1.0:
            i += 1
            cnt += 1
            mean += (float(peaks[i]) - mean) / cnt
        deduped.append(int(math.floor(mean + 0.5)))
        i += 1
    refined = []
    for frame in deduped:
        if frame <= 0 or frame + 1 >= n:
            refined.append(float(frame))
            continue
        left, center, right = float(logits[frame - 1]), float(logits[frame]), float(logits[frame + 1])
        denom = left - 2.0 * center + right
        if abs(denom) <= 1e-9:
            refined.append(float(frame))
        else:
            delta = max(-0.5, min(0.5, 0.5 * (left - right) / denom))
            refined.append(float(frame) + delta)
    return np.array(refined, dtype=np.float64)


def tempo_from_beats(beats_sec: np.ndarray) -> float:
    if len(beats_sec) < 8:
        return 0.0
    gaps = np.diff(beats_sec)
    rough = float(np.median(gaps))
    if rough <= 0:
        return 0.0
    kept = gaps[np.abs(gaps - rough) <= rough * 0.2]
    interval = float(np.median(kept if len(kept) >= 4 else gaps))
    return 60.0 / interval if interval > 0 else 0.0


def match_f1(ref_times: np.ndarray, cand_times: np.ndarray, tol_sec: float = 0.035) -> float:
    if len(ref_times) == 0 and len(cand_times) == 0:
        return 1.0
    if len(ref_times) == 0 or len(cand_times) == 0:
        return 0.0
    used = np.zeros(len(cand_times), dtype=bool)
    tp = 0
    for rt in ref_times:
        diffs = np.abs(cand_times - rt)
        diffs[used] = 1e9
        best = int(np.argmin(diffs))
        if diffs[best] <= tol_sec:
            used[best] = True
            tp += 1
    prec = tp / len(cand_times)
    rec = tp / len(ref_times)
    return 0.0 if prec + rec == 0 else 2.0 * prec * rec / (prec + rec)


def reduce_to_band_curve(mix_4d: np.ndarray, target_4d: np.ndarray, usable_frames: int) -> np.ndarray:
    """Exact match to VocalTracker.reduceToBandCurve (200..4000 Hz)."""
    bins = mix_4d.shape[2]
    sample_rate = 44_100.0
    fft_size = 4096
    low_bin = max(0, int(math.floor(200.0 * fft_size / sample_rate)))
    high_bin = min(bins - 1, int(math.ceil(4000.0 * fft_size / sample_rate)))
    m = mix_4d[0, :, low_bin : high_bin + 1, :usable_frames]
    t = target_4d[0, :, low_bin : high_bin + 1, :usable_frames]
    valid = m > 1e-8
    ratio = np.where(valid, np.clip(t / np.maximum(m, 1e-8), 0.0, 1.0), 0.0)
    sum_ratio = ratio.sum(axis=(0, 1))
    count = valid.sum(axis=(0, 1))
    return np.where(count > 0, sum_ratio / np.maximum(count, 1), 0.0).astype(np.float32)


def pearson_r(a: np.ndarray, b: np.ndarray) -> float:
    a = a.astype(np.float64).ravel()
    b = b.astype(np.float64).ravel()
    if a.size < 2:
        return 1.0
    a_c = a - a.mean()
    b_c = b - b.mean()
    denom = float(np.linalg.norm(a_c) * np.linalg.norm(b_c))
    return 1.0 if denom == 0 else float(np.dot(a_c, b_c) / denom)


# ---------------------------------------------------------------------------
# Compression helpers
# ---------------------------------------------------------------------------


def apply_compression(mlmodel: ct.models.MLModel, variant: str) -> ct.models.MLModel:
    if variant == "fp16":
        return mlmodel
    if variant == "int8":
        op_cfg = cto.coreml.OpLinearQuantizerConfig(mode="linear_symmetric", weight_threshold=512)
        return cto.coreml.linear_quantize_weights(mlmodel, config=cto.coreml.OptimizationConfig(global_config=op_cfg))
    if variant in ("pal6", "pal4"):
        nbits = 6 if variant == "pal6" else 4
        op_cfg = cto.coreml.OpPalettizerConfig(mode="kmeans", nbits=nbits, weight_threshold=512)
        return cto.coreml.palettize_weights(mlmodel, config=cto.coreml.OptimizationConfig(global_config=op_cfg))
    raise ValueError(f"Unknown compression variant: {variant}")


# ---------------------------------------------------------------------------
# Beat This! conversion & parity benchmark (static 1500 + attention_mask)
# ---------------------------------------------------------------------------


class MaskedBeatThisWrapper(nn.Module):
    """Fixed-shape (1, 1500, 128) + attention_mask (1, 1, 1, 1500) wrapper for ANE execution."""

    def __init__(self, inner: nn.Module, mask_holder: list[torch.Tensor | None]):
        super().__init__()
        self.inner = inner
        self.mask_holder = mask_holder

    def forward(
        self, input_spectrogram: torch.Tensor, attention_mask: torch.Tensor
    ) -> tuple[torch.Tensor, torch.Tensor]:
        # Zero padded tail entering Conv2d frontend layers so BatchNorm biases do not leak across length
        valid_mask = (attention_mask > -1.0).to(input_spectrogram.dtype)  # (1, 1, 1, 1500)
        self.mask_holder[0] = attention_mask
        self.mask_holder[1] = valid_mask
        out = self.inner(input_spectrogram)
        self.mask_holder[0] = None
        self.mask_holder[1] = None
        return out["beat"], out["downbeat"]


def patch_beat_this_for_coreml(model: nn.Module) -> list[torch.Tensor | None]:
    from beat_this.model.beat_tracker import PartialFTTransformer
    from beat_this.model.roformer import Attend
    from rotary_embedding_torch import RotaryEmbedding, apply_rotary_emb

    # mask_holder[0]: additive attention mask (1,1,1,1500), mask_holder[1]: binary valid mask (1,1,1,1500)
    mask_holder: list[torch.Tensor | None] = [None, None]

    for mod in model.modules():
        if isinstance(mod, RotaryEmbedding):
            with torch.no_grad():
                seq = torch.arange(BEAT_CHUNK_FRAMES, dtype=mod.freqs.dtype)
                f = seq.unsqueeze(-1) * mod.freqs
                static_freqs = torch.stack((f, f), dim=-1).reshape(*f.shape[:-1], f.shape[-1] * 2)
            mod.register_buffer("static_freqs_table", static_freqs)

            def make_rope_rot(rope: RotaryEmbedding):
                def rot(t, seq_dim=None, offset=0, scale=None, inverse=False):
                    sd = rope.default_seq_dim if seq_dim is None else seq_dim
                    seq_len = t.shape[sd]
                    freqs = rope.static_freqs_table[:seq_len]
                    if sd == -3:
                        freqs = freqs.unsqueeze(1)
                    return apply_rotary_emb(
                        freqs, t, scale=1.0 if scale is None else scale, seq_dim=sd, inverse=inverse
                    )

                return rot

            mod.rotate_queries_or_keys = make_rope_rot(mod)

    time_attends: set[int] = set()
    for mod in model.modules():
        if isinstance(mod, PartialFTTransformer):
            time_attends.add(id(mod.attnT.attend))
    for attn_mod, _ in model.transformer_blocks.layers:
        time_attends.add(id(attn_mod.attend))

    for mod in model.modules():
        if isinstance(mod, Attend):
            is_time = id(mod) in time_attends

            def make_attn_fwd(orig_scale, apply_time_mask: bool):
                def attn_fwd(q, k, v):
                    scale = float(orig_scale) if orig_scale is not None else (32.0**-0.5)
                    scores = torch.matmul(q * scale, k.transpose(-2, -1))
                    if apply_time_mask and mask_holder[0] is not None:
                        scores = scores + mask_holder[0]
                    attn = torch.softmax(scores, dim=-1)
                    return torch.matmul(attn, v)

                return attn_fwd

            mod.forward = make_attn_fwd(mod.scale, is_time)

    # Zero padded tail on frontend block outputs (shape 1, C, F, 1500) before the next Conv2d
    for block in model.frontend.blocks:
        orig_fwd = block.forward

        def make_block_fwd(fn):
            def block_fwd(x):
                y = fn(x)
                if mask_holder[1] is not None:
                    y = y * mask_holder[1]
                return y

            return block_fwd

        block.forward = make_block_fwd(orig_fwd)

    return mask_holder


def build_beat_this(upstream_onnx: Path) -> Path:
    from beat_this.inference import load_model

    print("\n=== Building BeatThisFinal0 ===")
    ckpt_path = curl_download(BEAT_THIS_CKPT_URL, CHECKPOINTS_DIR / "final0.ckpt")
    raw_model = load_model(str(ckpt_path), device="cpu").eval()
    mask_holder = patch_beat_this_for_coreml(raw_model)
    wrapped = MaskedBeatThisWrapper(raw_model, mask_holder).eval()

    fixtures = [
        ("96_full", compute_beat_mel_spectrogram(synth_drum_track(96.0, 30.0))[:, :1500, :], True),
        ("120_musical", compute_beat_mel_spectrogram(synth_drum_track(120.0, 30.0, with_bass=True))[:, :1500, :], True),
        ("120_short600", compute_beat_mel_spectrogram(synth_drum_track(120.0, 12.0, with_bass=True))[:, :600, :], False),
        ("96_mid1000", compute_beat_mel_spectrogram(synth_drum_track(96.0, 20.0))[:, :1000, :], True),
    ]

    ort_sess = ort.InferenceSession(str(upstream_onnx), providers=["CPUExecutionProvider"])
    ort_in_name = ort_sess.get_inputs()[0].name

    def run_ort(mel: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
        b, d = ort_sess.run(None, {ort_in_name: mel})
        return b[0], d[0]

    # Sanity-check PyTorch masked wrapper against unmasked ONNX on full & mid chunks
    with torch.no_grad():
        ex_mel = fixtures[1][1]
        pt_b, pt_d = wrapped(torch.from_numpy(ex_mel), torch.zeros(1, 1, 1, BEAT_CHUNK_FRAMES))
    ort_b, ort_d = run_ort(ex_mel)
    print(
        f"PyTorch vs ONNX logit r (120_musical full): "
        f"beat={pearson_r(pt_b.numpy(), ort_b):.5f}, downbeat={pearson_r(pt_d.numpy(), ort_d):.5f}"
    )

    with torch.no_grad():
        traced = torch.jit.trace(
            wrapped,
            (torch.randn(1, BEAT_CHUNK_FRAMES, 128), torch.zeros(1, 1, 1, BEAT_CHUNK_FRAMES)),
        )

    def eval_beat_model(mlmodel: ct.models.MLModel) -> dict[str, float]:
        beat_f1s, db_f1s_strict, bpm_errs, beat_corrs, db_corrs, times = [], [], [], [], [], []
        for _, mel, strict_db in fixtures:
            t_len = mel.shape[1]
            ob, od = run_ort(mel)
            padded = np.zeros((1, BEAT_CHUNK_FRAMES, 128), dtype=np.float32)
            padded[:, :t_len, :] = mel
            mask = np.zeros((1, 1, 1, BEAT_CHUNK_FRAMES), dtype=np.float32)
            if t_len < BEAT_CHUNK_FRAMES:
                mask[:, :, :, t_len:] = -1e4
            t0 = time.perf_counter()
            out = mlmodel.predict({"input_spectrogram": padded, "attention_mask": mask})
            times.append((time.perf_counter() - t0) * 1000.0)
            cb = np.asarray(out["beat"])[0, :t_len]
            cd = np.asarray(out["downbeat"])[0, :t_len]

            ob_t, od_t = pick_peaks(ob) / 50.0, pick_peaks(od) / 50.0
            cb_t, cd_t = pick_peaks(cb) / 50.0, pick_peaks(cd) / 50.0
            beat_f1s.append(match_f1(ob_t, cb_t))
            if strict_db:
                db_f1s_strict.append(match_f1(od_t, cd_t))
            r_bpm = tempo_from_beats(ob_t)
            c_bpm = tempo_from_beats(cb_t)
            bpm_err = 100.0 if r_bpm <= 0 or c_bpm <= 0 else abs(c_bpm - r_bpm) / r_bpm * 100.0
            bpm_errs.append(bpm_err)
            beat_corrs.append(pearson_r(ob, cb))
            db_corrs.append(pearson_r(od, cd))
        return {
            "min_beat_f1": min(beat_f1s) * 100.0,
            "min_db_f1": min(db_f1s_strict) * 100.0,
            "max_bpm_err": max(bpm_errs),
            "min_beat_corr": min(beat_corrs),
            "min_db_corr": min(db_corrs),
            "mean_ms": float(np.mean(times)),
        }

    def convert_beat(fp32_sensitive: bool) -> ct.models.MLModel:
        if fp32_sensitive:

            def op_selector(op):
                return op.op_type not in {"layer_norm", "softmax", "sin", "cos", "pow", "reduce_mean", "rsqrt"}

            prec = ct.transform.FP16ComputePrecision(op_selector=op_selector)
        else:
            prec = ct.precision.FLOAT16
        return ct.convert(
            traced,
            inputs=[
                ct.TensorType(name="input_spectrogram", shape=(1, BEAT_CHUNK_FRAMES, 128), dtype=np.float32),
                ct.TensorType(name="attention_mask", shape=(1, 1, 1, BEAT_CHUNK_FRAMES), dtype=np.float32),
            ],
            outputs=[ct.TensorType(name="beat", dtype=np.float32), ct.TensorType(name="downbeat", dtype=np.float32)],
            minimum_deployment_target=ct.target.iOS17,
            convert_to="mlprogram",
            compute_precision=prec,
            compute_units=ct.ComputeUnit.CPU_AND_NE,
        )

    def passes_gates(m: dict[str, float]) -> bool:
        return (
            m["min_beat_f1"] >= 98.0
            and m["min_db_f1"] >= 98.0
            and m["max_bpm_err"] <= 0.5
            and m["min_beat_corr"] >= 0.99
            and m["min_db_corr"] >= 0.985
        )

    base_ml = None
    for fp32_sens in (False, True):
        cand = convert_beat(fp32_sens)
        metrics = eval_beat_model(cand)
        print(
            f"Beat baseline fp32_sens={fp32_sens}: "
            f"beatF1={metrics['min_beat_f1']:.1f}% dbF1={metrics['min_db_f1']:.1f}% "
            f"bpmErr={metrics['max_bpm_err']:.3f}% r=({metrics['min_beat_corr']:.4f}, {metrics['min_db_corr']:.4f}) "
            f"ms={metrics['mean_ms']:.1f}"
        )
        if passes_gates(metrics):
            base_ml = cand
            break

    if base_ml is None:
        raise RuntimeError("BeatThisFinal0 baseline failed parity gates!")

    beat_work = WORK_DIR / "beat"
    if beat_work.exists():
        shutil.rmtree(beat_work)
    beat_work.mkdir(parents=True, exist_ok=True)

    print(
        f"\n{'Variant':<10} {'Pkg MiB':>8} {'Compiled MiB':>12} {'Beat F1':>9} {'DB F1':>8} "
        f"{'BPM Err':>9} {'Beat r':>8} {'DB r':>8} {'ms':>7} {'Pass':>6}"
    )
    candidates: list[tuple[int, str, Path, dict[str, float]]] = []
    for variant in ("fp16", "int8", "pal6", "pal4"):
        compressed = apply_compression(base_ml, variant)
        pkg_path = beat_work / f"BeatThisFinal0_{variant}.mlpackage"
        compressed.save(str(pkg_path))
        compiled_tmp = beat_work / f"compiled_{variant}"
        compiled_tmp.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            ["xcrun", "coremlcompiler", "compile", str(pkg_path), str(compiled_tmp)],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        mlc_path = compiled_tmp / f"{pkg_path.stem}.mlmodelc"
        pkg_mb = dir_size_bytes(pkg_path) / (1024 * 1024)
        mlc_mb = dir_size_bytes(mlc_path) / (1024 * 1024)

        reloaded = ct.models.MLModel(str(pkg_path), compute_units=ct.ComputeUnit.CPU_AND_NE)
        metrics = eval_beat_model(reloaded)
        passed = passes_gates(metrics)
        print(
            f"{variant:<10} {pkg_mb:>8.2f} {mlc_mb:>12.2f} {metrics['min_beat_f1']:>8.1f}% "
            f"{metrics['min_db_f1']:>7.1f}% {metrics['max_bpm_err']:>8.3f}% "
            f"{metrics['min_beat_corr']:>8.4f} {metrics['min_db_corr']:>8.4f} "
            f"{metrics['mean_ms']:>7.1f} {str(passed):>6}"
        )
        if passed:
            candidates.append((dir_size_bytes(mlc_path), variant, pkg_path, metrics))

    if not candidates:
        raise RuntimeError("No BeatThisFinal0 variant passed parity gates!")

    candidates.sort(key=lambda item: item[0])
    _, win_variant, win_pkg, _ = candidates[0]
    out_mlc = coreml_compile(win_pkg, MODELS_OUT_DIR, "BeatThisFinal0")
    print(f"--> Winner BeatThisFinal0: {win_variant} -> {out_mlc} ({dir_size_bytes(out_mlc)/(1024*1024):.2f} MiB)")
    return out_mlc


# ---------------------------------------------------------------------------
# Open-Unmix vocals conversion & parity benchmark
# ---------------------------------------------------------------------------


def build_vocals_umxhq(upstream_onnx: Path) -> Path:
    from coremltools.models.neural_network.quantization_utils import quantize_weights
    from openunmix import umxhq_spec

    print("\n=== Building VocalsUmxhq ===")
    curl_download(UMXHQ_VOCALS_URL, CHECKPOINTS_DIR / "vocals-b62c91ce.pth")
    models = umxhq_spec(targets=["vocals"], device="cpu", pretrained=True)
    vocals_model = models["vocals"].eval()

    audio = synth_voice_over_drums(seconds=20.0, sample_rate=44_100.0)
    spec = compute_vocal_stft(audio)
    usable_frames = spec.shape[3]
    assert usable_frames <= 960, f"Unexpected frames: {usable_frames}"
    padded = np.zeros((1, 2, 2049, 960), dtype=np.float32)
    padded[:, :, :, :usable_frames] = spec

    ort_sess = ort.InferenceSession(str(upstream_onnx), providers=["CPUExecutionProvider"])
    ort_in_name = ort_sess.get_inputs()[0].name
    ort_out = ort_sess.run(None, {ort_in_name: padded})[0]
    ort_curve = reduce_to_band_curve(padded, ort_out, usable_frames)

    with torch.no_grad():
        pt_out = vocals_model(torch.from_numpy(padded)).numpy()
    pt_curve = reduce_to_band_curve(padded, pt_out, usable_frames)
    print(
        f"PyTorch vs ONNX vocal curve: MAE={np.mean(np.abs(pt_curve - ort_curve)):.5f}, "
        f"r={pearson_r(pt_curve, ort_curve):.5f}"
    )

    with torch.no_grad():
        traced = torch.jit.trace(vocals_model, torch.from_numpy(padded))

    vocals_work = WORK_DIR / "vocals"
    if vocals_work.exists():
        shutil.rmtree(vocals_work)
    vocals_work.mkdir(parents=True, exist_ok=True)

    # Note: OpenUnmix's 3-layer BiLSTM triggers an E5RT BNNS runtime failure on iOS 27.2 Simulator
    # (`kernel id 266 does not support blocking`) when exported as an `mlprogram`. Using Core ML's
    # `neuralnetwork` backend (Espresso/BNNS/ANE) avoids that failure while keeping parity and
    # ~9 MiB size via 8-bit linear weight quantization.
    base_nn = ct.convert(
        traced,
        inputs=[ct.TensorType(name="spectrogram", shape=(1, 2, 2049, 960), dtype=np.float32)],
        outputs=[ct.TensorType(name="vocals", dtype=np.float32)],
        convert_to="neuralnetwork",
        compute_units=ct.ComputeUnit.CPU_AND_NE,
    )

    candidates: list[tuple[int, str, Path, dict[str, float]]] = []
    print(f"{'Variant':<16} {'Model MiB':>8} {'Compiled MiB':>12} {'Curve MAE':>10} {'Pearson r':>10} {'ms':>7} {'Pass':>6}")

    for variant in ("fp32", "int8"):
        nn_model = base_nn if variant == "fp32" else quantize_weights(base_nn, nbits=8)
        mlmodel_path = vocals_work / f"VocalsUmxhq_{variant}.mlmodel"
        nn_model.save(str(mlmodel_path))
        compiled_tmp = vocals_work / f"compiled_{variant}"
        compiled_tmp.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            ["xcrun", "coremlcompiler", "compile", str(mlmodel_path), str(compiled_tmp)],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        mlc_path = compiled_tmp / f"{mlmodel_path.stem}.mlmodelc"
        pkg_mb = dir_size_bytes(mlmodel_path) / (1024 * 1024)
        mlc_mb = dir_size_bytes(mlc_path) / (1024 * 1024)

        reloaded = ct.models.MLModel(str(mlmodel_path), compute_units=ct.ComputeUnit.CPU_AND_NE)
        t0 = time.perf_counter()
        out = reloaded.predict({"spectrogram": padded})
        dt_ms = (time.perf_counter() - t0) * 1000.0
        cm_out = np.asarray(out["vocals"]).astype(np.float32)
        cm_curve = reduce_to_band_curve(padded, cm_out, usable_frames)
        mae = float(np.mean(np.abs(cm_curve - ort_curve)))
        corr = pearson_r(cm_curve, ort_curve)
        passed = mae <= 0.025 and corr >= 0.98
        print(f"{variant:<16} {pkg_mb:>8.2f} {mlc_mb:>12.2f} {mae:>10.5f} {corr:>10.5f} {dt_ms:>7.1f} {str(passed):>6}")
        if passed:
            candidates.append((dir_size_bytes(mlc_path), variant, mlmodel_path, {"mae": mae, "corr": corr, "ms": dt_ms}))

    if not candidates:
        raise RuntimeError("No VocalsUmxhq variant passed parity gates!")

    candidates.sort(key=lambda item: item[0])
    _, win_tag, win_pkg, _ = candidates[0]
    out_mlc = coreml_compile(win_pkg, MODELS_OUT_DIR, "VocalsUmxhq")
    print(f"--> Winner VocalsUmxhq: {win_tag} -> {out_mlc} ({dir_size_bytes(out_mlc)/(1024*1024):.2f} MiB)")
    return out_mlc


# ---------------------------------------------------------------------------
# Generic FP32 ONNX -> Core ML utility (for future models e.g. SCNet FP32)
# ---------------------------------------------------------------------------


def convert_from_onnx(input_onnx: Path, output_dir: Path, compress: str) -> Path:
    model = onnx.load(str(input_onnx), load_external_data=False)
    found_quant_ops: set[str] = set()

    def walk(graph):
        for node in graph.node:
            if node.op_type in QUANTIZED_UNSUPPORTED_OPS:
                found_quant_ops.add(node.op_type)
            for attr in node.attribute:
                if attr.g is not None and attr.g.node:
                    walk(attr.g)
                for g in attr.graphs:
                    walk(g)

    walk(model.graph)
    if found_quant_ops:
        raise SystemExit(
            f"Refusing {input_onnx.name}: quantized/contrib ONNX ops detected {sorted(found_quant_ops)}. "
            "Quantized ONNX graphs cannot be converted cleanly via onnx2torch without double-quantization or "
            "unsupported contrib ops; export from the FP32 ONNX (e.g. model_stems_scnet.onnx) or PyTorch source instead."
        )

    import onnx2torch

    torch_model = onnx2torch.convert(str(input_onnx)).eval()
    sess = ort.InferenceSession(str(input_onnx), providers=["CPUExecutionProvider"])
    ct_inputs = []
    example_inputs = []
    for inp in sess.get_inputs():
        shape = [d if isinstance(d, int) and d > 0 else 1 for d in inp.shape]
        ct_inputs.append(ct.TensorType(name=inp.name, shape=tuple(shape), dtype=np.float32))
        example_inputs.append(torch.randn(*shape))

    with torch.no_grad():
        traced = torch.jit.trace(torch_model, example_inputs[0] if len(example_inputs) == 1 else tuple(example_inputs))

    mlmodel = ct.convert(
        traced,
        inputs=ct_inputs,
        minimum_deployment_target=ct.target.iOS17,
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        compute_units=ct.ComputeUnit.CPU_AND_NE,
    )
    if compress != "none":
        mlmodel = apply_compression(mlmodel, compress)

    name = input_onnx.stem
    WORK_DIR.mkdir(parents=True, exist_ok=True)
    pkg = WORK_DIR / f"{name}.mlpackage"
    if pkg.exists():
        shutil.rmtree(pkg)
    mlmodel.save(str(pkg))
    out_mlc = coreml_compile(pkg, output_dir, name)
    print(f"Compiled {out_mlc} ({dir_size_bytes(out_mlc)/(1024*1024):.2f} MiB)")
    return out_mlc


def main() -> int:
    parser = argparse.ArgumentParser(description="Convert and optimize BitChord Automix models to Core ML")
    sub = parser.add_subparsers(dest="cmd", required=True)
    sub.add_parser("sync-upstream", help="Download and verify upstream v1.10.1 ONNX reference models")
    sub.add_parser("build", help="Convert BeatThisFinal0 and VocalsUmxhq to optimized .mlmodelc bundles")

    from_onnx_p = sub.add_parser("from-onnx", help="Convert a future FP32 ONNX model to Core ML .mlmodelc")
    from_onnx_p.add_argument("input_onnx", type=Path)
    from_onnx_p.add_argument("--output", type=Path, default=MODELS_OUT_DIR)
    from_onnx_p.add_argument("--compress", choices=["none", "int8", "pal6", "pal4"], default="int8")

    args = parser.parse_args()
    if args.cmd == "sync-upstream":
        sync_upstream()
        return 0
    if args.cmd == "build":
        upstream = sync_upstream()
        beat_mlc = build_beat_this(upstream["beat_this_final0_q8.onnx"])
        vocal_mlc = build_vocals_umxhq(upstream["vocals_umxhq_int8.onnx"])
        total_mb = (dir_size_bytes(beat_mlc) + dir_size_bytes(vocal_mlc)) / (1024 * 1024)
        print(f"\nDone! Total compiled Core ML models size: {total_mb:.2f} MiB")
        return 0
    if args.cmd == "from-onnx":
        convert_from_onnx(args.input_onnx, args.output, args.compress)
        return 0
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
