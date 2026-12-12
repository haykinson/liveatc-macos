#!/usr/bin/env bash
# Run the app's current recognizers (via LiveATC --benchmark) and the main
# Python candidates over one prepared set, then score everything.
#   ./run_baseline.sh atcasr [limit]
set -euo pipefail
cd "$(dirname "$0")"
SET=${1:-atcasr}
LIMIT=${2:-0}
MAN=data/$SET.jsonl
OUT=hyps/$SET
APP=../LiveATC.app/Contents/MacOS/LiveATC
mkdir -p "$OUT"

if [ ! -x "$APP" ]; then (cd .. && ./build_app.sh); fi

# --- current app engines
for e in apple apple-ondevice apple-nocontext speechtranscriber dictation; do
  "$APP" --benchmark --engine $e --manifest "$MAN" --out "$OUT/app-$e.jsonl" --limit $LIMIT || echo "!! $e failed"
done
for m in atc turbo base; do
  "$APP" --benchmark --engine whisperkit --model $m --manifest "$MAN" --out "$OUT/app-whisperkit-$m.jsonl" --limit $LIMIT || echo "!! whisperkit $m failed"
done

# --- python candidates
PY="python run_python.py --manifest $MAN --limit $LIMIT"
$PY --engine parakeet-mlx --model mlx-community/parakeet-tdt-0.6b-v3 --out "$OUT/parakeet-tdt-0.6b-v3.jsonl" || true
$PY --engine parakeet-mlx --model mlx-community/parakeet-tdt-0.6b-v2 --out "$OUT/parakeet-tdt-0.6b-v2.jsonl" || true
$PY --engine nemo --model qenneth/parakeet-tdt-0.6b-v3-finetuned-for-ATC --out "$OUT/parakeet-v3-atc-qenneth.jsonl" || true
$PY --engine hf-whisper --model jacktol/whisper-large-v3-finetuned-for-ATC --out "$OUT/hf-jacktol-large-v3-atc.jsonl" || true
$PY --engine hf-whisper --model jacktol/whisper-medium.en-fine-tuned-for-ATC --out "$OUT/hf-jacktol-medium.en-atc.jsonl" || true
$PY --engine mlx-whisper --model mlx-community/whisper-large-v3-turbo --out "$OUT/mlx-whisper-turbo.jsonl" || true
$PY --engine hf-asr --model UsefulSensors/moonshine-base --out "$OUT/moonshine-base.jsonl" || true

python score.py --data data --hyps hyps --sets "$SET" --details results/details
