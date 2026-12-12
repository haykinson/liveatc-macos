#!/usr/bin/env python3
"""Build a small US benchmark set from your own LiveATC recordings.

No public human-transcribed US LiveATC corpus exists (ATCO2/UWB are European, and
European-trained models lose a lot on US speech: one 2026 study saw 3.9% -> 30% WER).
So this cuts transmissions out of recordings the app already saves, and gives you
a TSV to correct by hand.

1. cut:    python make_us_set.py cut --recordings ~/Library/Application\\ Support/LiveATC/Recordings \\
               --out data/us --max-clips 150
2. draft:  run any engine on data/us.jsonl, then
           python make_us_set.py draft --out data/us --hyps hyps/us/<best>.jsonl
           (fills the 'text' column with that engine's guess so you only fix errors)
3. edit data/us/labels.tsv by hand (listen to each clip; fix 'text'; blank = drop clip)
4. import: python make_us_set.py import --out data/us   -> data/us.jsonl with real labels

The ICAO code is taken from the recording file name when present (KSFO-Twr-...).
"""
from __future__ import annotations

import argparse
import csv
import json
import re
import subprocess
from pathlib import Path

import numpy as np
import soundfile as sf

SR = 16000


def load_mp3(path: Path) -> np.ndarray:
    raw = subprocess.run(["ffmpeg", "-loglevel", "error", "-i", str(path), "-ac", "1", "-ar", str(SR),
                          "-f", "f32le", "-"], check=True, capture_output=True).stdout
    return np.frombuffer(raw, dtype=np.float32)


def segments(x: np.ndarray, hang=0.65, min_dur=0.7, max_dur=15.0, preroll=0.3):
    """Energy VAD with an adaptive noise floor, close to the app's capturer."""
    frame = int(0.02 * SR)
    n = len(x) // frame
    rms = np.sqrt(np.mean(x[: n * frame].reshape(n, frame) ** 2, axis=1) + 1e-12)
    floor = np.percentile(rms, 20)
    thresh = max(floor * 3.0, 0.01)
    speech = rms > thresh
    out, start, last = [], None, None
    for i, s in enumerate(speech):
        t = i * frame / SR
        if s:
            if start is None:
                start = t
            last = t
        if start is not None and (t - last > hang or t - start > max_dur):
            if last - start >= min_dur:
                out.append((max(0.0, start - preroll), last + 0.2))
            start = None
    if start is not None and last - start >= min_dur:
        out.append((max(0.0, start - preroll), last + 0.2))
    return out


def cmd_cut(a):
    rec = Path(a.recordings).expanduser()
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    files = sorted(rec.rglob("*.mp3"))
    if not files:
        raise SystemExit(f"no .mp3 recordings under {rec}")
    rows = []
    per_file = max(1, a.max_clips // len(files)) if a.spread else a.max_clips
    for f in files:
        icao = (re.match(r"([A-Z0-9]{3,4})[-_ ]", f.name) or [None, None])[1]
        x = load_mp3(f)
        taken = 0
        for (s, e) in segments(x):
            if len(rows) >= a.max_clips or taken >= per_file:
                break
            utt = f"us-{len(rows):05d}"
            clip = x[int(s * SR): int(e * SR)]
            p = out / f"{utt}.wav"
            sf.write(p, clip, SR, subtype="PCM_16")
            rows.append(dict(id=utt, audio=str(p.resolve()), text="", dataset="us",
                             duration=round(len(clip) / SR, 3), airport=icao, source=f.name,
                             start=round(s, 2)))
            taken += 1
        if len(rows) >= a.max_clips:
            break
    _write(out, rows)
    print(f"{len(rows)} clips from {len(files)} recordings -> {out}/labels.tsv")


def _write(out: Path, rows, manifest=True):
    if manifest:
        (out.parent / f"{out.name}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
    with open(out / "labels.tsv", "w", newline="") as fh:
        w = csv.writer(fh, delimiter="\t")
        w.writerow(["id", "airport", "duration", "audio", "text"])
        for r in rows:
            w.writerow([r["id"], r.get("airport") or "", r["duration"], r["audio"], r["text"]])


def _rows(out: Path):
    return [json.loads(l) for l in (out.parent / f"{out.name}.jsonl").read_text().splitlines() if l]


def cmd_draft(a):
    out = Path(a.out)
    rows = _rows(out)
    hyps = {j["id"]: j["hyp"] for j in map(json.loads, Path(a.hyps).read_text().splitlines()) if j}
    for r in rows:
        if not r["text"]:
            r["text"] = hyps.get(r["id"], "")
    _write(out, rows, manifest=False)  # manifest keeps empty text until import
    print(f"draft text filled from {a.hyps}; now edit {out}/labels.tsv")


def cmd_import(a):
    out = Path(a.out)
    rows = {r["id"]: r for r in _rows(out)}
    kept = []
    with open(out / "labels.tsv", newline="") as fh:
        for rec in csv.DictReader(fh, delimiter="\t"):
            t = (rec.get("text") or "").strip()
            if t and rec["id"] in rows:
                kept.append({**rows[rec["id"]], "text": t, "airport": rec.get("airport") or None})
    (out.parent / f"{out.name}.jsonl").write_text("".join(json.dumps(r) + "\n" for r in kept))
    print(f"{len(kept)} labeled clips -> {out.parent / (out.name + '.jsonl')}")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("cut")
    c.add_argument("--recordings", required=True)
    c.add_argument("--out", default="data/us")
    c.add_argument("--max-clips", type=int, default=150)
    c.add_argument("--spread", action="store_true", help="take clips evenly across recordings")
    d = sub.add_parser("draft")
    d.add_argument("--out", default="data/us")
    d.add_argument("--hyps", required=True)
    i = sub.add_parser("import")
    i.add_argument("--out", default="data/us")
    a = ap.parse_args()
    {"cut": cmd_cut, "draft": cmd_draft, "import": cmd_import}[a.cmd](a)


if __name__ == "__main__":
    main()
