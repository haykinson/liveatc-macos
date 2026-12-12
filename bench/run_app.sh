#!/usr/bin/env bash
# Run one LiveATC --benchmark engine through LaunchServices. Launching the
# binary directly from a shell aborts on the speech-recognition TCC check,
# so go through `open`, with absolute paths.
#   ./run_app.sh <engine> <manifest> <out> [limit] [--model m]
set -euo pipefail
cd "$(dirname "$0")"
ENGINE=$1; MAN=$2; OUT=$3; LIMIT=${4:-0}; shift $(( $# < 4 ? $# : 4 ))
abs() { python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$1"; }
mkdir -p "$(dirname "$OUT")" logs
LOG=$(abs "logs/$(basename "$OUT" .jsonl)-$(basename "$MAN" .jsonl).log")
open -W -n --stderr "$LOG" ../LiveATC.app --args --benchmark --engine "$ENGINE" \
  --manifest "$(abs "$MAN")" --out "$(abs "$OUT")" --limit "$LIMIT" "$@"
tail -2 "$LOG"
