#!/usr/bin/env python3
"""Download public labeled ATC test sets and write 16 kHz mono WAV clips plus a
JSONL manifest that every engine (Python or the Swift app) reads.

  python prepare_data.py --out data            # all public sets
  python prepare_data.py --out data --sets atcasr --limit 200
  python prepare_data.py --out data --codec-sim # also make LiveATC-like MP3 copies

Manifest line: {"id", "audio", "text", "dataset", "duration"}

Sets (all European; see README for the US gap and the contamination caveats):
  atcasr : jacktol/ATC-ASR-Dataset, test split (UWB-ATCC + ATCO2-1h mix). Held out
           from the jacktol Whisper and qenneth Parakeet ATC fine-tunes.
  atco2  : Jzuluaga/atco2_corpus_1h (real VHF from LKPR/LSGS/LSZH/YSSY...). Was in
           the *training* data of the ATC fine-tunes above, so only fair for
           general-purpose models.
  uwb    : Jzuluaga/uwb_atcc, test split (Czech controllers/pilots, noisy).
"""
from __future__ import annotations

import argparse
import io
import json
import shutil
import subprocess
from pathlib import Path

import numpy as np
import soundfile as sf

SETS = {
    "atcasr": ("jacktol/ATC-ASR-Dataset", None, "test"),
    "atco2": ("Jzuluaga/atco2_corpus_1h", None, "test"),
    "uwb": ("Jzuluaga/uwb_atcc", None, "test"),
}
TEXT_COLS = ("text", "transcription", "sentence", "transcript", "normalized_text")


def resample(x: np.ndarray, sr: int, target: int = 16000) -> np.ndarray:
    if sr == target:
        return x.astype(np.float32)
    try:
        import soxr
        return soxr.resample(x, sr, target).astype(np.float32)
    except ImportError:
        from scipy.signal import resample_poly
        from math import gcd
        g = gcd(sr, target)
        return resample_poly(x, target // g, sr // g).astype(np.float32)


def decode(audio_field) -> tuple[np.ndarray, int]:
    if audio_field.get("bytes"):
        data, sr = sf.read(io.BytesIO(audio_field["bytes"]), dtype="float32", always_2d=True)
    else:
        data, sr = sf.read(audio_field["path"], dtype="float32", always_2d=True)
    return data.mean(axis=1), sr


def codec_sim(wav: Path, out: Path):
    """Round-trip through the kind of MP3 LiveATC serves (mono, 22.05 kHz, 16 kbps)
    so models are tested on the same artifacts the app actually decodes."""
    mp3 = out.with_suffix(".mp3")
    subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", str(wav), "-ac", "1", "-ar", "22050",
                    "-b:a", "16k", str(mp3)], check=True)
    subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-i", str(mp3), "-ac", "1", "-ar", "16000",
                    str(out)], check=True)
    mp3.unlink()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="data")
    ap.add_argument("--sets", nargs="+", default=list(SETS))
    ap.add_argument("--limit", type=int, default=0, help="max clips per set (0 = all)")
    ap.add_argument("--codec-sim", action="store_true", help="also write <set>_mp3 copies")
    args = ap.parse_args()

    from datasets import Audio, load_dataset

    out = Path(args.out)
    for name in args.sets:
        repo, config, split = SETS[name]
        print(f"== {name}: {repo} [{split}]")
        ds = load_dataset(repo, config, split=split)
        ds = ds.cast_column("audio", Audio(decode=False))
        text_col = next((c for c in TEXT_COLS if c in ds.column_names), None)
        if text_col is None:
            raise SystemExit(f"{repo}: no transcript column in {ds.column_names}")
        clip_dir = out / name
        clip_dir.mkdir(parents=True, exist_ok=True)
        rows = []
        for i, ex in enumerate(ds):
            if args.limit and i >= args.limit:
                break
            x, sr = decode(ex["audio"])
            x = resample(x, sr)
            utt = f"{name}-{i:05d}"
            path = clip_dir / f"{utt}.wav"
            sf.write(path, x, 16000, subtype="PCM_16")
            rows.append(dict(id=utt, audio=str(path.resolve()), text=ex[text_col],
                             dataset=name, duration=round(len(x) / 16000, 3)))
        man = out / f"{name}.jsonl"
        man.write_text("".join(json.dumps(r) + "\n" for r in rows))
        print(f"   {len(rows)} clips, {sum(r['duration'] for r in rows)/60:.1f} min -> {man}")

        if args.codec_sim:
            if not shutil.which("ffmpeg"):
                raise SystemExit("--codec-sim needs ffmpeg (brew install ffmpeg)")
            sim_dir = out / f"{name}_mp3"
            sim_dir.mkdir(exist_ok=True)
            sim_rows = []
            for r in rows:
                p = sim_dir / Path(r["audio"]).name
                codec_sim(Path(r["audio"]), p)
                sim_rows.append({**r, "id": r["id"] + "-mp3", "audio": str(p.resolve()),
                                 "dataset": f"{name}_mp3"})
            (out / f"{name}_mp3.jsonl").write_text("".join(json.dumps(r) + "\n" for r in sim_rows))
            print(f"   codec-sim copies -> {out / (name + '_mp3.jsonl')}")


if __name__ == "__main__":
    main()
