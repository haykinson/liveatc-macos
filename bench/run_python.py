#!/usr/bin/env python3
"""Run a Python ASR engine over a manifest and write hypotheses as JSONL
({"id", "hyp", "seconds"}), the same format the app's --benchmark mode writes.

  python run_python.py --manifest data/atcasr.jsonl --engine hf-whisper \\
      --model jacktol/whisper-large-v3-finetuned-for-ATC --out hyps/atcasr/jacktol-large.jsonl

Engines (each imports its own deps lazily, install only what you test):
  hf-whisper   transformers Whisper (any HF repo; --prompt for context priming)   [torch, transformers]
  mlx-whisper  mlx-community Whisper repos, fast on Apple Silicon                 [mlx-whisper]
  parakeet-mlx Parakeet TDT/CTC via MLX (mlx-community/parakeet-tdt-0.6b-v3 ...)  [parakeet-mlx]
  nemo         NeMo .nemo checkpoints, e.g. qenneth/parakeet-tdt-0.6b-v3-finetuned-for-ATC [nemo_toolkit[asr]]
  hf-asr       generic transformers ASR pipeline (Moonshine, wav2vec2, ...)      [torch, transformers]

--preprocess applies the same chain to every engine:
  none | peak (the app's peak normalisation to 0.85) | radio (300-3400 Hz band-pass + peak)
"""
from __future__ import annotations

import argparse
import json
import time
from pathlib import Path

import numpy as np
import soundfile as sf


def load(path: str) -> np.ndarray:
    x, sr = sf.read(path, dtype="float32", always_2d=True)
    x = x.mean(axis=1)
    assert sr == 16000, f"{path}: expected 16 kHz, got {sr}"
    return x


def preprocess(x: np.ndarray, mode: str) -> np.ndarray:
    if mode in ("radio",):
        from scipy.signal import butter, sosfiltfilt
        sos = butter(4, [300, 3400], btype="bandpass", fs=16000, output="sos")
        x = sosfiltfilt(sos, x).astype(np.float32)
    if mode in ("peak", "radio"):
        peak = float(np.max(np.abs(x))) if len(x) else 0.0
        if peak > 0.005:
            x = x * min(0.85 / peak, 25.0)
    return x.astype(np.float32)


# ---------------------------------------------------------------- engines
class HFWhisper:
    def __init__(self, model, prompt=None, beams=1, **_):
        import torch
        from transformers import WhisperForConditionalGeneration, WhisperProcessor
        self.torch = torch
        self.device = "mps" if torch.backends.mps.is_available() else ("cuda" if torch.cuda.is_available() else "cpu")
        self.dtype = torch.float16 if self.device != "cpu" else torch.float32
        self.proc = WhisperProcessor.from_pretrained(model)
        self.model = WhisperForConditionalGeneration.from_pretrained(model, torch_dtype=self.dtype).to(self.device).eval()
        self.prompt_ids = self.proc.get_prompt_ids(prompt, return_tensors="pt").to(self.device) if prompt else None
        self.prompt_text = (prompt or "").strip()
        self.beams = beams
        self.english_only = model.endswith(".en") or ".en-" in model

    def __call__(self, x):
        feats = self.proc(x, sampling_rate=16000, return_tensors="pt").input_features.to(self.device, self.dtype)
        kw = dict(max_new_tokens=200, num_beams=self.beams)
        if not self.english_only:
            kw.update(language="en", task="transcribe")
        if self.prompt_ids is not None:
            kw["prompt_ids"] = self.prompt_ids
        with self.torch.inference_mode():
            ids = self.model.generate(feats, **kw)
        text = self.proc.batch_decode(ids, skip_special_tokens=True)[0].strip()
        # some transformers versions echo the prompt in the output
        if self.prompt_text and text.startswith(self.prompt_text):
            text = text[len(self.prompt_text):]
        return text.strip()


class MLXWhisper:
    def __init__(self, model, prompt=None, **_):
        import mlx_whisper
        self.m, self.model, self.prompt = mlx_whisper, model, prompt

    def __call__(self, x):
        r = self.m.transcribe(x, path_or_hf_repo=self.model, language="en", initial_prompt=self.prompt,
                              temperature=0.0, condition_on_previous_text=False, without_timestamps=True)
        return r["text"].strip()


class ParakeetMLX:
    def __init__(self, model, **_):
        from parakeet_mlx import from_pretrained
        import tempfile
        self.model = from_pretrained(model)
        self.tmp = Path(tempfile.mkdtemp())

    def __call__(self, x):
        p = self.tmp / "clip.wav"
        sf.write(p, x, 16000)
        return self.model.transcribe(str(p)).text.strip()


class NeMo:
    def __init__(self, model, **_):
        import nemo.collections.asr as nemo_asr
        if model.endswith(".nemo"):
            self.model = nemo_asr.models.ASRModel.restore_from(model)
        else:
            self.model = nemo_asr.models.ASRModel.from_pretrained(model)
        self.model.eval()

    def __call__(self, x):
        out = self.model.transcribe([x], verbose=False)
        o = out[0] if isinstance(out, list) else out
        if isinstance(o, list):
            o = o[0]
        return (o.text if hasattr(o, "text") else str(o)).strip()


class HFASR:
    def __init__(self, model, **_):
        import torch
        from transformers import pipeline
        dev = "mps" if torch.backends.mps.is_available() else -1
        self.pipe = pipeline("automatic-speech-recognition", model=model, device=dev)

    def __call__(self, x):
        return self.pipe({"raw": x, "sampling_rate": 16000})["text"].strip()


ENGINES = {"hf-whisper": HFWhisper, "mlx-whisper": MLXWhisper, "parakeet-mlx": ParakeetMLX,
           "nemo": NeMo, "hf-asr": HFASR}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--engine", required=True, choices=ENGINES)
    ap.add_argument("--model", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--prompt", default=None, help="Whisper initial prompt (vocabulary / context priming)")
    ap.add_argument("--beams", type=int, default=1)
    ap.add_argument("--preprocess", default="none", choices=["none", "peak", "radio"])
    ap.add_argument("--limit", type=int, default=0)
    args = ap.parse_args()

    rows = [json.loads(l) for l in Path(args.manifest).read_text().splitlines() if l.strip()]
    if args.limit:
        rows = rows[: args.limit]
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    done = set()
    if out.exists():  # resume
        done = {json.loads(l)["id"] for l in out.read_text().splitlines() if l.strip()}

    t0 = time.time()
    engine = ENGINES[args.engine](model=args.model, prompt=args.prompt, beams=args.beams)
    print(f"loaded {args.engine}:{args.model} in {time.time() - t0:.1f}s")
    engine(np.zeros(16000, dtype=np.float32))  # warm-up, not timed

    with open(out, "a") as fh:
        for k, r in enumerate(rows):
            if r["id"] in done:
                continue
            x = preprocess(load(r["audio"]), args.preprocess)
            t = time.time()
            try:
                hyp = engine(x)
            except Exception as e:  # keep going; record the failure as an empty hypothesis
                print(f"  {r['id']}: ERROR {e}")
                hyp = ""
            dt = time.time() - t
            fh.write(json.dumps(dict(id=r["id"], hyp=hyp, seconds=round(dt, 4))) + "\n")
            fh.flush()
            if k % 25 == 0:
                print(f"  [{k + 1}/{len(rows)}] {dt:.2f}s  {hyp[:80]}")


if __name__ == "__main__":
    main()
